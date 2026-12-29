//! Persistent agent runs, tool calls, permissions, automation schedules and
//! MCP server configuration. All queries are scoped by project and session.
use crate::tools::ToolCall;
use rusqlite::{params, OptionalExtension, Result};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentRun {
    pub id: String,
    pub workspace: String,
    pub provider: String,
    pub model: String,
    pub prompt: String,
    pub limits: String,
    pub error: String,
    pub state: String,
    pub step: i64,
    pub turn_id: i64,
    pub instructions: String,
    pub(crate) guard: String,
    pub estimated: u64,
    pub compacted: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentCall {
    pub step: i64,
    pub call_id: String,
    pub name: String,
    pub arguments: String,
    pub digest: String,
    pub state: String,
    pub diff: String,
    pub precondition: String,
    pub result: String,
    pub is_error: bool,
    pub checkpoint: Option<String>,
    pub restored: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentStepRow {
    pub step: i64,
    pub role: String,
    pub body: String,
    pub calls: String,
}

/// Project, session and run scope for one persistent agent operation.
pub struct AgentScope<'a> {
    pub p: &'a str,
    pub s: &'a str,
    pub run: &'a str,
}

/// Initial row for a new agent run.
pub struct NewAgentRun<'a> {
    pub p: &'a str,
    pub s: &'a str,
    pub id: &'a str,
    pub workspace: &'a str,
    pub provider: &'a str,
    pub model: &'a str,
    pub prompt: &'a str,
    pub limits: &'a str,
    pub turn: i64,
}

pub type AutomationRow = (String, String, String, i64, i64, bool);
pub type McpRow = (String, String, String, String, String, bool);
pub type McpConfigRow = (String, String, String, String, String);

/// Validated schedule to persist.
pub struct AutomationInput<'a> {
    pub p: &'a str,
    pub id: &'a str,
    pub name: &'a str,
    pub prompt: &'a str,
    pub interval: i64,
    pub next_due: i64,
    pub enabled: bool,
}

/// Validated MCP server configuration to persist.
pub struct McpInput<'a> {
    pub p: &'a str,
    pub id: &'a str,
    pub name: &'a str,
    pub transport: &'a str,
    pub target: &'a str,
    pub args: &'a str,
    pub enabled: bool,
}

fn call_row(row: &rusqlite::Row<'_>) -> Result<AgentCall> {
    Ok(AgentCall {
        step: row.get(0)?,
        call_id: row.get(1)?,
        name: row.get(2)?,
        arguments: row.get(3)?,
        digest: row.get(4)?,
        state: row.get(5)?,
        diff: row.get(6)?,
        precondition: row.get(7)?,
        result: row.get(8)?,
        is_error: row.get::<_, i64>(9)? == 1,
        checkpoint: row.get(10)?,
        restored: row.get(11)?,
    })
}

impl super::Store {
    pub fn agent_start(&self, new: &NewAgentRun<'_>) -> Result<()> {
        self.agent_start_with_instructions(new, "")
    }

    pub fn agent_start_with_instructions(
        &self,
        new: &NewAgentRun<'_>,
        instructions: &str,
    ) -> Result<()> {
        self.agent_start_guarded(new, instructions, "")
    }

    pub(crate) fn agent_start_guarded(
        &self,
        new: &NewAgentRun<'_>,
        instructions: &str,
        guard: &str,
    ) -> Result<()> {
        let inserted = self.0.execute(
            "INSERT INTO agent_run(id,project_id,session_id,workspace,provider,model,prompt,limits,state,step,turn_id,instructions,guard)
             SELECT ?1,?2,?3,?4,?5,?6,?7,?8,'running',0,?9,?10,?11
             WHERE EXISTS(SELECT 1 FROM session WHERE id=?3 AND project_id=?2)",
            params![
                new.id,
                new.p,
                new.s,
                new.workspace,
                new.provider,
                new.model,
                new.prompt,
                new.limits,
                new.turn, instructions, guard
            ],
        )?;
        if inserted != 1 {
            return Err(rusqlite::Error::InvalidQuery);
        }
        Ok(())
    }

    /// One irreversible reservation per model step. If the worker dies after
    /// taking it, a resume must never silently replay a possibly billed POST.
    pub(crate) fn agent_reserve(
        &self,
        scope: &AgentScope<'_>,
        run: &AgentRun,
        reserved: &str,
    ) -> Result<bool> {
        Ok(self.0.execute(
            "UPDATE agent_run SET guard=?6 WHERE project_id=?1 AND session_id=?2 AND id=?3
             AND state='running' AND step=?4 AND guard=?5",
            params![scope.p, scope.s, scope.run, run.step, run.guard, reserved],
        )? == 1)
    }

    /// Unsaved chats have no session row yet. Never borrow a row from another project.
    pub fn context_scope(&self, p: &str, s: &str) -> Result<bool> {
        if [p, s]
            .iter()
            .any(|v| v.trim().is_empty() || v.len() > 200 || v.chars().any(char::is_control))
        {
            return Ok(false);
        }
        self.0.query_row(
            "SELECT NOT EXISTS(SELECT 1 FROM session WHERE id=?1 AND project_id<>?2)",
            params![s, p],
            |r| r.get(0),
        )
    }

    pub fn agent_ensure_session(&self, p: &str, s: &str) -> Result<()> {
        if p.trim().is_empty()
            || p.len() > 200
            || s.trim().is_empty()
            || s.len() > 200
            || p.chars().any(char::is_control)
            || s.chars().any(char::is_control)
        {
            return Err(rusqlite::Error::InvalidQuery);
        }
        self.0.execute(
            "INSERT INTO project VALUES(?1,?1) ON CONFLICT DO NOTHING",
            [p],
        )?;
        self.0.execute(
            "INSERT INTO session(id,project_id,title) VALUES(?2,?1,?2) ON CONFLICT DO NOTHING",
            params![p, s],
        )?;
        Ok(())
    }

    pub fn agent_active(&self, p: &str, s: &str) -> Result<Option<String>> {
        self.0
            .query_row(
                "SELECT id FROM agent_run WHERE project_id=?1 AND session_id=?2 AND state IN ('running','awaiting_approval') ORDER BY created DESC,id LIMIT 1",
                params![p, s],
                |row| row.get(0),
            )
            .optional()
    }

    pub fn agent_get(&self, p: &str, s: &str, id: &str) -> Result<Option<AgentRun>> {
        self.0
            .query_row(
                "SELECT id,workspace,provider,model,prompt,limits,error,state,step,turn_id,instructions,estimated,compacted,guard FROM agent_run WHERE project_id=?1 AND session_id=?2 AND id=?3",
                params![p, s, id],
                |row| {
                    Ok(AgentRun {
                        id: row.get(0)?,
                        workspace: row.get(1)?,
                        provider: row.get(2)?,
                        model: row.get(3)?,
                        prompt: row.get(4)?,
                        limits: row.get(5)?,
                        error: row.get(6)?,
                        state: row.get(7)?,
                        step: row.get(8)?,
                        turn_id: row.get(9)?,
                        instructions: row.get(10)?,
                        estimated: row.get(11)?,
                        compacted: row.get(12)?,
                        guard: row.get(13)?,
                    })
                },
            )
            .optional()
    }

    pub fn agent_set_state(
        &self,
        p: &str,
        s: &str,
        id: &str,
        state: &str,
        step: i64,
    ) -> Result<bool> {
        Ok(self.0.execute(
            "UPDATE agent_run SET state=?4,updated=unixepoch() WHERE project_id=?1 AND session_id=?2 AND id=?3 AND step=?5 AND state IN ('running','awaiting_approval')",
            params![p, s, id, state, step],
        )? == 1)
    }

    pub fn agent_fail(&self, p: &str, s: &str, id: &str, state: &str, error: &str) -> Result<bool> {
        let bounded: String = error.chars().take(2048).collect();
        Ok(self.0.execute(
            "UPDATE agent_run SET state=?4,error=?5,updated=unixepoch() WHERE project_id=?1 AND session_id=?2 AND id=?3 AND state IN ('running','awaiting_approval')",
            params![p, s, id, state, bounded],
        )? == 1)
    }

    pub fn agent_recent(&self, p: &str, s: &str) -> Result<Vec<(String, String, i64)>> {
        let mut query = self.0.prepare(
            "SELECT id,state,step FROM agent_run WHERE project_id=?1 AND session_id=?2 ORDER BY created DESC,id DESC LIMIT 10",
        )?;
        let rows = query.query_map(params![p, s], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
        rows.collect()
    }

    /// Persist one assistant turn and its unprocessed tool calls atomically.
    pub fn agent_record_assistant(
        &self,
        scope: &AgentScope<'_>,
        step: i64,
        text: &str,
        calls_json: &str,
        calls: &[ToolCall],
    ) -> Result<bool> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        let tx = self.0.unchecked_transaction()?;
        let current: Option<(i64, String)> = tx
            .query_row(
                "SELECT step,state FROM agent_run WHERE project_id=?1 AND session_id=?2 AND id=?3",
                params![p, s, run],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?;
        let Some((current_step, state)) = current else {
            return Ok(false);
        };
        if state != "running" || step != current_step + 1 {
            return Ok(false);
        }
        tx.execute(
            "INSERT INTO agent_step(run_id,step,role,body,calls) VALUES(?1,?2,'assistant',?3,?4)
             ON CONFLICT(run_id,step,role) DO UPDATE SET body=excluded.body,calls=excluded.calls",
            params![run, step, text, calls_json],
        )?;
        for call in calls {
            tx.execute(
                "INSERT INTO agent_call(run_id,step,call_id,name,arguments,digest,state)
                 VALUES(?1,?2,?3,?4,?5,?6,'unprocessed')",
                params![run, step, call.id, call.name, call.arguments, call.digest()],
            )?;
        }
        tx.execute(
            "UPDATE agent_run SET step=?4,updated=unixepoch() WHERE project_id=?1 AND session_id=?2 AND id=?3",
            params![p, s, run, step],
        )?;
        tx.commit()?;
        Ok(true)
    }

    /// The approval protocol identifies a preview by run and provider call
    /// ID. Never let a stale approval for an earlier step match another edit.
    pub fn agent_call_preview(
        &self,
        scope: &AgentScope<'_>,
        step: i64,
        call_id: &str,
        diff: &str,
        precondition: &str,
    ) -> Result<bool> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        Ok(self.0.execute(
            "UPDATE agent_call SET state='pending',diff=?4,precondition=?5
             WHERE run_id=?1 AND step=?2 AND call_id=?3 AND state='unprocessed'
             AND NOT EXISTS(SELECT 1 FROM agent_call previous
                 WHERE previous.run_id=?1 AND previous.step<?2 AND previous.call_id=?3 AND previous.diff!='')
             AND EXISTS(SELECT 1 FROM agent_run r WHERE r.id=agent_call.run_id AND r.project_id=?6 AND r.session_id=?7 AND r.id=?1)",
            params![run, step, call_id, diff, precondition, p, s],
        )? == 1)
    }

    /// Atomically claim a still-pending call for execution. Returns false when
    /// another process already resolved it, preventing duplicate side effects.
    pub fn agent_call_claim(
        &self,
        scope: &AgentScope<'_>,
        step: i64,
        call_id: &str,
    ) -> Result<bool> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        Ok(self.0.execute(
            "UPDATE agent_call SET state='approved',result=''
             WHERE run_id=?1 AND step=?2 AND call_id=?3 AND state='pending'
             AND EXISTS(SELECT 1 FROM agent_run r WHERE r.id=agent_call.run_id AND r.project_id=?4 AND r.session_id=?5 AND r.step=?2 AND r.state='awaiting_approval')",
            params![run, step, call_id, p, s],
        )? == 1)
    }

    pub fn agent_call_resolve(
        &self,
        scope: &AgentScope<'_>,
        step: i64,
        call_id: &str,
        state: &str,
        result: &str,
        is_error: bool,
    ) -> Result<bool> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        Ok(self.0.execute(
            "UPDATE agent_call SET state=?4,result=?5,is_error=?6
             WHERE run_id=?1 AND step=?2 AND call_id=?3 AND state IN ('unprocessed','pending','approved')
             AND (?4!='denied' OR state!='approved')
             AND EXISTS(SELECT 1 FROM agent_run r WHERE r.id=agent_call.run_id AND r.project_id=?7 AND r.session_id=?8 AND r.id=?1)",
            params![run, step, call_id, state, result, is_error as i64, p, s],
        )? == 1)
    }

    pub fn agent_budget(
        &self,
        scope: &AgentScope<'_>,
        estimated: u64,
        compacted: usize,
    ) -> Result<()> {
        self.0.execute("UPDATE agent_run SET estimated=?4,compacted=?5 WHERE project_id=?1 AND session_id=?2 AND id=?3 AND state='running'",
            params![scope.p,scope.s,scope.run,estimated,compacted])?;
        Ok(())
    }

    pub fn agent_claim_child(&self, scope: &AgentScope<'_>, call: &AgentCall) -> Result<bool> {
        Ok(self.0.execute("UPDATE agent_call SET state='approved' WHERE run_id=?1 AND step=?2 AND call_id=?3 AND name='delegate' AND state='unprocessed'
            AND EXISTS(SELECT 1 FROM agent_run WHERE id=?1 AND project_id=?4 AND session_id=?5 AND state='running' AND step=?2)",
            params![scope.run,call.step,call.call_id,scope.p,scope.s])? == 1)
    }

    pub fn agent_checkpoint(
        &self,
        scope: &AgentScope<'_>,
        call: &AgentCall,
        old: &str,
    ) -> Result<bool> {
        Ok(self.0.execute("UPDATE agent_call SET checkpoint=?4 WHERE run_id=?1 AND step=?2 AND call_id=?3 AND name='write_file' AND state='approved' AND checkpoint IS NULL
            AND EXISTS(SELECT 1 FROM agent_run WHERE id=?1 AND project_id=?5 AND session_id=?6 AND state='awaiting_approval')",
            params![scope.run,call.step,call.call_id,old,scope.p,scope.s])? == 1)
    }

    pub fn agent_mark_restored(&self, scope: &AgentScope<'_>, call: &AgentCall) -> Result<bool> {
        Ok(self.0.execute("UPDATE agent_call SET restored=1 WHERE run_id=?1 AND step=?2 AND call_id=?3 AND checkpoint IS NOT NULL AND restored=0
            AND EXISTS(SELECT 1 FROM agent_run WHERE id=?1 AND project_id=?4 AND session_id=?5)",
            params![scope.run,call.step,call.call_id,scope.p,scope.s])? == 1)
    }

    pub fn agent_calls(&self, scope: &AgentScope<'_>, step: i64) -> Result<Vec<AgentCall>> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        let mut query = self.0.prepare(
            "SELECT c.step,c.call_id,c.name,c.arguments,c.digest,c.state,c.diff,c.precondition,c.result,c.is_error,c.checkpoint,c.restored
             FROM agent_call c JOIN agent_run r ON r.id=c.run_id
             WHERE r.project_id=?1 AND r.session_id=?2 AND c.run_id=?3 AND c.step=?4 ORDER BY c.rowid",
        )?;
        let rows = query.query_map(params![p, s, run, step], call_row)?;
        rows.collect()
    }

    pub fn agent_pending(&self, scope: &AgentScope<'_>) -> Result<Vec<AgentCall>> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        let mut query = self.0.prepare(
            "SELECT c.step,c.call_id,c.name,c.arguments,c.digest,c.state,c.diff,c.precondition,c.result,c.is_error,c.checkpoint,c.restored
             FROM agent_call c JOIN agent_run r ON r.id=c.run_id
             WHERE r.project_id=?1 AND r.session_id=?2 AND c.run_id=?3 AND c.state='pending' ORDER BY c.step,c.rowid",
        )?;
        let rows = query.query_map(params![p, s, run], call_row)?;
        rows.collect()
    }

    pub fn agent_call_count(&self, scope: &AgentScope<'_>) -> Result<i64> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        self.0.query_row(
            "SELECT COUNT(*) FROM agent_call c JOIN agent_run r ON r.id=c.run_id
             WHERE r.project_id=?1 AND r.session_id=?2 AND c.run_id=?3",
            params![p, s, run],
            |row| row.get(0),
        )
    }

    pub fn agent_record_tool(
        &self,
        scope: &AgentScope<'_>,
        step: i64,
        results_json: &str,
    ) -> Result<bool> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        Ok(self.0.execute(
            "INSERT INTO agent_step(run_id,step,role,body,calls)
             SELECT ?1,?2,'tool','',?3 WHERE EXISTS(SELECT 1 FROM agent_run WHERE id=?1 AND project_id=?4 AND session_id=?5)
             ON CONFLICT(run_id,step,role) DO UPDATE SET body='',calls=excluded.calls",
            params![run, step, results_json, p, s],
        )? == 1)
    }

    pub fn agent_steps(&self, scope: &AgentScope<'_>) -> Result<Vec<AgentStepRow>> {
        let (p, s, run) = (scope.p, scope.s, scope.run);
        let mut query = self.0.prepare(
            "SELECT st.step,st.role,st.body,st.calls
             FROM agent_step st JOIN agent_run r ON r.id=st.run_id
             WHERE r.project_id=?1 AND r.session_id=?2 AND st.run_id=?3
             ORDER BY st.step, CASE st.role WHEN 'assistant' THEN 0 ELSE 1 END",
        )?;
        let rows = query.query_map(params![p, s, run], |row| {
            Ok(AgentStepRow {
                step: row.get(0)?,
                role: row.get(1)?,
                body: row.get(2)?,
                calls: row.get(3)?,
            })
        })?;
        rows.collect()
    }

    /// Commit the completed agent exchange as a durable session turn.
    pub fn agent_complete(
        &self,
        p: &str,
        s: &str,
        run: &str,
        prompt: &str,
        text: &str,
        step: i64,
    ) -> Result<bool> {
        let tx = self.0.unchecked_transaction()?;
        let changed = tx.execute(
            "UPDATE agent_run SET state='completed',error='',step=?4,updated=unixepoch()
             WHERE project_id=?1 AND session_id=?2 AND id=?3 AND state='running' AND step=?4-1",
            params![p, s, run, step],
        )?;
        if changed != 1 {
            return Ok(false);
        }
        tx.execute(
            "INSERT INTO agent_step(run_id,step,role,body,calls) VALUES(?1,?2,'assistant',?3,'[]')",
            params![run, step, text],
        )?;
        tx.execute(
            "INSERT INTO message(session_id,role,body) SELECT id,'user',?3 FROM session WHERE project_id=?1 AND id=?2",
            params![p, s, prompt],
        )?;
        tx.execute(
            "INSERT INTO message(session_id,role,body) SELECT id,'assistant',?3 FROM session WHERE project_id=?1 AND id=?2",
            params![p, s, text],
        )?;
        tx.commit()?;
        Ok(true)
    }

    pub fn agent_cancel(&self, p: &str, s: &str, run: &str) -> Result<bool> {
        let tx = self.0.unchecked_transaction()?;
        let changed = tx.execute(
            "UPDATE agent_run SET state='cancelled',updated=unixepoch()
             WHERE project_id=?1 AND session_id=?2 AND id=?3 AND state IN ('running','awaiting_approval')",
            params![p, s, run],
        )?;
        if changed == 1 {
            tx.execute(
                "UPDATE agent_call SET state='cancelled',result='Cancelled.',is_error=1 WHERE run_id=?1 AND state IN ('unprocessed','pending')",
                params![run],
            )?;
            tx.execute(
                "UPDATE agent_call SET state='interrupted',result='Execution interrupted. Verify effects before retrying.',is_error=1 WHERE run_id=?1 AND state='approved'",
                params![run],
            )?;
        }
        tx.commit()?;
        Ok(changed == 1)
    }

    pub fn policy_get(&self, p: &str, action: &str, target: &str) -> Result<Option<String>> {
        self.0
            .query_row(
                "SELECT decision FROM policy WHERE project_id=?1 AND action=?2
                 AND (target=?3 OR (decision='deny' AND (target='*' OR
                   (action='write' AND (target=?3 COLLATE NOCASE OR
                   (substr(target,-3)='/**' AND substr(?3,1,length(target)-2)=substr(target,1,length(target)-2) COLLATE NOCASE))))))
                 ORDER BY (decision='deny') DESC, length(target) DESC LIMIT 1",
                params![p, action, target],
                |row| row.get(0),
            )
            .optional()
    }

    pub fn policy_set(&self, p: &str, action: &str, target: &str, decision: &str) -> Result<()> {
        self.ensure_project(p)?;
        self.0.execute(
            "INSERT INTO policy(project_id,action,target,decision) VALUES(?1,?2,?3,?4)
             ON CONFLICT(project_id,action,target) DO UPDATE SET decision=excluded.decision",
            params![p, action, target, decision],
        )?;
        Ok(())
    }

    pub fn policy_remove(&self, p: &str, action: &str, target: &str) -> Result<bool> {
        Ok(self.0.execute(
            "DELETE FROM policy WHERE project_id=?1 AND action=?2 AND target=?3",
            params![p, action, target],
        )? == 1)
    }

    pub fn policy_list(&self, p: &str) -> Result<Vec<(String, String, String)>> {
        let mut query = self.0.prepare(
            "SELECT action,target,decision FROM policy WHERE project_id=?1 ORDER BY action,target LIMIT 500",
        )?;
        let rows = query.query_map([p], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?;
        rows.collect()
    }

    pub fn automation_add(&self, new: &AutomationInput<'_>) -> Result<()> {
        super::automation::insert(&self.0, new)
    }

    pub fn automation_list(&self, p: &str) -> Result<Vec<AutomationRow>> {
        let mut query = self.0.prepare(
            "SELECT id,name,prompt,interval_seconds,next_due,enabled FROM automation WHERE project_id=?1 ORDER BY id LIMIT 200",
        )?;
        let rows = query.query_map([p], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
                row.get::<_, i64>(5)? == 1,
            ))
        })?;
        rows.collect()
    }

    pub fn automation_set(
        &self,
        p: &str,
        id: &str,
        enabled: Option<bool>,
        next_due: Option<i64>,
    ) -> Result<bool> {
        if next_due.is_some_and(|due| due < 0) {
            return Err(rusqlite::Error::InvalidQuery);
        }
        Ok(self.0.execute(
            "UPDATE automation SET enabled=coalesce(?3,enabled),next_due=coalesce(?4,next_due) WHERE project_id=?1 AND id=?2",
            params![p, id, enabled.map(|value| value as i64), next_due],
        )? == 1)
    }

    pub fn automation_remove(&self, p: &str, id: &str) -> Result<bool> {
        Ok(self.0.execute(
            "DELETE FROM automation WHERE project_id=?1 AND id=?2",
            params![p, id],
        )? == 1)
    }

    pub fn automation_due(&self, p: &str, now: i64) -> Result<Vec<(String, String, String)>> {
        let mut query = self.0.prepare(
            "SELECT id,name,prompt FROM automation WHERE project_id=?1 AND enabled=1 AND next_due<=?2
             AND NOT EXISTS(SELECT 1 FROM automation_rule WHERE schedule_id=automation.id AND kind='wake')
             ORDER BY next_due,id LIMIT 20",
        )?;
        let rows = query.query_map(params![p, now], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
        rows.collect()
    }

    /// Explicitly advance one due schedule after its prompt was queued.
    pub fn automation_advance(&self, p: &str, id: &str, now: i64) -> Result<Option<i64>> {
        let interval: Option<i64> = self
            .0
            .query_row(
                "SELECT interval_seconds FROM automation WHERE project_id=?1 AND id=?2 AND enabled=1 AND next_due<=?3
                 AND NOT EXISTS(SELECT 1 FROM automation_rule WHERE schedule_id=automation.id)",
                params![p, id, now],
                |row| row.get(0),
            )
            .optional()?;
        let Some(interval) = interval else {
            return Ok(None);
        };
        let next = now.saturating_add(interval);
        if self.0.execute(
            "UPDATE automation SET next_due=?3 WHERE project_id=?1 AND id=?2 AND next_due<=?4 AND enabled=1
             AND NOT EXISTS(SELECT 1 FROM automation_rule WHERE schedule_id=automation.id)",
            params![p, id, next, now],
        )? == 1
        {
            Ok(Some(next))
        } else {
            Ok(None)
        }
    }

    pub fn mcp_add(&self, new: &McpInput<'_>) -> Result<()> {
        let (p, id, name, transport, target, args) =
            (new.p, new.id, new.name, new.transport, new.target, new.args);
        if id.is_empty()
            || id.len() > 64
            || !id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
            || name.trim().is_empty()
            || name.len() > 64
            || !name
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
            || !matches!(transport, "stdio" | "http")
            || target.len() > 4096
        {
            return Err(rusqlite::Error::InvalidQuery);
        }
        self.0.execute(
            "INSERT INTO project VALUES(?1,?1) ON CONFLICT DO NOTHING",
            [p],
        )?;
        let changed = self.0.execute(
            "INSERT INTO mcp_server(id,project_id,name,transport,target,args,enabled) VALUES(?1,?2,?3,?4,?5,?6,?7)
             ON CONFLICT(id) DO UPDATE SET name=excluded.name,transport=excluded.transport,target=excluded.target,args=excluded.args,enabled=excluded.enabled
             WHERE mcp_server.project_id=excluded.project_id",
            params![id, p, name, transport, target, args, new.enabled as i64],
        )?;
        if changed != 1 {
            return Err(rusqlite::Error::InvalidQuery);
        }
        Ok(())
    }

    pub fn mcp_list(&self, p: &str) -> Result<Vec<McpRow>> {
        let mut query = self.0.prepare(
            "SELECT id,name,transport,target,args,enabled FROM mcp_server WHERE project_id=?1 ORDER BY name,id LIMIT 50",
        )?;
        let rows = query.query_map([p], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
                row.get::<_, i64>(5)? == 1,
            ))
        })?;
        rows.collect()
    }

    pub fn mcp_enabled(&self, p: &str) -> Result<Vec<McpConfigRow>> {
        let mut query = self.0.prepare(
            "SELECT id,name,transport,target,args FROM mcp_server WHERE project_id=?1 AND enabled=1 ORDER BY name,id LIMIT 20",
        )?;
        let rows = query.query_map([p], |row| {
            Ok((
                row.get(0)?,
                row.get(1)?,
                row.get(2)?,
                row.get(3)?,
                row.get(4)?,
            ))
        })?;
        rows.collect()
    }

    pub fn mcp_set(&self, p: &str, id: &str, enabled: bool) -> Result<bool> {
        Ok(self.0.execute(
            "UPDATE mcp_server SET enabled=?3 WHERE project_id=?1 AND id=?2",
            params![p, id, enabled as i64],
        )? == 1)
    }

    pub fn mcp_remove(&self, p: &str, id: &str) -> Result<bool> {
        Ok(self.0.execute(
            "DELETE FROM mcp_server WHERE project_id=?1 AND id=?2",
            params![p, id],
        )? == 1)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tools::ToolCall;

    #[test]
    fn call_preview_marks_pending_and_stays_scoped() {
        let store = super::super::Store::open(":memory:").unwrap();
        store.agent_ensure_session("p", "s").unwrap();
        store
            .agent_start(&NewAgentRun {
                p: "p",
                s: "s",
                id: "run1",
                workspace: "/tmp",
                provider: "local",
                model: "m",
                prompt: "hi",
                limits: "{}",
                turn: 0,
            })
            .unwrap();
        let scope = AgentScope {
            p: "p",
            s: "s",
            run: "run1",
        };
        let call = ToolCall {
            id: "call1".into(),
            name: "write_file".into(),
            arguments: r#"{"path":"a.txt","content":"x"}"#.into(),
        };
        assert!(store
            .agent_record_assistant(&scope, 1, "", "[]", std::slice::from_ref(&call))
            .unwrap());
        assert!(store
            .agent_call_preview(&scope, 1, "call1", "diff-text", "absent")
            .unwrap());
        let pending = store.agent_pending(&scope).unwrap();
        assert_eq!(pending.len(), 1);
        assert_eq!(pending[0].diff, "diff-text");
        assert_eq!(pending[0].precondition, "absent");
        // A second preview must not match: the call is no longer unprocessed.
        assert!(!store
            .agent_call_preview(&scope, 1, "call1", "again", "absent")
            .unwrap());
        let wrong = AgentScope {
            p: "p",
            s: "other",
            run: "run1",
        };
        assert!(store.agent_pending(&wrong).unwrap().is_empty());
        assert!(store
            .agent_record_assistant(&scope, 2, "", "[]", &[call])
            .unwrap());
        assert!(!store
            .agent_call_preview(&scope, 2, "call1", "different edit", "absent")
            .unwrap());
        // One active run per session is enforced by the database, even when
        // two processes race to start.
        assert!(store
            .agent_start(&NewAgentRun {
                p: "p",
                s: "s",
                id: "run2",
                workspace: "/tmp",
                provider: "local",
                model: "m",
                prompt: "again",
                limits: "{}",
                turn: 0,
            })
            .is_err());
        assert!(store
            .agent_set_state("p", "s", "run1", "completed", 2)
            .unwrap());
        assert!(store
            .agent_start(&NewAgentRun {
                p: "p",
                s: "s",
                id: "run2",
                workspace: "/tmp",
                provider: "local",
                model: "m",
                prompt: "again",
                limits: "{}",
                turn: 0,
            })
            .is_ok());
    }
}

#[test]
fn project_denies_take_precedence() {
    let db = super::Store::open(":memory:").unwrap();
    db.policy_set("p", "write", "src/**", "deny").unwrap();
    db.policy_set("p", "write", "src/app.rs", "allow").unwrap();
    for path in ["src/app.rs", "SRC/deep/main.rs"] {
        assert_eq!(
            db.policy_get("p", "write", path).unwrap().as_deref(),
            Some("deny")
        );
    }
    assert_eq!(db.policy_get("p", "write", "src2/main.rs").unwrap(), None);
    assert_eq!(db.policy_get("other", "write", "src/app.rs").unwrap(), None);
    db.policy_set("p", "execute", "*", "deny").unwrap();
    assert_eq!(
        db.policy_get("p", "execute", "/usr/bin/wc")
            .unwrap()
            .as_deref(),
        Some("deny")
    );
}
