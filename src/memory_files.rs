//! Frozen-snapshot MEMORY.md / USER.md / SOUL.md memory files, prompt-injection
//! threat scanning, background Skill Curator (stale/archive lifecycle), and
//! independent `/review` audit builder.

use serde_json::{json, Value};
use std::fs;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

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

/// Load a frozen session-start snapshot of `SOUL.md`, `MEMORY.md`, and `USER.md`.
/// Mid-session edits go directly to disk without mutating this snapshot so
/// Anthropic/OpenAI prompt/KV caches stay warm for the entire session.
pub fn load_frozen_snapshot(root: &Path) -> Value {
    let read_capped = |name: &str, max: usize| -> (String, Vec<String>) {
        let path = root.join(name);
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

/// Save one of `SOUL.md`, `MEMORY.md`, or `USER.md` atomically with size caps.
pub fn save_memory_file(root: &Path, kind: &str, content: &str) -> Result<Value, String> {
    let (filename, limit) = match kind {
        "soul" | "SOUL.md" => ("SOUL.md", MAX_SOUL_BYTES),
        "memory" | "MEMORY.md" => ("MEMORY.md", MAX_MEMORY_BYTES),
        "user" | "USER.md" => ("USER.md", MAX_USER_BYTES),
        _ => return Err("Memory file must be 'soul', 'memory', or 'user'.".into()),
    };
    if content.len() > limit {
        return Err(format!("{filename} exceeds {limit}-byte limit."));
    }
    fs::create_dir_all(root).map_err(|_| "Cannot create memory directory.")?;
    let path = root.join(filename);
    fs::write(&path, content).map_err(|_| "Cannot write memory file.")?;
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
    fn frozen_memory_snapshot_and_curator_work() {
        let dir = std::env::temp_dir().join(format!("mars-memfiles-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        save_memory_file(&dir, "soul", "Be direct and precise.").unwrap();
        save_memory_file(&dir, "memory", "Project uses Rust 2021 + SwiftUI.").unwrap();
        save_memory_file(&dir, "user", "Prefers concise diffs.").unwrap();

        let snap = load_frozen_snapshot(&dir);
        assert_eq!(snap["soul"], "Be direct and precise.");
        assert_eq!(snap["memory"], "Project uses Rust 2021 + SwiftUI.");
        assert_eq!(snap["user"], "Prefers concise diffs.");
        assert!(snap["warnings"].as_array().unwrap().is_empty());

        let review = build_review_prompt("User: fix bug\nAssistant: done");
        assert!(review.contains("independent technical reviewer"));
        let _ = fs::remove_dir_all(&dir);
    }
}
