//! Constrained command execution: direct argv spawning without a shell,
//! sanitized environment, workspace cwd, bounded output and an owned process
//! group that is terminated on cancellation, timeout or overflow.
pub mod guard;
#[cfg(unix)]
use std::os::unix::process::CommandExt;
use std::{
    io::{Read, Write},
    path::Path,
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};

pub const MAX_ARGS: usize = 64;
pub const MAX_ARG_BYTES: usize = 4096;
pub const MAX_COMMAND_BYTES: usize = 16384;
pub const MAX_OUTPUT_BYTES: usize = 131072;
pub const MAX_TIMEOUT_SECONDS: u64 = 60;
const READER_LIMIT: usize = MAX_OUTPUT_BYTES;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Outcome {
    pub exit_code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
    pub truncated: bool,
    pub timed_out: bool,
    pub cancelled: bool,
    pub duration_ms: u64,
}

fn invalid(message: &str) -> String {
    message.to_owned()
}

/// Validate and canonicalize one direct executable invocation.
pub fn prepare(
    program: &str,
    args: &[String],
    timeout_seconds: Option<u64>,
) -> Result<(String, Vec<String>, u64), String> {
    if program.is_empty()
        || program.len() > 4096
        || program.contains('\0')
        || !Path::new(program).is_absolute()
    {
        return Err(invalid("Program must be an absolute path."));
    }
    if args.len() > MAX_ARGS
        || args.iter().any(|arg| {
            arg.len() > MAX_ARG_BYTES || arg.chars().any(crate::workspace::unsafe_display)
        })
        || args.iter().map(|arg| arg.len() + 1).sum::<usize>() > MAX_COMMAND_BYTES
    {
        return Err(invalid("Command arguments exceed the limit."));
    }
    let path = Path::new(program);
    let metadata = std::fs::symlink_metadata(path).map_err(|_| invalid("Program not found."))?;
    if metadata.file_type().is_symlink() {
        return Err(invalid("Program may not be a symbolic link."));
    }
    if !metadata.is_file() {
        return Err(invalid("Program must be a regular file."));
    }
    let canonical = path
        .canonicalize()
        .map_err(|_| invalid("Program path is not accessible."))?;
    if !cfg!(target_os = "macos") {
        return Err(invalid("Agent commands require the macOS sandbox."));
    }
    // Only sealed system binaries, not user-writable executables checked by
    // path before spawn. Filters never receive a filename or options.
    match program {
        "/bin/echo" => {}
        "/bin/sleep" if args.len() == 1 && args[0].parse::<u8>().is_ok() => {}
        "/usr/bin/wc" | "/usr/bin/head" | "/usr/bin/tail" | "/bin/cat" if args.len() == 1 => {}
        _ => return Err(invalid("Unsupported sandbox command or arguments.")),
    }
    if canonical != path {
        return Err(invalid("Program path must be canonical."));
    }
    let timeout = timeout_seconds.unwrap_or(30);
    if !(1..=MAX_TIMEOUT_SECONDS).contains(&timeout) {
        return Err(invalid("Timeout must be between 1 and 60 seconds."));
    }
    Ok((
        canonical
            .to_str()
            .ok_or_else(|| invalid("Program path must be UTF-8."))?
            .to_owned(),
        args.to_vec(),
        timeout,
    ))
}

/// SHA-256 of a program file, bound into the approval precondition so an
/// approved command cannot be redirected by replacing the binary afterwards.
pub fn program_digest(program: &str) -> Result<String, String> {
    use sha2::{Digest, Sha256};
    let mut file = crate::platform::fs::open_readonly_nofollow(Path::new(program))
        .map_err(|_| invalid("Program not found."))?;
    if !file.metadata().is_ok_and(|m| m.is_file()) {
        return Err(invalid("Program must be a regular file."));
    }
    let mut hash = Sha256::new();
    let mut buffer = [0u8; 8192];
    let mut total = 0u64;
    loop {
        let n = file
            .read(&mut buffer)
            .map_err(|_| invalid("Program is not readable."))?;
        if n == 0 {
            break;
        }
        total += n as u64;
        if total > 256 * 1024 * 1024 {
            return Err(invalid("Program exceeds the digest limit."));
        }
        hash.update(&buffer[..n]);
    }
    Ok(crate::policy::hex(&hash.finalize()))
}

struct GroupGuard {
    pid: u32,
    armed: bool,
}
impl GroupGuard {
    fn kill(&self) {
        #[cfg(unix)]
        // SAFETY: negative PID targets the process group created for this child.
        unsafe {
            libc::kill(-(self.pid as i32), libc::SIGKILL);
        }
        #[cfg(windows)]
        {
            let _ = Command::new("taskkill")
                .args(["/T", "/F", "/PID", &self.pid.to_string()])
                .status();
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

fn read_bounded(
    mut pipe: impl Read + Send + 'static,
    exceeded: Arc<AtomicBool>,
) -> std::thread::JoinHandle<(Vec<u8>, bool)> {
    std::thread::spawn(move || {
        let mut output = Vec::new();
        let mut buffer = [0u8; 8192];
        loop {
            match pipe.read(&mut buffer) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if output.len() + n > READER_LIMIT {
                        let room = READER_LIMIT.saturating_sub(output.len());
                        output.extend_from_slice(&buffer[..room]);
                        exceeded.store(true, Ordering::Release);
                        break;
                    }
                    output.extend_from_slice(&buffer[..n]);
                }
            }
        }
        let truncated = exceeded.load(Ordering::Acquire);
        (output, truncated)
    })
}

/// Apply per-child hard limits before running the sandbox launcher. Only
/// tighten inherited limits. Never run the target when setup fails.
pub(crate) fn restrict_child(command: &mut Command, seconds: u64) -> Result<(), String> {
    #[cfg(unix)]
    {
        let mut limits = Vec::new();
        for (kind, cap) in [
            (libc::RLIMIT_CPU, seconds),
            (libc::RLIMIT_CORE, 0),
            (libc::RLIMIT_NOFILE, 128),
        ] {
            let mut limit = libc::rlimit {
                rlim_cur: 0,
                rlim_max: 0,
            };
            // SAFETY: writable rlimit for a known resource, in the parent.
            if unsafe { libc::getrlimit(kind, &mut limit) } != 0 {
                return Err("Could not inspect sandbox limits.".into());
            }
            limit.rlim_cur = limit.rlim_cur.min(cap);
            limit.rlim_max = limit.rlim_cur;
            limits.push((kind, limit));
        }
        // SAFETY: process group and limits use only fixed parent-owned data and
        // system calls in the child. No allocator, logging, environment or locks.
        unsafe {
            command.pre_exec(move || {
                if libc::setpgid(0, 0) != 0 {
                    return Err(std::io::Error::last_os_error());
                }
                for (kind, limit) in &limits {
                    if libc::setrlimit(*kind, limit) != 0 {
                        return Err(std::io::Error::last_os_error());
                    }
                }
                Ok(())
            });
        }
    }
    #[cfg(not(unix))]
    {
        let _ = seconds;
        crate::platform::process::isolate_process_group(command);
    }
    Ok(())
}

// The literal "/" is required by dyld; it is NOT a recursive grant.
pub(crate) const PROFILE: &str = r#"(version 1)
(deny default)
(allow process-exec (literal (param "BIN")))
(allow file-map-executable file-read* (literal "/") (literal (param "BIN"))
    (subpath "/usr/lib") (subpath "/System/Library"))"#;

fn snapshot(root: &Path, program: &str, args: &[String]) -> Result<Option<String>, String> {
    match program {
        "/bin/echo" | "/bin/sleep" => Ok(None),
        _ => crate::workspace::read_file(root, &args[0]).map(Some),
    }
}

fn binding(
    program: &str,
    args: &[String],
    timeout: u64,
    input: Option<&str>,
) -> Result<String, String> {
    use sha2::{Digest, Sha256};
    let bytes = serde_json::to_vec(&(program, program_digest(program)?, args, timeout, input))
        .map_err(|_| invalid("Cannot bind command."))?;
    Ok(crate::policy::hex(&Sha256::digest(bytes)))
}

pub fn preview(
    root: &Path,
    program: &str,
    args: &[String],
    timeout: u64,
) -> Result<(String, String), String> {
    prepare(program, args, Some(timeout))?;
    let input = snapshot(root, program, args)?;
    let digest = binding(program, args, timeout, input.as_deref())?;
    let mode = if input.is_some() {
        "workspace file → stdin"
    } else {
        "argv"
    };
    Ok((format!("Sandbox · once · {timeout}s · no writes, network or subprocesses\n{program} · {mode}: {}\nSHA-256: {digest}", serde_json::json!(args)), digest))
}

/// Execute one prepared program. The child runs in a new process group; all
/// filter input is a bounded, digest-bound snapshot, never a reopened path.
pub fn run(
    root: &Path,
    program: &str,
    args: &[String],
    timeout_seconds: u64,
    expected: &str,
    cancel: &AtomicBool,
) -> Result<Outcome, String> {
    if cancel.load(Ordering::Acquire) {
        return Ok(Outcome {
            exit_code: None,
            stdout: String::new(),
            stderr: String::new(),
            truncated: false,
            timed_out: false,
            cancelled: true,
            duration_ms: 0,
        });
    }
    prepare(program, args, Some(timeout_seconds))?;
    let input = snapshot(root, program, args)?;
    if binding(program, args, timeout_seconds, input.as_deref())? != expected {
        return Err(invalid("Command or input changed. Review it again."));
    }
    let mut command = Command::new("/usr/bin/sandbox-exec");
    command.args(["-D", &format!("BIN={program}"), "-p", PROFILE, program]);
    if input.is_none() {
        command.args(args);
    }
    command
        .current_dir("/")
        .env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .env("LANG", "C.UTF-8")
        .env("LC_ALL", "C.UTF-8")
        .env("TERM", "dumb")
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    restrict_child(&mut command, timeout_seconds)?;
    let started = Instant::now();
    let mut child = command
        .spawn()
        .map_err(|error| format!("Could not start command: {}", error.kind()))?;
    let pid = child.id();
    let mut guard = GroupGuard { pid, armed: true };
    let writer = input.map(|text| {
        let mut stdin = child.stdin.take().expect("piped filter input");
        std::thread::spawn(move || stdin.write_all(text.as_bytes()))
    });
    let exceeded = Arc::new(AtomicBool::new(false));
    let out_thread = read_bounded(
        child.stdout.take().ok_or("Could not capture output.")?,
        Arc::clone(&exceeded),
    );
    let err_thread = read_bounded(
        child.stderr.take().ok_or("Could not capture output.")?,
        Arc::clone(&exceeded),
    );
    let deadline = Duration::from_secs(timeout_seconds);
    let mut timed_out = false;
    let mut cancelled = false;
    let mut overflow = false;
    let mut status = None;
    loop {
        if let Some(found) = child
            .try_wait()
            .map_err(|_| "Could not wait for command.")?
        {
            status = Some(found);
            break;
        }
        if cancel.load(Ordering::Acquire) {
            cancelled = true;
            break;
        }
        if exceeded.load(Ordering::Acquire) {
            overflow = true;
            break;
        }
        if started.elapsed() >= deadline {
            timed_out = true;
            break;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    if status.is_none() {
        guard.kill();
        status = child.wait().ok();
    }
    guard.disarm();
    if let Some(writer) = writer {
        // head can close the pipe after its first ten lines.
        let _ = writer.join();
    }
    let (stdout, out_truncated) = out_thread.join().unwrap_or_default();
    let (stderr, err_truncated) = err_thread.join().unwrap_or_default();
    let truncated = out_truncated || err_truncated || overflow;
    let code = status.and_then(|status| status.code());
    let text = |bytes: Vec<u8>| String::from_utf8_lossy(&bytes).into_owned();
    Ok(Outcome {
        exit_code: code,
        stdout: text(stdout),
        stderr: text(stderr),
        truncated,
        timed_out,
        cancelled,
        duration_ms: started.elapsed().as_millis().min(u64::MAX as u128) as u64,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn no_unrestricted_fallback() {
        assert!(prepare("/bin/sh", &[], None).is_err());
        assert!(prepare("/bin/echo", &["bad\u{202e}text".into()], None).is_err());
        assert!(prepare("/bin/echo", &["line\nchange".into()], None).is_err());
        assert!(prepare("/usr/bin/env", &[], None).is_err());
        if !cfg!(target_os = "macos") {
            assert!(prepare("/bin/echo", &[], None).is_err());
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn direct_command_has_clean_environment_and_bounded_output() {
        let dir = std::env::temp_dir().join(format!(
            "mars-exec-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        // /bin may itself be a symlink (Linux); prepare requires the real file.
        let dir = dir.canonicalize().unwrap();
        let echo = std::fs::canonicalize("/bin/echo").unwrap();
        let (program, args, timeout) =
            prepare(echo.to_str().unwrap(), &["hello".into()], Some(2)).unwrap();
        assert!(args.len() == 1 && timeout == 2);
        let cancel = AtomicBool::new(false);
        let (_, digest) = preview(&dir, &program, &args, timeout).unwrap();
        let out = run(&dir, &program, &args, timeout, &digest, &cancel).unwrap();
        assert_eq!(out.exit_code, Some(0));
        assert_eq!(out.stdout.trim(), "hello");
        assert!(!out.timed_out && !out.cancelled && !out.truncated);
        // Shells and relative paths are rejected before spawn.
        assert!(prepare("sh", &["-c".into(), "true".into()], None).is_err());
        assert!(prepare("/bin/sh", &["-c".into(), "true".into()], None).is_err());
        assert!(prepare("echo", &[], None).is_err());
        assert!(prepare("/bin/echo", &[], Some(61)).is_err());
        // Cancel terminates an owned process group quickly.
        let sleep_bin = std::fs::canonicalize("/bin/sleep").unwrap();
        let (sleep, args, _) =
            prepare(sleep_bin.to_str().unwrap(), &["30".into()], Some(30)).unwrap();
        let (_, digest) = preview(&dir, &sleep, &args, 30).unwrap();
        let stopped = std::thread::scope(|scope| {
            scope.spawn(|| {
                std::thread::sleep(Duration::from_millis(150));
                cancel.store(true, Ordering::Release);
            });
            run(&dir, &sleep, &args, 30, &digest, &cancel).unwrap()
        });
        assert!(stopped.cancelled && stopped.duration_ms < 2000);
        cancel.store(false, Ordering::Release);
        let args = ["note.txt".to_string()];
        let file = dir.join("note.txt");
        std::fs::write(&file, "test\n").unwrap();
        let (_, digest) = preview(&dir, "/bin/cat", &args, 2).unwrap();
        assert_eq!(
            run(&dir, "/bin/cat", &args, 2, &digest, &cancel)
                .unwrap()
                .stdout,
            "test\n"
        );
        std::fs::write(&file, "changed").unwrap();
        assert!(run(&dir, "/bin/cat", &args, 2, &digest, &cancel).is_err());
        assert!(preview(&dir, "/bin/cat", &[".env".into()], 2).is_err());
        for bin in ["/bin/cat", "/usr/bin/touch"] {
            let blocked = Command::new("/usr/bin/sandbox-exec")
                .args(["-D", &format!("BIN={bin}"), "-p", PROFILE, bin])
                .arg(&file)
                .output()
                .unwrap();
            assert!(!blocked.status.success() && blocked.stdout.is_empty());
        }
        // Approval digests bind exact program bytes and change with content.
        let script = dir.join("tool.bin");
        std::fs::write(&script, b"one").unwrap();
        let first = program_digest(script.to_str().unwrap()).unwrap();
        assert_eq!(first.len(), 64);
        std::fs::write(&script, b"two").unwrap();
        assert_ne!(first, program_digest(script.to_str().unwrap()).unwrap());
        let _ = std::fs::remove_dir_all(dir);
    }
}
