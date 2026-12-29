//! Read-only macOS Git index inspection. No hooks, filters, config or gitdir links.
use super::*;
use std::collections::BTreeMap;
const DIR: i32 = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
const FILE: i32 = libc::O_RDONLY | libc::O_NONBLOCK | libc::O_NOFOLLOW | libc::O_CLOEXEC;
const FORMAT: &str =
    "Choose a standard Git repository with a complete SHA-1 index (v2 or v3, up to 4 MiB).";
const OBJECT:&str="The indexed version is unavailable. Only local, loose text blobs up to 256 KiB can be compared.";

#[link(name = "z")]
extern "C" {
    fn uncompress(
        out: *mut u8,
        len: *mut libc::c_ulong,
        input: *const u8,
        size: libc::c_ulong,
    ) -> i32;
    fn CC_SHA1(data: *const libc::c_void, len: u32, out: *mut u8) -> *mut u8;
}

fn oid(bytes: &[u8]) -> [u8; 20] {
    let mut out = [0; 20];
    // SAFETY: input is a live slice bounded to 4 MiB, output has 20 bytes.
    unsafe {
        CC_SHA1(bytes.as_ptr().cast(), bytes.len() as u32, out.as_mut_ptr());
    }
    out
}

fn entries(data: &[u8]) -> Option<BTreeMap<&str, [u8; 20]>> {
    if data.len() < 32
        || &data[..4] != b"DIRC"
        || !matches!(&data[4..8], b"\0\0\0\x02" | b"\0\0\0\x03")
    {
        return None;
    }
    let (body, sum) = data.split_at(data.len() - 20);
    if oid(body) != sum {
        return None;
    }
    let count = u32::from_be_bytes(body[8..12].try_into().ok()?);
    let mut rest = &body[12..];
    let mut files = BTreeMap::new();
    for _ in 0..count {
        let header = rest.get(..62)?;
        let flags = u16::from_be_bytes(header[60..62].try_into().ok()?);
        if flags & 0x7000 != 0 {
            return None;
        }
        let len = rest[62..].iter().position(|b| *b == 0)?;
        if len == 0 || len.min(4095) != usize::from(flags & 4095) {
            return None;
        }
        let path = std::str::from_utf8(&rest[62..62 + len]).ok()?;
        let mode = u32::from_be_bytes(header[24..28].try_into().ok()?);
        if mode & 0o170000 == 0o100000
            && files
                .insert(path, header[40..60].try_into().ok()?)
                .is_some()
        {
            return None;
        }
        rest = rest.get((63 + len).next_multiple_of(8)..)?;
    }
    while !rest.is_empty() {
        if !rest[0].is_ascii_uppercase() {
            return None;
        }
        let size = u32::from_be_bytes(rest.get(4..8)?.try_into().ok()?) as usize;
        rest = rest.get(8 + size..)?;
    }
    Some(files)
}

fn original(git: &File, id: &[u8; 20]) -> Option<String> {
    let name = crate::policy::hex(id);
    let objects = open_child(git, "objects", DIR, 0).ok()?;
    let bucket = open_child(&objects, &name[..2], DIR, 0).ok()?;
    let compressed = read_open(
        open_child(&bucket, &name[2..], FILE, 0).ok()?,
        MAX_READ_BYTES + 1024,
    )
    .ok()?;
    let mut blob = vec![0; MAX_READ_BYTES + 32];
    let mut len = blob.len() as libc::c_ulong;
    // SAFETY: both buffers are live, separate, and passed with their true capacities.
    if unsafe {
        uncompress(
            blob.as_mut_ptr(),
            &mut len,
            compressed.as_ptr(),
            compressed.len() as libc::c_ulong,
        )
    } != 0
    {
        return None;
    }
    blob.truncate(len as usize);
    if oid(&blob) != *id {
        return None;
    }
    let pos = blob.iter().position(|b| *b == 0)?;
    let text = std::str::from_utf8(&blob[pos + 1..]).ok()?;
    if text.len() > MAX_READ_BYTES
        || blob[..pos] != *format!("blob {}", text.len()).as_bytes()
        || sensitive_text(text)
    {
        return None;
    }
    Some(text.to_owned())
}

pub(super) fn compare(root: &Path, path: &str) -> Result<(String, bool), String> {
    let git = open_child(&open_root_path(root).map_err(|_| FORMAT)?, ".git", DIR, 0)
        .map_err(|_| FORMAT)?;
    let data = read_open(
        open_child(&git, "index", FILE, 0).map_err(|_| FORMAT)?,
        4 * 1024 * 1024,
    )
    .map_err(|_| FORMAT)?;
    let files = entries(&data).ok_or(FORMAT)?;
    if !path.is_empty() {
        let now = read_file(root, path)?;
        let id = files.get(path).ok_or("Choose an indexed regular file.")?;
        let old = original(&git, id).ok_or(OBJECT)?;
        if old
            .chars()
            .chain(now.chars())
            .any(|c| unsafe_display(c) && !matches!(c, '\r' | '\n' | '\t'))
        {
            return Err("Cannot display ambiguous text.".into());
        }
        return Ok((
            if old == now {
                "Content matches the index.".into()
            } else {
                line_diff(path, &old, &now)?
            },
            false,
        ));
    }
    let mut lines=vec!["Tracked file bytes vs index · excludes staged-only changes, modes, filters and untracked files".to_owned()];
    let mut checked = 0;
    let mut omitted = files.len() > 200;
    for (path, id) in files.iter().take(200) {
        let Ok(bytes) = exact(root, path, MAX_READ_BYTES) else {
            omitted = true;
            continue;
        };
        checked += 1;
        let mut blob = format!("blob {}\0", bytes.len()).into_bytes();
        blob.extend(bytes);
        if oid(&blob) != *id {
            lines.push(format!("Modified · {path}"));
        }
    }
    lines.push(format!(
        "{checked} files compared. Enter a relative file path to inspect its diff."
    ));
    Ok((lines.join("\n"), omitted))
}
