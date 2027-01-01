//! Slice F: Durable versioned workflows (approvals, waits, signals, shared state,
//! concurrency pools, restart recovery), parent-to-child delegation cancellation,
//! and exact-once deduplicated webhook deliveries.

use crate::host::CancellationRegistry;
use crate::store::Store;
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::time::{SystemTime, UNIX_EPOCH};

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

impl Store {
    #[allow(clippy::too_many_arguments)]
    pub fn start_workflow(
        &self,
        id: &str,
        name: &str,
        version: i64,
        project_id: &str,
        session_id: &str,
        pool: &str,
        pool_limit: i64,
        parent_id: Option<&str>,
    ) -> Result<Value, String> {
        if id.is_empty() || name.is_empty() || version < 1 {
            return Err("Workflow requires non-empty id, name, and version >= 1.".into());
        }
        let active: i64 = self
            .conn()
            .query_row(
                "SELECT COUNT(*) FROM workflow_run WHERE pool=?1 AND state IN ('running','waiting_approval','waiting_signal')",
                params![pool],
                |r| r.get(0),
            )
            .map_err(|e| e.to_string())?;
        if active >= pool_limit.max(1) {
            return Err(format!(
                "Concurrency pool '{pool}' is at capacity ({pool_limit})."
            ));
        }
        let now = now_secs();
        self.conn()
            .execute(
                "INSERT INTO workflow_run(id,name,version,project_id,session_id,state,step_index,shared_state,pool,parent_id,updated_at)
                 VALUES(?1,?2,?3,?4,?5,'running',0,'{}',?6,?7,?8)",
                params![id, name, version, project_id, session_id, pool, parent_id, now],
            )
            .map_err(|e| e.to_string())?;
        self.get_workflow(id)?
            .ok_or("Workflow missing after start.".into())
    }

    pub fn get_workflow(&self, id: &str) -> Result<Option<Value>, String> {
        self.conn()
            .query_row(
                "SELECT id,name,version,project_id,session_id,state,step_index,shared_state,pool,parent_id,updated_at
                 FROM workflow_run WHERE id=?1",
                params![id],
                |r| {
                    Ok(json!({
                        "id": r.get::<_, String>(0)?,
                        "name": r.get::<_, String>(1)?,
                        "version": r.get::<_, i64>(2)?,
                        "project_id": r.get::<_, String>(3)?,
                        "session_id": r.get::<_, String>(4)?,
                        "state": r.get::<_, String>(5)?,
                        "step_index": r.get::<_, i64>(6)?,
                        "shared_state": serde_json::from_str::<Value>(&r.get::<_, String>(7)?).unwrap_or_else(|_| json!({})),
                        "pool": r.get::<_, String>(8)?,
                        "parent_id": r.get::<_, Option<String>>(9)?,
                        "updated_at": r.get::<_, i64>(10)?,
                    }))
                },
            )
            .optional()
            .map_err(|e| e.to_string())
    }

    pub fn transition_workflow(
        &self,
        id: &str,
        state: &str,
        step_index: i64,
        shared_state: &Value,
    ) -> Result<Value, String> {
        self.conn()
            .execute(
                "UPDATE workflow_run SET state=?2, step_index=?3, shared_state=?4, updated_at=?5 WHERE id=?1",
                params![id, state, step_index, shared_state.to_string(), now_secs()],
            )
            .map_err(|e| e.to_string())?;
        self.get_workflow(id)?.ok_or("Workflow not found.".into())
    }

    /// Cancel a workflow and recursively cancel every active descendant child workflow.
    pub fn cancel_workflow_tree(&self, root_id: &str) -> Result<usize, String> {
        let mut queue = vec![root_id.to_owned()];
        let mut cancelled = 0usize;
        let now = now_secs();
        while let Some(id) = queue.pop() {
            let mut stmt = self
                .conn()
                .prepare("SELECT id FROM workflow_run WHERE parent_id=?1")
                .map_err(|e| e.to_string())?;
            let children: Vec<String> = stmt
                .query_map(params![id], |r| r.get(0))
                .map_err(|e| e.to_string())?
                .collect::<Result<Vec<_>, _>>()
                .map_err(|e| e.to_string())?;
            queue.extend(children);
            let n = self
                .conn()
                .execute(
                    "UPDATE workflow_run SET state='cancelled', updated_at=?2
                     WHERE id=?1 AND state NOT IN ('completed','failed','cancelled')",
                    params![id, now],
                )
                .map_err(|e| e.to_string())?;
            cancelled += n;
            CancellationRegistry::global().cancel_request(&id);
        }
        Ok(cancelled)
    }

    /// Record an inbound webhook delivery with exact-once deduplication by `delivery_id`.
    /// Returns `(accepted_new, payload_hash)`.
    pub fn record_webhook_delivery(
        &self,
        delivery_id: &str,
        hook_id: &str,
        payload: &[u8],
    ) -> Result<(bool, String), String> {
        if delivery_id.is_empty() || hook_id.is_empty() {
            return Err("Webhook delivery_id and hook_id are required.".into());
        }
        let mut h = Sha256::new();
        h.update(payload);
        let digest = format!("{:x}", h.finalize());
        let existing: Option<String> = self
            .conn()
            .query_row(
                "SELECT payload_hash FROM webhook_delivery WHERE delivery_id=?1",
                params![delivery_id],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        if existing.is_some() {
            return Ok((false, digest));
        }
        self.conn()
            .execute(
                "INSERT INTO webhook_delivery(delivery_id,hook_id,status,payload_hash,received_at)
                 VALUES(?1,?2,'accepted',?3,?4)",
                params![delivery_id, hook_id, digest, now_secs()],
            )
            .map_err(|e| e.to_string())?;
        Ok((true, digest))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn workflow_restart_recovery_webhook_dedup_and_parent_child_cancel() {
        let db = std::env::temp_dir().join(format!("mars-wf-test-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&db);

        // 1. Start parent + child workflows; pause parent for approval; replay webhook twice.
        {
            let store = Store::open(&db).unwrap();
            store
                .start_workflow("wf-parent", "deploy", 2, "p1", "s1", "default", 4, None)
                .unwrap();
            store
                .transition_workflow("wf-parent", "waiting_approval", 1, &json!({"step": "prod"}))
                .unwrap();
            store
                .start_workflow(
                    "wf-child-1",
                    "verify",
                    1,
                    "p1",
                    "s1",
                    "default",
                    4,
                    Some("wf-parent"),
                )
                .unwrap();

            let (first, _) = store
                .record_webhook_delivery("deliv-100", "hook-gh", b"{\"action\":\"opened\"}")
                .unwrap();
            let (second, _) = store
                .record_webhook_delivery("deliv-100", "hook-gh", b"{\"action\":\"opened\"}")
                .unwrap();
            assert!(first);
            assert!(!second);
        }

        // 2. Reopen after simulated host restart: approval boundary survives, parent cancel reaches child.
        let reopened = Store::open(&db).unwrap();
        let parent = reopened.get_workflow("wf-parent").unwrap().unwrap();
        assert_eq!(parent["state"], "waiting_approval");
        assert_eq!(parent["version"], 2);

        let cancelled = reopened.cancel_workflow_tree("wf-parent").unwrap();
        assert_eq!(cancelled, 2);
        assert_eq!(
            reopened.get_workflow("wf-parent").unwrap().unwrap()["state"],
            "cancelled"
        );
        assert_eq!(
            reopened.get_workflow("wf-child-1").unwrap().unwrap()["state"],
            "cancelled"
        );

        let _ = std::fs::remove_file(&db);
    }
}
