pub mod agent;
pub mod automation;
pub mod vault;
use rusqlite::{params, Connection, OptionalExtension, Result};
use std::path::Path;
pub struct Store(Connection);
pub type History = Vec<(String, String)>;
pub type SessionSummary = (String, String, bool, bool, i64);

fn recent(db: &Connection, p: &str, s: &str, budget: usize) -> Result<History> {
    let mut left = budget.min(65536);
    let mut pairs = Vec::new();
    if left == 0 {
        return Ok(pairs);
    }
    let mut query = db.prepare(
        "SELECT role, CASE WHEN length(CAST(body AS BLOB))<=?3 THEN body END
 FROM message m JOIN session s ON m.session_id=s.id
 WHERE s.project_id=?1 AND s.id=?2 ORDER BY m.id DESC LIMIT 24",
    )?;
    let mut rows = query.query(params![p, s, left])?;
    while let Some(reply) = rows.next()? {
        if reply.get::<_, String>(0)? != "assistant" {
            break;
        }
        let Some(answer) = reply.get::<_, Option<String>>(1)? else {
            break;
        };
        let Some(question) = rows.next()? else { break };
        if question.get::<_, String>(0)? != "user" {
            break;
        }
        let Some(text) = question.get::<_, Option<String>>(1)? else {
            break;
        };
        let size = text.len() + answer.len();
        if size > left || text.is_empty() || answer.is_empty() {
            break;
        }
        left -= size;
        pairs.push((text, answer));
    }
    pairs.reverse();
    Ok(pairs)
}
impl Store {
    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        let db = Connection::open(path)?;
        db.execute_batch("PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA cache_size=-2048; PRAGMA busy_timeout=3000;")?;
        Self::migrate(&db)?;
        Ok(Self(db))
    }
    fn migrate(db: &Connection) -> Result<()> {
        let version: i32 = db.query_row("pragma user_version", [], |r| r.get(0))?;
        if version > 7 {
            return Err(rusqlite::Error::InvalidQuery);
        }
        if version == 0 {
            db.execute_batch(include_str!("001.sql"))?;
        }
        if version < 2 {
            db.execute_batch(include_str!("002.sql"))?;
        }
        if version < 3 {
            db.execute_batch(include_str!("003.sql"))?;
        }
        if version < 4 {
            db.execute_batch(include_str!("004.sql"))?;
        }
        if version < 5 {
            db.execute_batch(include_str!("005.sql"))?;
        }
        if version < 6 {
            db.execute_batch(include_str!("006.sql"))?;
        }
        if version < 7 {
            db.execute_batch(include_str!("007.sql"))?;
        }
        Ok(())
    }
    /// Session metadata for sidebar lists: pinned first, then newest.
    pub fn sessions(&self, p: &str) -> Result<Vec<SessionSummary>> {
        let mut q = self.0.prepare(
            "SELECT s.id,s.title,s.pinned,s.archived,(SELECT COUNT(*) FROM message m WHERE m.session_id=s.id)
 FROM session s WHERE s.project_id=? ORDER BY s.archived,s.pinned DESC,
 (SELECT MAX(id) FROM message WHERE session_id=s.id) DESC,s.id DESC LIMIT 100",
        )?;
        let rows = q.query_map([p], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?;
        rows.collect()
    }
    /// Register an empty workspace without manufacturing a conversation.
    pub fn ensure_project(&self, p: &str) -> Result<()> {
        if p.trim().is_empty() || p.trim() != p || p.len() > 200 || p.chars().any(char::is_control)
        {
            return Err(rusqlite::Error::InvalidQuery);
        }
        self.0.execute(
            "INSERT INTO project(id,name) VALUES(?1,?1) ON CONFLICT(id) DO NOTHING",
            [p],
        )?;
        Ok(())
    }
    pub fn projects(&self) -> Result<Vec<String>> {
        let mut q = self.0.prepare("SELECT id FROM project WHERE length(CAST(id AS BLOB)) BETWEEN 1 AND 200 ORDER BY id LIMIT 100")?;
        let rows = q.query_map([], |r| r.get(0))?;
        rows.collect()
    }
    pub fn recent_tasks(&self, p: &str) -> Result<Vec<(i64, String, String)>> {
        let mut q = self.0.prepare("SELECT id,state,substr(description,1,240) FROM task WHERE project_id=?1 ORDER BY id DESC LIMIT 50")?;
        let rows = q.query_map([p], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        rows.collect()
    }
    pub fn create(&mut self, p: &str, s: &str, title: &str) -> Result<()> {
        let tx = self.0.transaction()?;
        tx.execute(
            "INSERT INTO project VALUES(?1,?1) ON CONFLICT DO NOTHING",
            [p],
        )?;
        tx.execute(
            "INSERT INTO session(id,project_id,title) VALUES(?,?,?)",
            [s, p, title],
        )?;
        tx.commit()
    }
    pub fn append(&self, p: &str, s: &str, role: &str, body: &str) -> Result<i64> {
        // Reserve the writer before reading the session. A contended lock can
        // be retried here without replaying an insert or an uncertain commit.
        // The 4 s retry window is not a deadline: a final BEGIN can still
        // wait for SQLite's 3 s busy timeout on either connection path.
        let start = std::time::Instant::now();
        let mut delays = [10, 40, 160, 320].into_iter();
        let tx = loop {
            match rusqlite::Transaction::new_unchecked(
                &self.0,
                rusqlite::TransactionBehavior::Immediate,
            ) {
                Err(e)
                    if matches!(
                        e.sqlite_error_code(),
                        Some(
                            rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked
                        )
                    ) && start.elapsed() < std::time::Duration::from_secs(4) =>
                {
                    let Some(ms) = delays.next() else {
                        return Err(e);
                    };
                    std::thread::sleep(std::time::Duration::from_millis(ms));
                }
                result => break result?,
            }
        };
        let id = tx.query_row(
            "INSERT INTO message(session_id,role,body)
             SELECT id,?3,?4 FROM session WHERE project_id=?1 AND id=?2 RETURNING id",
            params![p, s, role, body],
            |r| r.get(0),
        )?;
        tx.commit()?;
        Ok(id)
    }
    /// Newest page of full message bodies for timeline rendering: at most 50
    /// messages and 4 MiB of body text, each body capped at 256 KiB with the
    /// truncation flag set when the stored body is longer. Returned ascending.
    pub fn timeline(
        &self,
        p: &str,
        s: &str,
        before: i64,
    ) -> Result<Vec<(i64, String, String, bool)>> {
        let mut q = self.0.prepare(
            "SELECT m.id,role,substr(body,1,262144),length(CAST(body AS BLOB))>262144
             FROM message m JOIN session s ON s.id=m.session_id
             WHERE s.project_id=? AND s.id=? AND m.id<? ORDER BY m.id DESC LIMIT 50",
        )?;
        let mut rows = q.query(params![p, s, before])?;
        let mut page = Vec::new();
        let mut total = 0usize;
        while let Some(row) = rows.next()? {
            let body: String = row.get(2)?;
            if !page.is_empty() && total + body.len() > 4_194_304 {
                break;
            }
            total += body.len();
            page.push((row.get(0)?, row.get(1)?, body, row.get(3)?));
        }
        page.reverse();
        Ok(page)
    }
    pub fn page(&self, p: &str, s: &str, before: i64) -> Result<Vec<(i64, String, String)>> {
        let mut q=self.0.prepare("SELECT m.id,role,substr(body,1,512) FROM message m JOIN session s ON s.id=m.session_id WHERE s.project_id=? AND s.id=? AND m.id<? ORDER BY m.id DESC LIMIT 50")?;
        let rows = q.query_map(params![p, s, before], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?))
        })?;
        rows.collect()
    }
    pub fn flags(&self, p: &str, s: &str, pin: bool, archive: bool) -> Result<bool> {
        Ok(self.0.execute(
            "UPDATE session SET pinned=?,archived=? WHERE project_id=? AND id=?",
            params![pin, archive, p, s],
        )? == 1)
    }
    /// Rename a session in its project. The title is normalized exactly like
    /// automatic first-turn titles; an empty result is refused.
    pub fn rename(&self, p: &str, s: &str, title: &str) -> Result<bool> {
        let title: String = title
            .trim()
            .lines()
            .next()
            .unwrap_or("")
            .split_whitespace()
            .take(64)
            .collect::<Vec<_>>()
            .join(" ")
            .chars()
            .filter(|c| {
                !c.is_control() && !matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}')
            })
            .take(64)
            .collect();
        if title.is_empty() {
            return Ok(false);
        }
        Ok(self.0.execute(
            "UPDATE session SET title=? WHERE project_id=? AND id=?",
            params![title, p, s],
        )? == 1)
    }
    /// Duplicate a committed transcript inside a project, without a live draft.
    pub fn duplicate(&mut self, p: &str, s: &str, target: &str) -> Result<()> {
        let tx = self.0.transaction()?;
        if target.trim().is_empty()
            || tx.execute(
                "INSERT INTO session(id,project_id,title)
             SELECT ?3,project_id,'Copy · '||substr(title,1,57) FROM session
             WHERE project_id=?1 AND id=?2 AND NOT EXISTS(SELECT 1 FROM draft WHERE session_id=?2)",
                params![p, s, target],
            )? != 1
        {
            return Err(rusqlite::Error::QueryReturnedNoRows);
        }
        tx.execute("INSERT INTO message(session_id,role,body) SELECT ?2,role,body FROM message WHERE session_id=?1 ORDER BY id", params![s,target])?;
        tx.commit()
    }

    /// Only move into an existing project. A live turn must stay with its owner.
    pub fn move_session(&self, p: &str, s: &str, destination: &str) -> Result<bool> {
        Ok(self.0.execute(
            "UPDATE session SET project_id=?3 WHERE project_id=?1 AND id=?2
            AND ?1<>?3 AND EXISTS(SELECT 1 FROM project WHERE id=?3)
            AND NOT EXISTS(SELECT 1 FROM draft WHERE session_id=?2)",
            params![p, s, destination],
        )? == 1)
    }

    pub fn branch(&mut self, p: &str, s: &str, new: &str, at: i64) -> Result<()> {
        let tx = self.0.transaction()?;
        if tx.execute("INSERT INTO session(id,project_id,title) SELECT ?1,project_id,title FROM session WHERE project_id=?2 AND id=?3 AND EXISTS(SELECT 1 FROM message WHERE session_id=?3 AND id=?4)",params![new,p,s,at])?!=1{return Err(rusqlite::Error::QueryReturnedNoRows)}
        tx.execute("INSERT INTO message(session_id,role,body) SELECT ?,role,body FROM message WHERE session_id=? AND id<=? ORDER BY id",params![new,s,at])?;
        tx.commit()
    }
    /// Prepare an independent continuation before a user turn. No external request.
    pub fn fork_before(&mut self, p: &str, s: &str, new: &str, at: i64) -> Result<()> {
        let tx = self.0.transaction()?;
        let created = tx.execute(
            "INSERT INTO session(id,project_id,title)
             SELECT ?1,project_id,'Branch · '||substr(title,1,60) FROM session
             WHERE project_id=?2 AND id=?3 AND EXISTS
             (SELECT 1 FROM message WHERE session_id=?3 AND id=?4 AND role='user')",
            params![new, p, s, at],
        )?;
        if created != 1 {
            return Err(rusqlite::Error::QueryReturnedNoRows);
        }
        tx.execute("INSERT INTO message(session_id,role,body) SELECT ?1,role,body FROM message WHERE session_id=?2 AND id<?3 ORDER BY id",
            params![new,s,at])?;
        tx.commit()
    }
    pub fn search(&self, p: &str, text: &str) -> Result<Vec<(i64, String, String)>> {
        if text.trim().is_empty() {
            return Ok(vec![]);
        }
        let literal = format!("\"{}\"", text.replace('"', "\"\""));
        let mut q = self.0.prepare(include_str!("search.sql"))?;
        let rows = q.query_map(&[(":project", p), (":query", literal.as_str())], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?))
        })?;
        rows.collect()
    }
    pub fn remember(
        &self,
        p: &str,
        key: &str,
        value: &str,
        source: &str,
        expires: Option<i64>,
    ) -> Result<()> {
        self.0.execute("INSERT INTO memory VALUES(?,?,?,?,?) ON CONFLICT(project_id,name) DO UPDATE SET value=excluded.value,source=excluded.source,expires=excluded.expires",params![p,key.trim().to_lowercase(),value,source,expires])?;
        Ok(())
    }
    pub fn recall(&self, p: &str, key: &str, now: i64) -> Result<Option<String>> {
        self.0.query_row("SELECT value FROM memory WHERE project_id=? AND name=? AND (expires IS NULL OR expires>?)",params![p,key.trim().to_lowercase(),now],|r|r.get(0)).optional()
    }
    pub fn forget(&self, p: &str, key: &str) -> Result<bool> {
        Ok(self.0.execute(
            "DELETE FROM memory WHERE project_id=? AND name=?",
            params![p, key.trim().to_lowercase()],
        )? == 1)
    }
    pub fn schedule(&self, p: &str, description: &str, due: i64) -> Result<i64> {
        self.0.query_row(
            "INSERT INTO task(project_id,description,due) VALUES(?,?,?) RETURNING id",
            params![p, description, due],
            |r| r.get(0),
        )
    }
    pub fn claim(&self, p: &str, now: i64) -> Result<Option<(i64, String)>> {
        self.0.query_row("UPDATE task SET state='running', lease_until=?2+300 WHERE id=(SELECT t.id FROM task t WHERE t.project_id=?1 AND t.state='waiting' AND t.due<=?2 AND (t.dependency IS NULL OR EXISTS(SELECT 1 FROM task d WHERE d.id=t.dependency AND d.project_id=t.project_id AND d.state='done')) ORDER BY priority DESC,due,id LIMIT 1) RETURNING id,description",params![p,now],|r|Ok((r.get(0)?,r.get(1)?))).optional()
    }
    pub fn finish(&self, p: &str, id: i64, state: &str, outcome: &str) -> Result<bool> {
        Ok(self.0.execute("UPDATE task SET state=?1,outcome=?2 WHERE project_id=?3 AND id=?4 AND ((state='running' AND ?1 IN ('done','failed','cancelled')) OR (state='waiting' AND ?1='cancelled'))",params![state,outcome,p,id])?==1)
    }
    pub fn document(&self, p: &str, title: &str, body: &str) -> Result<i64> {
        self.0.query_row(
            "INSERT INTO source(project_id,title,body) VALUES(?,?,?) RETURNING id",
            params![p, title, body],
            |r| r.get(0),
        )
    }
    pub fn excerpts(&self, p: &str, term: &str) -> Result<Vec<(i64, String, String)>> {
        if term.trim().is_empty() {
            return Ok(vec![]);
        }
        let mut q=self.0.prepare("SELECT id,substr(title,1,200),substr(body,max(1,instr(lower(body),lower(?1))-80),240) FROM source WHERE project_id=?2 AND instr(lower(body),lower(?1))>0 ORDER BY id LIMIT 10")?;
        let rows = q.query_map(params![term, p], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        rows.collect()
    }
    pub fn enqueue(
        &self,
        p: &str,
        text: &str,
        due: i64,
        priority: i32,
        dependency: Option<i64>,
    ) -> Result<i64> {
        self.0.query_row(
            "INSERT INTO task(project_id,description,due,priority,dependency)
 SELECT ?1,?2,?3,?4,?5 WHERE ?5 IS NULL OR EXISTS(SELECT 1 FROM task WHERE id=?5 AND project_id=?1)
 RETURNING id",
            params![p, text, due, priority, dependency],
            |r| r.get(0),
        )
    }
    pub fn recover(&self, p: &str, now: i64) -> Result<usize> {
        self.0.execute("UPDATE task SET state='failed',outcome='Expired lease. Review effects before retry.' WHERE project_id=? AND state='running' AND lease_until<=?",params![p,now])
    }
    pub fn events(&self, p: &str, id: i64) -> Result<Vec<String>> {
        let mut q=self.0.prepare("SELECT e.state FROM task_event e JOIN task t ON t.id=e.task_id WHERE t.project_id=? AND e.task_id=? ORDER BY e.seq")?;
        let rows = q.query_map(params![p, id], |r| r.get(0))?;
        rows.collect()
    }
    pub fn message(&self, p: &str, id: i64) -> Result<String> {
        self.0.query_row("SELECT m.body FROM message m JOIN session s ON m.session_id=s.id WHERE s.project_id=? AND m.id=? AND length(CAST(m.body AS BLOB))<=1048576",params![p,id],|r|r.get(0))
    }
    pub fn edit(&self, p: &str, id: i64, text: &str) -> Result<bool> {
        Ok(self.0.execute("UPDATE message SET body=? WHERE id=? AND session_id IN (SELECT id FROM session WHERE project_id=?) AND role='user'",params![text,id,p])?==1)
    }
    pub fn begin_turn(&mut self, p: &str, s: &str, text: &str) -> Result<i64> {
        self.start_chat(p, s, text, false).map(|(id, _)| id)
    }
    pub fn context(&self, p: &str, s: &str, budget: usize) -> Result<History> {
        recent(&self.0, p, s, budget)
    }
    pub fn start_chat(
        &mut self,
        p: &str,
        s: &str,
        text: &str,
        share: bool,
    ) -> Result<(i64, History)> {
        let tx = self
            .0
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let history = recent(
            &tx,
            p,
            s,
            if share {
                262144usize.saturating_sub(text.len())
            } else {
                0
            },
        )?;
        // First message in a new conversation creates its project/session rows
        // inside the same transaction; existing rows are reused unchanged.
        tx.execute(
            "INSERT INTO project VALUES(?1,?1) ON CONFLICT DO NOTHING",
            [p],
        )?;
        let title: String = text
            .trim_start()
            .lines()
            .next()
            .unwrap_or("")
            .split_whitespace()
            .take(64)
            .collect::<Vec<_>>()
            .join(" ")
            .chars()
            .filter(|c| {
                !c.is_control() && !matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}')
            })
            .take(64)
            .collect();
        let title = if s.starts_with("chat-") && !title.is_empty() {
            title.as_str()
        } else {
            s
        };
        tx.execute(
            "INSERT INTO session(id,project_id,title) VALUES(?1,?2,?3) ON CONFLICT DO NOTHING",
            params![s, p, title],
        )?;
        let id:i64=tx.query_row("INSERT INTO message(session_id,role,body) SELECT id,'user',?3 FROM session WHERE project_id=?1 AND id=?2 RETURNING id",params![p,s,text],|r|r.get(0))?;
        tx.execute(
            "INSERT INTO draft(session_id,turn_id) VALUES(?,?)",
            params![s, id],
        )?;
        tx.commit()?;
        Ok((id, history))
    }
    pub fn checkpoint(&self, p: &str, s: &str, turn: i64, text: &str) -> Result<bool> {
        if text.len() > 1048576 {
            return Err(rusqlite::Error::InvalidQuery);
        }
        Ok(self.0.execute("UPDATE draft SET body=?,updated=unixepoch() WHERE session_id=? AND turn_id=? AND session_id IN(SELECT id FROM session WHERE project_id=?)",params![text,s,turn,p])?==1)
    }
    pub fn draft(&self, p: &str, s: &str) -> Result<Option<String>> {
        self.0.query_row("SELECT body FROM draft JOIN session ON session.id=draft.session_id WHERE project_id=? AND session_id=?",params![p,s],|r|r.get(0)).optional()
    }
    pub fn close_turn(&mut self, p: &str, s: &str, turn: Option<i64>, save: bool) -> Result<()> {
        self.finish_draft(p, s, turn, None, save)
    }

    /// Metadata only. A legacy draft created before schema v4 has no turn ID.
    pub fn draft_state(&self, p: &str, s: &str) -> Result<Option<(i64, i64)>> {
        self.0
            .query_row(
                "SELECT coalesce(turn_id,0),length(CAST(body AS BLOB))
                 FROM draft JOIN session ON session.id=draft.session_id
                 WHERE project_id=? AND session_id=?",
                params![p, s],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
    }

    pub fn resolve_draft(&mut self, p: &str, s: &str, state: (i64, i64), save: bool) -> Result<()> {
        if state.1 < 0 || (save && state.1 == 0) {
            return Err(rusqlite::Error::InvalidQuery);
        }
        self.finish_draft(p, s, Some(state.0), Some(state.1), save)
    }

    fn finish_draft(
        &mut self,
        p: &str,
        s: &str,
        turn: Option<i64>,
        bytes: Option<i64>,
        save: bool,
    ) -> Result<()> {
        let tx = self.0.transaction()?;
        let body: String = tx.query_row(
            "DELETE FROM draft WHERE session_id=?1
             AND session_id IN (SELECT id FROM session WHERE project_id=?2)
             AND (?3 IS NULL OR turn_id=?3 OR (?3=0 AND turn_id IS NULL AND ?4 IS NOT NULL))
             AND (?4 IS NULL OR length(CAST(body AS BLOB))=?4) RETURNING body",
            params![s, p, turn, bytes],
            |r| r.get(0),
        )?;
        if save {
            tx.execute(
                "INSERT INTO message(session_id,role,body) VALUES(?,'assistant',?)",
                params![s, body],
            )?;
        }
        tx.commit()
    }
    pub fn memories(&self, p: &str, now: i64) -> Result<Vec<(String, String, String)>> {
        let mut q=self.0.prepare("SELECT name,value,substr(source,1,256) FROM memory WHERE project_id=? AND (expires IS NULL OR expires>?) ORDER BY name LIMIT 100")?;
        let rows = q.query_map(params![p, now], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        rows.collect()
    }
}

impl Store {
    /// A consistent transcript with a terminal count so interrupted exports are detectable.
    pub fn export(
        &mut self,
        p: &str,
        s: &str,
        path: &Path,
    ) -> std::result::Result<u64, Box<dyn std::error::Error>> {
        use serde_json::json;
        use std::io::{BufWriter, Write};
        let tx = self.0.transaction()?;
        let title:String=tx.query_row("SELECT title FROM session WHERE project_id=? AND id=? AND length(CAST(title AS BLOB))<=262144",params![p,s],|r|r.get(0))?;
        // Refuse before creating the destination when any body exceeds the
        // export cap, so a failed export never leaves a partial transcript.
        let oversize: i64 = tx.query_row(
            "SELECT COUNT(*) FROM message WHERE session_id=? AND length(CAST(body AS BLOB))>1048576",
            [s],
            |r| r.get(0),
        )?;
        if oversize > 0 {
            return Err(rusqlite::Error::InvalidQuery.into());
        }
        let mut stmt=tx.prepare("SELECT id, role, CASE WHEN length(CAST(body AS BLOB))<=1048576 THEN body END FROM message WHERE session_id=? ORDER BY id")?;
        let mut rows = stmt.query([s])?;
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut out = BufWriter::new(options.open(path)?);
        writeln!(
            out,
            "{}",
            json!({"format":"mars.chat.v1","project":p,"session":s,"title":title})
        )?;
        let mut count = 0u64;
        while let Some(row) = rows.next()? {
            let id: i64 = row.get(0)?;
            let role: String = row.get(1)?;
            let body: String = row.get(2)?;
            writeln!(out, "{}", json!({"id":id,"role":role,"body":body}))?;
            count += 1;
        }
        writeln!(out, "{}", json!({"messages":count}))?;
        out.flush()?;
        out.get_ref().sync_all()?;
        Ok(count)
    }
}

#[cfg(all(test, unix))]
mod profile;
