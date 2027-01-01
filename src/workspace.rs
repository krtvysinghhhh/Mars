//! Workspace-scoped filesystem tools. Every operation is rooted at an
//! explicitly canonicalized directory and pins parents with openat chains so
//! links cannot redirect it outside that directory.
pub mod checkpoint;
pub mod editor;
#[cfg(target_os = "macos")]
mod index;
pub mod multiproject;
pub mod patch;
pub mod repo;
use sha2::{Digest, Sha256};
#[cfg(unix)]
use std::io::Write;
use std::{
    fs::File,
    io::{self, Read},
    path::{Path, PathBuf},
};

pub const MAX_READ_BYTES: usize = 262144;
pub const MAX_WRITE_BYTES: usize = 131072;
pub const MAX_DIFF_BYTES: usize = 262144;
pub const MAX_LIST_ENTRIES: usize = 200;
pub const MAX_SEARCH_FILES: usize = 500;
pub const MAX_SEARCH_DEPTH: usize = 8;
#[cfg(unix)]
const MAX_SEARCH_FILE_BYTES: u64 = 65536;

fn deny() -> io::Error {
    io::Error::from(io::ErrorKind::PermissionDenied)
}

fn invalid() -> io::Error {
    io::Error::from(io::ErrorKind::InvalidInput)
}

/// Resolve and pin the explicitly chosen workspace directory.
pub fn canonical_root(input: &str) -> io::Result<PathBuf> {
    let path = Path::new(input);
    if !path.is_absolute() || input.len() > 4096 || input.chars().any(unsafe_display) {
        return Err(deny());
    }
    let meta = std::fs::symlink_metadata(path)?;
    if !meta.is_dir() || meta.file_type().is_symlink() {
        return Err(deny());
    }
    let canonical = path.canonicalize()?;
    #[cfg(windows)]
    let canonical = {
        let s = canonical.to_string_lossy();
        if let Some(stripped) = s.strip_prefix(r"\\?\") {
            if !stripped.to_ascii_uppercase().starts_with(r"UNC\") {
                PathBuf::from(stripped)
            } else {
                canonical
            }
        } else {
            canonical
        }
    };
    if canonical == Path::new("/") {
        return Err(deny());
    }
    Ok(canonical)
}

pub(crate) fn unsafe_display(c: char) -> bool {
    c.is_control()
        || matches!(c, '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
}

fn sensitive_text(text: &str) -> bool {
    (text.contains("-----BEGIN ") && text.contains("PRIVATE KEY-----"))
        || text
            .split(|c: char| !c.is_ascii_alphanumeric() && !matches!(c, '-' | '_'))
            .any(|word| {
                word.len() >= 24
                    && ["ghp_", "gho_", "github_pat_", "sk-", "AIza", "xoxb-"]
                        .iter()
                        .any(|prefix| word.starts_with(prefix))
            })
}

fn sensitive(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    name.chars().any(unsafe_display)
        || matches!(
            lower.as_str(),
            "node_modules"
                | "target"
                | "vendor"
                | "dist"
                | "build"
                | "__pycache__"
                | "secrets.json"
                | "secrets.yaml"
                | "secrets.yml"
        )
        || lower.starts_with('.')
        || [
            "id_rsa",
            "id_dsa",
            "id_ed25519",
            "id_ecdsa",
            "credentials",
            "credentials.json",
            "auth.json",
        ]
        .contains(&lower.as_str())
        || [".pem", ".p12", ".key", ".pfx"]
            .iter()
            .any(|ext| lower.ends_with(ext))
}

fn parts(relative: &str, allow_empty: bool) -> io::Result<Vec<String>> {
    if relative.is_empty() {
        return if allow_empty {
            Ok(Vec::new())
        } else {
            Err(invalid())
        };
    }
    if relative.len() > 2048 || relative.contains('\0') || relative.starts_with('/') {
        return Err(invalid());
    }
    let mut out = Vec::new();
    for component in relative.split('/') {
        if component.is_empty()
            || component == "."
            || component == ".."
            || component.len() > 255
            || component.chars().any(|c| {
                c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
            })
            || sensitive(component)
        {
            return Err(deny());
        }
        out.push(component.to_owned());
    }
    Ok(out)
}

#[cfg(unix)]
fn cstring(name: &str) -> io::Result<std::ffi::CString> {
    std::ffi::CString::new(name).map_err(|_| invalid())
}

#[cfg(unix)]
fn open_root_path(root: &Path) -> io::Result<File> {
    use std::os::unix::fs::OpenOptionsExt;
    if !root.is_absolute() || root == Path::new("/") {
        return Err(deny());
    }
    let flags = libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    let mut dir = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(flags)
        .open("/")?;
    for component in root.components().skip(1) {
        let std::path::Component::Normal(name) = component else {
            return Err(deny());
        };
        dir = open_component(
            &dir,
            name.to_str().ok_or_else(deny)?,
            libc::O_RDONLY | flags,
            0,
            false,
        )?;
    }
    Ok(dir)
}

#[cfg(unix)]
fn open_child(dir: &File, name: &str, flags: i32, mode: u32) -> io::Result<File> {
    open_component(dir, name, flags, mode, true)
}
#[cfg(unix)]
fn open_component(
    dir: &File,
    name: &str,
    flags: i32,
    mode: u32,
    same_device: bool,
) -> io::Result<File> {
    use std::os::unix::io::{AsRawFd, FromRawFd};
    let name = cstring(name)?;
    // SAFETY: dir remains open during openat and name is NUL terminated.
    let fd = unsafe { libc::openat(dir.as_raw_fd(), name.as_ptr(), flags, mode) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: openat returned a new owned descriptor.
    let child = unsafe { File::from_raw_fd(fd) };
    use std::os::unix::fs::MetadataExt;
    if same_device && child.metadata()?.dev() != dir.metadata()?.dev() {
        return Err(deny());
    }
    Ok(child)
}

// Evaluate workspace-local exclusions through the pinned directory. Negations
// never re-enable a blocked file. Match slash patterns against ancestor paths.
#[cfg(unix)]
fn allowed(root: &Path, relative: &str) -> io::Result<File> {
    let mut dir = open_root_path(root)?;
    let components = parts(relative, true)?;
    if components.len() > 64 {
        return Err(deny());
    }
    let mut budget = 65536usize;
    for (i, component) in components.iter().enumerate() {
        let flags = libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC;
        match open_child(&dir, ".gitignore", flags, 0) {
            Ok(file) => {
                let data = read_open(file, budget)?;
                budget -= data.len();
                let rules = std::str::from_utf8(&data).map_err(|_| deny())?;
                let targets = (i..components.len())
                    .map(|end| {
                        Ok((
                            cstring(&components[i..=end].join("/").to_lowercase())?,
                            cstring(&components[end].to_lowercase())?,
                        ))
                    })
                    .collect::<io::Result<Vec<_>>>()?;
                for (number, line) in rules.lines().enumerate() {
                    if number >= 1024 {
                        return Err(deny());
                    }
                    let line = line.trim_end();
                    if line.is_empty() || line.starts_with(['#', '!']) {
                        continue;
                    }
                    let rule = line.trim_matches('/').to_lowercase();
                    if rule.len() > 512 {
                        return Err(deny());
                    }
                    let pattern = cstring(&rule)?;
                    for (path, leaf) in &targets {
                        let target = if rule.contains('/') || line.starts_with('/') {
                            path
                        } else {
                            leaf
                        };
                        // SAFETY: both strings are NUL-terminated and live for the call.
                        let matched = |pat: &std::ffi::CString| unsafe {
                            libc::fnmatch(pat.as_ptr(), target.as_ptr(), 0) == 0
                        };
                        if matched(&pattern)
                            || (rule.contains("**/")
                                && matched(&cstring(&rule.replace("**/", ""))?))
                        {
                            return Err(deny());
                        }
                    }
                }
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
        if i + 1 < components.len() {
            dir = open_child(&dir, component, flags | libc::O_DIRECTORY, 0)?;
        }
    }
    Ok(dir)
}

/// A bounded local preview. No provider receives anything until the user
/// chooses to include this exact copy and explicitly submits the prompt.
pub fn context_preview(
    root: &Path,
    kind: &str,
    path: &str,
    query: &str,
) -> Result<serde_json::Value, String> {
    let (mut text, limited) = match (kind, query) {
        #[cfg(target_os = "macos")]
        ("git", "" | "staged" | "working") => index::compare(root, path, query)?,
        ("file", "") => (read_file(root, path)?, false),
        ("skill", "") if path.is_empty() => {
            let (names, limited) = search_bounded(root, "", "SKILL.md", 40, true)?;
            (names.join("\n"), limited)
        }
        ("skill", "") if Path::new(path).file_name().is_some_and(|n| n == "SKILL.md") => {
            let text = read_file(root, path)?;
            if text.len() > 16000
                || text
                    .chars()
                    .any(|c| unsafe_display(c) && !matches!(c, '\r' | '\n' | '\t'))
            {
                return Err("Choose a complete, readable skill of at most 16000 bytes.".into());
            }
            let hash = crate::policy::hex(&Sha256::digest(text.as_bytes()));
            (
                format!("Local skill snapshot · SHA-256 {hash}\n{text}"),
                false,
            )
        }
        ("folder", "") => {
            let names = list_dir(root, path)?;
            (names.join("\n"), names.len() == MAX_LIST_ENTRIES)
        }
        ("search" | "glob", q) if !q.trim().is_empty() => {
            let (hits, capped) = search_bounded(root, path, q, 40, kind == "glob")?;
            (hits.join("\n"), capped)
        }
        _ => return Err("Choose a file, folder or search term.".into()),
    };
    let mut end = text.len().min(16384);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    let clipped = end < text.len();
    // A clipped status row could otherwise identify a different file.
    if clipped && kind == "git" && path.is_empty() {
        end = text[..end].rfind('\n').unwrap_or(0);
    }
    text.truncate(end);
    Ok(
        serde_json::json!({"kind":kind,"path":path,"query":query,"text":text,
        "limited":limited || clipped,"head":git_head(root)}),
    )
}
#[cfg(unix)]
fn pin_parent(root: &Path, relative: &str) -> io::Result<(File, String)> {
    let dir = allowed(root, relative)?;
    let leaf = parts(relative, false)?.pop().ok_or_else(invalid)?;
    Ok((dir, leaf))
}

#[cfg(unix)]
fn pin_dir(root: &Path, relative: &str) -> io::Result<File> {
    let mut dir = allowed(root, relative)?;
    if let Some(leaf) = parts(relative, true)?.last() {
        dir = open_child(
            &dir,
            leaf,
            libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            0,
        )?;
    }
    Ok(dir)
}

#[cfg(unix)]
fn read_open(file: File, limit: usize) -> io::Result<Vec<u8>> {
    use std::os::unix::fs::MetadataExt;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.nlink() != 1 || meta.len() > limit as u64 {
        return Err(deny());
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.take(limit as u64 + 1).read_to_end(&mut bytes)?;
    if bytes.len() > limit {
        return Err(io::Error::from(io::ErrorKind::InvalidData));
    }
    Ok(bytes)
}

#[cfg(unix)]
fn exact(root: &Path, relative: &str, limit: usize) -> Result<Vec<u8>, String> {
    let (parent, leaf) =
        pin_parent(root, relative).map_err(|_| "Path is not permitted.".to_string())?;
    let file = open_child(
        &parent,
        &leaf,
        libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK,
        0,
    )
    .map_err(|e| {
        if e.kind() == io::ErrorKind::NotFound {
            "File not found.".to_string()
        } else {
            "File is not readable.".to_string()
        }
    })?;
    read_open(file, limit)
        .map_err(|_| "File exceeds the workspace limit or is not a regular file.".to_string())
}

#[cfg(not(unix))]
fn is_gitignored_portable(root: &Path, relative: &str) -> bool {
    let Ok(raw) = std::fs::read_to_string(root.join(".gitignore")) else {
        return false;
    };
    let rel_norm = relative.replace('\\', "/");
    let leaf = rel_norm.rsplit('/').next().unwrap_or(&rel_norm);
    for line in raw.lines() {
        let pat = line.trim();
        if pat.is_empty() || pat.starts_with('#') || pat.starts_with('!') {
            continue;
        }
        let pat = pat.trim_end_matches('/');
        if pat == rel_norm || pat == leaf || rel_norm.starts_with(&format!("{pat}/")) {
            return true;
        }
        if let Some(suffix) = pat.strip_prefix('*') {
            if leaf.ends_with(suffix) || rel_norm.ends_with(suffix) {
                return true;
            }
        }
    }
    false
}

#[cfg(not(unix))]
fn allowed(root: &Path, relative: &str) -> io::Result<File> {
    let _ = parts(relative, false)?;
    if is_gitignored_portable(root, relative) {
        return Err(deny());
    }
    let joined = root.join(relative);
    if !joined.exists() {
        return Err(io::Error::from(io::ErrorKind::NotFound));
    }
    let target = crate::platform::fs::ensure_within_workspace(root, Path::new(relative))
        .map_err(|_| deny())?;
    crate::platform::fs::open_readonly_nofollow(&target)
}

#[cfg(not(unix))]
fn exact(root: &Path, relative: &str, limit: usize) -> Result<Vec<u8>, String> {
    let file = allowed(root, relative).map_err(|e| {
        if e.kind() == io::ErrorKind::NotFound {
            "File not found.".to_string()
        } else {
            "Path is not permitted.".to_string()
        }
    })?;
    let meta = file
        .metadata()
        .map_err(|_| "File is not readable.".to_string())?;
    if !meta.is_file() || meta.len() > limit as u64 {
        return Err("File exceeds the workspace limit or is not a regular file.".to_string());
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.take(limit as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "File is not readable.".to_string())?;
    if bytes.len() > limit {
        return Err("File exceeds the workspace limit or is not a regular file.".to_string());
    }
    Ok(bytes)
}

/// Read a bounded UTF-8 file inside the workspace root.
pub fn read_file(root: &Path, relative: &str) -> Result<String, String> {
    let bytes = exact(root, relative, MAX_READ_BYTES)?;
    if bytes.contains(&0) {
        return Err("Binary files are not returned as text.".into());
    }
    let text = String::from_utf8(bytes).map_err(|_| "File is not valid UTF-8 text.")?;
    if sensitive_text(&text) {
        return Err("Possible credentials are excluded.".into());
    }
    Ok(text)
}

// Only accept a standard linked worktree whose administrative directory
// points back to this exact checkout. A .git file alone cannot authorize
// reading another repository's branch, index or object database.
#[cfg(unix)]
fn git_layout(root: &Path) -> Option<(File, File)> {
    use std::path::Component;
    const FILE: i32 = libc::O_RDONLY | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK;
    const DIR: i32 = FILE | libc::O_DIRECTORY;
    fn pointer(parent: &File, name: &str, base: &Path, prefix: &str) -> Option<PathBuf> {
        let raw = read_open(open_child(parent, name, FILE, 0).ok()?, 4096).ok()?;
        let line = std::str::from_utf8(&raw)
            .ok()?
            .trim_end_matches(['\r', '\n']);
        let value = line.strip_prefix(prefix)?;
        if value.is_empty() || value.chars().any(unsafe_display) {
            return None;
        }
        // Git can write relative pointers. Only leading parent steps are
        // meaningful here. Never collapse a possibly symlinked component.
        let mut result = base.to_path_buf();
        let mut descending = false;
        for component in Path::new(value).components() {
            match component {
                Component::RootDir => result = PathBuf::from("/"),
                Component::CurDir => (),
                Component::ParentDir if !descending && result.pop() => (),
                Component::Normal(name) => {
                    descending = true;
                    result.push(name);
                }
                _ => return None,
            }
        }
        Some(result)
    }

    let root_dir = open_root_path(root).ok()?;
    if let Ok(git) = open_child(&root_dir, ".git", DIR, 0) {
        return Some((git.try_clone().ok()?, git));
    }
    let admin_path = pointer(&root_dir, ".git", root, "gitdir: ")?;
    let common_path = admin_path.parent()?.parent()?;
    if admin_path.parent()?.file_name()? != "worktrees" || common_path.file_name()? != ".git" {
        return None;
    }
    let common = open_root_path(common_path).ok()?;
    let worktrees = open_child(&common, "worktrees", DIR, 0).ok()?;
    let admin = open_child(&worktrees, admin_path.file_name()?.to_str()?, DIR, 0).ok()?;
    if pointer(&admin, "gitdir", &admin_path, "")? != root.join(".git")
        || pointer(&admin, "commondir", &admin_path, "")? != common_path
    {
        return None;
    }
    Some((admin, common))
}

/// Read a local branch label or detached HEAD without running hooks or loading config.
#[cfg(unix)]
pub fn git_head(root: &Path) -> Option<String> {
    let flags = libc::O_RDONLY | libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK;
    let (git, _objects) = git_layout(root)?;
    let head = read_open(open_child(&git, "HEAD", flags, 0).ok()?, 512).ok()?;
    let head = std::str::from_utf8(&head).ok()?.trim();
    if let Some(branch) = head.strip_prefix("ref: refs/heads/") {
        if branch.is_empty()
            || !branch
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"._-/".contains(&c))
        {
            return None;
        }
        return Some(format!("Git branch: {branch}"));
    }
    (matches!(head.len(), 40 | 64) && head.bytes().all(|c| c.is_ascii_hexdigit()))
        .then(|| format!("Git HEAD: {head}"))
}

#[cfg(not(unix))]
pub fn git_head(root: &Path) -> Option<String> {
    let head_path = root.join(".git").join("HEAD");
    if crate::platform::fs::is_reparse_or_symlink(&head_path) {
        return None;
    }
    let raw = std::fs::read_to_string(head_path).ok()?;
    let head = raw.trim();
    if let Some(branch) = head.strip_prefix("ref: refs/heads/") {
        if !branch.is_empty()
            && branch
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"._-/".contains(&c))
        {
            return Some(format!("Git branch: {branch}"));
        }
    }
    (matches!(head.len(), 40 | 64) && head.bytes().all(|c| c.is_ascii_hexdigit()))
        .then(|| format!("Git HEAD: {head}"))
}

#[cfg(unix)]
fn dir_entries(dir: &File) -> io::Result<Vec<(String, bool, bool)>> {
    use std::ffi::CStr;
    use std::os::unix::io::AsRawFd;
    // SAFETY: dir is live; fdopendir takes ownership of the duplicate only.
    let dup = unsafe { libc::dup(dir.as_raw_fd()) };
    if dup < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: dup is an owned descriptor from dup().
    let stream = unsafe { libc::fdopendir(dup) };
    if stream.is_null() {
        // SAFETY: dup was not consumed by fdopendir on failure.
        unsafe { libc::close(dup) };
        return Err(io::Error::last_os_error());
    }
    struct Entries(*mut libc::DIR);
    impl Drop for Entries {
        fn drop(&mut self) {
            // SAFETY: exact owner of the stream returned by fdopendir.
            unsafe { libc::closedir(self.0) };
        }
    }
    let _owner = Entries(stream);
    let mut out = Vec::new();
    // Bound even directories containing only hidden/non-UTF8 names.
    for _ in 0..=4096 {
        // SAFETY: stream is a valid DIR* until closedir.
        let entry = unsafe { libc::readdir(stream) };
        if entry.is_null() {
            return Ok(out);
        }
        // SAFETY: d_name is NUL terminated within the dirent.
        let name = unsafe { CStr::from_ptr((*entry).d_name.as_ptr()) };
        let bytes = name.to_bytes();
        if bytes == b"." || bytes == b".." {
            continue;
        }
        let Ok(name) = std::str::from_utf8(bytes) else {
            continue;
        };
        let kind = unsafe { (*entry).d_type };
        let (is_dir, is_file) = if kind == libc::DT_DIR {
            (true, false)
        } else if kind == libc::DT_REG {
            (false, true)
        } else if kind == libc::DT_UNKNOWN {
            // Fall back to opening the entry without following links.
            match open_child(
                dir,
                name,
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK,
                0,
            ) {
                Ok(file) => {
                    let meta = file.metadata()?;
                    (meta.is_dir(), meta.is_file())
                }
                Err(_) => (false, false),
            }
        } else {
            (false, false)
        };
        out.push((name.to_owned(), is_dir, is_file));
    }
    Err(invalid())
}

/// List non-hidden, non-sensitive entries in a workspace directory.
pub fn list_dir(root: &Path, relative: &str) -> Result<Vec<String>, String> {
    #[cfg(unix)]
    {
        let dir = pin_dir(root, relative).map_err(|_| "Directory is not permitted.".to_string())?;
        let mut entries: Vec<String> = dir_entries(&dir)
            .map_err(|_| "Directory is not readable.".to_string())?
            .into_iter()
            .filter(|(name, dir, file)| {
                (*dir || *file)
                    && !sensitive(name)
                    && allowed(
                        root,
                        &if relative.is_empty() {
                            name.clone()
                        } else {
                            format!("{relative}/{name}")
                        },
                    )
                    .is_ok()
            })
            .map(|(name, is_dir, _)| if is_dir { format!("{name}/") } else { name })
            .collect();
        entries.sort();
        entries.truncate(MAX_LIST_ENTRIES);
        Ok(entries)
    }
    #[cfg(not(unix))]
    {
        let dir_path = if relative.is_empty() {
            root.to_path_buf()
        } else {
            crate::platform::fs::ensure_within_workspace(root, Path::new(relative))
                .map_err(|_| "Directory is not permitted.".to_string())?
        };
        let mut entries = Vec::new();
        for entry in
            std::fs::read_dir(&dir_path).map_err(|_| "Directory is not readable.".to_string())?
        {
            let Ok(entry) = entry else { continue };
            let path = entry.path();
            if crate::platform::fs::is_reparse_or_symlink(&path) {
                continue;
            }
            let name = entry.file_name().to_string_lossy().to_string();
            if sensitive(&name) {
                continue;
            }
            let rel = if relative.is_empty() {
                name.clone()
            } else {
                format!("{relative}/{name}")
            };
            if is_gitignored_portable(root, &rel) {
                continue;
            }
            let Ok(meta) = std::fs::symlink_metadata(&path) else {
                continue;
            };
            if meta.is_dir() {
                entries.push(format!("{name}/"));
            } else if meta.is_file() {
                entries.push(name);
            }
        }
        entries.sort();
        entries.truncate(MAX_LIST_ENTRIES);
        Ok(entries)
    }
}

pub fn search_text(
    root: &Path,
    relative: &str,
    query: &str,
    max_results: usize,
) -> Result<Vec<String>, String> {
    search_bounded(root, relative, query, max_results, false).map(|(hits, _)| hits)
}

fn search_bounded(
    root: &Path,
    relative: &str,
    query: &str,
    max_results: usize,
    glob: bool,
) -> Result<(Vec<String>, bool), String> {
    if query.is_empty() || query.len() > 256 || query.contains(['\n', '\r', '\0']) {
        return Err("Search text must be 1-256 characters on one line.".into());
    }
    if !(1..=100).contains(&max_results) {
        return Err("Search limit must be between 1 and 100.".into());
    }
    #[cfg(unix)]
    {
        let dir = pin_dir(root, relative).map_err(|_| "Directory is not permitted.".to_string())?;
        let mut results = Vec::new();
        let mut capped = false;
        let mut files = 0usize;
        let mut total = 0usize;
        walk_search(
            (root, relative),
            &dir,
            "",
            (query, glob),
            max_results,
            (&mut files, &mut total, &mut capped),
            &mut results,
        )?;
        Ok((
            results,
            capped || files >= MAX_SEARCH_FILES || total >= 131072,
        ))
    }
    #[cfg(not(unix))]
    {
        let start = if relative.is_empty() {
            root.to_path_buf()
        } else {
            crate::platform::fs::ensure_within_workspace(root, Path::new(relative))
                .map_err(|_| "Directory is not permitted.".to_string())?
        };
        let mut results = Vec::new();
        let mut stack = vec![(start, String::new(), 0usize)];
        let mut files = 0usize;
        let mut capped = false;
        while let Some((dir, prefix, depth)) = stack.pop() {
            if depth > MAX_SEARCH_DEPTH || files >= MAX_SEARCH_FILES || results.len() >= max_results
            {
                capped = true;
                break;
            }
            let Ok(rd) = std::fs::read_dir(&dir) else {
                continue;
            };
            for entry in rd.flatten() {
                let path = entry.path();
                if crate::platform::fs::is_reparse_or_symlink(&path) {
                    continue;
                }
                let name = entry.file_name().to_string_lossy().to_string();
                if sensitive(&name) {
                    continue;
                }
                let rel = if prefix.is_empty() {
                    name.clone()
                } else {
                    format!("{prefix}/{name}")
                };
                if is_gitignored_portable(root, &rel) {
                    continue;
                }
                let Ok(meta) = std::fs::symlink_metadata(&path) else {
                    continue;
                };
                if meta.is_dir() {
                    stack.push((path, rel, depth + 1));
                } else if meta.is_file() && meta.len() <= 65536 {
                    files += 1;
                    if glob {
                        if rel.contains(query) || name.contains(query) {
                            results.push(rel);
                        }
                    } else if let Ok(text) = std::fs::read_to_string(&path) {
                        if !sensitive_text(&text) {
                            for (idx, line) in text.lines().enumerate() {
                                if line.contains(query) {
                                    results.push(format!("{rel}:{}:{}", idx + 1, line.trim()));
                                    if results.len() >= max_results {
                                        capped = true;
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }
                if results.len() >= max_results {
                    capped = true;
                    break;
                }
            }
        }
        Ok((results, capped))
    }
}

#[cfg(unix)]
fn walk_search(
    scope: (&Path, &str),
    dir: &File,
    prefix: &str,
    pattern: (&str, bool),
    max_results: usize,
    counts: (&mut usize, &mut usize, &mut bool),
    results: &mut Vec<String>,
) -> Result<(), String> {
    let (query, glob) = pattern;
    let (files, total, capped) = counts;
    if prefix.split('/').filter(|p| !p.is_empty()).count() > MAX_SEARCH_DEPTH {
        *capped = true;
        return Ok(());
    }
    let mut entries = dir_entries(dir).map_err(|_| "Directory is not readable.".to_string())?;
    entries.sort_by(|a, b| a.0.cmp(&b.0));
    for (name, is_dir, is_file) in entries {
        if results.len() >= max_results || *files >= MAX_SEARCH_FILES || *total >= 131072 {
            break;
        }
        if sensitive(&name) {
            continue;
        }
        let relative = if prefix.is_empty() {
            name.clone()
        } else {
            format!("{prefix}/{name}")
        };
        let full = if scope.1.is_empty() {
            relative.clone()
        } else {
            format!("{}/{relative}", scope.1)
        };
        if allowed(scope.0, &full).is_err() {
            *files += 1;
            continue;
        }
        if is_dir {
            *files += 1;
            if let Ok(child) = open_child(
                dir,
                &name,
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
                0,
            ) {
                walk_search(
                    scope,
                    &child,
                    &relative,
                    pattern,
                    max_results,
                    (files, total, capped),
                    results,
                )?;
            }
        } else if is_file {
            *files += 1;
            let Ok(file) = open_child(
                dir,
                &name,
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK,
                0,
            ) else {
                continue;
            };
            if glob {
                let pat = cstring(query).map_err(|_| "Invalid pattern.")?;
                let value = cstring(if query.contains('/') {
                    &relative
                } else {
                    &name
                })
                .map_err(|_| "Invalid filename.")?;
                // SAFETY: both C strings are live for this call.
                if unsafe { libc::fnmatch(pat.as_ptr(), value.as_ptr(), 0) } == 0 {
                    *total += relative.len();
                    results.push(relative);
                    *capped |= results.len() >= max_results;
                }
                continue;
            }
            if let Ok(bytes) = read_open(file, MAX_SEARCH_FILE_BYTES as usize) {
                if bytes.contains(&0) {
                    continue;
                }
                let Ok(text) = std::str::from_utf8(&bytes) else {
                    continue;
                };
                if sensitive_text(text) {
                    continue;
                }
                for (number, line) in text.lines().enumerate() {
                    if line.contains(query) {
                        *capped |=
                            line.chars().nth(240).is_some() || results.len() + 1 >= max_results;
                        let hit = format!(
                            "{relative}:{}:{}",
                            number + 1,
                            line.chars().take(240).collect::<String>()
                        );
                        *total += hit.len();
                        results.push(hit);
                        if results.len() >= max_results || *total >= 131072 {
                            break;
                        }
                    }
                }
            }
        }
    }
    Ok(())
}

pub(crate) fn precondition(bytes: Option<&[u8]>) -> String {
    match bytes {
        None => "absent".into(),
        Some(bytes) => {
            let mut hash = Sha256::new();
            hash.update(b"present\0");
            hash.update(bytes);
            crate::policy::hex(&hash.finalize())
        }
    }
}

/// Produce a native reviewable diff and content precondition for a write.
pub struct WritePreview {
    pub diff: String,
    pub precondition: String,
}

pub fn preview_write(root: &Path, relative: &str, content: &str) -> Result<WritePreview, String> {
    let bytes = content.as_bytes();
    if bytes.is_empty() || bytes.len() > MAX_WRITE_BYTES || bytes.contains(&0) {
        return Err(
            "Write content must be non-empty UTF-8 text within the workspace limit.".into(),
        );
    }
    parts(relative, false).map_err(|_| "Path is not permitted.".to_string())?;
    let existing = match exact(root, relative, MAX_WRITE_BYTES) {
        Ok(bytes) => Some(bytes),
        Err(message) if message == "File not found." => None,
        Err(message) => return Err(message),
    };
    if existing.as_deref() == Some(bytes) {
        return Ok(WritePreview {
            diff: String::new(),
            precondition: precondition(existing.as_deref()),
        });
    }
    let old = match &existing {
        Some(old) => {
            std::str::from_utf8(old).map_err(|_| "Existing file is not UTF-8 text.".to_string())?
        }
        None => "",
    };
    for (side, text) in [("current", old), ("proposed", content)] {
        if let Some(c)=text.chars().find(|c| matches!(c,'\u{061c}'|'\u{200e}'|'\u{200f}'|'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}')){
            return Err(format!("Bidirectional control U+{:04X} in {side} file. Review blocked.",c as u32));
        }
    }
    if [old, content].iter().any(|text| {
        sensitive_text(text)
            || text
                .chars()
                .any(|c| unsafe_display(c) && !matches!(c, '\n' | '\t' | '\r'))
    }) {
        return Err(
            "Possible credentials and ambiguous display characters cannot be reviewed.".into(),
        );
    }
    let diff = line_diff(relative, old, content)?;
    if diff.len() > MAX_DIFF_BYTES {
        return Err("Diff exceeds the review limit.".into());
    }
    Ok(WritePreview {
        diff,
        precondition: precondition(existing.as_deref()),
    })
}

fn line_diff(path: &str, old: &str, new: &str) -> Result<String, String> {
    diff_with_header(
        format!("--- {path} (current)\n+++ {path} (proposed)\n"),
        old,
        new,
    )
}

fn diff_with_header(mut out: String, old: &str, new: &str) -> Result<String, String> {
    let old_lines: Vec<&str> = old.split_inclusive('\n').collect();
    let new_lines: Vec<&str> = new.split_inclusive('\n').collect();
    // Index matching lines once. Prefer the nearest forward alignment
    // so a large, repetitive edit never needs a quadratic LCS matrix.
    fn index<'a>(lines: &[&'a str]) -> std::collections::HashMap<&'a str, Vec<usize>> {
        let mut positions = std::collections::HashMap::<_, Vec<_>>::new();
        for (i, line) in lines.iter().enumerate() {
            positions.entry(*line).or_default().push(i)
        }
        positions
    }
    let left = index(&old_lines);
    let right = index(&new_lines);
    let next = |indices: Option<&Vec<usize>>, offset: usize| {
        indices
            .and_then(|v| v.get(v.partition_point(|&i| i < offset)))
            .map_or(usize::MAX, |i| i - offset)
    };
    let (mut i, mut j) = (0, 0);
    let mut rows = Vec::new();
    while i < old_lines.len() || j < new_lines.len() {
        let a = old_lines.get(i);
        let b = new_lines.get(j);
        if a == b {
            rows.push((' ', old_lines[i], i, j));
            i += 1;
            j += 1;
            continue;
        }
        let skip_old = next(b.and_then(|line| left.get(line)), i);
        let skip_new = next(a.and_then(|line| right.get(line)), j);
        if a.is_some() && (b.is_none() || skip_old <= skip_new) {
            rows.push(('-', old_lines[i], i, j));
            i += 1;
            if b.is_some() && skip_old == usize::MAX {
                rows.push(('+', new_lines[j], i, j));
                j += 1;
            }
        } else {
            rows.push(('+', new_lines[j], i, j));
            j += 1;
        }
    }
    let mut hunks: Vec<std::ops::Range<usize>> = Vec::new();
    for (n, row) in rows.iter().enumerate() {
        if row.0 == ' ' {
            continue;
        }
        let range = n.saturating_sub(3)..(n + 4).min(rows.len());
        if let Some(last) = hunks.last_mut().filter(|h| h.end >= range.start) {
            last.end = range.end
        } else {
            hunks.push(range)
        }
    }
    for range in hunks {
        let group = &rows[range];
        let (_, _, x, y) = group[0];
        let old_count = group.iter().filter(|r| r.0 != '+').count();
        let new_count = group.iter().filter(|r| r.0 != '-').count();
        out.push_str(&format!(
            "@@ -{},{old_count} +{},{new_count} @@\n",
            x + usize::from(old_count > 0),
            y + usize::from(new_count > 0)
        ));
        for &(sign, line, _, _) in group {
            out.push(sign);
            out.push_str(line);
            if !line.ends_with('\n') {
                out.push_str("\n\\ No newline at end of file\n")
            }
        }
    }
    if out.len() > MAX_DIFF_BYTES {
        return Err("Diff exceeds the review limit.".into());
    }
    Ok(out)
}

/// Apply a previously reviewed write only when the file still matches the
/// approved precondition. Stage within the pinned parent, then publish atomically.
pub fn execute_write(
    root: &Path,
    relative: &str,
    content: &str,
    expected: &str,
) -> Result<String, String> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let bytes = content.as_bytes();
        if bytes.is_empty() || bytes.len() > MAX_WRITE_BYTES || bytes.contains(&0) {
            return Err("Write content is not permitted.".into());
        }
        let (parent, leaf) =
            pin_parent(root, relative).map_err(|_| "Path is not permitted.".to_string())?;
        use std::os::unix::{fs::PermissionsExt, io::AsRawFd};
        let fd = parent.as_raw_fd();
        let name = cstring(&leaf).map_err(|_| "Invalid path.")?;
        let mut nonce = [0; 16];
        File::open("/dev/urandom")
            .and_then(|mut f| f.read_exact(&mut nonce))
            .map_err(|_| "No secure temporary filename.")?;
        let temp = format!(".mars-{}", crate::policy::hex(&nonce));
        let tmp = cstring(&temp).map_err(|_| "Invalid temporary filename.")?;
        let flags = libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK;
        let mut staged = open_child(
            &parent,
            &temp,
            flags | libc::O_CREAT | libc::O_EXCL | libc::O_WRONLY,
            0o600,
        )
        .map_err(|_| "Cannot stage the edit.")?;
        let result = (|| -> Result<String, String> {
            staged
                .write_all(bytes)
                .map_err(|_| "Cannot write temporary file.")?;
            let stale = "The file changed after the diff was prepared. Review the new diff.";
            let existing = match open_child(&parent, &leaf, flags | libc::O_RDWR, 0) {
                Ok(file) => {
                    let meta = file.metadata().map_err(|_| stale)?;
                    let own = staged.metadata().map_err(|_| stale)?;
                    if !meta.is_file()
                        || meta.nlink() != 1
                        || meta.uid() != own.uid()
                        || meta.gid() != own.gid()
                        || meta.mode() & 0o7000 != 0
                    {
                        return Err("Cannot safely preserve file ownership or permissions.".into());
                    }
                    staged
                        .set_permissions(std::fs::Permissions::from_mode(meta.mode() & 0o777))
                        .map_err(|_| "Cannot preserve permissions.")?;
                    Some((file, meta))
                }
                Err(e) if e.kind() == io::ErrorKind::NotFound && expected == "absent" => None,
                Err(_) => return Err(stale.into()),
            };
            staged
                .sync_all()
                .map_err(|_| "Cannot sync temporary file.")?;
            let staged_meta = staged.metadata().map_err(|_| stale)?;
            let check = open_child(&parent, &temp, flags | libc::O_WRONLY, 0)
                .and_then(|f| f.metadata())
                .map_err(|_| stale)?;
            if check.ino() != staged_meta.ino() || check.nlink() != 1 {
                return Err(stale.into());
            }
            let action = if let Some((file, meta)) = existing {
                let old = read_open(file, MAX_WRITE_BYTES).map_err(|_| stale)?;
                let current = open_child(&parent, &leaf, flags | libc::O_RDWR, 0)
                    .and_then(|f| f.metadata())
                    .map_err(|_| stale)?;
                if current.ino() != meta.ino()
                    || current.nlink() != 1
                    || current.mode() != meta.mode()
                    || precondition(Some(&old)) != expected
                {
                    return Err(stale.into());
                }
                // SAFETY: both names are single components relative to the pinned directory.
                if unsafe { libc::renameat(fd, tmp.as_ptr(), fd, name.as_ptr()) } != 0 {
                    return Err("Atomic replacement failed.".into());
                }
                "Updated"
            } else {
                // linkat publishes a complete inode without overwriting a racing creator.
                // SAFETY: both names and the parent descriptor are live.
                if unsafe { libc::linkat(fd, tmp.as_ptr(), fd, name.as_ptr(), 0) } != 0 {
                    return Err(stale.into());
                }
                "Created"
            };
            Ok(format!("{action} {relative} ({} bytes).", bytes.len()))
        })();
        if result.is_err() || expected == "absent" {
            // SAFETY: only remove our exclusive temporary entry, never the destination.
            unsafe { libc::unlinkat(fd, tmp.as_ptr(), 0) };
        }
        result
    }
    #[cfg(not(unix))]
    {
        let bytes = content.as_bytes();
        if bytes.is_empty() || bytes.len() > MAX_WRITE_BYTES || bytes.contains(&0) {
            return Err("Write content is not permitted.".into());
        }
        let rel_path = Path::new(relative);
        crate::platform::fs::validate_path_safety(rel_path)?;
        if relative.split('/').any(sensitive) {
            return Err("Path is not permitted.".into());
        }
        let canon_root = root
            .canonicalize()
            .map_err(|_| "Workspace unavailable.".to_string())?;
        let dest = canon_root.join(rel_path);
        let parent = dest.parent().ok_or("Path is not permitted.")?;
        if crate::platform::fs::is_reparse_or_symlink(parent)
            || crate::platform::fs::is_reparse_or_symlink(&dest)
        {
            return Err("Path is not permitted.".into());
        }
        let existing = std::fs::read(&dest).ok();
        let current_pre = precondition(existing.as_deref());
        if current_pre != expected {
            return Err("File changed before applying the edit. Review the diff again.".into());
        }
        let temp = parent.join(format!(".mars-write-{}.tmp", std::process::id()));
        std::fs::write(&temp, bytes).map_err(|_| "Cannot write temporary file.".to_string())?;
        std::fs::rename(&temp, &dest).map_err(|_| {
            let _ = std::fs::remove_file(&temp);
            "Atomic replacement failed.".to_string()
        })?;
        let action = if existing.is_some() {
            "Updated"
        } else {
            "Created"
        };
        Ok(format!("{action} {relative} ({} bytes).", bytes.len()))
    }
}

#[cfg(test)]
mod tests;
