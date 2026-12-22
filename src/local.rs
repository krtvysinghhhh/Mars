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
