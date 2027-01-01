//! Explicit, metadata-only scan. Never load weights or execute candidates.
use serde_json::{json, Value};
#[cfg(unix)]
use std::{
    ffi::CStr,
    fs::File,
    os::unix::{
        ffi::OsStrExt,
        io::{AsRawFd, FromRawFd},
    },
};
use std::{io, path::Path};

#[derive(Default)]
struct Catalog {
    mlx: Vec<String>,
    models: Vec<String>,
    tools: Vec<String>,
    examined: usize,
    partial: bool,
}

#[cfg(unix)]
struct Directory(*mut libc::DIR);
#[cfg(unix)]
impl Drop for Directory {
    fn drop(&mut self) {
        // SAFETY: fdopendir transferred unique ownership to this guard.
        unsafe {
            libc::closedir(self.0);
        }
    }
}

#[cfg(unix)]
const FLAGS: i32 = libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;

#[cfg(unix)]
impl Catalog {
    fn walk(
        &mut self,
        folder: File,
        path: &Path,
        depth: usize,
        device: libc::dev_t,
    ) -> io::Result<()> {
        let fd = folder.as_raw_fd();
        // SAFETY: the descriptor belongs to folder until fdopendir succeeds.
        let ptr = unsafe { libc::fdopendir(fd) };
        if ptr.is_null() {
            return Err(io::Error::last_os_error());
        }
        std::mem::forget(folder);
        let dir = Directory(ptr);
        let mut config = false;
        let mut weights = false;
        let mut tokenizer = false;
        loop {
            if self.examined >= 4096 || self.models.len() + self.tools.len() + self.mlx.len() >= 64
            {
                self.partial = true;
                return Ok(());
            }
            // SAFETY: dir stays open and its entry is consumed before the next read.
            let entry = unsafe { libc::readdir(dir.0) };
            if entry.is_null() {
                break;
            }
            let raw = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
            self.examined += 1;
            let Ok(name) = raw.to_str() else { continue };
            if name.starts_with('.') || name.chars().any(char::is_control) {
                continue;
            }
            let mut stat = std::mem::MaybeUninit::<libc::stat>::uninit();
            // SAFETY: name is NUL terminated and stat is read only on success.
            if unsafe {
                libc::fstatat(
                    fd,
                    raw.as_ptr(),
                    stat.as_mut_ptr(),
                    libc::AT_SYMLINK_NOFOLLOW,
                )
            } != 0
            {
                self.partial = true;
                continue;
            }
            let info = unsafe { stat.assume_init() };
            if info.st_dev != device {
                continue;
            }
            let child = path.join(name);
            // Metadata candidates only. Do not open or follow snapshot links.
            if matches!(info.st_mode & libc::S_IFMT, libc::S_IFREG | libc::S_IFLNK) {
                config |= name == "config.json";
                tokenizer |= name == "tokenizer.json";
                weights |= name.ends_with(".safetensors");
            }
            match info.st_mode & libc::S_IFMT {
                libc::S_IFDIR => {
                    if depth == 4 {
                        self.partial = true;
                        continue;
                    }
                    // SAFETY: single component relative to a live directory. Never follow links.
                    let next = unsafe { libc::openat(fd, raw.as_ptr(), FLAGS | libc::O_RDONLY) };
                    if next < 0 {
                        self.partial = true;
                        continue;
                    }
                    let file = unsafe { File::from_raw_fd(next) };
                    if self.walk(file, &child, depth + 1, device).is_err() {
                        self.partial = true;
                    }
                }
                libc::S_IFREG => {
                    let Some(full) = child.to_str() else { continue };
                    if full.len() > 4096 {
                        self.partial = true;
                        continue;
                    }
                    if (name == "llama-cli" || name == "llama-completion" || name == "llama-server")
                        && info.st_mode & 0o111 != 0
                    {
                        self.tools.push(full.to_owned());
                    } else if name.to_ascii_lowercase().ends_with(".gguf")
                        && !name.to_ascii_lowercase().starts_with("ggml-vocab-")
                        && info.st_size >= 24
                    {
                        self.models.push(full.to_owned());
                    }
                }
                _ => {}
            }
        }
        if config
            && weights
            && tokenizer
            && self.models.len() + self.tools.len() + self.mlx.len() < 64
        {
            if let Some(full) = path.to_str().filter(|s| s.len() <= 4096) {
                self.mlx.push(full.to_owned());
            }
        }
        Ok(())
    }
}

#[cfg(unix)]
pub fn catalog(root: &Path) -> io::Result<Value> {
    use std::os::unix::fs::MetadataExt;
    if !root.is_absolute() || root.parent().is_none() || root.canonicalize()? != root {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    // Pin each component even if a parent is swapped after canonicalization.
    let mut folder = File::open("/")?;
    for part in root.components().skip(1) {
        let std::path::Component::Normal(name) = part else {
            return Err(io::ErrorKind::InvalidInput.into());
        };
        let name = std::ffi::CString::new(name.as_bytes())?;
        // SAFETY: the parent remains open, and name is one NUL-terminated component.
        let fd = unsafe { libc::openat(folder.as_raw_fd(), name.as_ptr(), FLAGS | libc::O_RDONLY) };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        // SAFETY: openat returned a fresh descriptor with unique ownership.
        folder = unsafe { File::from_raw_fd(fd) };
    }
    let device = folder.metadata()?.dev() as libc::dev_t;
    let mut result = Catalog::default();
    result.walk(folder, root, 0, device)?;
    result.models.sort();
    result.tools.sort();
    result.mlx.sort();
    Ok(
        json!({"models":result.models,"mlx":result.mlx,"tools":result.tools,"partial":result.partial}),
    )
}

#[cfg(not(unix))]
impl Catalog {
    fn walk_portable(&mut self, dir: &Path, depth: usize) -> io::Result<()> {
        if depth > 4 {
            return Ok(());
        }
        let mut config = false;
        let mut weights = false;
        let mut tokenizer = false;
        for entry in std::fs::read_dir(dir)? {
            if self.examined >= 4096 || self.models.len() + self.tools.len() + self.mlx.len() >= 64
            {
                self.partial = true;
                return Ok(());
            }
            let Ok(entry) = entry else { continue };
            let path = entry.path();
            if crate::platform::fs::is_reparse_or_symlink(&path) {
                continue;
            }
            self.examined += 1;
            let Ok(meta) = std::fs::symlink_metadata(&path) else {
                continue;
            };
            let name = entry.file_name().to_string_lossy().to_string();
            if name.starts_with('.') {
                continue;
            }
            if meta.is_dir() {
                let _ = self.walk_portable(&path, depth + 1);
            } else if meta.is_file() {
                let lower = name.to_ascii_lowercase();
                if lower == "config.json" {
                    config = true;
                } else if lower.ends_with(".safetensors") {
                    weights = true;
                } else if lower == "tokenizer.json" || lower == "tokenizer_config.json" {
                    tokenizer = true;
                } else if lower.ends_with(".gguf") && meta.len() >= 24 {
                    if let Some(full) = path.to_str().filter(|s| s.len() <= 4096) {
                        self.models.push(full.to_owned());
                    }
                } else if matches!(
                    lower.as_str(),
                    "llama-cli.exe" | "llama-server.exe" | "ollama.exe"
                ) {
                    if let Some(full) = path.to_str().filter(|s| s.len() <= 4096) {
                        self.tools.push(full.to_owned());
                    }
                }
            }
        }
        if config
            && weights
            && tokenizer
            && self.models.len() + self.tools.len() + self.mlx.len() < 64
        {
            if let Some(full) = dir.to_str().filter(|s| s.len() <= 4096) {
                self.mlx.push(full.to_owned());
            }
        }
        Ok(())
    }
}

#[cfg(not(unix))]
pub fn catalog(root: &Path) -> io::Result<Value> {
    if !root.is_absolute() || root.parent().is_none() || root.canonicalize()? != root {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let mut result = Catalog::default();
    result.walk_portable(root, 0)?;
    result.models.sort();
    result.tools.sort();
    result.mlx.sort();
    Ok(
        json!({"models":result.models,"mlx":result.mlx,"tools":result.tools,"partial":result.partial}),
    )
}
