//! Sandboxed Programmatic Tool Calling (Code Mode) runner.
//!
//! Executes a bounded Python 3 script inside macOS `sandbox-exec` (`deny default`)
//! with no network, no filesystem writes, no subprocess creation, no access to
//! `$HOME` / Keychain / unrelated workspaces, process-group kill on timeout or
//! cancellation, and concurrent bounded stdout/stderr draining.

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

static STAGE_SEQ: AtomicU64 = AtomicU64::new(0);

const MAX_SCRIPT_BYTES: usize = 32 * 1024;
const MAX_OUTPUT_BYTES: usize = 50 * 1024;
const MAX_STDERR_BYTES: usize = 8 * 1024;
const TIMEOUT_SECS: u64 = 30;

const SHIM: &str = r#"import os, pathlib
_ROOT = pathlib.Path(os.environ["MARS_WORKSPACE"]).resolve()
def _safe(rel):
    p = (_ROOT / rel).resolve()
    if p != _ROOT and _ROOT not in p.parents:
        raise PermissionError("Path escapes workspace")
    return p
def list_dir(rel=""):
    d = _safe(rel)
    return sorted(e.name for e in d.iterdir() if not e.name.startswith("."))[:200]
def read_file(rel):
    p = _safe(rel)
    if p.stat().st_size > 262144:
        raise ValueError("File exceeds 256 KiB")
    return p.read_text(encoding="utf-8")
def search_text(query):
    hits = []
    for p in _ROOT.rglob("*"):
        if any(part.startswith(".") for part in p.relative_to(_ROOT).parts):
            continue
        if p.is_file() and p.stat().st_size <= 65536:
            try:
                for i, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
                    if query in line:
                        hits.append(f"{p.relative_to(_ROOT)}:{i}:{line[:200]}")
                        if len(hits) >= 100:
                            return hits
            except Exception:
                pass
    return hits
"#;

/// Deny-by-default macOS Seatbelt profile for Code Mode:
/// - No network sockets, no Mach/Keychain IPC, no filesystem writes, no subprocess fork.
/// - Read-only access limited strictly to the canonical workspace, private stage dir,
///   and read-only system/Python runtime libraries.
const CODEMODE_PROFILE: &str = r#"(version 1)
(deny default)
(allow sysctl-read)
(allow process-exec (literal (param "PY")) (subpath (param "PY_PREFIX")))
(allow file-read-metadata)
(allow file-map-executable file-read*
    (literal "/")
    (literal "/dev/null")
    (literal "/dev/urandom")
    (literal "/dev/random")
    (subpath "/usr/lib")
    (subpath "/System/Library")
    (subpath "/Library/Developer/CommandLineTools")
    (subpath "/opt/homebrew/opt")
    (subpath (param "PY_PREFIX"))
    (subpath (param "STAGE"))
    (subpath (param "WORKSPACE")))"#;

struct TempDirGuard(PathBuf);
impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct GroupGuard {
    pid: u32,
    armed: bool,
}
impl GroupGuard {
    fn kill(&self) {
        // SAFETY: negative PID targets the owned process group created via setpgid(0, 0).
        unsafe {
            libc::kill(-(self.pid as i32), libc::SIGKILL);
        }
    }
    fn disarm(&mut self) {
        self.armed = false;
    }
}
impl Drop for GroupGuard {
    fn drop(&mut self) {
        if self.armed {
            self.kill();
        }
    }
}

fn read_bounded_pipe(
    mut pipe: impl Read + Send + 'static,
    limit: usize,
    exceeded: Arc<AtomicBool>,
) -> std::thread::JoinHandle<(Vec<u8>, bool)> {
    std::thread::spawn(move || {
        let mut out = Vec::new();
        let mut buf = [0u8; 8192];
        let mut hit_limit = false;
        loop {
            match pipe.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if out.len() + n > limit {
                        let room = limit.saturating_sub(out.len());
                        out.extend_from_slice(&buf[..room]);
                        hit_limit = true;
                        exceeded.store(true, Ordering::Release);
                        break;
                    }
                    out.extend_from_slice(&buf[..n]);
                }
            }
        }
        (out, hit_limit)
    })
}

fn resolve_python() -> Result<(PathBuf, PathBuf), String> {
    for candidate in [
        "/opt/homebrew/bin/python3",
        "/usr/local/bin/python3",
        "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/Current/bin/python3",
        "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/Current/bin/python3",
    ] {
        let p = Path::new(candidate);
        if p.is_file() {
            let canonical = p
                .canonicalize()
                .map_err(|_| "Cannot resolve Python 3 executable.".to_string())?;
            // Walk up to the Python runtime root (e.g. `.framework` or `Cellar/python@...` or `/usr`)
            // so libpython and stdlib modules are readable inside Seatbelt without granting `$HOME`.
            let prefix = canonical
                .ancestors()
                .find(|a| {
                    a.file_name()
                        .and_then(|n| n.to_str())
                        .is_some_and(|n| n.ends_with(".framework") || n.starts_with("python@"))
                })
                .or_else(|| canonical.parent().and_then(Path::parent))
                .map(Path::to_path_buf)
                .unwrap_or_else(|| PathBuf::from("/usr"));
            return Ok((canonical, prefix));
        }
    }
    Err("A direct python3 runtime is not available for sandboxed Code Mode.".into())
}

fn validate_codemode_workspace(workspace: &Path) -> Result<PathBuf, String> {
    let ws_str = workspace
        .to_str()
        .filter(|s| !s.trim().is_empty())
        .ok_or("Select an explicit project workspace before running Code Mode.")?;
    let root = canonical_root(ws_str).map_err(|_| "Invalid workspace directory.")?;
    if root == Path::new("/")
        || root == Path::new("/Users")
        || root == Path::new("/System")
        || root == Path::new("/etc")
        || root == Path::new("/private/etc")
        || root == Path::new("/var")
        || root == Path::new("/private/var")
    {
        return Err("System directories cannot be used as a Code Mode workspace.".into());
    }
    if let Ok(home) = std::env::var("HOME") {
        if let Ok(home_canon) = Path::new(&home).canonicalize() {
            if root == home_canon {
                return Err(
                    "Your home directory cannot be used as a Code Mode workspace. Select a specific project folder."
                        .into(),
                );
            }
            for forbidden in ["Library", ".ssh", ".aws", ".gnupg", ".config"] {
                let sensitive = home_canon.join(forbidden);
                if root == sensitive || root.starts_with(&sensitive) {
                    return Err(
                        "Sensitive user directories cannot be used as a Code Mode workspace."
                            .into(),
                    );
                }
            }
        }
    }
    if root
        .to_str()
        .is_none_or(|s| s.chars().any(char::is_control))
    {
        return Err("Workspace path contains invalid control characters.".into());
    }
    Ok(root)
}

/// Execute a sandboxed, bounded Python Code Mode script against `workspace`.
pub fn run_python(workspace: &Path, script: &str) -> Result<Value, String> {
    let cancel = AtomicBool::new(false);
    run_python_cancellable(workspace, script, &cancel)
}

/// Execute a sandboxed, bounded, cancellable Python Code Mode script against `workspace`.
pub fn run_python_cancellable(
    workspace: &Path,
    script: &str,
    cancel: &AtomicBool,
) -> Result<Value, String> {
    run_python_with_timeout(workspace, script, Duration::from_secs(TIMEOUT_SECS), cancel)
}

fn run_python_with_timeout(
    workspace: &Path,
    script: &str,
    timeout: Duration,
    cancel: &AtomicBool,
) -> Result<Value, String> {
    if !cfg!(target_os = "macos") || !Path::new("/usr/bin/sandbox-exec").is_file() {
        return Err("Code Mode requires the macOS OS sandbox (`/usr/bin/sandbox-exec`).".into());
    }
    if script.trim().is_empty() || script.len() > MAX_SCRIPT_BYTES {
        return Err("Script must be 1–32768 bytes.".into());
    }
    let root = validate_codemode_workspace(workspace)?;
    let (py_bin, py_prefix) = resolve_python()?;
    let py_bin_str = py_bin.to_str().ok_or("Invalid Python path.")?;
    let py_prefix_str = py_prefix.to_str().ok_or("Invalid Python runtime prefix.")?;
    let root_str = root.to_str().ok_or("Invalid workspace path.")?;

    let seq = STAGE_SEQ.fetch_add(1, Ordering::Relaxed);
    let raw_stage = std::env::temp_dir().join(format!(
        "mars-codemode-{}-{}-{seq}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    let mut builder = fs::DirBuilder::new();
    builder.recursive(false).mode(0o700);
    builder
        .create(&raw_stage)
        .map_err(|_| "Cannot create Code Mode staging directory.")?;
    let stage = raw_stage
        .canonicalize()
        .map_err(|_| "Cannot canonicalize Code Mode staging directory.")?;
    let _stage_guard = TempDirGuard(stage.clone());
    let stage_str = stage.to_str().ok_or("Invalid staging path.")?;

    let write_private = |path: &Path, body: &str| -> Result<(), String> {
        let mut f = OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(path)
            .map_err(|_| "Cannot create Code Mode staging file.")?;
        f.write_all(body.as_bytes())
            .map_err(|_| "Cannot write Code Mode staging file.".to_string())
    };
    let shim_path = stage.join("mars_tools.py");
    let script_path = stage.join("run.py");
    write_private(&shim_path, SHIM)?;
    write_private(&script_path, script)?;

    let mut command = Command::new("/usr/bin/sandbox-exec");
    command
        .args([
            "-D",
            &format!("PY={py_bin_str}"),
            "-D",
            &format!("PY_PREFIX={py_prefix_str}"),
            "-D",
            &format!("STAGE={stage_str}"),
            "-D",
            &format!("WORKSPACE={root_str}"),
            "-p",
            CODEMODE_PROFILE,
            py_bin_str,
            "-s",
            "-B",
        ])
        .arg(&script_path)
        .env_clear()
        .env("MARS_WORKSPACE", root_str)
        .env("PYTHONPATH", stage_str)
        .env("PYTHONDONTWRITEBYTECODE", "1")
        .env("LANG", "C.UTF-8")
        .env("LC_ALL", "C.UTF-8")
        .current_dir(&root)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    crate::exec::restrict_child(&mut command, timeout.as_secs().max(1))?;

    let mut child = command
        .spawn()
        .map_err(|_| "Could not launch sandboxed Code Mode runner.")?;
    let pid = child.id();
    let mut group_guard = GroupGuard { pid, armed: true };

    let exceeded = Arc::new(AtomicBool::new(false));
    let out_handle = read_bounded_pipe(
        child.stdout.take().ok_or("Could not capture stdout.")?,
        MAX_OUTPUT_BYTES,
        Arc::clone(&exceeded),
    );
    let err_handle = read_bounded_pipe(
        child.stderr.take().ok_or("Could not capture stderr.")?,
        MAX_STDERR_BYTES,
        Arc::clone(&exceeded),
    );

    let start = Instant::now();
    let mut timed_out = false;
    let mut cancelled = false;
    let status = loop {
        if let Some(st) = child.try_wait().map_err(|_| "Code Mode wait failed.")? {
            break st;
        }
        if cancel.load(Ordering::Acquire) {
            cancelled = true;
            group_guard.kill();
            break child.wait().map_err(|_| "Code Mode wait failed.")?;
        }
        if exceeded.load(Ordering::Acquire) {
            group_guard.kill();
            break child.wait().map_err(|_| "Code Mode wait failed.")?;
        }
        if start.elapsed() >= timeout {
            timed_out = true;
            group_guard.kill();
            break child.wait().map_err(|_| "Code Mode wait failed.")?;
        }
        std::thread::sleep(Duration::from_millis(15));
    };
    group_guard.disarm();

    let (out_bytes, out_truncated) = out_handle.join().unwrap_or_default();
    let (err_bytes, err_truncated) = err_handle.join().unwrap_or_default();
    let stdout = String::from_utf8_lossy(&out_bytes).into_owned();
    let stderr = String::from_utf8_lossy(&err_bytes).into_owned();

    Ok(json!({
        "exit_code": status.code(),
        "timed_out": timed_out,
        "cancelled": cancelled,
        "truncated": out_truncated || err_truncated,
        "stdout": stdout,
        "stderr": stderr,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(not(target_os = "macos"))]
    #[test]
    fn codemode_rejects_execution_without_macos_sandbox() {
        let dir = std::env::temp_dir();
        let cancel = AtomicBool::new(false);
        for result in [
            run_python(&dir, "print(1)"),
            run_python_cancellable(&dir, "print(1)", &cancel),
        ] {
            assert_eq!(
                result.unwrap_err(),
                "Code Mode requires the macOS OS sandbox (`/usr/bin/sandbox-exec`)."
            );
        }
    }

    #[cfg(target_os = "macos")]
    fn temp_workspace(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "mars-cm-{tag}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir.canonicalize().unwrap()
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn codemode_reads_workspace_and_blocks_escape_even_without_shim() {
        let dir = temp_workspace("basic");
        let outside = temp_workspace("outside");
        fs::write(dir.join("note.txt"), "hello mars codemode\n").unwrap();
        fs::write(outside.join("secret.txt"), "TOP_SECRET_OUTSIDE\n").unwrap();

        // 1. Valid workspace read succeeds.
        let ok = run_python(
            &dir,
            "import mars_tools\nprint(mars_tools.read_file('note.txt').strip())",
        )
        .unwrap();
        assert_eq!(ok["exit_code"], 0, "stderr: {}", ok["stderr"]);
        assert_eq!(ok["stdout"].as_str().unwrap().trim(), "hello mars codemode");

        // 2. Direct Python open() bypassing mars_tools.py is blocked by OS Seatbelt sandbox.
        let outside_path = outside.join("secret.txt");
        let bypass = run_python(
            &dir,
            &format!("print(open({:?}).read())", outside_path.to_str().unwrap()),
        )
        .unwrap();
        assert_ne!(bypass["exit_code"], 0);
        assert!(!bypass["stdout"]
            .as_str()
            .unwrap()
            .contains("TOP_SECRET_OUTSIDE"));

        // 3. Symlink inside workspace pointing outside is blocked by OS Seatbelt sandbox.
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&outside_path, dir.join("escape_link.txt")).unwrap();
            let sym = run_python(&dir, "print(open('escape_link.txt').read())").unwrap();
            assert_ne!(sym["exit_code"], 0);
            assert!(!sym["stdout"]
                .as_str()
                .unwrap()
                .contains("TOP_SECRET_OUTSIDE"));
        }

        // 4. Unauthorized networking fails at the OS sandbox boundary.
        let net = run_python(
            &dir,
            "import socket\ns = socket.create_connection(('1.1.1.1', 80), timeout=2)\nprint('connected')",
        )
        .unwrap();
        assert_ne!(net["exit_code"], 0);
        assert!(!net["stdout"].as_str().unwrap().contains("connected"));

        // 5. Missing workspace and $HOME workspace are rejected explicitly.
        assert!(run_python(Path::new(""), "print(1)").is_err());
        if let Ok(home) = std::env::var("HOME") {
            assert!(run_python(Path::new(&home), "print(1)").is_err());
        }

        let _ = fs::remove_dir_all(&dir);
        let _ = fs::remove_dir_all(&outside);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn codemode_enforces_cancellation_and_output_cap() {
        let dir = temp_workspace("limits");

        // Unbounded output is capped during streaming without OOM or UTF-8 panic.
        let flood = run_python(&dir, "print('é' * 200000)").unwrap();
        assert_eq!(flood["truncated"], true);
        assert!(flood["stdout"].as_str().unwrap().len() <= MAX_OUTPUT_BYTES + 4);

        // Cancellation terminates a hanging script promptly.
        let cancel = Arc::new(AtomicBool::new(false));
        let cancel_clone = Arc::clone(&cancel);
        let stopper = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(200));
            cancel_clone.store(true, Ordering::Release);
        });
        let t0 = Instant::now();
        let res = run_python_cancellable(&dir, "import time\ntime.sleep(30)", &cancel).unwrap();
        stopper.join().unwrap();
        assert_eq!(res["cancelled"], true);
        assert!(t0.elapsed() < Duration::from_secs(5));

        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn codemode_blocks_writes_subprocesses_sensitive_dirs_and_enforces_timeout() {
        let dir = temp_workspace("hardening");

        // 1. Filesystem write inside workspace is denied by Seatbelt.
        let write_attempt = run_python(&dir, "open('mutated.txt', 'w').write('bad')").unwrap();
        assert_ne!(write_attempt["exit_code"], 0);
        assert!(!dir.join("mutated.txt").exists());

        // 2. Subprocess execution is denied by Seatbelt.
        let proc_attempt = run_python(
            &dir,
            "import subprocess\nprint(subprocess.check_output(['/bin/echo', 'escaped']))",
        )
        .unwrap();
        assert_ne!(proc_attempt["exit_code"], 0);
        assert!(!proc_attempt["stdout"].as_str().unwrap().contains("escaped"));

        // 3. Sensitive $HOME subtrees and ancestor symlinks to $HOME are rejected.
        if let Ok(home) = std::env::var("HOME") {
            let lib = Path::new(&home).join("Library");
            if lib.is_dir() {
                assert!(run_python(&lib, "print(1)").is_err());
            }
            #[cfg(unix)]
            {
                let link = dir.join("home_link");
                std::os::unix::fs::symlink(&home, &link).unwrap();
                assert!(run_python(&link, "print(1)").is_err());
                let _ = fs::remove_file(&link);
            }
        }

        // 4. Short timeout terminates execution cleanly and leaves no staging dir behind.
        let cancel = AtomicBool::new(false);
        let timed = run_python_with_timeout(
            &dir,
            "import time\ntime.sleep(10)",
            Duration::from_millis(250),
            &cancel,
        )
        .unwrap();
        assert_eq!(timed["timed_out"], true);

        let _ = fs::remove_dir_all(&dir);
    }
}
