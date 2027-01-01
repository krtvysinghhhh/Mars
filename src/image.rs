//! Bounded local image staging. Files are validated by content, never by
//! extension alone, and are never reopened by the sending operation.
#[cfg(unix)]
use std::{fs::File, io::Read};
use std::{io, path::Path};

pub const MAX_IMAGE_BYTES: usize = 8 * 1024 * 1024;
pub const MAX_IMAGE_TOTAL: usize = 16 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageInput {
    pub mime: &'static str,
    /// Encoded bytes used for provider payloads. Callers keep them bounded.
    pub data: Vec<u8>,
}

/// Map the native frame code to an allowed MIME type.
pub fn mime_from_code(code: u8) -> Option<&'static str> {
    match code {
        0 => Some("image/png"),
        1 => Some("image/jpeg"),
        2 => Some("image/webp"),
        3 => Some("image/gif"),
        4 => Some("application/pdf"),
        _ => None,
    }
}

pub fn code_from_mime(mime: &str) -> Option<u8> {
    match mime {
        "image/png" => Some(0),
        "image/jpeg" => Some(1),
        "image/webp" => Some(2),
        "image/gif" => Some(3),
        "application/pdf" => Some(4),
        _ => None,
    }
}

/// Identify a supported image by its leading bytes.
pub fn sniff(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"%PDF-")
        && bytes[bytes.len().saturating_sub(1024)..]
            .windows(5)
            .any(|w| w == b"%%EOF")
    {
        Some("application/pdf")
    } else if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Some("image/jpeg")
    } else if bytes.len() >= 12 && &bytes[..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        Some("image/webp")
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some("image/gif")
    } else {
        None
    }
}

/// Read one explicitly chosen image below `root`. The final component is
/// opened without following symlinks; size is bounded before reading.
#[cfg(unix)]
pub fn read(root: &Path, file: &str) -> io::Result<(Vec<u8>, &'static str)> {
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt};

    let deny = || io::Error::from(io::ErrorKind::PermissionDenied);
    let unsafe_char =
        |c: char| c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}');
    // `file` is a single basename chosen inside the explicitly selected root.
    let is_basename = !file.is_empty()
        && file.len() <= 255
        && file != "."
        && file != ".."
        && !file.contains('/')
        && !file.contains('\0')
        && !file.chars().any(unsafe_char);
    if !is_basename || !root.is_absolute() {
        return Err(deny());
    }
    // Pin the explicitly selected parent directory. Its components are
    // canonicalized by the caller before this point.
    let root_meta = std::fs::symlink_metadata(root)?;
    if !root_meta.is_dir() || root_meta.file_type().is_symlink() {
        return Err(deny());
    }
    // Open the leaf with O_NOFOLLOW relative to the pinned parent directory.
    let parent = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(root)?;
    let leaf = std::ffi::CString::new(file).map_err(|_| deny())?;
    let file = {
        use std::os::unix::io::{AsRawFd, FromRawFd};
        // SAFETY: parent stays open across openat and leaf is NUL terminated.
        let fd = unsafe {
            libc::openat(
                parent.as_raw_fd(),
                leaf.as_ptr(),
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK,
            )
        };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: openat returned a fresh owned descriptor.
        unsafe { File::from_raw_fd(fd) }
    };
    let meta = file.metadata()?;
    if !meta.is_file()
        || meta.nlink() != 1
        || meta.len() == 0
        || meta.len() > MAX_IMAGE_BYTES as u64
    {
        return Err(deny());
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.take(MAX_IMAGE_BYTES as u64 + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() > MAX_IMAGE_BYTES {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mime = sniff(&bytes).ok_or_else(|| io::Error::from(io::ErrorKind::InvalidData))?;
    Ok((bytes, mime))
}

#[cfg(not(unix))]
pub fn read(_: &Path, _: &str) -> io::Result<(Vec<u8>, &'static str)> {
    Err(io::ErrorKind::Unsupported.into())
}

const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// Standard padded base64. Small local implementation to avoid a dependency.
pub fn encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b0 = u32::from(chunk[0]);
        let b1 = chunk.get(1).copied().map(u32::from);
        let b2 = chunk.get(2).copied().map(u32::from);
        let triple = (b0 << 16) | (b1.unwrap_or(0) << 8) | b2.unwrap_or(0);
        out.push(ALPHABET[((triple >> 18) & 63) as usize] as char);
        out.push(ALPHABET[((triple >> 12) & 63) as usize] as char);
        out.push(if b1.is_some() {
            ALPHABET[((triple >> 6) & 63) as usize] as char
        } else {
            '='
        });
        out.push(if b2.is_some() {
            ALPHABET[(triple & 63) as usize] as char
        } else {
            '='
        });
    }
    out
}

#[cfg(test)]
pub fn decode(input: &str) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let bytes = input.as_bytes();
    if !bytes.len().is_multiple_of(4) {
        return None;
    }
    let value = |c: u8| -> Option<u8> {
        match c {
            b'A'..=b'Z' => Some(c - b'A'),
            b'a'..=b'z' => Some(c - b'a' + 26),
            b'0'..=b'9' => Some(c - b'0' + 52),
            b'+' => Some(62),
            b'/' => Some(63),
            _ => None,
        }
    };
    for chunk in bytes.chunks(4) {
        let pad = chunk.iter().filter(|&&c| c == b'=').count();
        if pad > 2 || (pad > 0 && !chunk[4 - pad..].iter().all(|&c| c == b'=')) {
            return None;
        }
        let a = value(chunk[0])?;
        let b = value(chunk[1])?;
        let c = if pad >= 2 { 0 } else { value(chunk[2])? };
        let d = if pad >= 1 { 0 } else { value(chunk[3])? };
        out.push((a << 2) | (b >> 4));
        if pad < 2 {
            out.push((b << 4) | (c >> 2));
        }
        if pad < 1 {
            out.push((c << 6) | d);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn base64_matches_known_vectors_and_roundtrips() {
        for (input, expected) in [
            (&b""[..], ""),
            (b"f", "Zg=="),
            (b"fo", "Zm8="),
            (b"foo", "Zm9v"),
            (b"foobar", "Zm9vYmFy"),
            (&[0xff, 0x00, 0x10][..], "/wAQ"),
        ] {
            assert_eq!(encode(input), expected);
            assert_eq!(decode(expected).unwrap(), input);
        }
        assert!(decode("Zg=").is_none());
        assert!(decode("Z===").is_none());
        assert!(decode("!!!!").is_none());
    }

    #[test]
    fn image_types_are_sniffed_from_content_only() {
        assert_eq!(sniff(b"\x89PNG\r\n\x1a\nrest"), Some("image/png"));
        assert_eq!(sniff(&[0xff, 0xd8, 0xff, 0xe0]), Some("image/jpeg"));
        assert_eq!(sniff(b"RIFF1234WEBPxxxx"), Some("image/webp"));
        assert_eq!(sniff(b"GIF89a...."), Some("image/gif"));
        assert_eq!(sniff(b"not an image"), None);
        assert_eq!(sniff(b"%PDF-1.7\n%%EOF"), Some("application/pdf"));
        assert_eq!(sniff(b"%PDF-1.7"), None);
        for (mime, code) in [
            ("image/png", 0),
            ("image/jpeg", 1),
            ("image/webp", 2),
            ("image/gif", 3),
        ] {
            assert_eq!(mime_from_code(code), Some(mime));
            assert_eq!(code_from_mime(mime), Some(code));
        }
        assert_eq!(mime_from_code(9), None);
        assert_eq!(code_from_mime("image/svg+xml"), None);
    }

    #[cfg(unix)]
    #[test]
    fn rejected_files_are_bounded_and_never_follow_links() {
        use std::os::unix::fs::symlink;
        let dir = std::env::temp_dir().join(format!("mars-image-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let root = dir.canonicalize().unwrap();
        let png = root.join("ok.png");
        std::fs::write(&png, b"\x89PNG\r\n\x1a\nbody").unwrap();
        let (bytes, mime) = read(&root, "ok.png").unwrap();
        assert_eq!(
            (bytes.as_slice(), mime),
            (&b"\x89PNG\r\n\x1a\nbody"[..], "image/png")
        );
        // Extension is irrelevant; content decides.
        let disguised = root.join("photo.txt");
        std::fs::write(&disguised, b"GIF87a....").unwrap();
        assert_eq!(read(&root, "photo.txt").unwrap().1, "image/gif");
        // Non-images, paths and symlinks are rejected.
        std::fs::write(root.join("notes.txt"), b"plain text").unwrap();
        assert!(read(&root, "notes.txt").is_err());
        let outside = dir.join("outside.png");
        std::fs::write(&outside, b"\x89PNG\r\n\x1a\noutside").unwrap();
        symlink(&outside, root.join("link.png")).unwrap();
        assert!(read(&root, "link.png").is_err());
        assert!(read(&root, "../outside.png").is_err());
        assert!(read(&root, outside.to_str().unwrap()).is_err());
        assert!(read(&root, "sub/ok.png").is_err());
        assert!(read(&root, "").is_err());
        // Oversized content is rejected before buffering it all.
        let huge = root.join("huge.png");
        let mut data = b"\x89PNG\r\n\x1a\n".to_vec();
        data.resize(MAX_IMAGE_BYTES + 1, 0);
        std::fs::write(&huge, data).unwrap();
        assert!(read(&root, "huge.png").is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
