//! Named, project-scoped context. Store entries alongside project memory so
//! existing encrypted backup and restore operations include them.
use super::*;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

fn revision(project: &str, name: &str, title: &str, text: &str) -> String {
    let mut digest = Sha256::new();
    for part in [project, name, title, text] {
        digest.update((part.len() as u64).to_be_bytes());
        digest.update(part.as_bytes());
    }
    crate::policy::hex(&digest.finalize())
}

const LIMIT: usize = 100;
const QUERY: &str = "SELECT name, source, value FROM memory
    WHERE project_id=? AND name GLOB 'library.*' AND source GLOB 'library:*'
    ORDER BY name LIMIT 101";

impl Store {
    pub fn library(&self, project: &str) -> Result<Vec<Value>> {
        let mut statement = self.0.prepare(QUERY)?;
        let entries = statement.query_map([project], |row| {
            let name: String = row.get(0)?;
            let source: String = row.get(1)?;
            let title = source
                .strip_prefix("library:")
                .unwrap_or_default()
                .to_owned();
            let text: String = row.get(2)?;
            let kind = name.split('.').nth(1).unwrap_or_default();
            Ok(json!({"kind":kind,"title":title,"text":text,
                "revision":revision(project,&name,&source,&text)}))
        })?;
        entries.collect()
    }

    pub fn edit_library(&mut self, project: &str, edit: Value) -> std::result::Result<(), String> {
        let failed = |_| "Could not update the project library.";
        let title = edit["title"].as_str().unwrap_or_default().trim();
        let kind = edit["kind"].as_str().unwrap_or_default();
        let stamp = edit["revision"].as_str();
        let content = edit["text"].as_str();
        if content.is_none() && edit["delete"] != true {
            return Err("Missing item text.".into());
        }
        if !matches!(kind, "assistant" | "summary" | "prompt")
            || title.is_empty()
            || title.len() > 120
            || title.chars().any(char::is_control)
        {
            return Err("Choose a valid title of up to 120 bytes.".into());
        }
        let key = format!("library.{kind}.{}", title.to_lowercase());
        if key.chars().count() > 200 {
            return Err("Shorten the title.".into());
        }
        let tx = self
            .0
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(failed)?;
        let existing: Option<(String, String)> = tx
            .query_row(
                "SELECT source,value FROM memory WHERE project_id=? AND name=?",
                params![project, key],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(failed)?;
        match (&existing, stamp) {
            (None, None) if content.is_some() => {
                let count: usize = tx.query_row(
                    "SELECT count(*) FROM memory WHERE project_id=? AND name GLOB 'library.*' AND source GLOB 'library:*'",
                    [project], |r| r.get(0)).map_err(failed)?;
                if count >= LIMIT {
                    return Err("Remove an item before saving another.".into());
                }
            }
            (Some((source, text)), Some(stamp))
                if source.starts_with("library:")
                    && revision(project, &key, source, text) == stamp => {}
            _ => {
                return Err(
                    "This item already exists or has changed. Reload it before saving.".into(),
                )
            }
        }
        if let Some(value) = content {
            let value = value.trim();
            if value.is_empty() || value.chars().count() > 4096 || value.contains('\0') {
                return Err("Use 1–4096 characters.".into());
            }
            tx.execute("INSERT INTO memory(project_id,name,value,source) VALUES(?,?,?,?)
                 ON CONFLICT(project_id,name) DO UPDATE SET value=excluded.value,source=excluded.source",
                params![project,key,value,format!("library:{title}")]).map_err(failed)?;
        } else {
            tx.execute(
                "DELETE FROM memory WHERE project_id=? AND name=?",
                params![project, key],
            )
            .map_err(failed)?;
        }
        tx.commit().map_err(failed)?;
        Ok(())
    }
}
