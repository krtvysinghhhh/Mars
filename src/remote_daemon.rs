//! Gate 1 Remote Host & Companion HTTP Server.
//!
//! Uses a bounded multi-read HTTP/1.1 parser (handling segmented headers/bodies
//! and timeouts), backs remote sessions with the real Mars encrypted vault
//! (`Store::unlock`), issues role/scope pairing grants strictly from the host,
//! enforces expiry & revocation, binds `request_id` idempotency + conflict checks,
//! runs real owned workers with conversation history, live approval channels, and
//! cooperative cancellation, reconciles interrupted work on restart, and serves
//! the original Mars Web Companion.

use crate::host::{negotiate_version, CancellationRegistry, ClientRole, HOST_PROTOCOL_VERSION};
use crate::remote::{dpop_replay_key, normalize_pairing_code};
use crate::store::vault::Key;
use crate::store::Store;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

const COMPANION_HTML: &str = include_str!("../web/companion/index.html");
const COMPANION_MANIFEST: &str = include_str!("../web/companion/manifest.json");
const PAIRING_TTL_SECS: i64 = 900;
const TOKEN_TTL_SECS: i64 = 3600;
const MAX_HEADER_BYTES: usize = 16 * 1024;
const MAX_BODY_BYTES: usize = 256 * 1024;
const READ_TIMEOUT: Duration = Duration::from_secs(5);

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn payload_hash(owner: &str, project: &str, session: &str, prompt: &str) -> String {
    let mut h = Sha256::new();
    h.update(owner.as_bytes());
    h.update(b"\0");
    h.update(project.as_bytes());
    h.update(b"\0");
    h.update(session.as_bytes());
    h.update(b"\0");
    h.update(prompt.as_bytes());
    format!("{:x}", h.finalize())
}

#[derive(Clone, Debug)]
pub struct PairingGrant {
    pub code: String,
    pub role: ClientRole,
    pub scopes: String,
    pub expires_at: i64,
}

impl PairingGrant {
    pub fn new(code: &str, role: ClientRole, scopes: &str, ttl_secs: i64) -> Result<Self, String> {
        let normalized = normalize_pairing_code(code).ok_or("Invalid 8-character pairing code.")?;
        Ok(Self {
            code: normalized,
            role,
            scopes: scopes.to_owned(),
            expires_at: now_secs() + ttl_secs.clamp(60, 3600),
        })
    }
}

#[derive(Clone)]
pub struct VaultTarget {
    pub path: PathBuf,
    pub key: Option<Key>,
}

impl VaultTarget {
    pub fn open(&self) -> Result<Store, String> {
        match &self.key {
            Some(k) => Store::unlock(&self.path, k)
                .map_err(|_| "Encrypted vault locked or invalid.".into()),
            None => Store::open(&self.path).map_err(|e| e.to_string()),
        }
    }
}

pub type RunExecutor = Arc<dyn Fn(RunContext) -> Result<String, String> + Send + Sync + 'static>;

pub struct RunContext {
    pub request_id: String,
    pub project_id: String,
    pub session_id: String,
    pub prompt: String,
    pub history: Vec<(String, String)>,
    pub cancel: Arc<AtomicBool>,
    pub vault: VaultTarget,
    pending_approvals: Arc<Mutex<HashMap<String, PendingCall>>>,
}

impl RunContext {
    pub fn emit_delta(&self, text: &str) {
        if let Ok(store) = self.vault.open() {
            let mut partial = store
                .get_operation(&self.request_id)
                .ok()
                .flatten()
                .and_then(|o| o["partial_output"].as_str().map(str::to_owned))
                .unwrap_or_default();
            partial.push_str(text);
            let _ = store.update_operation_state(
                &self.request_id,
                "running",
                Some(&partial),
                None,
                None,
            );
            let _ = store.append_host_event(
                &self.request_id,
                &self.project_id,
                &self.session_id,
                "delta",
                &json!({"text": text}),
            );
        }
    }

    pub fn request_approval(&self, call_id: &str, summary: &str) -> Result<bool, String> {
        let (tx, rx) = mpsc::channel::<bool>();
        {
            let mut map = self
                .pending_approvals
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            map.insert(
                call_id.to_owned(),
                PendingCall {
                    request_id: self.request_id.clone(),
                    project_id: self.project_id.clone(),
                    session_id: self.session_id.clone(),
                    tx,
                },
            );
        }
        if let Ok(store) = self.vault.open() {
            let _ = store.update_operation_state(
                &self.request_id,
                "awaiting_approval",
                None,
                None,
                None,
            );
            let _ = store.append_host_event(
                &self.request_id,
                &self.project_id,
                &self.session_id,
                "approval_requested",
                &json!({"call_id": call_id, "summary": summary}),
            );
        }
        loop {
            if self.cancel.load(Ordering::Acquire) {
                let mut map = self
                    .pending_approvals
                    .lock()
                    .unwrap_or_else(|e| e.into_inner());
                map.remove(call_id);
                return Err("Cancelled while awaiting approval.".into());
            }
            match rx.recv_timeout(Duration::from_millis(25)) {
                Ok(decision) => return Ok(decision),
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
                Err(mpsc::RecvTimeoutError::Disconnected) => {
                    return Err("Approval channel closed.".into());
                }
            }
        }
    }
}

struct PendingCall {
    request_id: String,
    project_id: String,
    session_id: String,
    tx: mpsc::Sender<bool>,
}

struct ClientRecord {
    id: String,
    role: ClientRole,
    scopes: String,
    revoked: bool,
    expires_at: i64,
}

struct HostState {
    grants: HashMap<String, PairingGrant>,
    failed_attempts: u32,
    used_replays: HashSet<String>,
    vault: VaultTarget,
    clients: HashMap<String, ClientRecord>,
    pending_approvals: Arc<Mutex<HashMap<String, PendingCall>>>,
    executor: RunExecutor,
}

/// Default production Marsian executor: runs local GGUF inference with the actual
/// encrypted-vault conversation history and emits incremental streamed deltas.
pub fn default_executor() -> RunExecutor {
    Arc::new(|ctx: RunContext| {
        if let (Ok(bin), Ok(model), Ok(ram)) = (
            std::env::var("MARS_LLAMA"),
            std::env::var("MARS_GGUF"),
            std::env::var("MARS_RAM")
                .and_then(|v| v.parse::<u64>().map_err(|_| std::env::VarError::NotPresent)),
        ) {
            let reply = crate::local::chat(
                bin.as_ref(),
                model.as_ref(),
                ram,
                &ctx.prompt,
                &ctx.history,
                &ctx.cancel,
            )
            .map_err(|_| "Local Marsian worker failed or was cancelled.".to_string())?;
            for chunk in reply.as_bytes().chunks(24) {
                if ctx.cancel.load(Ordering::Acquire) {
                    return Err("Cancelled during output streaming.".into());
                }
                ctx.emit_delta(&String::from_utf8_lossy(chunk));
            }
            return Ok(reply);
        }
        Err("No local GGUF runtime configured for headless remote execution (set MARS_LLAMA, MARS_GGUF, MARS_RAM).".into())
    })
}

pub fn reconcile_on_startup(vault: &VaultTarget) -> Result<usize, String> {
    let store = vault.open()?;
    let mut stmt = store
        .conn()
        .prepare(
            "SELECT request_id, project_id, session_id FROM host_operation WHERE state='running'",
        )
        .map_err(|e| e.to_string())?;
    let rows: Vec<(String, String, String)> = stmt
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .map_err(|e| e.to_string())?
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())?;
    let count = rows.len();
    for (req_id, proj, sess) in rows {
        let _ = store.update_operation_state(
            &req_id,
            "failed",
            None,
            None,
            Some("Host restarted while run was active. Partial reply preserved for review."),
        );
        let _ = store.append_host_event(
            &req_id,
            &proj,
            &sess,
            "run_interrupted",
            &json!({"reason": "host_restart"}),
        );
    }
    Ok(count)
}

pub fn serve_vault(
    port: u16,
    pairing_code: &str,
    vault: VaultTarget,
    executor: RunExecutor,
) -> Result<(), String> {
    if port < 1024 {
        return Err("Remote companion port must be >= 1024.".into());
    }
    if vault.key.is_none() {
        return Err(
            "Production remote host requires an authenticated encrypted vault (--vault).".into(),
        );
    }
    let grant = PairingGrant::new(pairing_code, ClientRole::Operator, "*", PAIRING_TTL_SECS)?;
    let mut grants = HashMap::new();
    grants.insert(grant.code.clone(), grant);
    reconcile_on_startup(&vault)?;
    let state = Arc::new(Mutex::new(HostState {
        grants,
        failed_attempts: 0,
        used_replays: HashSet::new(),
        vault,
        clients: HashMap::new(),
        pending_approvals: Arc::new(Mutex::new(HashMap::new())),
        executor,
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

pub fn spawn_loopback_with_grants(
    grant_list: Vec<PairingGrant>,
    vault: VaultTarget,
    executor: RunExecutor,
) -> Result<(u16, Arc<AtomicBool>), String> {
    reconcile_on_startup(&vault)?;
    let std_listener = std::net::TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
    let port = std_listener.local_addr().map_err(|e| e.to_string())?.port();
    std_listener
        .set_nonblocking(true)
        .map_err(|e| e.to_string())?;

    let mut grants = HashMap::new();
    for g in grant_list {
        grants.insert(g.code.clone(), g);
    }
    let state = Arc::new(Mutex::new(HostState {
        grants,
        failed_attempts: 0,
        used_replays: HashSet::new(),
        vault,
        clients: HashMap::new(),
        pending_approvals: Arc::new(Mutex::new(HashMap::new())),
        executor,
    }));
    let shutdown = Arc::new(AtomicBool::new(false));
    let stop_flag = Arc::clone(&shutdown);

    std::thread::spawn(move || {
        let Ok(rt) = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
        else {
            return;
        };
        rt.block_on(async move {
            let Ok(listener) = TcpListener::from_std(std_listener) else {
                return;
            };
            while !stop_flag.load(Ordering::Acquire) {
                match tokio::time::timeout(Duration::from_millis(40), listener.accept()).await {
                    Ok(Ok((stream, _))) => {
                        let st = Arc::clone(&state);
                        tokio::spawn(async move {
                            let _ = handle_client(stream, st).await;
                        });
                    }
                    _ => continue,
                }
            }
        });
    });
    Ok((port, shutdown))
}

/// Unencrypted remote startup is closed in production: callers must unlock a vault.
pub fn serve(_port: u16, _pairing_code: &str) -> Result<(), String> {
    Err("Unencrypted remote host startup is disabled. Use `mars-core --vault remote-serve-vault <vault.mars> <port> <code>`.".into())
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
) -> Result<(String, ClientRole, String), (u16, Value)> {
    let Some(tok) = token else {
        return Err((401, json!({"error": "Missing bearer token."})));
    };
    let Some(rec) = state.clients.get(tok) else {
        return Err((401, json!({"error": "Unauthorized client token."})));
    };
    if rec.revoked {
        return Err((401, json!({"error": "Client access has been revoked."})));
    }
    if now_secs() > rec.expires_at {
        return Err((
            401,
            json!({"error": "Client session token has expired. Pair again."}),
        ));
    }
    if require_mutate && !rec.role.can_mutate() {
        return Err((
            403,
            json!({"error": "Read-only guest client cannot perform mutating actions."}),
        ));
    }
    if let Some(proj) = project {
        if rec.scopes != "*" && !rec.scopes.split(',').any(|s| s.trim() == proj) {
            return Err((
                403,
                json!({"error": "Client is not authorized for this project scope."}),
            ));
        }
    }
    Ok((rec.id.clone(), rec.role, rec.scopes.clone()))
}

fn reason_phrase(code: u16) -> &'static str {
    match code {
        200 => "OK",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        409 => "Conflict",
        410 => "Gone",
        413 => "Payload Too Large",
        426 => "Upgrade Required",
        429 => "Too Many Requests",
        503 => "Service Unavailable",
        _ => "Internal Server Error",
    }
}

async fn read_http_request(
    stream: &mut TcpStream,
) -> Result<Option<(String, Vec<u8>)>, (u16, String)> {
    let mut raw = Vec::with_capacity(4096);
    let mut chunk = [0u8; 4096];
    let header_end = loop {
        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos;
        }
        if raw.len() >= MAX_HEADER_BYTES {
            return Err((413, "HTTP headers exceed 16 KiB limit.".into()));
        }
        let n = match tokio::time::timeout(READ_TIMEOUT, stream.read(&mut chunk)).await {
            Ok(Ok(n)) => n,
            Ok(Err(_)) => return Ok(None),
            Err(_) => return Err((400, "Timed out reading HTTP headers.".into())),
        };
        if n == 0 {
            return Ok(None);
        }
        raw.extend_from_slice(&chunk[..n]);
    };

    let head_str = String::from_utf8_lossy(&raw[..header_end]).into_owned();
    let content_length = match extract_header(&head_str, "content-length") {
        Some(val) => {
            let parsed = val
                .parse::<usize>()
                .map_err(|_| (400, "Invalid Content-Length header.".to_string()))?;
            if parsed > MAX_BODY_BYTES {
                return Err((413, "Request body exceeds 256 KiB limit.".into()));
            }
            parsed
        }
        None => 0,
    };

    let body_start = header_end + 4;
    let mut body = raw[body_start..].to_vec();
    while body.len() < content_length {
        let need = (content_length - body.len()).min(chunk.len());
        let n = match tokio::time::timeout(READ_TIMEOUT, stream.read(&mut chunk[..need])).await {
            Ok(Ok(0)) => {
                return Err((
                    400,
                    "Connection closed before complete request body.".into(),
                ))
            }
            Ok(Ok(n)) => n,
            Ok(Err(_)) => return Err((400, "I/O error reading request body.".into())),
            Err(_) => return Err((400, "Timed out reading request body.".into())),
        };
        body.extend_from_slice(&chunk[..n]);
    }
    body.truncate(content_length);
    Ok(Some((head_str, body)))
}

async fn handle_client(mut stream: TcpStream, state: Arc<Mutex<HostState>>) -> std::io::Result<()> {
    let (req, body_bytes) = match read_http_request(&mut stream).await {
        Ok(Some(v)) => v,
        Ok(None) => return Ok(()),
        Err((code, msg)) => return send_json(&mut stream, code, &json!({"error": msg})).await,
    };
    let first = req.lines().next().unwrap_or("");
    let mut parts = first.split_whitespace();
    let method = parts.next().unwrap_or("");
    let raw_path = parts.next().unwrap_or("");
    let (path, query) = parse_query(raw_path);
    let body = String::from_utf8_lossy(&body_bytes);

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

    let (code, payload) = dispatch_api(method, path, &query, &body, bearer, &state);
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
            json!({"protocol_version": HOST_PROTOCOL_VERSION, "capabilities": ["projects", "threads", "transcript", "runs", "events", "approvals", "cancel", "revoke"]}),
        ),
        ("POST", "/pair") => handle_pair(body, state),
        ("GET", "/v1/host/projects") => handle_projects(bearer, state),
        ("GET", "/v1/host/threads") => handle_threads(query, bearer, state),
        ("GET", "/v1/host/transcript") => handle_transcript(query, bearer, state),
        ("POST", "/v1/host/runs") => handle_start_run(body, bearer, state),
        ("GET", "/v1/host/events") => handle_events(query, bearer, state),
        ("POST", "/v1/host/approvals") => handle_approval(body, bearer, state),
        ("POST", "/v1/host/cancel") => handle_cancel(body, bearer, state),
        ("POST", "/v1/host/clients/revoke") => handle_revoke(body, bearer, state),
        _ => (404, json!({"error": "Not found"})),
    }
}

fn handle_pair(body: &str, state: &Arc<Mutex<HostState>>) -> (u16, Value) {
    let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let supplied = parsed["code"].as_str().unwrap_or("");
    let thumbprint = parsed["thumbprint"].as_str().unwrap_or("device");
    let jti = parsed["jti"].as_str().unwrap_or("pair-1");
    let mut guard = state.lock().unwrap_or_else(|e| e.into_inner());
    if guard.failed_attempts >= 5 {
        return (
            429,
            json!({"error": "Pairing locked after 5 failed attempts."}),
        );
    }
    let Some(norm) = normalize_pairing_code(supplied) else {
        guard.failed_attempts += 1;
        return (401, json!({"error": "Invalid pairing code."}));
    };
    let Some(grant) = guard.grants.get(&norm).cloned() else {
        guard.failed_attempts += 1;
        return (401, json!({"error": "Invalid pairing code."}));
    };
    if now_secs() > grant.expires_at {
        return (
            410,
            json!({"error": "Pairing code has expired. Generate a new code."}),
        );
    }
    let replay = dpop_replay_key(thumbprint, jti).unwrap_or_default();
    if !replay.is_empty() && !guard.used_replays.insert(replay) {
        return (409, json!({"error": "Replayed DPoP proof rejected."}));
    }
    let role = grant.role;
    let scopes = grant.scopes;
    let token = dpop_replay_key(&format!("{}:{jti}", grant.code), thumbprint).unwrap_or_default();
    let client_id = format!("client-{}", &token[..12]);
    let expires_at = now_secs() + TOKEN_TTL_SECS;
    guard.clients.insert(
        token.clone(),
        ClientRecord {
            id: client_id.clone(),
            role,
            scopes: scopes.clone(),
            revoked: false,
            expires_at,
        },
    );
    if let Ok(store) = guard.vault.open() {
        let _ = store.register_host_client(&client_id, thumbprint, role, &token, &scopes);
    }
    (
        200,
        json!({
            "paired": true,
            "client_id": client_id,
            "role": role.as_str(),
            "scopes": scopes,
            "token": token,
            "expires_at": expires_at,
            "ttl_seconds": TOKEN_TTL_SECS,
        }),
    )
}

fn handle_projects(bearer: Option<&str>, state: &Arc<Mutex<HostState>>) -> (u16, Value) {
    let guard = state.lock().unwrap_or_else(|e| e.into_inner());
    let (_, _, scopes) = match auth_check(&guard, bearer, false, None) {
        Ok(v) => v,
        Err(e) => return e,
    };
    let Ok(store) = guard.vault.open() else {
        return (503, json!({"error": "Encrypted vault unavailable."}));
    };
    let all = store.projects().unwrap_or_default();
    let filtered: Vec<String> = all
        .into_iter()
        .filter(|p| scopes == "*" || scopes.split(',').any(|s| s.trim() == p))
        .collect();
    (200, json!({"projects": filtered}))
}

fn handle_threads(
    query: &HashMap<String, String>,
    bearer: Option<&str>,
    state: &Arc<Mutex<HostState>>,
) -> (u16, Value) {
    let proj = query.get("project").map(String::as_str).unwrap_or("");
    if proj.is_empty() {
        return (400, json!({"error": "Missing project parameter."}));
    }
    let guard = state.lock().unwrap_or_else(|e| e.into_inner());
    if let Err(e) = auth_check(&guard, bearer, false, Some(proj)) {
        return e;
    }
    let Ok(store) = guard.vault.open() else {
        return (503, json!({"error": "Encrypted vault unavailable."}));
    };
    let rows = store.sessions(proj).unwrap_or_default();
    let threads: Vec<Value> = rows
        .into_iter()
        .map(|(id, title, pinned, archived, count)| {
            json!({"id": id, "title": title, "pinned": pinned, "archived": archived, "messages": count})
        })
        .collect();
    (200, json!({"project": proj, "threads": threads}))
}

fn handle_transcript(
    query: &HashMap<String, String>,
    bearer: Option<&str>,
    state: &Arc<Mutex<HostState>>,
) -> (u16, Value) {
    let proj = query.get("project").map(String::as_str).unwrap_or("");
    let sess = query.get("session").map(String::as_str).unwrap_or("");
    if proj.is_empty() || sess.is_empty() {
        return (
            400,
            json!({"error": "Missing project or session parameter."}),
        );
    }
    let guard = state.lock().unwrap_or_else(|e| e.into_inner());
    if let Err(e) = auth_check(&guard, bearer, false, Some(proj)) {
        return e;
    }
    let Ok(store) = guard.vault.open() else {
        return (503, json!({"error": "Encrypted vault unavailable."}));
    };
    match store.page(proj, sess, i64::MAX) {
        Ok(msgs) => (
            200,
            json!({"project": proj, "session": sess, "messages": msgs}),
        ),
        Err(e) => (500, json!({"error": e.to_string()})),
    }
}

fn handle_start_run(
    body: &str,
    bearer: Option<&str>,
    state: &Arc<Mutex<HostState>>,
) -> (u16, Value) {
    let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let req_id = parsed["request_id"]
        .as_str()
        .unwrap_or("")
        .trim()
        .to_owned();
    let proj = parsed["project_id"]
        .as_str()
        .unwrap_or("")
        .trim()
        .to_owned();
    let sess = parsed["session_id"]
        .as_str()
        .unwrap_or("")
        .trim()
        .to_owned();
    let prompt = parsed["prompt"].as_str().unwrap_or("").to_owned();
    if req_id.is_empty() || proj.is_empty() || sess.is_empty() || prompt.trim().is_empty() {
        return (
            400,
            json!({"error": "request_id, project_id, session_id, and prompt are required."}),
        );
    }

    let (client_id, vault, pending, executor) = {
        let guard = state.lock().unwrap_or_else(|e| e.into_inner());
        let (cid, _, _) = match auth_check(&guard, bearer, true, Some(&proj)) {
            Ok(v) => v,
            Err(e) => return e,
        };
        (
            cid,
            guard.vault.clone(),
            Arc::clone(&guard.pending_approvals),
            Arc::clone(&guard.executor),
        )
    };

    let Ok(mut store) = vault.open() else {
        return (503, json!({"error": "Encrypted vault unavailable."}));
    };
    let sig = payload_hash(&client_id, &proj, &sess, &prompt);
    let stored_payload = json!({
        "owner": client_id,
        "project_id": proj,
        "session_id": sess,
        "payload_hash": sig,
    });

    if let Ok(Some(existing)) = store.get_operation(&req_id) {
        let matches = existing["project_id"].as_str() == Some(proj.as_str())
            && existing["session_id"].as_str() == Some(sess.as_str())
            && existing["payload"]["owner"].as_str() == Some(client_id.as_str())
            && existing["payload"]["payload_hash"].as_str() == Some(sig.as_str());
        if !matches {
            return (
                409,
                json!({"error": "Conflicting reuse of request_id with different owner, scope, or payload."}),
            );
        }
        return (200, json!({"created": false, "operation": existing}));
    }

    let history: Vec<(String, String)> = store
        .page(&proj, &sess, i64::MAX)
        .map(|mut rows| {
            rows.sort_by_key(|(id, _, _)| *id);
            let mut pairs = Vec::new();
            let mut pending_user: Option<String> = None;
            for (_, role, text) in rows {
                if role == "user" {
                    pending_user = Some(text);
                } else if role == "assistant" {
                    if let Some(u) = pending_user.take() {
                        pairs.push((u, text));
                    }
                }
            }
            pairs
        })
        .unwrap_or_default();

    let _ = store.create(&proj, &sess, &sess);
    if let Err(e) = store.append(&proj, &sess, "user", &prompt) {
        return (
            500,
            json!({"error": format!("Failed to persist user turn: {e}")}),
        );
    }
    let (created, op) = match store.begin_or_lookup_operation(
        &req_id,
        "marsian",
        &proj,
        &sess,
        "local",
        &stored_payload,
    ) {
        Ok(v) => v,
        Err(e) => return (400, json!({"error": e})),
    };
    if !created {
        return (200, json!({"created": false, "operation": op}));
    }
    let _ = store.append_host_event(
        &req_id,
        &proj,
        &sess,
        "run_started",
        &json!({"owner": client_id}),
    );

    let cancel = CancellationRegistry::global().register(&req_id, &client_id);
    let req_clone = req_id.clone();
    let proj_clone = proj.clone();
    let sess_clone = sess.clone();
    std::thread::spawn(move || {
        let ctx = RunContext {
            request_id: req_clone.clone(),
            project_id: proj_clone.clone(),
            session_id: sess_clone.clone(),
            prompt,
            history,
            cancel: Arc::clone(&cancel),
            vault: vault.clone(),
            pending_approvals: pending,
        };
        let outcome = (executor)(ctx);
        CancellationRegistry::global().unregister(&req_clone);
        if let Ok(st) = vault.open() {
            if cancel.load(Ordering::Acquire) {
                let _ = st.update_operation_state(
                    &req_clone,
                    "cancelled",
                    None,
                    None,
                    Some("Cancelled by client"),
                );
                let _ = st.append_host_event(
                    &req_clone,
                    &proj_clone,
                    &sess_clone,
                    "run_cancelled",
                    &json!({}),
                );
            } else {
                match outcome {
                    Ok(reply) => {
                        let _ = st.append(&proj_clone, &sess_clone, "assistant", &reply);
                        let _ = st.update_operation_state(
                            &req_clone,
                            "completed",
                            Some(&reply),
                            Some(&json!({"bytes": reply.len()})),
                            None,
                        );
                        let _ = st.append_host_event(
                            &req_clone,
                            &proj_clone,
                            &sess_clone,
                            "run_completed",
                            &json!({"bytes": reply.len()}),
                        );
                    }
                    Err(err) => {
                        let _ =
                            st.update_operation_state(&req_clone, "failed", None, None, Some(&err));
                        let _ = st.append_host_event(
                            &req_clone,
                            &proj_clone,
                            &sess_clone,
                            "run_failed",
                            &json!({"error": err}),
                        );
                    }
                }
            }
        }
    });

    (200, json!({"created": true, "operation": op}))
}

fn handle_events(
    query: &HashMap<String, String>,
    bearer: Option<&str>,
    state: &Arc<Mutex<HostState>>,
) -> (u16, Value) {
    let proj = query.get("project").map(String::as_str).unwrap_or("");
    let sess = query.get("session").map(String::as_str);
    let since = query
        .get("since")
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(0);
    if proj.is_empty() {
        return (400, json!({"error": "Missing project parameter."}));
    }
    let guard = state.lock().unwrap_or_else(|e| e.into_inner());
    if let Err(e) = auth_check(&guard, bearer, false, Some(proj)) {
        return e;
    }
    let Ok(store) = guard.vault.open() else {
        return (503, json!({"error": "Encrypted vault unavailable."}));
    };
    match store.host_events_since(proj, sess, since, 200) {
        Ok(events) => (200, json!({"events": events})),
        Err(e) => (500, json!({"error": e})),
    }
}

fn handle_approval(
    body: &str,
    bearer: Option<&str>,
    state: &Arc<Mutex<HostState>>,
) -> (u16, Value) {
    let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let req_id = parsed["request_id"].as_str().unwrap_or("");
    let call_id = parsed["call_id"].as_str().unwrap_or("");
    let allow = parsed["allow"].as_bool().unwrap_or(false);

    let (vault, pending_arc) = {
        let guard = state.lock().unwrap_or_else(|e| e.into_inner());
        let Ok(store) = guard.vault.open() else {
            return (503, json!({"error": "Encrypted vault unavailable."}));
        };
        let Ok(Some(op)) = store.get_operation(req_id) else {
            return (404, json!({"error": "Operation not found."}));
        };
        let target_proj = op["project_id"].as_str().unwrap_or("");
        if let Err(e) = auth_check(&guard, bearer, true, Some(target_proj)) {
            return e;
        }
        (guard.vault.clone(), Arc::clone(&guard.pending_approvals))
    };

    let call = {
        let mut map = pending_arc.lock().unwrap_or_else(|e| e.into_inner());
        match map.get(call_id) {
            Some(entry) if entry.request_id == req_id => map.remove(call_id),
            _ => None,
        }
    };
    let Some(pending) = call else {
        return (
            409,
            json!({"error": "Approval call_id is stale, unknown, or already answered."}),
        );
    };
    if let Ok(store) = vault.open() {
        let _ = store.append_host_event(
            &pending.request_id,
            &pending.project_id,
            &pending.session_id,
            "approval_answered",
            &json!({"call_id": call_id, "allow": allow}),
        );
    }
    let _ = pending.tx.send(allow);
    (200, json!({"ok": true, "call_id": call_id, "allow": allow}))
}

fn handle_cancel(body: &str, bearer: Option<&str>, state: &Arc<Mutex<HostState>>) -> (u16, Value) {
    let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let req_id = parsed["request_id"].as_str().unwrap_or("");
    let guard = state.lock().unwrap_or_else(|e| e.into_inner());
    let Ok(store) = guard.vault.open() else {
        return (503, json!({"error": "Encrypted vault unavailable."}));
    };
    let Ok(Some(op)) = store.get_operation(req_id) else {
        return (404, json!({"error": "Operation not found."}));
    };
    let target_proj = op["project_id"].as_str().unwrap_or("");
    if let Err(e) = auth_check(&guard, bearer, true, Some(target_proj)) {
        return e;
    }
    let signalled = CancellationRegistry::global().cancel_request(req_id);
    {
        let mut map = guard
            .pending_approvals
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        map.retain(|_, v| v.request_id != req_id);
    }
    let _ = store.update_operation_state(
        req_id,
        "cancelled",
        None,
        None,
        Some("Cancelled by remote client"),
    );
    (
        200,
        json!({"cancelled": true, "request_id": req_id, "worker_signalled": signalled}),
    )
}

fn handle_revoke(body: &str, bearer: Option<&str>, state: &Arc<Mutex<HostState>>) -> (u16, Value) {
    let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let target_id = parsed["client_id"].as_str().unwrap_or("");
    let mut guard = state.lock().unwrap_or_else(|e| e.into_inner());
    if let Err(e) = auth_check(&guard, bearer, true, None) {
        return e;
    }
    let mut found = false;
    for rec in guard.clients.values_mut() {
        if rec.id == target_id {
            rec.revoked = true;
            found = true;
        }
    }
    if let Ok(store) = guard.vault.open() {
        let _ = store.revoke_host_client(target_id);
    }
    (200, json!({"revoked": found, "client_id": target_id}))
}

async fn send_json(stream: &mut TcpStream, code: u16, payload: &Value) -> std::io::Result<()> {
    let bytes = serde_json::to_vec(payload).unwrap_or_else(|_| b"{}".to_vec());
    let phrase = reason_phrase(code);
    let head = format!(
        "HTTP/1.1 {code} {phrase}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        bytes.len()
    );
    stream.write_all(head.as_bytes()).await?;
    stream.write_all(&bytes).await?;
    Ok(())
}
