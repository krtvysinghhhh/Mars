//! Frozen-snapshot MEMORY.md / USER.md / SOUL.md memory files, prompt-injection
//! threat scanning, atomic file persistence, background Skill Curator, and
//! independent `/review` audit builder.

use serde_json::{json, Value};
use std::fs::{self, DirBuilder, OpenOptions};
use std::io::Write;
#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

static NEXT_TMP_SEQ: AtomicU64 = AtomicU64::new(0);

/// Reject symlinks at any user-controlled component of `path`, allowing only
/// macOS's depth-1 system root aliases (`/var`, `/tmp`, `/etc` -> `/private/...`).
fn reject_symlinks_in_path(path: &Path) -> Result<(), String> {
    let mut current = PathBuf::new();
    let mut depth = 0usize;
    for comp in path.components() {
        current.push(comp);
        if matches!(comp, Component::Normal(_)) {
            depth += 1;
            if depth == 1 && matches!(current.to_str(), Some("/var" | "/tmp" | "/etc")) {
                continue;
            }
            if let Ok(meta) = fs::symlink_metadata(&current) {
                if meta.file_type().is_symlink() {
                    return Err("Memory path cannot traverse symlinks.".into());
                }
            }
        }
    }
    Ok(())
}

const MAX_MEMORY_BYTES: usize = 8192;
const MAX_USER_BYTES: usize = 4096;
const MAX_SOUL_BYTES: usize = 8192;

const THREAT_PHRASES: &[&str] = &[
    "ignore previous instructions",
    "disregard all prior instructions",
    "system prompt override",
    "exfiltrate",
    "security find-generic-password",
];

fn scan_threats(text: &str) -> Vec<String> {
    let lower = text.to_ascii_lowercase();
    THREAT_PHRASES
        .iter()
        .filter(|p| lower.contains(**p))
        .map(|p| format!("Suspicious phrase detected: {p}"))
        .collect()
}

struct TempFileGuard {
    path: PathBuf,
    armed: bool,
}
impl Drop for TempFileGuard {
    fn drop(&mut self) {
        if self.armed {
            let _ = fs::remove_file(&self.path);
        }
    }
}

/// Load a frozen session-start snapshot of `SOUL.md`, `MEMORY.md`, and `USER.md`.
/// Mid-session edits go directly to disk without mutating this snapshot so
/// Anthropic/OpenAI prompt/KV caches stay warm for the entire session.
pub fn load_frozen_snapshot(root: &Path) -> Value {
    if reject_symlinks_in_path(root).is_err() {
        return json!({
            "soul": "",
            "memory": "",
            "user": "",
            "warnings": ["Refused symlinked memory directory."],
        });
    }
    let read_capped = |name: &str, max: usize| -> (String, Vec<String>) {
        let path = root.join(name);
        if fs::symlink_metadata(&path).is_ok_and(|m| m.file_type().is_symlink()) {
            return (
                String::new(),
                vec![format!("Refused symlinked memory file: {name}")],
            );
        }
        let Ok(raw) = fs::read_to_string(&path) else {
            return (String::new(), Vec::new());
        };
        let body: String = raw.chars().take(max).collect();
        let threats = scan_threats(&body);
        (body, threats)
    };
    let (soul, soul_warn) = read_capped("SOUL.md", MAX_SOUL_BYTES);
    let (memory, mem_warn) = read_capped("MEMORY.md", MAX_MEMORY_BYTES);
    let (user, user_warn) = read_capped("USER.md", MAX_USER_BYTES);
    let mut warnings = Vec::new();
    warnings.extend(soul_warn);
    warnings.extend(mem_warn);
    warnings.extend(user_warn);
    json!({
        "soul": soul,
        "memory": memory,
        "user": user,
        "warnings": warnings,
    })
}

/// Save one of `SOUL.md`, `MEMORY.md`, or `USER.md` atomically via temp-file +
/// `sync_all` + atomic `rename`, rejecting symlinks and enforcing size caps.
pub fn save_memory_file(root: &Path, kind: &str, content: &str) -> Result<Value, String> {
    let (filename, limit) = match kind {
        "soul" | "SOUL.md" => ("SOUL.md", MAX_SOUL_BYTES),
        "memory" | "MEMORY.md" => ("MEMORY.md", MAX_MEMORY_BYTES),
        "user" | "USER.md" => ("USER.md", MAX_USER_BYTES),
        _ => return Err("Memory file must be 'soul', 'memory', or 'user'.".into()),
    };
    if root.as_os_str().is_empty() {
        return Err("Memory directory path cannot be empty.".into());
    }
    reject_symlinks_in_path(root)?;
    if content.len() > limit {
        return Err(format!("{filename} exceeds {limit}-byte limit."));
    }
    if let Ok(meta) = fs::symlink_metadata(root) {
        if meta.file_type().is_symlink() || !meta.is_dir() {
            return Err("Memory directory must be a regular directory (symlinks rejected).".into());
        }
    } else {
        let mut builder = DirBuilder::new();
        builder.recursive(true);
        #[cfg(unix)]
        builder.mode(0o700);
        builder
            .create(root)
            .map_err(|_| "Cannot create memory directory.")?;
    }

    let dest = root.join(filename);
    if let Ok(meta) = fs::symlink_metadata(&dest) {
        if meta.file_type().is_symlink() || !meta.is_file() {
            return Err(format!(
                "Refusing to overwrite non-regular or symlinked {filename}."
            ));
        }
    }

    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let seq = NEXT_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let tmp_path = root.join(format!(
        ".tmp-{filename}-{}-{nanos}-{seq}",
        std::process::id()
    ));
    let mut guard = TempFileGuard {
        path: tmp_path.clone(),
        armed: true,
    };

    let mut opts = OpenOptions::new();
    opts.create_new(true).write(true);
    #[cfg(unix)]
    opts.mode(0o600);
    let mut file = opts
        .open(&tmp_path)
        .map_err(|_| "Cannot create temporary memory file.")?;
    file.write_all(content.as_bytes())
        .map_err(|_| "Cannot write memory file.")?;
    file.sync_all().map_err(|_| "Cannot sync memory file.")?;
    drop(file);

    fs::rename(&tmp_path, &dest).map_err(|_| "Cannot atomically replace memory file.")?;
    guard.armed = false;
    if let Ok(dir) = fs::File::open(root) {
        let _ = dir.sync_all();
    }

    let warnings = scan_threats(content);
    Ok(json!({"file": filename, "bytes": content.len(), "warnings": warnings}))
}

/// Background Skill Curator (inspired by Hermes `agent/curator.py`):
/// marks unused skills stale after `stale_days` (default 14) and moves skills
/// untouched for `archive_days` (default 30) into `.archive/` without ever deleting them.
pub fn curate_skills(
    skills_root: &Path,
    stale_days: u64,
    archive_days: u64,
) -> Result<Value, String> {
    if !skills_root.is_dir() {
        return Ok(json!({"stale": [], "archived": []}));
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let stale_cutoff = now.saturating_sub(stale_days.saturating_mul(86_400));
    let archive_cutoff = now.saturating_sub(archive_days.saturating_mul(86_400));
    let archive_dir = skills_root.join(".archive");
    let mut stale = Vec::new();
    let mut archived = Vec::new();

    let entries = fs::read_dir(skills_root).map_err(|_| "Cannot read skills directory.")?;
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = path.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        if name.starts_with('.') || !path.is_dir() {
            continue;
        }
        let skill_md = path.join("SKILL.md");
        let Ok(meta) = fs::metadata(&skill_md) else {
            continue;
        };
        if path.join(".pinned").exists() {
            continue;
        }
        let mtime = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_secs())
            .unwrap_or(now);
        if mtime <= archive_cutoff {
            let _ = fs::create_dir_all(&archive_dir);
            let dest = archive_dir.join(name);
            if !dest.exists() && fs::rename(&path, &dest).is_ok() {
                archived.push(name.to_owned());
            }
        } else if mtime <= stale_cutoff {
            stale.push(name.to_owned());
        }
    }
    Ok(json!({"stale": stale, "archived": archived}))
}

/// Build an independent `/review` audit prompt over the last N turns of a conversation.
pub fn build_review_prompt(transcript_excerpt: &str) -> String {
    format!(
        "You are an independent technical reviewer auditing the recent conversation below.\n\
         Identify: (1) any factual or logical bugs, (2) security or privacy regressions, \
         (3) missed edge cases, and (4) one concrete next action.\n\
         Keep your verdict concise and structured.\n\n\
         <recent_transcript>\n{transcript_excerpt}\n</recent_transcript>"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frozen_memory_snapshot_atomic_write_and_symlink_rejection() {
        let dir = std::env::temp_dir().join(format!("mars-memfiles-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        save_memory_file(&dir, "soul", "Be direct and precise.").unwrap();
        save_memory_file(&dir, "memory", "Project uses Rust 2021 + SwiftUI.").unwrap();
        save_memory_file(&dir, "user", "Prefers concise diffs.").unwrap();

        // Oversized write fails without corrupting the existing valid file.
        let huge = "x".repeat(MAX_USER_BYTES + 10);
        assert!(save_memory_file(&dir, "user", &huge).is_err());
        assert_eq!(
            fs::read_to_string(dir.join("USER.md")).unwrap(),
            "Prefers concise diffs."
        );

        // Destination symlink is rejected.
        #[cfg(unix)]
        {
            let outside =
                std::env::temp_dir().join(format!("mars-mem-out-{}.txt", std::process::id()));
            fs::write(&outside, "outside").unwrap();
            let _ = fs::remove_file(dir.join("SOUL.md"));
            std::os::unix::fs::symlink(&outside, dir.join("SOUL.md")).unwrap();
            assert!(save_memory_file(&dir, "soul", "overwrite attempt").is_err());
            assert_eq!(fs::read_to_string(&outside).unwrap(), "outside");
            let _ = fs::remove_file(&outside);
            let _ = fs::remove_file(dir.join("SOUL.md"));
            save_memory_file(&dir, "soul", "Be direct and precise.").unwrap();
        }

        // No stray temporary files left behind.
        let temp_leftovers: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().starts_with(".tmp-"))
            .collect();
        assert!(temp_leftovers.is_empty());

        let snap = load_frozen_snapshot(&dir);
        assert_eq!(snap["soul"], "Be direct and precise.");
        assert_eq!(snap["memory"], "Project uses Rust 2021 + SwiftUI.");
        assert_eq!(snap["user"], "Prefers concise diffs.");
        assert!(snap["warnings"].as_array().unwrap().is_empty());

        let review = build_review_prompt("User: fix bug\nAssistant: done");
        assert!(review.contains("independent technical reviewer"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn memory_files_reject_ancestor_symlinks_and_survive_concurrent_writes() {
        let base = std::env::temp_dir()
            .canonicalize()
            .unwrap()
            .join(format!("mars-memhard-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let real_dir = base.join("real");
        fs::create_dir_all(&real_dir).unwrap();

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let link_parent = base.join("link_parent");
            std::os::unix::fs::symlink(&real_dir, &link_parent).unwrap();
            let nested_via_link = link_parent.join("sub");
            // Both write and snapshot read must reject ancestor symlinks.
            assert!(save_memory_file(&nested_via_link, "memory", "escape").is_err());
            let snap = load_frozen_snapshot(&nested_via_link);
            assert!(!snap["warnings"].as_array().unwrap().is_empty());

            // Permissions check on newly created directory and file.
            let target = base.join("private_mem");
            save_memory_file(&target, "memory", "secret note").unwrap();
            let dir_mode = fs::metadata(&target).unwrap().permissions().mode() & 0o777;
            let file_mode = fs::metadata(target.join("MEMORY.md"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(dir_mode, 0o700);
            assert_eq!(file_mode, 0o600);
        }

        // Concurrent writers must never collide or leave temp files or partial content.
        let conc_dir = base.join("concurrent");
        save_memory_file(&conc_dir, "memory", "init").unwrap();
        let handles: Vec<_> = (0..4)
            .map(|tid| {
                let d = conc_dir.clone();
                std::thread::spawn(move || {
                    for i in 0..8 {
                        let body = format!("thread-{tid}-iter-{i}");
                        save_memory_file(&d, "memory", &body).unwrap();
                    }
                })
            })
            .collect();
        for h in handles {
            h.join().unwrap();
        }
        let final_body = fs::read_to_string(conc_dir.join("MEMORY.md")).unwrap();
        assert!(final_body.starts_with("thread-"));
        let leftovers: Vec<_> = fs::read_dir(&conc_dir)
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().starts_with(".tmp-"))
            .collect();
        assert!(leftovers.is_empty());

        let _ = fs::remove_dir_all(&base);
    }
}
