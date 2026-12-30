//! Privacy-preserving project usage statistics aggregated from the encrypted
//! SQLCipher vault (session counts, turns, byte/token estimates, memories)
//! without exposing message text.

use crate::store::Store;
use serde_json::{json, Value};

/// Compute aggregate usage metrics for `project` from its encrypted vault.
pub fn project_usage(db: &Store, project: &str) -> Result<Value, String> {
    let sessions = db
        .sessions(project)
        .map_err(|e| format!("Could not read sessions: {e}"))?;
    let mut total_messages = 0usize;
    let mut user_messages = 0usize;
    let mut assistant_messages = 0usize;
    let mut total_bytes = 0usize;

    for s in &sessions {
        if let Ok(rows) = db.timeline(project, &s.0, i64::MAX) {
            for (_id, role, body, _truncated) in rows {
                total_messages += 1;
                total_bytes += body.len();
                match role.as_str() {
                    "user" => user_messages += 1,
                    "assistant" => assistant_messages += 1,
                    _ => {}
                }
            }
        }
    }

    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let memories_count = db
        .memories(project, now)
        .map(|m| {
            m.iter()
                .filter(|(k, _, _)| !k.starts_with("forgotten."))
                .count()
        })
        .unwrap_or(0);

    Ok(json!({
        "project": project,
        "sessions": sessions.len(),
        "messages": total_messages,
        "user_messages": user_messages,
        "assistant_messages": assistant_messages,
        "total_bytes": total_bytes,
        "estimated_tokens": total_bytes.div_ceil(4),
        "active_memories": memories_count,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn project_usage_aggregates_sessions_and_memories_without_leaking_text() {
        let dir = std::env::temp_dir().join(format!(
            "mars-usage-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("vault.mars");
        let mut store = Store::open(&path).unwrap();
        store.ensure_project("demo").unwrap();
        store.create("demo", "s1", "Demo chat").unwrap();
        let (turn, _) = store
            .start_chat("demo", "s1", "hello world", false)
            .unwrap();
        assert!(store.checkpoint("demo", "s1", turn, "hi there!").unwrap());
        store.close_turn("demo", "s1", Some(turn), true).unwrap();
        store
            .remember("demo", "auto.preference", "short replies", "test", None)
            .unwrap();

        let stats = project_usage(&store, "demo").unwrap();
        assert_eq!(stats["sessions"], 1);
        assert_eq!(stats["messages"], 2);
        assert_eq!(stats["user_messages"], 1);
        assert_eq!(stats["assistant_messages"], 1);
        assert_eq!(stats["active_memories"], 1);
        assert!(stats["estimated_tokens"].as_u64().unwrap() >= 5);
        assert!(!stats.to_string().contains("hello world"));

        let _ = std::fs::remove_dir_all(dir);
    }
}
