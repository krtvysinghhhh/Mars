//! Shared Mars Host Foundation: protocol version negotiation, host-side client
//! authorization (owner/operator/guest + revocation), durable idempotent
//! operations, ordered reconnect event replay, and centralized cancellation.

use crate::store::Store;
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

pub const HOST_PROTOCOL_VERSION: u32 = 1;
pub const MIN_CLIENT_PROTOCOL_VERSION: u32 = 1;

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

pub fn hash_token(token: &str) -> String {
    let mut h = Sha256::new();
    h.update(token.as_bytes());
    format!("{:x}", h.finalize())
}

/// Negotiate client/host protocol compatibility with clear upgrade guidance.
pub fn negotiate_version(client_version: u32) -> Result<Value, String> {
    if client_version < MIN_CLIENT_PROTOCOL_VERSION {
        return Err(format!(
            "Client protocol v{client_version} is unsupported. Minimum supported version is v{MIN_CLIENT_PROTOCOL_VERSION}; update your Mars client."
        ));
    }
    if client_version > HOST_PROTOCOL_VERSION {
        return Err(format!(
            "Client protocol v{client_version} is newer than this Mars host (v{HOST_PROTOCOL_VERSION}). Update Mars on the host."
        ));
    }
    Ok(json!({
        "negotiated": client_version,
        "host_version": HOST_PROTOCOL_VERSION,
        "min_client_version": MIN_CLIENT_PROTOCOL_VERSION,
    }))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ClientRole {
    Owner,
    Operator,
    Guest,
}

impl ClientRole {
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "owner" => Some(Self::Owner),
            "operator" => Some(Self::Operator),
            "guest" => Some(Self::Guest),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Owner => "owner",
            Self::Operator => "operator",
            Self::Guest => "guest",
        }
    }

    pub fn can_mutate(self) -> bool {
        matches!(self, Self::Owner | Self::Operator)
    }

    pub fn can_admin(self) -> bool {
        matches!(self, Self::Owner)
    }
}

#[derive(Clone, Debug)]
pub struct AuthorizedClient {
    pub id: String,
    pub name: String,
    pub role: ClientRole,
    pub scopes: String,
}

/// Centralized process-wide cancellation registry so tab close, client revocation,
/// agent stop, or host shutdown cleanly cancels every matching active run.
#[derive(Default)]
pub struct CancellationRegistry {
    tokens: Mutex<HashMap<String, (String, Arc<AtomicBool>)>>,
}

impl CancellationRegistry {
    pub fn global() -> &'static Self {
        static REG: OnceLock<CancellationRegistry> = OnceLock::new();
        REG.get_or_init(CancellationRegistry::default)
    }

    pub fn register(&self, request_id: &str, owner_scope: &str) -> Arc<AtomicBool> {
        let flag = Arc::new(AtomicBool::new(false));
        let mut guard = self.tokens.lock().unwrap_or_else(|e| e.into_inner());
        guard.insert(
            request_id.to_owned(),
            (owner_scope.to_owned(), Arc::clone(&flag)),
        );
        flag
    }

    pub fn cancel_request(&self, request_id: &str) -> bool {
        let guard = self.tokens.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((_, flag)) = guard.get(request_id) {
            flag.store(true, Ordering::Release);
            return true;
        }
        false
    }

    pub fn cancel_scope(&self, owner_scope: &str) -> usize {
        let guard = self.tokens.lock().unwrap_or_else(|e| e.into_inner());
        let mut count = 0usize;
        for (scope, flag) in guard.values() {
            if scope == owner_scope {
                flag.store(true, Ordering::Release);
                count += 1;
            }
        }
        count
    }

    pub fn cancel_all(&self) -> usize {
        let guard = self.tokens.lock().unwrap_or_else(|e| e.into_inner());
        let mut count = 0usize;
        for (_, flag) in guard.values() {
            flag.store(true, Ordering::Release);
            count += 1;
        }
        count
    }

    pub fn unregister(&self, request_id: &str) {
        let mut guard = self.tokens.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove(request_id);
    }
}

impl Store {
    pub fn register_host_client(
        &self,
        id: &str,
        name: &str,
        role: ClientRole,
        token: &str,
        scopes: &str,
    ) -> Result<(), String> {
        if id.is_empty() || name.is_empty() || token.len() < 16 {
            return Err("Invalid client registration parameters.".into());
        }
        let now = now_secs();
        let hash = hash_token(token);
        self.conn()
            .execute(
                "INSERT OR REPLACE INTO host_client(id,name,role,token_hash,revoked,scopes,created_at,last_seen)
                 VALUES(?1,?2,?3,?4,0,?5,?6,?6)",
                params![id, name, role.as_str(), hash, scopes, now],
            )
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn authorize_host_client(
        &self,
        token: &str,
        require_mutate: bool,
        project_id: Option<&str>,
    ) -> Result<AuthorizedClient, String> {
        let hash = hash_token(token);
        let row: Option<(String, String, String, i64, String)> = self
            .conn()
            .query_row(
                "SELECT id,name,role,revoked,scopes FROM host_client WHERE token_hash=?1",
                params![hash],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some((id, name, role_str, revoked, scopes)) = row else {
            return Err("Unauthorized client token.".into());
        };
        if revoked != 0 {
            return Err("Client access has been revoked.".into());
        }
        let role = ClientRole::parse(&role_str).ok_or("Invalid client role.")?;
        if require_mutate && !role.can_mutate() {
            return Err("Read-only guest client cannot perform mutating actions.".into());
        }
        if let Some(proj) = project_id {
            if scopes != "*" && !scopes.split(',').any(|s| s.trim() == proj) {
                return Err("Client is not authorized for this project scope.".into());
            }
        }
        let _ = self.conn().execute(
            "UPDATE host_client SET last_seen=?1 WHERE id=?2",
            params![now_secs(), id],
        );
        Ok(AuthorizedClient {
            id,
            name,
            role,
            scopes,
        })
    }

    pub fn revoke_host_client(&self, client_id: &str) -> Result<bool, String> {
        let changed = self
            .conn()
            .execute(
                "UPDATE host_client SET revoked=1 WHERE id=?1",
                params![client_id],
            )
            .map_err(|e| e.to_string())?;
        CancellationRegistry::global().cancel_scope(client_id);
        Ok(changed > 0)
    }

    pub fn list_host_clients(&self) -> Result<Value, String> {
        let mut stmt = self
            .conn()
            .prepare(
                "SELECT id,name,role,revoked,scopes,created_at,last_seen FROM host_client ORDER BY created_at DESC",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |r| {
                Ok(json!({
                    "id": r.get::<_, String>(0)?,
                    "name": r.get::<_, String>(1)?,
                    "role": r.get::<_, String>(2)?,
                    "revoked": r.get::<_, i64>(3)? != 0,
                    "scopes": r.get::<_, String>(4)?,
                    "created_at": r.get::<_, i64>(5)?,
                    "last_seen": r.get::<_, i64>(6)?,
                }))
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;
        Ok(json!(rows))
    }

    /// Idempotently create or look up a durable operation by `request_id`.
    /// Returns `(created_new, operation_json)` so reconnecting clients never re-launch active runs.
    pub fn begin_or_lookup_operation(
        &self,
        request_id: &str,
        kind: &str,
        project_id: &str,
        session_id: &str,
        env_id: &str,
        payload: &Value,
    ) -> Result<(bool, Value), String> {
        if request_id.is_empty() || request_id.len() > 128 {
            return Err("Invalid request_id.".into());
        }
        if let Some(existing) = self.get_operation(request_id)? {
            return Ok((false, existing));
        }
        let now = now_secs();
        self.conn()
            .execute(
                "INSERT INTO host_operation(request_id,kind,project_id,session_id,env_id,state,payload,partial_output,updated_at)
                 VALUES(?1,?2,?3,?4,?5,'running',?6,'',?7)",
                params![
                    request_id,
                    kind,
                    project_id,
                    session_id,
                    env_id,
                    payload.to_string(),
                    now
                ],
            )
            .map_err(|e| e.to_string())?;
        let created = self
            .get_operation(request_id)?
            .ok_or("Operation missing after insert.")?;
        Ok((true, created))
    }

    pub fn get_operation(&self, request_id: &str) -> Result<Option<Value>, String> {
        self.conn()
            .query_row(
                "SELECT request_id,kind,project_id,session_id,env_id,state,payload,partial_output,result,error,updated_at
                 FROM host_operation WHERE request_id=?1",
                params![request_id],
                |r| {
                    Ok(json!({
                        "request_id": r.get::<_, String>(0)?,
                        "kind": r.get::<_, String>(1)?,
                        "project_id": r.get::<_, String>(2)?,
                        "session_id": r.get::<_, String>(3)?,
                        "env_id": r.get::<_, String>(4)?,
                        "state": r.get::<_, String>(5)?,
                        "payload": serde_json::from_str::<Value>(&r.get::<_, String>(6)?).unwrap_or(Value::Null),
                        "partial_output": r.get::<_, String>(7)?,
                        "result": r.get::<_, Option<String>>(8)?.and_then(|s| serde_json::from_str::<Value>(&s).ok()),
                        "error": r.get::<_, Option<String>>(9)?,
                        "updated_at": r.get::<_, i64>(10)?,
                    }))
                },
            )
            .optional()
            .map_err(|e| e.to_string())
    }

    pub fn update_operation_state(
        &self,
        request_id: &str,
        state: &str,
        partial_output: Option<&str>,
        result: Option<&Value>,
        error: Option<&str>,
    ) -> Result<(), String> {
        self.conn()
            .execute(
                "UPDATE host_operation
                 SET state=?2,
                     partial_output=COALESCE(?3, partial_output),
                     result=COALESCE(?4, result),
                     error=COALESCE(?5, error),
                     updated_at=?6
                 WHERE request_id=?1",
                params![
                    request_id,
                    state,
                    partial_output,
                    result.map(Value::to_string),
                    error,
                    now_secs()
                ],
            )
            .map_err(|e| e.to_string())?;
        if state == "cancelled" {
            CancellationRegistry::global().cancel_request(request_id);
        }
        Ok(())
    }

    pub fn append_host_event(
        &self,
        request_id: &str,
        project_id: &str,
        session_id: &str,
        kind: &str,
        payload: &Value,
    ) -> Result<i64, String> {
        self.conn()
            .execute(
                "INSERT INTO host_event(request_id,project_id,session_id,kind,payload,created_at)
                 VALUES(?1,?2,?3,?4,?5,?6)",
                params![
                    request_id,
                    project_id,
                    session_id,
                    kind,
                    payload.to_string(),
                    now_secs()
                ],
            )
            .map_err(|e| e.to_string())?;
        Ok(self.conn().last_insert_rowid())
    }

    pub fn host_events_since(
        &self,
        project_id: &str,
        session_id: Option<&str>,
        since_seq: i64,
        limit: usize,
    ) -> Result<Vec<Value>, String> {
        let cap = limit.clamp(1, 500) as i64;
        let mut out = Vec::new();
        if let Some(sid) = session_id {
            let mut stmt = self
                .conn()
                .prepare(
                    "SELECT seq,request_id,project_id,session_id,kind,payload,created_at
                     FROM host_event WHERE project_id=?1 AND session_id=?2 AND seq>?3
                     ORDER BY seq ASC LIMIT ?4",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![project_id, sid, since_seq, cap], |r| {
                    Ok(json!({
                        "seq": r.get::<_, i64>(0)?,
                        "request_id": r.get::<_, String>(1)?,
                        "project_id": r.get::<_, String>(2)?,
                        "session_id": r.get::<_, String>(3)?,
                        "kind": r.get::<_, String>(4)?,
                        "payload": serde_json::from_str::<Value>(&r.get::<_, String>(5)?).unwrap_or(Value::Null),
                        "created_at": r.get::<_, i64>(6)?,
                    }))
                })
                .map_err(|e| e.to_string())?;
            for r in rows {
                out.push(r.map_err(|e| e.to_string())?);
            }
        } else {
            let mut stmt = self
                .conn()
                .prepare(
                    "SELECT seq,request_id,project_id,session_id,kind,payload,created_at
                     FROM host_event WHERE project_id=?1 AND seq>?2
                     ORDER BY seq ASC LIMIT ?3",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![project_id, since_seq, cap], |r| {
                    Ok(json!({
                        "seq": r.get::<_, i64>(0)?,
                        "request_id": r.get::<_, String>(1)?,
                        "project_id": r.get::<_, String>(2)?,
                        "session_id": r.get::<_, String>(3)?,
                        "kind": r.get::<_, String>(4)?,
                        "payload": serde_json::from_str::<Value>(&r.get::<_, String>(5)?).unwrap_or(Value::Null),
                        "created_at": r.get::<_, i64>(6)?,
                    }))
                })
                .map_err(|e| e.to_string())?;
            for r in rows {
                out.push(r.map_err(|e| e.to_string())?);
            }
        }
        Ok(out)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn upsert_host_environment(
        &self,
        id: &str,
        name: &str,
        transport: &str,
        endpoint: &str,
        trust_scope: &str,
        status: &str,
        preference: i64,
    ) -> Result<(), String> {
        let now = now_secs();
        self.conn()
            .execute(
                "INSERT INTO host_environment(id,name,transport,endpoint,trust_scope,status,preference,created_at,updated_at)
                 VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?8)
                 ON CONFLICT(id) DO UPDATE SET
                   name=excluded.name, transport=excluded.transport, endpoint=excluded.endpoint,
                   trust_scope=excluded.trust_scope, status=excluded.status,
                   preference=excluded.preference, updated_at=excluded.updated_at",
                params![id, name, transport, endpoint, trust_scope, status, preference, now],
            )
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn list_host_environments(&self) -> Result<Value, String> {
        let mut stmt = self
            .conn()
            .prepare(
                "SELECT id,name,transport,endpoint,trust_scope,status,preference,updated_at
                 FROM host_environment ORDER BY preference ASC, name ASC",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |r| {
                Ok(json!({
                    "id": r.get::<_, String>(0)?,
                    "name": r.get::<_, String>(1)?,
                    "transport": r.get::<_, String>(2)?,
                    "endpoint": r.get::<_, String>(3)?,
                    "trust_scope": r.get::<_, String>(4)?,
                    "status": r.get::<_, String>(5)?,
                    "preference": r.get::<_, i64>(6)?,
                    "updated_at": r.get::<_, i64>(7)?,
                }))
            })
            .map_err(|e| e.to_string())?
            .collect::<Result<Vec<_>, _>>()
            .map_err(|e| e.to_string())?;
        Ok(json!(rows))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn host_foundation_lifecycle_reconnect_approval_cancel_and_auth() {
        let dir = std::env::temp_dir().join(format!("mars-host-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let db_path = dir.join("host.db");

        // 1. Version negotiation rejects unsupported versions clearly.
        assert!(negotiate_version(1).is_ok());
        assert!(negotiate_version(0).is_err());
        assert!(negotiate_version(99).is_err());

        {
            let mut store = Store::open(&db_path).unwrap();
            store
                .create("proj-a", "thread-1", "Foundation Test")
                .unwrap();

            // 2. Host-side client auth: owner, operator (scoped), guest (read-only), revocation.
            store
                .register_host_client(
                    "c-owner",
                    "MacBook",
                    ClientRole::Owner,
                    "tok-owner-1234567890",
                    "*",
                )
                .unwrap();
            store
                .register_host_client(
                    "c-guest",
                    "Guest Web",
                    ClientRole::Guest,
                    "tok-guest-1234567890",
                    "proj-a",
                )
                .unwrap();
            assert!(store
                .authorize_host_client("tok-owner-1234567890", true, Some("proj-a"))
                .is_ok());
            assert!(store
                .authorize_host_client("tok-guest-1234567890", false, Some("proj-a"))
                .is_ok());
            assert!(store
                .authorize_host_client("tok-guest-1234567890", true, Some("proj-a"))
                .is_err());
            assert!(store
                .authorize_host_client("tok-guest-1234567890", false, Some("proj-b"))
                .is_err());

            // 3. Idempotent durable operation + event stream + disconnect/reconnect + approval.
            let (created, op1) = store
                .begin_or_lookup_operation(
                    "req-1",
                    "chat",
                    "proj-a",
                    "thread-1",
                    "local",
                    &json!({"prompt": "hi"}),
                )
                .unwrap();
            assert!(created);
            assert_eq!(op1["state"], "running");
            let (created_again, _) = store
                .begin_or_lookup_operation(
                    "req-1",
                    "chat",
                    "proj-a",
                    "thread-1",
                    "local",
                    &json!({"prompt": "hi"}),
                )
                .unwrap();
            assert!(!created_again);

            let seq1 = store
                .append_host_event(
                    "req-1",
                    "proj-a",
                    "thread-1",
                    "delta",
                    &json!({"text": "Hello "}),
                )
                .unwrap();
            store
                .update_operation_state("req-1", "awaiting_approval", Some("Hello "), None, None)
                .unwrap();
            let seq2 = store
                .append_host_event(
                    "req-1",
                    "proj-a",
                    "thread-1",
                    "approval_requested",
                    &json!({"call_id": "call-1"}),
                )
                .unwrap();

            // Reconnect client replays only events after seq1.
            let replay = store
                .host_events_since("proj-a", Some("thread-1"), seq1, 50)
                .unwrap();
            assert_eq!(replay.len(), 1);
            assert_eq!(replay[0]["seq"], seq2);
            assert_eq!(replay[0]["kind"], "approval_requested");

            // Answer approval and complete turn 1.
            store
                .append_host_event(
                    "req-1",
                    "proj-a",
                    "thread-1",
                    "approval_answered",
                    &json!({"call_id": "call-1", "allow": true}),
                )
                .unwrap();
            store
                .update_operation_state(
                    "req-1",
                    "completed",
                    Some("Hello world"),
                    Some(&json!({"ok": true})),
                    None,
                )
                .unwrap();

            // Start turn 2 and cancel via centralized cancellation registry.
            let cancel_flag = CancellationRegistry::global().register("req-2", "c-owner");
            store
                .begin_or_lookup_operation(
                    "req-2",
                    "chat",
                    "proj-a",
                    "thread-1",
                    "local",
                    &json!({"prompt": "long"}),
                )
                .unwrap();
            store
                .update_operation_state("req-2", "cancelled", None, None, Some("User stopped"))
                .unwrap();
            assert!(cancel_flag.load(Ordering::Acquire));
            CancellationRegistry::global().unregister("req-2");

            // Revoke guest client.
            assert!(store.revoke_host_client("c-guest").unwrap());
            assert!(store
                .authorize_host_client("tok-guest-1234567890", false, Some("proj-a"))
                .is_err());
        }

        // 4. Reopen after restart and confirm durable agreement.
        let reopened = Store::open(&db_path).unwrap();
        let op1 = reopened.get_operation("req-1").unwrap().unwrap();
        assert_eq!(op1["state"], "completed");
        assert_eq!(op1["partial_output"], "Hello world");
        let op2 = reopened.get_operation("req-2").unwrap().unwrap();
        assert_eq!(op2["state"], "cancelled");
        let events = reopened
            .host_events_since("proj-a", Some("thread-1"), 0, 50)
            .unwrap();
        assert_eq!(events.len(), 3);

        let _ = fs::remove_dir_all(&dir);
    }
}
