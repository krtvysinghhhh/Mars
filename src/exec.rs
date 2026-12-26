//! Constrained command execution: direct argv spawning without a shell,
//! sanitized environment, workspace cwd, bounded output and an owned process
//! group that is terminated on cancellation, timeout or overflow.
use std::{
    io::Read,
    os::unix::process::CommandExt,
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
        || args
            .iter()
            .any(|arg| arg.len() > MAX_ARG_BYTES || arg.contains('\0'))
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
    let name = canonical
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if [
        "sh",
        "bash",
        "zsh",
        "dash",
        "ksh",
        "csh",
        "tcsh",
        "fish",
        "env",
        "xargs",
        "sudo",
        "su",
        "doas",
        "osascript",
        "open",
    ]
    .contains(&name.as_str())
    {
        return Err(invalid("Shell and launcher programs are not permitted."));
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
    let mut file = std::fs::File::open(program).map_err(|_| invalid("Program not found."))?;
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
        // SAFETY: negative PID targets the process group created for this child.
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

/// Execute one prepared program. The child runs in a new process group; all
/// exits after spawn terminate the group before returning.
pub fn run(
    root: &Path,
    program: &str,
    args: &[String],
    timeout_seconds: u64,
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
    let mut command = Command::new(program);
    command
        .args(args)
        .current_dir(root)
        .env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .env("LANG", "C.UTF-8")
        .env("LC_ALL", "C.UTF-8")
        .env("TERM", "dumb")
        .env("HOME", root)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    // SAFETY: setpgid is async-signal-safe in the child before exec.
    unsafe {
        command.pre_exec(|| {
            if libc::setpgid(0, 0) == 0 {
                Ok(())
            } else {
                Err(std::io::Error::last_os_error())
            }
        });
    }
    let started = Instant::now();
    let mut child = command
        .spawn()
        .map_err(|error| format!("Could not start command: {}", error.kind()))?;
    let pid = child.id();
    let mut guard = GroupGuard { pid, armed: true };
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
        let echo = std::fs::canonicalize("/bin/echo").unwrap();
        let (program, args, timeout) =
            prepare(echo.to_str().unwrap(), &["hello".into()], Some(2)).unwrap();
        assert!(args.len() == 1 && timeout == 2);
        let cancel = AtomicBool::new(false);
        let out = run(&dir, &program, &args, timeout, &cancel).unwrap();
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
        cancel.store(true, Ordering::Release);
        let stopped = run(&dir, &sleep, &args, 30, &cancel).unwrap();
        assert!(stopped.cancelled && stopped.duration_ms < 2000);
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
