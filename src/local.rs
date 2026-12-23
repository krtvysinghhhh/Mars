//! One-shot external llama.cpp worker. Only use a trusted executable and model.
use std::{
    fs::File,
    io::{self, Read},
    path::Path,
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant},
};

pub fn inspect(path: &Path) -> io::Result<u64> {
    let meta = path.metadata()?;
    if !meta.is_file() || meta.len() < 24 {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mut header = [0; 8];
    File::open(path)?.read_exact(&mut header)?;
    if &header[..4] != b"GGUF"
        || !matches!(u32::from_le_bytes(header[4..].try_into().unwrap()), 2 | 3)
    {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(meta.len())
}
pub fn complete(binary: &Path, model: &Path, prompt: &Path) -> io::Result<()> {
    if !binary.is_absolute()
        || !binary.is_file()
        || !prompt.is_file()
        || prompt.metadata()?.len() > 262144
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    inspect(model)?;
    let mut child = Command::new(binary)
        .env_clear()
        .arg("-m")
        .arg(model.canonicalize()?)
        .arg("-f")
        .arg(prompt.canonicalize()?)
        .args(["-no-cnv", "-c", "2048", "-n", "256"])
        .stdin(Stdio::null())
        .spawn()?;
    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(s)) if s.success() => return Ok(()),
            Ok(Some(_)) => return Err(io::Error::other("Inference worker failed")),
            Ok(None) if start.elapsed() < Duration::from_secs(180) => {
                thread::sleep(Duration::from_millis(100))
            }
            status => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(status
                    .err()
                    .unwrap_or_else(|| io::ErrorKind::TimedOut.into()));
            }
        }
    }
}

mod plan;
pub use plan::{plan, Plan};

#[cfg(unix)]
pub fn configuration(model: &Path, memory: u64) -> io::Result<Plan> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(model)?;
    let meta = file.metadata()?;
    if !model.is_absolute() || !meta.is_file() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let settings = plan(io::BufReader::new(&file), meta.len(), memory)?;
    if let Some(name) = model
        .file_stem()
        .and_then(|s| s.to_str())
        .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        let digest =
            crate::download::checksum(&mut file).map_err(|_| io::ErrorKind::InvalidData)?;
        if !digest.eq_ignore_ascii_case(name) {
            return Err(io::ErrorKind::InvalidData.into());
        }
    }
    Ok(settings)
}

/// Replace the helper so cancellation addresses the actual worker, without a shell.
/// The user picks a trusted local llama-cli for each workspace.
#[cfg(unix)]
pub fn run_stdin(binary: &Path, model: &Path, memory: u64, metal: bool) -> io::Result<()> {
    use std::os::unix::process::CommandExt;
    if !binary.is_absolute()
        || binary.file_name() != Some("llama-cli".as_ref())
        || !binary.symlink_metadata()?.is_file()
        || metal && !cfg!(all(target_os = "macos", target_arch = "aarch64"))
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let settings = configuration(model, memory)?;
    let error = Command::new(binary)
        .env_clear()
        .arg("-m")
        .arg(model.canonicalize()?)
        .args([
            "-f",
            "/dev/stdin",
            "-no-cnv",
            "--no-display-prompt",
            "--no-escape",
            "--no-context-shift",
            "-c",
        ])
        .arg(settings.context.to_string())
        .args([
            "-n",
            "256",
            "-ngl",
            if metal { "999" } else { "0" },
            "-ctk",
            "f16",
            "-ctv",
            "f16",
        ])
        .exec();
    Err(error)
}
