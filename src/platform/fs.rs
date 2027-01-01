//! Cross-platform filesystem safety, containment, and identity helpers.

use std::fs::{self, File, Metadata, OpenOptions};
use std::io;
use std::path::{Component, Path, PathBuf};

/// Windows reserved device filenames that must never be opened or created inside a workspace.
const WINDOWS_RESERVED_NAMES: &[&str] = &[
    "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8",
    "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
];

/// Validates a relative or workspace path against Windows-specific traversal,
/// reserved device names, alternate data streams, and UNC escapes.
pub fn validate_path_safety(path: &Path) -> Result<(), String> {
    let raw = path.to_string_lossy();
    let is_ext_local =
        raw.starts_with(r"\\?\") && !raw.to_ascii_uppercase().starts_with(r"\\?\UNC\");
    if !is_ext_local && (raw.starts_with(r"\\") || raw.starts_with("//")) {
        return Err("UNC network paths are not permitted inside workspace scope.".into());
    }

    for (idx, component) in path.components().enumerate() {
        match component {
            Component::ParentDir => {
                return Err("Parent directory traversal ('..') is not permitted.".into());
            }
            Component::Normal(part) => {
                let s = part.to_string_lossy();
                if s.contains(':') && !(idx == 0 && s.len() == 2 && s.ends_with(':')) {
                    return Err("Alternate data streams (':') are not permitted.".into());
                }
                let stem = s.split('.').next().unwrap_or("").to_ascii_uppercase();
                if WINDOWS_RESERVED_NAMES.contains(&stem.as_str()) {
                    return Err(format!(
                        "Reserved Windows device name '{s}' is not permitted."
                    ));
                }
            }
            _ => {}
        }
    }
    Ok(())
}

/// Returns true if `path` is a symlink or Windows NTFS junction/reparse point.
pub fn is_reparse_or_symlink(path: &Path) -> bool {
    let Ok(meta) = fs::symlink_metadata(path) else {
        return false;
    };
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0400;
        meta.file_type().is_symlink()
            || (meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT) != 0
    }
    #[cfg(not(windows))]
    {
        meta.file_type().is_symlink()
    }
}

/// Ensures `candidate` resolves inside `root` without escaping through symlinks,
/// NTFS junctions, or case-normalization mismatches.
pub fn ensure_within_workspace(root: &Path, candidate: &Path) -> Result<PathBuf, String> {
    validate_path_safety(candidate)?;
    let canon_root = root
        .canonicalize()
        .map_err(|e| format!("Cannot canonicalize workspace root: {e}"))?;
    let joined = if candidate.is_absolute() {
        candidate.to_path_buf()
    } else {
        canon_root.join(candidate)
    };
    if is_reparse_or_symlink(&joined) {
        return Err(
            "Symlinks and NTFS junctions are not permitted across workspace boundaries.".into(),
        );
    }
    let canon_target = joined
        .canonicalize()
        .map_err(|e| format!("Cannot resolve path inside workspace: {e}"))?;

    #[cfg(windows)]
    {
        let root_lower = canon_root.to_string_lossy().to_ascii_lowercase();
        let target_lower = canon_target.to_string_lossy().to_ascii_lowercase();
        let same = target_lower == root_lower;
        let child = target_lower.starts_with(&format!("{root_lower}\\"))
            || target_lower.starts_with(&format!("{root_lower}/"));
        if !same && !child {
            return Err("Resolved path escapes authorized workspace root.".into());
        }
    }
    #[cfg(not(windows))]
    {
        if !canon_target.starts_with(&canon_root) {
            return Err("Resolved path escapes authorized workspace root.".into());
        }
    }

    Ok(canon_target)
}

/// Stable file identity string for cache/session validation.
pub fn file_identity(path: &str) -> Option<String> {
    let meta = fs::metadata(path).ok()?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        Some(format!("{}:{}", meta.dev(), meta.ino()))
    }
    #[cfg(not(unix))]
    {
        let canon = Path::new(path).canonicalize().ok()?;
        let modified = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        Some(format!(
            "{}:{}:{}",
            canon.to_string_lossy().to_ascii_lowercase(),
            meta.len(),
            modified
        ))
    }
}

/// Cross-platform `(dev, ino)` style file identity tuple.
pub fn metadata_id(meta: &Metadata) -> (u64, u64) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        (meta.dev(), meta.ino())
    }
    #[cfg(not(unix))]
    {
        let created = meta
            .created()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_nanos() as u64)
            .unwrap_or(0);
        (meta.len(), created)
    }
}

/// Reads bytes at a specific offset without mutating the file cursor.
pub fn read_at(file: &File, buf: &mut [u8], offset: u64) -> io::Result<usize> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::FileExt;
        file.read_at(buf, offset)
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::FileExt;
        file.seek_read(buf, offset)
    }
}

/// Opens a file read-only while rejecting symlinks/reparse points.
pub fn open_readonly_nofollow(path: &Path) -> io::Result<File> {
    if is_reparse_or_symlink(path) {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "Refusing to follow symlink or reparse point",
        ));
    }
    let mut opts = OpenOptions::new();
    opts.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    opts.open(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_windows_reserved_names_and_unc_and_ads() {
        assert!(validate_path_safety(Path::new("CON")).is_err());
        assert!(validate_path_safety(Path::new("sub/nul.txt")).is_err());
        assert!(validate_path_safety(Path::new(r"\\server\share\file.txt")).is_err());
        assert!(validate_path_safety(Path::new("file.txt:hidden")).is_err());
        assert!(validate_path_safety(Path::new("../escape.txt")).is_err());
        assert!(validate_path_safety(Path::new("src/main.rs")).is_ok());
    }
}
