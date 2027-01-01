//! Live loopback Remote Companion & Host HTTP server with one-time pairing-code
//! exchange, 5-attempt lockout, DPoP replay tracking, role-scoped client auth
//! (owner/operator/guest + revocation), durable idempotent runs, event replay,
//! approvals, cancellation, and embedded original Mars Web Companion UI.

use crate::host::{negotiate_version, ClientRole, HOST_PROTOCOL_VERSION};
use crate::remote::{dpop_replay_key, normalize_pairing_code};
use crate::store::Store;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

const COMPANION_HTML: &str = include_str!("../web/companion/index.html");
const COMPANION_MANIFEST: &str = include_str!("../web/companion/manifest.json");

struct HostState {
    expected_code: String,
    failed_attempts: u32,
    used_replays: HashSet<String>,
    db_path: PathBuf,
    // In-memory fast lookup mirrored with SQLite `host_client`
    clients: HashMap<String, (String, ClientRole, String, bool)>, // token -> (id, role, scopes, revoked)
}

impl HostState {
    fn open_store(&self) -> Result<Store, String> {
        Store::open(&self.db_path).map_err(|e| e.to_string())
    }
}

/// Start the loopback Remote Companion server for LAN/Tailscale/Cloudflare/SSH pairing.
pub fn serve(port: u16, pairing_code: &str) -> Result<(), String> {
    if port < 1024 {
        return Err("Remote companion port must be >= 1024.".into());
    }
    let db_path = std::env::temp_dir().join(format!("mars-remote-host-{port}.db"));
    serve_with_db(port, pairing_code, db_path)
}

/// Start the loopback Remote Companion server backed by a specific SQLite store.
pub fn serve_with_db(port: u16, pairing_code: &str, db_path: PathBuf) -> Result<(), String> {
    let normalized =
        normalize_pairing_code(pairing_code).ok_or("Invalid 8-character pairing code.")?;
    let _ = Store::open(&db_path).map_err(|e| e.to_string())?;
    let state = Arc::new(Mutex::new(HostState {
        expected_code: normalized,
        failed_attempts: 0,
        used_replays: HashSet::new(),
        db_path,
        clients: HashMap::new(),
    }));
    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .map_err(|_| "Cannot start remote companion runtime.")?;
    rt.block_on(async move {
        let listener = TcpListener::bind(("127.0.0.1", port))
            .await
            .map_err(|_| format!("Cannot bind 127.0.0.1:{port}"))?;
        eprintln!(
            "{}",
            json!({
                "status": "listening",
                "url": format!("http://127.0.0.1:{port}"),
                "protocol_version": HOST_PROTOCOL_VERSION,
                "pairing": "active"
            })
        );
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                continue;
            };
            let st = Arc::clone(&state);
            tokio::spawn(async move {
                let _ = handle_client(stream, st).await;
            });
        }
    })
}

fn extract_header<'a>(req: &'a str, name: &str) -> Option<&'a str> {
    let lower = name.to_ascii_lowercase();
    for line in req.lines().skip(1) {
        if line.is_empty() {
            break;
        }
        if let Some((k, v)) = line.split_once(':') {
            if k.trim().to_ascii_lowercase() == lower {
                return Some(v.trim());
            }
        }
    }
    None
}

fn parse_query(path: &str) -> (&str, HashMap<String, String>) {
    let Some((base, q)) = path.split_once('?') else {
        return (path, HashMap::new());
    };
    let mut map = HashMap::new();
    for pair in q.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            map.insert(k.to_owned(), v.to_owned());
        }
    }
    (base, map)
}

fn auth_check(
    state: &HostState,
    token: Option<&str>,
    require_mutate: bool,
    project: Option<&str>,
) -> Result<(String, ClientRole), (u16, Value)> {
    let Some(tok) = token else {
        return Err((401, json!({"error": "Missing bearer token."})));
    };
    let Some((id, role, scopes, revoked)) = state.clients.get(tok) else {
        return Err((401, json!({"error": "Unauthorized client token."})));
    };
    if *revoked {
        return Err((401, json!({"error": "Client access has been revoked."})));
    }
    if require_mutate && !role.can_mutate() {
        return Err((
            403,
            json!({"error": "Read-only guest client cannot perform mutating actions."}),
        ));
    }
    if let Some(proj) = project {
        if scopes != "*" && !scopes.split(',').any(|s| s.trim() == proj) {
            return Err((
                403,
                json!({"error": "Client is not authorized for this project scope."}),
            ));
        }
    }
    Ok((id.clone(), *role))
}

async fn handle_client(mut stream: TcpStream, state: Arc<Mutex<HostState>>) -> std::io::Result<()> {
    let mut buf = vec![0u8; 16384];
    let n = stream.read(&mut buf).await?;
    if n == 0 {
        return Ok(());
    }
    let req = String::from_utf8_lossy(&buf[..n]);
    let first = req.lines().next().unwrap_or("");
    let mut parts = first.split_whitespace();
    let method = parts.next().unwrap_or("");
    let raw_path = parts.next().unwrap_or("");
    let (path, query) = parse_query(raw_path);
    let body = req.split_once("\r\n\r\n").map(|(_, b)| b).unwrap_or("");

    if method == "GET" && path == "/" {
        let head = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            COMPANION_HTML.len()
        );
        stream.write_all(head.as_bytes()).await?;
        stream.write_all(COMPANION_HTML.as_bytes()).await?;
        return Ok(());
    }
    if method == "GET" && path == "/manifest.json" {
        let head = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/manifest+json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            COMPANION_MANIFEST.len()
        );
        stream.write_all(head.as_bytes()).await?;
        stream.write_all(COMPANION_MANIFEST.as_bytes()).await?;
        return Ok(());
    }

    if let Some(proto_hdr) = extract_header(&req, "x-mars-protocol") {
        if let Ok(v) = proto_hdr.parse::<u32>() {
            if let Err(msg) = negotiate_version(v) {
                return send_json(&mut stream, 426, &json!({"error": msg})).await;
            }
        }
    }

    let bearer = extract_header(&req, "authorization")
        .and_then(|h| h.strip_prefix("Bearer "))
        .map(str::trim);

    let (code, payload) = dispatch_api(method, path, &query, body, bearer, &state);
    send_json(&mut stream, code, &payload).await
}

fn dispatch_api(
    method: &str,
    path: &str,
    query: &HashMap<String, String>,
    body: &str,
    bearer: Option<&str>,
    state: &Arc<Mutex<HostState>>,
) -> (u16, Value) {
    match (method, path) {
        ("GET", "/health") => (
            200,
            json!({"status": "ok", "service": "mars-remote", "protocol_version": HOST_PROTOCOL_VERSION}),
        ),
        ("GET", "/v1/host/info") => (
            200,
            json!({"protocol_version": HOST_PROTOCOL_VERSION, "capabilities": ["projects", "runs", "events", "approvals", "cancel", "revoke"]}),
        ),
        ("POST", "/pair") => {
            let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
            let supplied = parsed["code"].as_str().unwrap_or("");
            let thumbprint = parsed["thumbprint"].as_str().unwrap_or("device");
            let jti = parsed["jti"].as_str().unwrap_or("pair-1");
            let role = parsed["role"]
                .as_str()
                .and_then(ClientRole::parse)
                .unwrap_or(ClientRole::Operator);
            let scopes = parsed["scopes"].as_str().unwrap_or("*").to_owned();
            let mut guard = state.lock().unwrap_or_else(|e| e.into_inner());
            if guard.failed_attempts >= 5 {
                return (
                    429,
                    json!({"error": "Pairing locked after 5 failed attempts."}),
                );
            }
            if normalize_pairing_code(supplied).as_deref() != Some(guard.expected_code.as_str()) {
                guard.failed_attempts += 1;
                return (401, json!({"error": "Invalid pairing code."}));
            }
            let replay = dpop_replay_key(thumbprint, jti).unwrap_or_default();
            if !replay.is_empty() && !guard.used_replays.insert(replay) {
                return (409, json!({"error": "Replayed DPoP proof rejected."}));
            }
            let token = dpop_replay_key(&format!("{}:{jti}", guard.expected_code), thumbprint)
                .unwrap_or_default();
            let client_id = format!("client-{}", &token[..12]);
            guard.clients.insert(
                token.clone(),
                (client_id.clone(), role, scopes.clone(), false),
            );
            if let Ok(store) = guard.open_store() {
                let _ = store.register_host_client(&client_id, thumbprint, role, &token, &scopes);
            }
            (
                200,
                json!({"paired": true, "client_id": client_id, "role": role.as_str(), "token": token, "ttl_seconds": 3600}),
            )
        }
        ("GET", "/status") => {
            let guard = state.lock().unwrap_or_else(|e| e.into_inner());
            (
                200,
                json!({"paired": !guard.clients.is_empty(), "clients": guard.clients.len(), "failed_attempts": guard.failed_attempts}),
            )
        }
        ("POST", "/v1/host/runs") => {
            let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
            let req_id = parsed["request_id"].as_str().unwrap_or("");
            let proj = parsed["project_id"].as_str().unwrap_or("default");
            let sess = parsed["session_id"].as_str().unwrap_or("default");
            let prompt = parsed["prompt"].as_str().unwrap_or("");
            let guard = state.lock().unwrap_or_else(|e| e.into_inner());
            if let Err(e) = auth_check(&guard, bearer, true, Some(proj)) {
                return e;
            }
            let Ok(store) = guard.open_store() else {
                return (500, json!({"error": "Host storage unavailable."}));
            };
            match store.begin_or_lookup_operation(req_id, "marsian", proj, sess, "local", &parsed) {
                Ok((created, op)) => {
                    if created {
                        let _ = store.append_host_event(
                            req_id,
                            proj,
                            sess,
                            "run_started",
                            &json!({"prompt": prompt}),
                        );
                    }
                    (200, json!({"created": created, "operation": op}))
                }
                Err(e) => (400, json!({"error": e})),
            }
        }
        ("GET", "/v1/host/events") => {
            let proj = query
                .get("project")
                .map(String::as_str)
                .unwrap_or("default");
            let sess = query.get("session").map(String::as_str);
            let since = query
                .get("since")
                .and_then(|s| s.parse::<i64>().ok())
                .unwrap_or(0);
            let guard = state.lock().unwrap_or_else(|e| e.into_inner());
            if let Err(e) = auth_check(&guard, bearer, false, Some(proj)) {
                return e;
            }
            let Ok(store) = guard.open_store() else {
                return (500, json!({"error": "Host storage unavailable."}));
            };
            match store.host_events_since(proj, sess, since, 200) {
                Ok(events) => (200, json!({"events": events})),
                Err(e) => (500, json!({"error": e})),
            }
        }
        ("POST", "/v1/host/approvals") => {
            let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
            let req_id = parsed["request_id"].as_str().unwrap_or("");
            let call_id = parsed["call_id"].as_str().unwrap_or("");
            let allow = parsed["allow"].as_bool().unwrap_or(false);
            let guard = state.lock().unwrap_or_else(|e| e.into_inner());
            if let Err(e) = auth_check(&guard, bearer, true, None) {
                return e;
            }
            let Ok(store) = guard.open_store() else {
                return (500, json!({"error": "Host storage unavailable."}));
            };
            let Ok(Some(op)) = store.get_operation(req_id) else {
                return (404, json!({"error": "Operation not found."}));
            };
            let proj = op["project_id"].as_str().unwrap_or("default");
            let sess = op["session_id"].as_str().unwrap_or("default");
            let _ = store.append_host_event(
                req_id,
                proj,
                sess,
                "approval_answered",
                &json!({"call_id": call_id, "allow": allow}),
            );
            (200, json!({"ok": true, "call_id": call_id, "allow": allow}))
        }
        ("POST", "/v1/host/cancel") => {
            let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
            let req_id = parsed["request_id"].as_str().unwrap_or("");
            let guard = state.lock().unwrap_or_else(|e| e.into_inner());
            if let Err(e) = auth_check(&guard, bearer, true, None) {
                return e;
            }
            let Ok(store) = guard.open_store() else {
                return (500, json!({"error": "Host storage unavailable."}));
            };
            match store.update_operation_state(
                req_id,
                "cancelled",
                None,
                None,
                Some("Cancelled by remote client"),
            ) {
                Ok(()) => (200, json!({"cancelled": true, "request_id": req_id})),
                Err(e) => (400, json!({"error": e})),
            }
        }
        ("POST", "/v1/host/clients/revoke") => {
            let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
            let target_id = parsed["client_id"].as_str().unwrap_or("");
            let mut guard = state.lock().unwrap_or_else(|e| e.into_inner());
            if let Err(e) = auth_check(&guard, bearer, true, None) {
                return e;
            }
            let mut found = false;
            for entry in guard.clients.values_mut() {
                if entry.0 == target_id {
                    entry.3 = true;
                    found = true;
                }
            }
            if let Ok(store) = guard.open_store() {
                let _ = store.revoke_host_client(target_id);
            }
            (200, json!({"revoked": found, "client_id": target_id}))
        }
        _ => (404, json!({"error": "Not found"})),
    }
}

async fn send_json(stream: &mut TcpStream, code: u16, payload: &Value) -> std::io::Result<()> {
    let bytes = serde_json::to_vec(payload).unwrap_or_else(|_| b"{}".to_vec());
    let head = format!(
        "HTTP/1.1 {code} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        bytes.len()
    );
    stream.write_all(head.as_bytes()).await?;
    stream.write_all(&bytes).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remote_host_two_clients_guest_readonly_revocation_and_reconnect() {
        let db = std::env::temp_dir().join(format!("mars-remoted-test-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&db);
        let _ = Store::open(&db).unwrap();
        let state = Arc::new(Mutex::new(HostState {
            expected_code: "ABCD-EFGH".into(),
            failed_attempts: 0,
            used_replays: HashSet::new(),
            db_path: db.clone(),
            clients: HashMap::new(),
        }));
        let empty_q = HashMap::new();

        // 1. Pair operator and read-only guest.
        let (c1, op_pair) = dispatch_api(
            "POST",
            "/pair",
            &empty_q,
            r#"{"code":"ABCD-EFGH","role":"operator","thumbprint":"mac-op","jti":"j1"}"#,
            None,
            &state,
        );
        assert_eq!(c1, 200);
        let op_tok = op_pair["token"].as_str().unwrap().to_owned();

        let (c2, guest_pair) = dispatch_api(
            "POST",
            "/pair",
            &empty_q,
            r#"{"code":"ABCD-EFGH","role":"guest","scopes":"proj-1","thumbprint":"web-guest","jti":"j2"}"#,
            None,
            &state,
        );
        assert_eq!(c2, 200);
        let guest_tok = guest_pair["token"].as_str().unwrap().to_owned();
        let guest_id = guest_pair["client_id"].as_str().unwrap().to_owned();

        // 2. Guest cannot launch a run (403), operator can (200) and repeat is idempotent.
        let run_body =
            r#"{"request_id":"req-a1","project_id":"proj-1","session_id":"s1","prompt":"hello"}"#;
        let (gc, _) = dispatch_api(
            "POST",
            "/v1/host/runs",
            &empty_q,
            run_body,
            Some(&guest_tok),
            &state,
        );
        assert_eq!(gc, 403);

        let (oc, run1) = dispatch_api(
            "POST",
            "/v1/host/runs",
            &empty_q,
            run_body,
            Some(&op_tok),
            &state,
        );
        assert_eq!(oc, 200);
        assert_eq!(run1["created"], true);
        let (oc2, run2) = dispatch_api(
            "POST",
            "/v1/host/runs",
            &empty_q,
            run_body,
            Some(&op_tok),
            &state,
        );
        assert_eq!(oc2, 200);
        assert_eq!(run2["created"], false);

        // 3. Guest can read proj-1 events, blocked from proj-2.
        let mut q1 = HashMap::new();
        q1.insert("project".into(), "proj-1".into());
        q1.insert("session".into(), "s1".into());
        let (ec, evs) = dispatch_api("GET", "/v1/host/events", &q1, "", Some(&guest_tok), &state);
        assert_eq!(ec, 200);
        assert_eq!(evs["events"].as_array().unwrap().len(), 1);

        let mut q2 = HashMap::new();
        q2.insert("project".into(), "proj-2".into());
        let (ec2, _) = dispatch_api("GET", "/v1/host/events", &q2, "", Some(&guest_tok), &state);
        assert_eq!(ec2, 403);

        // 4. Operator approves and cancels; revoking guest blocks further reads (401).
        let (ac, _) = dispatch_api(
            "POST",
            "/v1/host/approvals",
            &empty_q,
            r#"{"request_id":"req-a1","call_id":"call-9","allow":true}"#,
            Some(&op_tok),
            &state,
        );
        assert_eq!(ac, 200);
        let (cc, _) = dispatch_api(
            "POST",
            "/v1/host/cancel",
            &empty_q,
            r#"{"request_id":"req-a1"}"#,
            Some(&op_tok),
            &state,
        );
        assert_eq!(cc, 200);
        let (rc, _) = dispatch_api(
            "POST",
            "/v1/host/clients/revoke",
            &empty_q,
            &json!({"client_id": guest_id}).to_string(),
            Some(&op_tok),
            &state,
        );
        assert_eq!(rc, 200);
        let (ec3, _) = dispatch_api("GET", "/v1/host/events", &q1, "", Some(&guest_tok), &state);
        assert_eq!(ec3, 401);

        let _ = std::fs::remove_file(&db);
    }
}
