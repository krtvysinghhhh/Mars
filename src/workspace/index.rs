//! Bounded Git inspection without running Git, hooks, filters or external helpers on Unix,
//! and bounded structured `git` diff/status on Windows.

#[cfg(unix)]
mod unix_impl {
    use super::super::*;
    use std::collections::{BTreeMap, BTreeSet};
    use std::os::unix::fs::MetadataExt;
    const DIR: i32 = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    const FILE: i32 = libc::O_RDONLY | libc::O_NONBLOCK | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    const FORMAT: &str =
        "Choose a standard Git repository with a complete SHA-1 index (v2 or v3, up to 4 MiB).";
    const OBJECT: &str =
    "Cannot read the local revision. Choose a text file up to 256 KiB with available Git objects.";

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

    type ObjectId = [u8; 20];

    #[derive(Clone, Copy, PartialEq, Eq)]
    struct Version {
        id: ObjectId,
        mode: u32,
    }

    impl Version {
        fn regular(self) -> bool {
            matches!(self.mode, 0o100644 | 0o100755)
        }
    }

    // Stage zero is the normal indexed version. During conflict resolution
    // Git stores the merge base, ours and theirs at stages 1 through 3.
    type Stages = [Option<Version>; 4];
    fn entries(data: &[u8]) -> Option<BTreeMap<&str, Stages>> {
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
            if flags & 0x4000 != 0 {
                return None;
            }
            let len = rest[62..].iter().position(|b| *b == 0)?;
            if len == 0 || len.min(4095) != usize::from(flags & 4095) {
                return None;
            }
            let path = std::str::from_utf8(&rest[62..62 + len]).ok()?;
            let mode = u32::from_be_bytes(header[24..28].try_into().ok()?);
            let stage = usize::from((flags >> 12) & 3);
            let stages = files.entry(path).or_insert([None; 4]);
            if stages[stage].is_some()
                || (stage == 0 && stages[1..].iter().any(Option::is_some))
                || (stage != 0 && stages[0].is_some())
            {
                return None;
            }
            stages[stage] = Some(Version {
                id: header[40..60].try_into().ok()?,
                mode,
            });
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

    fn inflate(compressed: &[u8], capacity: usize) -> Option<Vec<u8>> {
        let mut blob = vec![0; capacity];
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
        Some(blob)
    }

    // A v2 pack index stores a sorted table of IDs followed by CRCs and
    // offsets. Read only the lookup path, even for very large repositories.
    // Never trust an offset alone. Verify the expanded object against its ID.
    mod packed {
        use super::*;
        use std::os::unix::fs::FileExt;

        fn read<const N: usize>(file: &File, offset: u64) -> Option<[u8; N]> {
            let mut bytes = [0; N];
            file.read_exact_at(&mut bytes, offset).ok()?;
            Some(bytes)
        }

        fn locate(index: &File, id: &ObjectId) -> Option<(u64, u32)> {
            if &read::<8>(index, 0)? != b"\xfftOc\0\0\0\x02" {
                return None;
            }
            let count = u32::from_be_bytes(read(index, 1028)?);
            let n = u64::from(count);
            if 1032 + n * 28 + 40 > index.metadata().ok()?.len() {
                return None;
            }
            let mut lo = 0;
            let mut hi = n;
            while lo < hi {
                let mid = (lo + hi) / 2;
                match read::<20>(index, 1032 + mid * 20)?.cmp(id) {
                    std::cmp::Ordering::Less => lo = mid + 1,
                    std::cmp::Ordering::Greater => hi = mid,
                    std::cmp::Ordering::Equal => {
                        let offset = u32::from_be_bytes(read(index, 1032 + n * 24 + mid * 4)?);
                        if offset < (1 << 31) {
                            return Some((u64::from(offset), count));
                        }
                        let pos = u64::from(offset & 0x7fff_ffff);
                        return Some((
                            u64::from_be_bytes(read(index, 1032 + n * 28 + pos * 8)?),
                            count,
                        ));
                    }
                }
            }
            None
        }

        fn regular(parent: &File, name: &str) -> Option<File> {
            let file = open_child(parent, name, FILE, 0).ok()?;
            let meta = file.metadata().ok()?;
            (meta.is_file() && meta.nlink() == 1).then_some(file)
        }

        // Git deltas consist of literal bytes and bounded copies from a base
        // object. Both sizes are encoded as little-endian groups of seven bits.
        fn delta(base: &[u8], instructions: &[u8]) -> Option<Vec<u8>> {
            fn length(bytes: &mut std::slice::Iter<'_, u8>) -> Option<usize> {
                let mut n = 0;
                for shift in [0, 7, 14] {
                    let byte = *bytes.next()?;
                    n |= usize::from(byte & 127) << shift;
                    if byte & 128 == 0 {
                        return Some(n);
                    }
                }
                None
            }
            let mut bytes = instructions.iter();
            if length(&mut bytes)? != base.len() {
                return None;
            }
            let expected = length(&mut bytes)?;
            if expected > MAX_READ_BYTES {
                return None;
            }
            let mut output = Vec::with_capacity(expected);
            while let Some(&code) = bytes.next() {
                if code == 0 {
                    return None;
                }
                if code & 128 == 0 {
                    let count = usize::from(code);
                    if count > bytes.len() || output.len() + count > expected {
                        return None;
                    }
                    output.extend(bytes.by_ref().take(count));
                } else {
                    let mut fields = [0; 7];
                    for (bit, byte) in fields.iter_mut().enumerate() {
                        if code & (1 << bit) != 0 {
                            *byte = *bytes.next()?;
                        }
                    }
                    let start = u32::from_le_bytes(fields[..4].try_into().ok()?) as usize;
                    let mut count =
                        u32::from_le_bytes([fields[4], fields[5], fields[6], 0]) as usize;
                    if count == 0 {
                        count = 65536;
                    }
                    if output.len() + count > expected {
                        return None;
                    }
                    output.extend_from_slice(base.get(start..start + count)?);
                }
            }
            (output.len() == expected).then_some(output)
        }

        fn body(index: &File, pack: &File, offset: u64, kind: &str, depth: u8) -> Option<Vec<u8>> {
            if offset < 12 || depth > 12 {
                return None;
            }
            let header = read::<4>(pack, offset)?;
            let tag = (header[0] >> 4) & 7;
            let mut size = usize::from(header[0] & 15);
            let mut i = 1;
            while header[i - 1] & 0x80 != 0 {
                size |= usize::from(header.get(i)? & 127) << (4 + 7 * (i - 1));
                i += 1;
            }
            if size > MAX_READ_BYTES {
                return None;
            }
            let mut start = offset.checked_add(i as u64)?;
            let reference = match (tag, kind) {
                (1, "commit") | (2, "tree") | (3, "blob") => None,
                (6, _) => {
                    // OFS_DELTA stores a backwards distance in biased groups.
                    let mut distance = 0u64;
                    for &byte in &read::<10>(pack, start)? {
                        start += 1;
                        distance = distance
                            .checked_mul(128)?
                            .checked_add(u64::from(byte & 127))?;
                        if byte & 128 == 0 {
                            break;
                        }
                        distance = distance.checked_add(1)?;
                    }
                    if distance == 0 {
                        return None;
                    }
                    Some(offset.checked_sub(distance)?)
                }
                (7, _) => {
                    // REF_DELTA bases must be in this pack. Never load alternates.
                    let (base, _) = locate(index, &read(pack, start)?)?;
                    start += 20;
                    Some(base)
                }
                _ => return None,
            };
            let available = pack
                .metadata()
                .ok()?
                .len()
                .checked_sub(20)?
                .checked_sub(start)?;
            let mut input = vec![0; (size + 1024).min(available as usize)];
            pack.read_exact_at(&mut input, start).ok()?;
            let contents = inflate(&input, size.max(1))?;
            if contents.len() != size {
                return None;
            }
            if let Some(reference) = reference {
                let base = body(index, pack, reference, kind, depth + 1)?;
                return delta(&base, &contents);
            }
            Some(contents)
        }

        pub(super) fn load(objects: &File, id: &ObjectId, kind: &str) -> Option<Vec<u8>> {
            let dir = open_child(objects, "pack", DIR, 0).ok()?;
            let mut names = dir_entries(&dir).ok()?;
            names.sort_unstable();
            for (name, _, file) in names
                .into_iter()
                .filter(|(name, _, _)| name.ends_with(".idx"))
                .take(32)
            {
                let Some(stem) = name.strip_suffix(".idx") else {
                    continue;
                };
                if !file || stem.strip_prefix("pack-").and_then(parse_id).is_none() {
                    continue;
                }
                let Some(index) = regular(&dir, &name) else {
                    continue;
                };
                let Some((offset, count)) = locate(&index, id) else {
                    continue;
                };
                let pack = regular(&dir, &format!("{stem}.pack"))?;
                let header = read::<12>(&pack, 0)?;
                if &header[..4] != b"PACK"
                    || !matches!(&header[4..8], b"\0\0\0\x02" | b"\0\0\0\x03")
                    || header[8..12] != count.to_be_bytes()
                {
                    return None;
                }
                let bytes = body(&index, &pack, offset, kind, 0)?;
                let mut blob = format!("{kind} {}\0", bytes.len()).into_bytes();
                blob.extend(bytes);
                return Some(blob);
            }
            None
        }
    }

    fn object(git: &File, id: &ObjectId, kind: &str) -> Option<Vec<u8>> {
        let name = crate::policy::hex(id);
        let objects = open_child(git, "objects", DIR, 0).ok()?;
        let loose = open_child(&objects, &name[..2], DIR, 0)
            .and_then(|bucket| open_child(&bucket, &name[2..], FILE, 0));
        let mut blob = match loose {
            Ok(file) => inflate(
                &read_open(file, MAX_READ_BYTES + 1024).ok()?,
                MAX_READ_BYTES + 32,
            )?,
            Err(e) if e.kind() == io::ErrorKind::NotFound => packed::load(&objects, id, kind)?,
            Err(_) => return None,
        };
        if oid(&blob) != *id {
            return None;
        }
        let pos = blob.iter().position(|b| *b == 0)?;
        let size = blob.len() - pos - 1;
        if size > MAX_READ_BYTES || blob[..pos] != *format!("{kind} {size}").as_bytes() {
            return None;
        }
        Some(blob.split_off(pos + 1))
    }

    fn parse_id(value: &str) -> Option<ObjectId> {
        if value.len() != 40 || !value.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let mut id = [0u8; 20];
        for (i, byte) in id.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&value[2 * i..2 * i + 2], 16).ok()?;
        }
        Some(id)
    }

    // A missing branch on a fresh repository has an empty base. A broken
    // reference or inaccessible object must never be mistaken for an empty base.
    fn tip(git: &File, common: &File) -> Option<Option<ObjectId>> {
        let head = read_open(open_child(git, "HEAD", FILE, 0).ok()?, 512).ok()?;
        let head = std::str::from_utf8(&head).ok()?.trim_end();
        let Some(name) = head.strip_prefix("ref: ") else {
            return Some(Some(parse_id(head)?));
        };
        if !name.starts_with("refs/heads/")
            || name
                .split('/')
                .any(|p| p.is_empty() || p.starts_with('.') || p.chars().any(unsafe_display))
        {
            return None;
        }
        let mut dir = common.try_clone().ok()?;
        let mut parts = name.split('/').peekable();
        while let Some(part) = parts.next() {
            let last = parts.peek().is_none();
            match open_child(&dir, part, if last { FILE } else { DIR }, 0) {
                Ok(file) if last => {
                    let bytes = read_open(file, 64).ok()?;
                    return Some(Some(parse_id(
                        std::str::from_utf8(&bytes).ok()?.trim_end(),
                    )?));
                }
                Ok(child) => dir = child,
                Err(e) if e.kind() == io::ErrorKind::NotFound => break,
                Err(_) => return None,
            }
        }
        match open_child(common, "packed-refs", FILE, 0) {
            Ok(file) => {
                let bytes = read_open(file, 1024 * 1024).ok()?;
                for line in std::str::from_utf8(&bytes).ok()?.lines() {
                    if line.starts_with(['#', '^']) {
                        continue;
                    }
                    let (hash, branch) = line.split_once(' ')?;
                    if branch == name {
                        return Some(Some(parse_id(hash)?));
                    }
                }
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => (),
            Err(_) => return None,
        }
        Some(None)
    }

    fn committed(git: &File, common: &File) -> Option<BTreeMap<String, Version>> {
        let mut files = BTreeMap::new();
        let Some(id) = tip(git, common)? else {
            return Some(files);
        };
        let commit = object(common, &id, "commit")?;
        let tree_line = commit.split(|b| *b == b'\n').next()?;
        let tree_id = parse_id(std::str::from_utf8(tree_line).ok()?.strip_prefix("tree ")?)?;
        let mut stack = vec![(String::new(), tree_id)];
        let mut tree_budget = 256usize;
        let mut byte_budget = 4 * 1024 * 1024usize;
        while let Some((prefix, id)) = stack.pop() {
            tree_budget = tree_budget.checked_sub(1)?;
            let tree = object(common, &id, "tree")?;
            byte_budget = byte_budget.checked_sub(tree.len())?;
            let mut rest = tree.as_slice();
            while !rest.is_empty() {
                let end = rest.iter().position(|b| *b == 0)?;
                let (mode, name) = std::str::from_utf8(&rest[..end]).ok()?.split_once(' ')?;
                let mode = u32::from_str_radix(mode, 8).ok()?;
                let id = rest.get(end + 1..end + 21)?.try_into().ok()?;
                rest = rest.get(end + 21..)?;
                if matches!(name, "" | "." | "..")
                    || name.contains('/')
                    || prefix.len() + name.len() > 2048
                {
                    return None;
                }
                let path = format!("{prefix}{name}");
                if mode == 0o40000 {
                    if stack.len() >= tree_budget {
                        return None;
                    }
                    stack.push((format!("{path}/"), id));
                } else if files.len() >= 4096 || files.insert(path, Version { id, mode }).is_some()
                {
                    return None;
                }
            }
        }
        Some(files)
    }

    struct Checkout {
        version: Version,
        bytes: Vec<u8>,
    }

    fn working_file(root: &Path, path: &str) -> io::Result<Option<Checkout>> {
        let (dir, name) = match pin_parent(root, path) {
            Ok(parent) => parent,
            // Removing a directory removes its tracked children as well.
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        let file = match open_child(&dir, &name, FILE, 0) {
            Ok(file) => file,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e),
        };
        let mode = if file.metadata()?.mode() & 0o100 != 0 {
            0o100755
        } else {
            0o100644
        };
        let bytes = read_open(file, MAX_READ_BYTES)?;
        let mut blob = format!("blob {}\0", bytes.len()).into_bytes();
        blob.extend_from_slice(&bytes);
        Ok(Some(Checkout {
            version: Version {
                id: oid(&blob),
                mode,
            },
            bytes,
        }))
    }

    fn checked_text(bytes: Vec<u8>) -> Result<String, String> {
        let text = String::from_utf8(bytes).map_err(|_| "Choose a UTF-8 text file.")?;
        if sensitive_text(&text)
            || text
                .chars()
                .any(|c| unsafe_display(c) && !matches!(c, '\r' | '\n' | '\t'))
        {
            return Err(
                "Possible credentials, binary data or ambiguous characters cannot be displayed."
                    .into(),
            );
        }
        Ok(text)
    }

    fn original(common: &File, version: Option<Version>) -> Result<String, String> {
        match version {
            Some(v) if v.regular() => checked_text(object(common, &v.id, "blob").ok_or(OBJECT)?),
            Some(_) => Err("Choose a regular file.".into()),
            None => Ok(String::new()),
        }
    }

    fn diff(
        path: &str,
        title: &str,
        old: Option<Version>,
        new: Option<Version>,
        before: String,
        after: String,
    ) -> Result<String, String> {
        if old == new {
            return Ok(format!("{title} · No changes."));
        }
        let mode = match (old, new) {
            (Some(a), Some(b)) if a.mode != b.mode => {
                format!(" · mode {:o} → {:o}", a.mode, b.mode)
            }
            (None, Some(_)) => " · added".into(),
            (Some(_), None) => " · deleted".into(),
            _ => String::new(),
        };
        diff_with_header(
            format!("{title}{mode}\n--- {path}\n+++ {path}\n"),
            &before,
            &after,
        )
    }

    // Enumerate only paths allowed by the same file policy as the editor.
    // Directory, depth and entry caps keep status refreshes bounded.
    fn untracked(root: &Path, index: &BTreeMap<&str, Stages>, lines: &mut Vec<String>) -> bool {
        let mut dirs = vec![(String::new(), 0)];
        let mut limited = false;
        let mut count = 0;
        while let Some((prefix, depth)) = dirs.pop() {
            let Ok(mut items) = pin_dir(root, &prefix).and_then(|dir| dir_entries(&dir)) else {
                limited = true;
                continue;
            };
            items.sort_unstable();
            for (item, directory, file) in items {
                if count >= MAX_SEARCH_FILES {
                    return true;
                }
                count += 1;
                if (!directory && !file) || sensitive(&item) {
                    continue;
                }
                let path = if prefix.is_empty() {
                    item
                } else {
                    format!("{prefix}/{item}")
                };
                if index.contains_key(path.as_str()) || allowed(root, &path).is_err() {
                    continue;
                }
                if directory {
                    if depth >= MAX_SEARCH_DEPTH {
                        limited = true;
                    } else {
                        dirs.push((path, depth + 1));
                    }
                } else {
                    lines.push(format!("Untracked · {path}"));
                }
            }
        }
        limited
    }

    fn status(
        root: &Path,
        index: &BTreeMap<&str, Stages>,
        head: Option<&BTreeMap<String, Version>>,
    ) -> (String, bool) {
        let mut paths: BTreeSet<_> = index.keys().copied().collect();
        if let Some(versions) = head {
            paths.extend(versions.keys().map(String::as_str));
        }
        let mut lines = vec![];
        let mut checked = 0;
        let mut limited = paths.len() > MAX_SEARCH_FILES || head.is_none();
        let mut budget = 32 * 1024 * 1024usize;
        for path in paths.into_iter().take(MAX_SEARCH_FILES) {
            if budget == 0 {
                limited = true;
                break;
            }
            let stages = index.get(path).copied().unwrap_or_default();
            let prior = head.and_then(|map| map.get(path)).copied();
            if stages
                .iter()
                .flatten()
                .chain(prior.iter())
                .any(|v| !v.regular())
                || parts(path, false).is_err()
            {
                continue;
            }
            let Ok(current) = working_file(root, path) else {
                limited = true;
                continue;
            };
            budget = budget.saturating_sub(current.as_ref().map_or(0, |v| v.bytes.len()));
            checked += 1;
            if stages[1..].iter().any(Option::is_some) {
                lines.push(format!("Conflict · {path}"));
                continue;
            }
            if head.is_some() && prior != stages[0] {
                let action = match (prior, stages[0]) {
                    (None, Some(_)) => "addition",
                    (Some(_), None) => "deletion",
                    _ => "change",
                };
                lines.push(format!("Staged {action} · {path}"));
            }
            if let Some(base) = stages[0] {
                match current {
                    Some(work) if work.version != base => lines.push(format!("Modified · {path}")),
                    None => lines.push(format!("Deleted · {path}")),
                    _ => (),
                }
            }
        }
        limited |= untracked(root, index, &mut lines);
        if lines.is_empty() {
            lines.push("No changes in the inspected files.".into());
        }
        if head.is_none() {
            lines
                .push("Staged changes unavailable. The HEAD commit or tree is unavailable.".into());
        }
        lines.push(format!(
        "{checked} tracked paths checked. Local regular files only. Git filters are not applied."
    ));
        (lines.join("\n"), limited)
    }

    pub fn compare(root: &Path, path: &str, query: &str) -> Result<(String, bool), String> {
        let (git, common) = git_layout(root).ok_or(FORMAT)?;
        let data = match open_child(&git, "index", FILE, 0) {
            Ok(file) => {
                let bytes = read_open(file, 4 * 1024 * 1024).map_err(|_| FORMAT)?;
                if bytes.is_empty() {
                    return Err(FORMAT.into());
                }
                bytes
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound && tip(&git, &common) == Some(None) => {
                Vec::new()
            }
            Err(_) => return Err(FORMAT.into()),
        };
        let index = if data.is_empty() {
            BTreeMap::new()
        } else {
            entries(&data).ok_or(FORMAT)?
        };
        if path.is_empty() {
            if !query.is_empty() {
                return Err("Select a file to inspect.".into());
            }
            return Ok(status(root, &index, committed(&git, &common).as_ref()));
        }
        let file = working_file(root, path)
            .map_err(|_| "Choose a readable, permitted regular file up to 256 KiB.")?;
        let stages = index.get(path).copied().unwrap_or_default();
        if stages.iter().flatten().any(|v| !v.regular()) {
            return Err("Choose a regular file.".into());
        }
        let indexed = stages[0];
        let current = file.as_ref().map(|v| v.version);
        if stages[1..].iter().any(Option::is_some) {
            if query == "staged" {
                return Err("Resolve the merge conflict before staging.".into());
            }
            let mut sections = vec![];
            let work = checked_text(file.map(|f| f.bytes).unwrap_or_default())?;
            for (name, version) in [
                ("Ours → working tree", stages[2]),
                ("Theirs → working tree", stages[3]),
            ] {
                sections.push(diff(
                    path,
                    name,
                    version,
                    current,
                    original(&common, version)?,
                    work.clone(),
                )?);
            }
            return Ok((sections.join("\n"), false));
        }
        if query == "staged" || (query.is_empty() && indexed == current) {
            let head = committed(&git, &common)
                .ok_or("Staged comparison requires readable local commit and tree objects.")?;
            let prior = head.get(path).copied();
            if prior.is_none() && indexed.is_none() {
                return Err("No staged or working file at this path.".into());
            }
            return Ok((
                diff(
                    path,
                    "HEAD → index",
                    prior,
                    indexed,
                    original(&common, prior)?,
                    original(&common, indexed)?,
                )?,
                false,
            ));
        }
        if indexed.is_none() && current.is_none() {
            return Err("No working change at this path.".into());
        }
        let text = checked_text(file.map(|f| f.bytes).unwrap_or_default())?;
        Ok((
            diff(
                path,
                "Index → working tree",
                indexed,
                current,
                original(&common, indexed)?,
                text,
            )?,
            false,
        ))
    }
}

#[cfg(unix)]
pub(super) use unix_impl::compare;

#[cfg(not(unix))]
pub(super) fn compare(
    root: &std::path::Path,
    path: &str,
    query: &str,
) -> Result<(String, bool), String> {
    use std::process::Command;
    if !path.is_empty() {
        crate::platform::fs::validate_path_safety(std::path::Path::new(path))?;
    }
    let mut cmd = Command::new("git");
    cmd.current_dir(root).env("GIT_TERMINAL_PROMPT", "0");
    match query {
        "" => {
            cmd.args(["status", "--porcelain=v1", "--untracked-files=normal"]);
        }
        "staged" => {
            cmd.args(["diff", "--cached", "--no-ext-diff", "--", path]);
        }
        "working" => {
            cmd.args(["diff", "--no-ext-diff", "--", path]);
        }
        _ => return Err("Unsupported Git comparison mode.".into()),
    }
    let out = cmd
        .output()
        .map_err(|_| "Git executable not found in PATH.")?;
    if !out.status.success() {
        return Err("Not a Git repository or Git inspection failed.".into());
    }
    let mut text = String::from_utf8_lossy(&out.stdout).into_owned();
    let truncated = text.len() > 262_144;
    if truncated {
        text.truncate(262_144);
    }
    Ok((text, truncated))
}
