//! Bounded Programmatic Tool Calling (Code Mode) runner.
//!
//! Executes a short Python 3 script inside a scrubbed environment with a
//! generated `mars_tools.py` helper confined to the workspace root, collapsing
//! multi-step file reading and analysis into one bounded turn.

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const MAX_SCRIPT_BYTES: usize = 32 * 1024;
const MAX_OUTPUT_BYTES: usize = 50 * 1024;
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

/// Execute a bounded Python Code Mode script against `workspace`.
pub fn run_python(workspace: &Path, script: &str) -> Result<Value, String> {
    if script.trim().is_empty() || script.len() > MAX_SCRIPT_BYTES {
        return Err("Script must be 1–32768 bytes.".into());
    }
    let ws_str = workspace.to_str().ok_or("Invalid workspace path.")?;
    let root = canonical_root(ws_str).map_err(|_| "Invalid workspace directory.")?;

    let stage = std::env::temp_dir().join(format!(
        "mars-codemode-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    fs::create_dir_all(&stage).map_err(|_| "Cannot create Code Mode staging dir.")?;
    let shim_path = stage.join("mars_tools.py");
    let script_path = stage.join("run.py");
    fs::write(&shim_path, SHIM).map_err(|_| "Cannot write mars_tools shim.")?;
    fs::write(&script_path, script).map_err(|_| "Cannot write script.")?;

    let mut child = Command::new("python3")
        .env_clear()
        .env("MARS_WORKSPACE", &root)
        .env("PYTHONPATH", &stage)
        .env("PYTHONDONTWRITEBYTECODE", "1")
        .args(["-B"])
        .arg(&script_path)
        .current_dir(&root)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|_| "python3 is not available.")?;

    let start = Instant::now();
    let timed_out = loop {
        match child.try_wait() {
            Ok(Some(_)) => break false,
            Ok(None) if start.elapsed() < Duration::from_secs(TIMEOUT_SECS) => {
                std::thread::sleep(Duration::from_millis(25));
            }
            _ => {
                let _ = child.kill();
                break true;
            }
        }
    };
    let output = child
        .wait_with_output()
        .map_err(|_| "Code Mode wait failed.")?;
    let _ = fs::remove_dir_all(&stage);

    let mut stdout = String::from_utf8_lossy(&output.stdout).into_owned();
    let truncated = stdout.len() > MAX_OUTPUT_BYTES;
    if truncated {
        stdout.truncate(MAX_OUTPUT_BYTES);
    }
    let stderr: String = String::from_utf8_lossy(&output.stderr)
        .chars()
        .take(8192)
        .collect();
    Ok(json!({
        "exit_code": output.status.code(),
        "timed_out": timed_out,
        "truncated": truncated,
        "stdout": stdout,
        "stderr": stderr,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codemode_reads_workspace_and_blocks_escape() {
        let dir = std::env::temp_dir().join(format!("mars-cm-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join("note.txt"), "hello mars codemode\n").unwrap();

        let ok = run_python(
            &dir,
            "import mars_tools\nprint(mars_tools.read_file('note.txt').strip())",
        )
        .unwrap();
        assert_eq!(ok["exit_code"], 0);
        assert_eq!(ok["stdout"].as_str().unwrap().trim(), "hello mars codemode");

        let esc = run_python(
            &dir,
            "import mars_tools\nmars_tools.read_file('../etc/passwd')",
        )
        .unwrap();
        assert_ne!(esc["exit_code"], 0);
        let _ = fs::remove_dir_all(&dir);
    }
}
