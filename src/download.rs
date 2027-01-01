//! Download a checksum-pinned GGUF into a private, caller-owned model directory.
use crate::provider::Error;
use sha2::{Digest, Sha256};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    time::Duration,
};
pub fn download(url: &str, root: &Path, digest: &str, size: u64) -> Result<PathBuf, Error> {
    let uri = url.parse::<reqwest::Url>().map_err(|_| Error::Invalid)?;
    if !crate::routing::public_url(&uri) {
        return Err(Error::Invalid);
    }
    if tokio::runtime::Handle::try_current().is_ok() {
        return Err(Error::Invalid);
    }
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| Error::Invalid)?
        .block_on(transfer(uri, root, digest, size))
}
async fn transfer(
    url: reqwest::Url,
    root: &Path,
    digest: &str,
    size: u64,
) -> Result<PathBuf, Error> {
    if !root.is_dir()
        || digest.len() != 64
        || !digest.bytes().all(|b| b.is_ascii_hexdigit())
        || size < 24
    {
        return Err(Error::Invalid);
    }
    let digest = digest.to_ascii_lowercase();
    let path = root.join(format!("{digest}.gguf"));
    if path.try_exists().map_err(|_| Error::Invalid)? {
        return Err(Error::Invalid);
    }
    let staging = root.join(format!("{digest}.partial"));
    let mut options = OpenOptions::new();
    options.read(true).append(true).create(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    let mut file = options.open(&staging).map_err(|_| Error::Invalid)?;
    #[cfg(unix)]
    {
        use std::os::unix::{fs::MetadataExt, io::AsRawFd};
        if file.metadata().map_err(|_| Error::Invalid)?.nlink() != 1 {
            return Err(Error::Invalid);
        }
        // SAFETY: file owns the fd through the call. Closing it releases the lock.
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } != 0 {
            return Err(Error::Busy);
        }
    }
    let meta = file.metadata().map_err(|_| Error::Invalid)?;
    if !meta.is_file() || meta.len() > size {
        return Err(Error::Invalid);
    }
    let mut pos = meta.len();
    if pos < size {
        let client = reqwest::Client::builder()
            .no_proxy()
            .dns_resolver(std::sync::Arc::new(crate::routing::PublicDns))
            .connect_timeout(Duration::from_secs(10))
            .read_timeout(Duration::from_secs(60))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|_| Error::Network)?;
        // Follow at most three redirects, only to revalidated public
        // Hugging Face hosts (e.g. /resolve/ → CDN). All other hosts keep
        // the original no-redirect behaviour.
        let mut target = url.clone();
        let mut hops = 0u32;
        let mut response = loop {
            let mut request = client.get(target.clone());
            if pos > 0 {
                request = request.header("Range", format!("bytes={pos}-"));
            }
            let response = request.send().await.map_err(|_| Error::Network)?;
            if !matches!(response.status().as_u16(), 301 | 302 | 307 | 308) {
                break response;
            }
            let location = response
                .headers()
                .get(reqwest::header::LOCATION)
                .and_then(|v| v.to_str().ok())
                .ok_or(Error::Http(response.status().as_u16(), None))?;
            let next = target.join(location).map_err(|_| Error::Invalid)?;
            let host_ok = next.host_str().is_some_and(|host| {
                host == "huggingface.co"
                    || host.ends_with(".huggingface.co")
                    || host.ends_with(".hf.co")
            });
            if !host_ok || !crate::routing::public_url(&next) {
                return Err(Error::Http(response.status().as_u16(), None));
            }
            target = next;
            hops += 1;
            if hops > 3 {
                return Err(Error::Http(response.status().as_u16(), None));
            }
        };
        match response.status().as_u16() {
            206 => {
                let wanted = format!("bytes {pos}-{}/{size}", size - 1);
                if response
                    .headers()
                    .get("content-range")
                    .and_then(|v| v.to_str().ok())
                    != Some(wanted.as_str())
                {
                    return Err(Error::Protocol);
                }
            }
            200 => {
                file.set_len(0).map_err(|_| Error::Invalid)?;
                pos = 0;
            }
            n => return Err(Error::Http(n, None)),
        }
        while let Some(chunk) = response.chunk().await.map_err(|_| Error::Interrupted)? {
            if chunk.len() as u64 > size - pos {
                return Err(Error::Oversize);
            }
            file.write_all(&chunk).map_err(|_| Error::Interrupted)?;
            pos += chunk.len() as u64;
        }
    }
    if pos != size {
        return Err(Error::Interrupted);
    }
    file.sync_all().map_err(|_| Error::Interrupted)?;
    if checksum(&mut file)? != digest || crate::local::inspect(&staging).is_err() {
        fs::remove_file(&staging).map_err(|_| Error::Invalid)?;
        return Err(Error::Integrity);
    }
    fs::hard_link(&staging, &path).map_err(|_| Error::Invalid)?;
    let _ = fs::remove_file(staging);
    Ok(path)
}
pub(crate) fn checksum(file: &mut File) -> Result<String, Error> {
    use std::io::Seek;
    file.rewind().map_err(|_| Error::Interrupted)?;
    let mut hash = Sha256::new();
    let mut buf = vec![0; 65536];
    loop {
        let n = file.read(&mut buf).map_err(|_| Error::Interrupted)?;
        if n == 0 {
            break;
        }
        hash.update(&buf[..n]);
    }
    Ok(format!("{:x}", hash.finalize()))
}
#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn resume() {
        let folder = std::env::temp_dir().join(format!("model-{}", std::process::id()));
        fs::create_dir(&folder).unwrap();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/file", listener.local_addr().unwrap())
            .parse()
            .unwrap();
        let mut bytes = [0u8; 24];
        bytes[..5].copy_from_slice(b"GGUF\x03");
        let digest = format!("{:x}", Sha256::digest(bytes));
        fs::write(folder.join(format!("{digest}.partial")), &bytes[..8]).unwrap();
        let thread = std::thread::spawn(move || {
            use std::io::BufRead;
            let (mut stream, _) = listener.accept().unwrap();
            let lines: Vec<_> = std::io::BufReader::new(&stream)
                .lines()
                .map_while(Result::ok)
                .take_while(|s| !s.is_empty())
                .collect();
            assert!(lines.iter().any(|s| s.to_lowercase() == "range: bytes=8-"));
            write!(stream,"HTTP/1.1 206 Partial Content\r\nContent-Length: 16\r\nContent-Range: bytes 8-23/24\r\n\r\n").unwrap();
            stream.write_all(&bytes[8..]).unwrap();
        });
        let out = transfer(url, &folder, &digest, 24).await.unwrap();
        thread.join().unwrap();
        assert_eq!(fs::read(&out).unwrap(), bytes);
        let bad = "0".repeat(64);
        fs::write(folder.join(format!("{bad}.partial")), bytes).unwrap();
        assert_eq!(
            transfer("https://example.org/".parse().unwrap(), &folder, &bad, 24).await,
            Err(Error::Integrity)
        );
        assert!(!folder.join(format!("{bad}.gguf")).exists());
        fs::remove_dir_all(folder).unwrap();
    }
}
