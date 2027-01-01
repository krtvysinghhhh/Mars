//! Saved local locations are bookmarks, never permission grants.
use super::Store;
use rusqlite::{params, Result};

fn identity(path: &str) -> Option<String> {
    let root = crate::workspace::canonical_root(path).ok()?;
    if root.to_str()? != path {
        return None;
    }
    let meta = std::fs::symlink_metadata(root).ok()?;
    if !meta.is_dir() {
        return None;
    }
    let (dev, ino) = crate::platform::fs::metadata_id(&meta);
    Some(format!("{dev}:{ino}"))
}

impl Store {
    pub fn save_location(&self, p: &str, name: &str, path: &str) -> Result<()> {
        if name.trim() != name
            || name.is_empty()
            || name.len() > 64
            || name.chars().any(crate::workspace::unsafe_display)
        {
            return Err(rusqlite::Error::InvalidQuery);
        }
        let id = identity(path).ok_or(rusqlite::Error::InvalidQuery)?;
        self.ensure_project(p)?;
        if self.0.execute("INSERT INTO project_root(project_id,name,path,identity) SELECT ?1,?2,?3,?4 WHERE (SELECT COUNT(*) FROM project_root WHERE project_id=?1)<16",params![p,name,path,id])?!=1 {return Err(rusqlite::Error::InvalidQuery);}
        Ok(())
    }
    pub fn locations(&self, p: &str) -> Result<Vec<(String, String)>> {
        let mut q = self.0.prepare(
            "SELECT name,path FROM project_root WHERE project_id=? ORDER BY name LIMIT 16",
        )?;
        let rows = q.query_map([p], |r| Ok((r.get(0)?, r.get(1)?)))?;
        rows.collect()
    }
    pub fn use_location(&self, p: &str, name: &str, path: &str) -> Result<bool> {
        let saved: String = self.0.query_row(
            "SELECT identity FROM project_root WHERE project_id=? AND name=? AND path=?",
            params![p, name, path],
            |r| r.get(0),
        )?;
        Ok(identity(path).as_ref() == Some(&saved))
    }
    pub fn forget_location(&self, p: &str, name: &str, path: &str) -> Result<bool> {
        Ok(self.0.execute(
            "DELETE FROM project_root WHERE project_id=? AND name=? AND path=?",
            params![p, name, path],
        )? == 1)
    }
    pub fn focus(&self, p: &str, s: &str, action: &str) -> Result<bool> {
        let delay = match action {
            "settle" => -1,
            "hour" => 3600,
            "day" => 86400,
            "wake" => {
                return Ok(self.0.execute(
                    "DELETE FROM session_focus WHERE session_id=?2
                 AND EXISTS(SELECT 1 FROM session WHERE project_id=?1 AND id=?2)",
                    params![p, s],
                )? == 1)
            }
            _ => return Err(rusqlite::Error::InvalidQuery),
        };
        Ok(self.0.execute(
            "INSERT INTO session_focus
             SELECT id,CASE WHEN ?3=-1 THEN -1 ELSE unixepoch()+?3 END
             FROM session WHERE project_id=?1 AND id=?2 AND archived=0
             AND NOT EXISTS(SELECT 1 FROM agent_run WHERE session_id=?2
                 AND state IN ('running','awaiting_approval'))
             ON CONFLICT(session_id) DO UPDATE SET wake=excluded.wake",
            params![p, s, delay],
        )? == 1)
    }

    pub fn begin_manual_review(&self, p: &str, id: i64) -> Result<String> {
        self.0.query_row(
            "UPDATE task SET state='running', lease_until=unixepoch()+300
             WHERE project_id=?1 AND id=?2 AND state='waiting' AND due<=unixepoch()
             AND NOT EXISTS(SELECT 1 FROM automation_run WHERE project_id=?1 AND task_id=?2)
             AND (dependency IS NULL OR EXISTS(SELECT 1 FROM task d WHERE d.project_id=?1
                 AND d.id=task.dependency AND d.state='done'))
             AND length(CAST(description AS BLOB)) BETWEEN 1 AND 262144
             RETURNING description",
            params![p, id],
            |r| r.get(0),
        )
    }

    pub fn sidebar(&self, p: &str) -> Result<Vec<(super::SessionSummary, i64)>> {
        let mut q = self.0.prepare(
            "SELECT s.id,s.title,s.pinned,s.archived,
             (SELECT COUNT(*) FROM message m WHERE m.session_id=s.id),
             CASE WHEN f.wake=-1 OR f.wake>unixepoch() THEN f.wake ELSE 0 END AS deferred
             FROM session s LEFT JOIN session_focus f ON f.session_id=s.id
             WHERE s.project_id=? ORDER BY s.archived,(deferred<>0),s.pinned DESC,
             (SELECT MAX(id) FROM message WHERE session_id=s.id) DESC,s.id DESC LIMIT 100",
        )?;
        let rows = q.query_map([p], |r| {
            Ok((
                (r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?),
                r.get(5)?,
            ))
        })?;
        rows.collect()
    }
}
