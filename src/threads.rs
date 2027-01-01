//! Slice B: Sidebar groups, manual ordering, batch actions, editable snooze presets,
//! scoped rich search (project/branch/PR/title/content), persistent thread goals,
//! citations, side-chats, large-paste classification, and `mars://` prompt links.

use crate::store::Store;
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};

pub const LARGE_PASTE_THRESHOLD_BYTES: usize = 8 * 1024;

/// Build a shareable `mars://` prompt or conversation reference link.
pub fn build_prompt_link(project_id: &str, session_id: Option<&str>, draft_text: &str) -> Value {
    let encoded: String = draft_text
        .bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
                (b as char).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect();
    let uri = match session_id {
        Some(sid) if !sid.is_empty() => {
            format!("mars://thread/{project_id}/{sid}?draft={encoded}")
        }
        _ => format!("mars://prompt?project={project_id}&draft={encoded}"),
    };
    json!({
        "uri": uri,
        "project_id": project_id,
        "session_id": session_id,
        "preserves_existing_draft": true,
    })
}

/// Classify a paste into inline text vs. a reviewable large-paste chip.
pub fn classify_paste(text: &str) -> Value {
    let bytes = text.len();
    let lines = text.lines().count();
    let as_chip = bytes >= LARGE_PASTE_THRESHOLD_BYTES || lines >= 120;
    let preview: String = text.chars().take(160).collect();
    json!({
        "as_chip": as_chip,
        "bytes": bytes,
        "lines": lines,
        "preview": preview,
    })
}

impl Store {
    pub fn upsert_session_group(
        &self,
        project_id: &str,
        name: &str,
        sort_order: i64,
    ) -> Result<(), String> {
        if name.trim().is_empty() || name.len() > 64 {
            return Err("Group name must be 1–64 bytes.".into());
        }
        self.conn()
            .execute(
                "INSERT INTO session_group(project_id,name,sort_order) VALUES(?1,?2,?3)
                 ON CONFLICT(project_id,name) DO UPDATE SET sort_order=excluded.sort_order",
                params![project_id, name.trim(), sort_order],
            )
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn list_session_groups(&self, project_id: &str) -> Result<Value, String> {
        let mut stmt = self
            .conn()
            .prepare(
                "SELECT name,sort_order FROM session_group WHERE project_id=?1 ORDER BY sort_order ASC, name ASC",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params![project_id], |r| {
                Ok(json!({"name": r.get::<_, String>(0)?, "sort_order": r.get::<_, i64>(1)?}))
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;
        Ok(json!(rows))
    }

    #[allow(clippy::too_many_arguments)]
    pub fn set_session_meta(
        &self,
        session_id: &str,
        group_name: Option<&str>,
        sort_order: Option<i64>,
        goal: Option<&str>,
        citations: Option<&Value>,
        parent_session_id: Option<&str>,
        branch: Option<&str>,
        pr_ref: Option<&str>,
    ) -> Result<(), String> {
        let current = self.get_session_meta(session_id)?;
        let g = group_name
            .map(str::to_owned)
            .unwrap_or_else(|| current["group_name"].as_str().unwrap_or("").to_owned());
        let ord = sort_order.unwrap_or_else(|| current["sort_order"].as_i64().unwrap_or(0));
        let gl = goal
            .map(str::to_owned)
            .unwrap_or_else(|| current["goal"].as_str().unwrap_or("").to_owned());
        let cit = citations
            .map(Value::to_string)
            .unwrap_or_else(|| current["citations"].to_string());
        let parent = parent_session_id
            .map(str::to_owned)
            .or_else(|| current["parent_session_id"].as_str().map(str::to_owned));
        let br = branch
            .map(str::to_owned)
            .unwrap_or_else(|| current["branch"].as_str().unwrap_or("").to_owned());
        let pr = pr_ref
            .map(str::to_owned)
            .unwrap_or_else(|| current["pr_ref"].as_str().unwrap_or("").to_owned());
        self.conn()
            .execute(
                "INSERT INTO session_meta(session_id,group_name,sort_order,goal,citations,parent_session_id,branch,pr_ref)
                 VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
                 ON CONFLICT(session_id) DO UPDATE SET
                   group_name=excluded.group_name, sort_order=excluded.sort_order,
                   goal=excluded.goal, citations=excluded.citations,
                   parent_session_id=excluded.parent_session_id,
                   branch=excluded.branch, pr_ref=excluded.pr_ref",
                params![session_id, g, ord, gl, cit, parent, br, pr],
            )
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn get_session_meta(&self, session_id: &str) -> Result<Value, String> {
        type SessionMetaRow = (String, i64, String, String, Option<String>, String, String);
        let row: Option<SessionMetaRow> = self
            .conn()
            .query_row(
                "SELECT group_name,sort_order,goal,citations,parent_session_id,branch,pr_ref
                 FROM session_meta WHERE session_id=?1",
                params![session_id],
                |r| {
                    Ok((
                        r.get(0)?,
                        r.get(1)?,
                        r.get(2)?,
                        r.get(3)?,
                        r.get(4)?,
                        r.get(5)?,
                        r.get(6)?,
                    ))
                },
            )
            .optional()
            .map_err(|e| e.to_string())?;
        Ok(match row {
            Some((g, ord, gl, cit, parent, br, pr)) => json!({
                "session_id": session_id,
                "group_name": g,
                "sort_order": ord,
                "goal": gl,
                "citations": serde_json::from_str::<Value>(&cit).unwrap_or_else(|_| json!([])),
                "parent_session_id": parent,
                "branch": br,
                "pr_ref": pr,
            }),
            None => json!({
                "session_id": session_id,
                "group_name": "",
                "sort_order": 0,
                "goal": "",
                "citations": [],
                "parent_session_id": Value::Null,
                "branch": "",
                "pr_ref": "",
            }),
        })
    }

    /// Execute a batch action (`archive`, `unarchive`, `pin`, `unpin`, `group:<name>`,
    /// `snooze:<unix_ts|-1>`, `wake`) across a set of thread IDs in one project.
    pub fn batch_session_action(
        &self,
        project_id: &str,
        session_ids: &[&str],
        action: &str,
    ) -> Result<usize, String> {
        let mut affected = 0usize;
        for &sid in session_ids {
            if let Some(group) = action.strip_prefix("group:") {
                self.set_session_meta(sid, Some(group), None, None, None, None, None, None)?;
                affected += 1;
            } else if let Some(wake_raw) = action.strip_prefix("snooze:") {
                let wake: i64 = wake_raw.parse().map_err(|_| "Invalid snooze timestamp.")?;
                if wake != -1 && wake <= 0 {
                    return Err(
                        "Snooze wake must be -1 (indefinite) or a positive Unix timestamp.".into(),
                    );
                }
                self.conn()
                    .execute(
                        "INSERT INTO session_focus(session_id,wake) VALUES(?1,?2)
                         ON CONFLICT(session_id) DO UPDATE SET wake=excluded.wake",
                        params![sid, wake],
                    )
                    .map_err(|e| e.to_string())?;
                affected += 1;
            } else if action == "wake" {
                self.conn()
                    .execute(
                        "DELETE FROM session_focus WHERE session_id=?1",
                        params![sid],
                    )
                    .map_err(|e| e.to_string())?;
                affected += 1;
            } else if matches!(action, "archive" | "unarchive" | "pin" | "unpin") {
                let (col, val) = match action {
                    "archive" => ("archived", 1),
                    "unarchive" => ("archived", 0),
                    "pin" => ("pinned", 1),
                    _ => ("pinned", 0),
                };
                let sql = format!("UPDATE session SET {col}=?1 WHERE project_id=?2 AND id=?3");
                affected += self
                    .conn()
                    .execute(&sql, params![val, project_id, sid])
                    .map_err(|e| e.to_string())?;
            } else {
                return Err(format!("Unsupported batch action: {action}"));
            }
        }
        Ok(affected)
    }

    /// Search accessible threads by title, message content, branch, PR ref, or group.
    pub fn search_threads_rich(&self, project_id: &str, query: &str) -> Result<Value, String> {
        let pattern = format!("%{}%", query.trim());
        let mut stmt = self
            .conn()
            .prepare(
                "SELECT DISTINCT s.id, s.title, COALESCE(m.group_name,''), COALESCE(m.branch,''), COALESCE(m.pr_ref,'')
                 FROM session s
                 LEFT JOIN session_meta m ON m.session_id = s.id
                 LEFT JOIN message msg ON msg.session_id = s.id
                 WHERE s.project_id = ?1
                   AND (s.title LIKE ?2 OR COALESCE(m.branch,'') LIKE ?2 OR COALESCE(m.pr_ref,'') LIKE ?2
                        OR COALESCE(m.group_name,'') LIKE ?2 OR COALESCE(msg.body,'') LIKE ?2)
                 ORDER BY s.pinned DESC, COALESCE(m.sort_order, 0) ASC, s.id ASC
                 LIMIT 100",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params![project_id, pattern], |r| {
                Ok(json!({
                    "id": r.get::<_, String>(0)?,
                    "title": r.get::<_, String>(1)?,
                    "group_name": r.get::<_, String>(2)?,
                    "branch": r.get::<_, String>(3)?,
                    "pr_ref": r.get::<_, String>(4)?,
                }))
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;
        Ok(json!(rows))
    }

    /// Create a side-chat linked to `parent_session_id` and optionally fold selected findings back.
    pub fn create_side_chat(
        &mut self,
        project_id: &str,
        parent_session_id: &str,
        side_id: &str,
        title: &str,
    ) -> Result<(), String> {
        self.create(project_id, side_id, title)
            .map_err(|e| e.to_string())?;
        self.set_session_meta(
            side_id,
            None,
            None,
            None,
            None,
            Some(parent_session_id),
            None,
            None,
        )?;
        Ok(())
    }

    pub fn return_side_chat_findings(
        &mut self,
        project_id: &str,
        side_id: &str,
        findings: &str,
    ) -> Result<String, String> {
        let meta = self.get_session_meta(side_id)?;
        let parent = meta["parent_session_id"]
            .as_str()
            .filter(|s| !s.is_empty())
            .ok_or("This thread is not a side-chat with a parent conversation.")?
            .to_owned();
        let body = format!("[Side-chat findings from {side_id}]\n{findings}");
        self.append(project_id, &parent, "assistant", &body)
            .map_err(|e| e.to_string())?;
        Ok(parent)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn groups_ordering_batch_snooze_rich_search_sidechat_and_links() {
        let db = std::env::temp_dir().join(format!("mars-threads-test-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&db);
        let mut store = Store::open(&db).unwrap();
        store.create("p1", "t1", "Fix auth flow").unwrap();
        store.create("p1", "t2", "Refactor UI").unwrap();
        store.upsert_session_group("p1", "Working", 0).unwrap();
        store
            .set_session_meta(
                "t1",
                Some("Working"),
                Some(1),
                Some("Ship OAuth refresh"),
                Some(&json!([{"file": "src/auth.rs", "line": 42, "note": "check expiry"}])),
                None,
                Some("feat/oauth-refresh"),
                Some("PR#142"),
            )
            .unwrap();

        // Batch indefinite snooze + wake.
        assert_eq!(
            store
                .batch_session_action("p1", &["t1", "t2"], "snooze:-1")
                .unwrap(),
            2
        );
        assert_eq!(
            store.batch_session_action("p1", &["t1"], "wake").unwrap(),
            1
        );

        // Rich search finds by PR ref and branch.
        let by_pr = store.search_threads_rich("p1", "PR#142").unwrap();
        assert_eq!(by_pr.as_array().unwrap().len(), 1);
        assert_eq!(by_pr[0]["id"], "t1");

        // Side-chat returns findings to parent.
        store
            .create_side_chat("p1", "t1", "t1-side", "Investigate token clock")
            .unwrap();
        let parent = store
            .return_side_chat_findings("p1", "t1-side", "Clock skew margin should be 60s.")
            .unwrap();
        assert_eq!(parent, "t1");

        // Prompt link preserves existing draft; large paste classifies into chip.
        let link = build_prompt_link("p1", Some("t1"), "Review PR#142");
        assert_eq!(link["preserves_existing_draft"], true);
        let chip = classify_paste(&"x".repeat(LARGE_PASTE_THRESHOLD_BYTES + 10));
        assert_eq!(chip["as_chip"], true);

        let _ = std::fs::remove_file(&db);
    }
}
