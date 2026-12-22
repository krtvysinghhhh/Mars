use std::io::{self, Read};
use std::path::{Component, Path};
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Mode {
    LocalOnly,
    Fastest,
    Cheapest,
    Quality,
}
pub struct Model<'a> {
    pub name: &'a str,
    pub local: bool,
    pub approved: bool,
    pub cost: Option<u64>,
    pub latency_ms: u64,
    pub quality: u8,
    pub context: usize,
}
pub fn choose<'a>(
    models: &'a [Model<'a>],
    mode: Mode,
    tokens: usize,
    budget: u64,
) -> Option<&'a str> {
    models
        .iter()
        .filter(|m| {
            m.approved
                && m.context >= tokens
                && (mode != Mode::LocalOnly || m.local)
                && m.cost.is_some_and(|c| c <= budget)
        })
        .min_by_key(|m| match mode {
            Mode::Cheapest => m.cost.unwrap_or(u64::MAX),
            Mode::Fastest => m.latency_ms,
            _ => u64::from(255 - m.quality),
        })
        .map(|m| m.name)
}
pub fn fits(
    available: u64,
    reserve: u64,
    resident: &[u64],
    weights: u64,
    kv: u64,
    scratch: u64,
) -> bool {
    resident
        .iter()
        .copied()
        .chain([reserve, weights, kv, scratch])
        .try_fold(0u64, u64::checked_add)
        .is_some_and(|n| n <= available)
}
/// Walk from an explicitly selected directory, pinning every component.
#[cfg(unix)]
pub fn preview(root: &Path, relative: &Path) -> io::Result<String> {
    use std::{
        ffi::CString,
        fs::{File, OpenOptions},
        os::unix::{
            ffi::OsStrExt,
            fs::{MetadataExt, OpenOptionsExt},
            io::{AsRawFd, FromRawFd},
        },
    };
    let deny = || io::Error::from(io::ErrorKind::PermissionDenied);
    let mut current = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(root)?;
    let mut parts = relative.components().peekable();
    while let Some(part) = parts.next() {
        let Component::Normal(name) = part else {
            return Err(deny());
        };
        let lower = name.to_string_lossy().to_lowercase();
        if lower.starts_with('.')
            || ["id_rsa", "id_ed25519", "credentials", "credentials.json"].contains(&lower.as_str())
            || [".pem", ".p12", ".key", ".pfx"]
                .iter()
                .any(|x| lower.ends_with(x))
        {
            return Err(deny());
        }
        let name = CString::new(name.as_bytes()).map_err(|_| deny())?;
        let flags = libc::O_RDONLY
            | libc::O_NOFOLLOW
            | libc::O_CLOEXEC
            | libc::O_NONBLOCK
            | if parts.peek().is_some() {
                libc::O_DIRECTORY
            } else {
                0
            };
        // SAFETY: current remains open during openat and name is NUL terminated.
        let fd = unsafe { libc::openat(current.as_raw_fd(), name.as_ptr(), flags) };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: openat returned a fresh owned descriptor.
        current = unsafe { File::from_raw_fd(fd) };
    }
    let meta = current.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 || meta.len() > 65536 {
        return Err(deny());
    }
    let mut text = String::new();
    current.take(65537).read_to_string(&mut text)?;
    if text.len() > 65536 {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(text)
}
#[cfg(not(unix))]
pub fn preview(_: &Path, _: &Path) -> io::Result<String> {
    Err(io::ErrorKind::Unsupported.into())
}
