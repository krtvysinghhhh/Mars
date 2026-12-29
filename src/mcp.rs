//! Minimal, bounded MCP client for explicitly configured stdio and HTTP
//! servers. Every operation starts a fresh connection and kills any child
//! process group it created; no background service is kept alive.
use crate::store::Store;
use crate::tools::{self, ToolDefinition};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::path::Path;
pub mod oauth;
mod protocol;
pub mod server;
#[cfg(test)]
use protocol::negotiate;
use protocol::Connection;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, SyncSender};
use std::time::{Duration, Instant};

const MAX_LINE_BYTES: usize = 2 * 1024 * 1024;
const MAX_RESPONSE_BYTES: usize = 2 * 1024 * 1024;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(15);
const MAX_TOOLS_PER_SERVER: usize = 64;

fn invalid(message: &str) -> String {
    message.to_owned()
}

fn parse_args(args: &str) -> Result<Vec<String>, String> {
    let value: Value = serde_json::from_str(args).map_err(|_| invalid("Invalid MCP arguments."))?;
    let list = value
        .as_array()
        .ok_or_else(|| invalid("MCP arguments must be a JSON array."))?;
    if list.len() > 64 {
        return Err(invalid("Too many MCP arguments."));
    }
    let mut out = Vec::with_capacity(list.len());
    for item in list {
        let text = item
            .as_str()
            .ok_or_else(|| invalid("MCP arguments must be strings."))?;
        if text.len() > 4096 || text.contains('\0') {
            return Err(invalid("MCP argument exceeds the limit."));
        }
        out.push(text.to_owned());
    }
    Ok(out)
}

#[derive(Clone, Copy)]
struct Exchange<'a> {
    deadline: Instant,
    cancel: &'a AtomicBool,
}

impl Exchange<'_> {
    fn remaining(self) -> Result<Duration, String> {
        if self.cancel.load(Ordering::Acquire) {
            return Err(invalid(
                "MCP request interrupted. Verify any external effects.",
            ));
        }
        self.deadline
            .checked_duration_since(Instant::now())
            .ok_or_else(|| invalid("MCP server timed out."))
    }
}

struct StdioClient<'a> {
    child: Child,
    to_child: Option<SyncSender<Vec<u8>>>,
    from_child: Receiver<Result<Vec<u8>, String>>,

    exchange: Exchange<'a>,
}

impl Drop for StdioClient<'_> {
    fn drop(&mut self) {
        self.to_child.take();
        for _ in 0..5 {
            if let Ok(Some(_)) = self.child.try_wait() {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        let pid = self.child.id() as i32;
        // SAFETY: the child was started in its own process group.
        unsafe {
            libc::kill(-pid, libc::SIGKILL);
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl<'a> StdioClient<'a> {
    fn spawn(program: &str, args: &[String], exchange: Exchange<'a>) -> Result<Self, String> {
        exchange.remaining()?;
        if !Path::new(program).is_absolute() {
            return Err(invalid("MCP program must be an absolute path."));
        }
        let meta = std::fs::symlink_metadata(program)
            .map_err(|_| invalid("MCP program is not accessible."))?;
        if meta.file_type().is_symlink() || !meta.is_file() {
            return Err(invalid("MCP program must be a regular file."));
        }
        let canonical = Path::new(program)
            .canonicalize()
            .map_err(|_| invalid("MCP program is not accessible."))?;
        let canonical = canonical
            .to_str()
            .ok_or_else(|| invalid("MCP program path must be UTF-8."))?;
        if matches!(
            Path::new(canonical)
                .file_name()
                .and_then(|name| name.to_str())
                .map(|name| name.to_ascii_lowercase())
                .as_deref(),
            Some("sh" | "bash" | "zsh" | "dash" | "ksh" | "csh" | "fish" | "env" | "xargs")
        ) {
            return Err(invalid("Shell MCP programs are not permitted."));
        }
        if !cfg!(target_os = "macos") {
            return Err(invalid("Local MCP requires the macOS sandbox."));
        }
        // Self-contained stdio servers only. No arbitrary workspace reads,
        // writes, network access or subprocess grants during discovery.
        let mut command = Command::new("/usr/bin/sandbox-exec");
        command.args([
            "-D",
            &format!("BIN={canonical}"),
            "-p",
            crate::exec::PROFILE,
            canonical,
        ]);
        command
            .args(args)
            .current_dir("/")
            .env_clear()
            .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
            .env("LANG", "C.UTF-8")
            .env("LC_ALL", "C.UTF-8")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        crate::exec::restrict_child(&mut command, REQUEST_TIMEOUT.as_secs())?;
        let mut child = command
            .spawn()
            .map_err(|error| format!("Could not start MCP server: {}", error.kind()))?;
        let mut stdin = child.stdin.take().ok_or("Missing MCP stdin.")?;
        let stdout = child.stdout.take().ok_or("Missing MCP stdout.")?;
        let mut stderr = child.stderr.take().ok_or("Missing MCP stderr.")?;
        let (to_write, write_rx) = mpsc::sync_channel::<Vec<u8>>(4);
        std::thread::spawn(move || {
            while let Ok(message) = write_rx.recv() {
                if stdin.write_all(&message).is_err() || stdin.flush().is_err() {
                    break;
                }
            }
        });
        let (line_tx, line_rx) = mpsc::sync_channel(2);
        std::thread::spawn(move || {
            let mut reader = BufReader::new(stdout);
            loop {
                let mut line = Vec::new();
                match reader
                    .by_ref()
                    .take(MAX_LINE_BYTES as u64 + 1)
                    .read_until(b'\n', &mut line)
                {
                    Ok(0) | Err(_) => break,
                    Ok(_) if line.len() > MAX_LINE_BYTES => {
                        let _ = line_tx.send(Err("MCP response is too large.".into()));
                        break;
                    }
                    Ok(_) => {
                        if line_tx.send(Ok(line)).is_err() {
                            break;
                        }
                    }
                }
            }
        });
        // Drain stderr so a chatty server can never block on a full pipe.
        std::thread::spawn(move || {
            let mut buffer = [0u8; 4096];
            let mut total = 0usize;
            while total < 262144 {
                match stderr.read(&mut buffer) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => total += n,
                }
            }
        });
        Ok(Self {
            child,
            to_child: Some(to_write),
            from_child: line_rx,

            exchange,
        })
    }

    fn send(&self, value: &Value) -> Result<(), String> {
        self.exchange.remaining()?;
        let mut bytes = serde_json::to_vec(value).map_err(|_| invalid("Invalid MCP message."))?;
        if bytes.len() > MAX_LINE_BYTES {
            return Err(invalid("MCP request is too large."));
        }
        bytes.push(b'\n');
        self.to_child
            .as_ref()
            .ok_or_else(|| invalid("MCP connection closed."))?
            .try_send(bytes)
            .map_err(|_| invalid("MCP connection closed."))
    }

    fn exchange(
        &mut self,
        message: &Value,
        id: u64,
        modern: bool,
    ) -> Result<Option<Value>, String> {
        self.send(message)?;
        if id == 0 {
            return Ok(Some(Value::Null));
        }
        let probing = message["method"] == "server/discover";
        let started = Instant::now();
        let mut budget = MAX_RESPONSE_BYTES;
        loop {
            let remaining = match self.exchange.remaining() {
                Ok(remaining) => remaining,
                Err(error) => {
                    if let Some(sender) = &self.to_child {
                        let data=json!({"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":id}}).to_string()+"\n";
                        let _ = sender.try_send(data.into_bytes());
                    }
                    return Err(error);
                }
            };
            if probing && started.elapsed() >= Duration::from_secs(2) {
                return Ok(None);
            }
            let line = match self
                .from_child
                .recv_timeout(remaining.min(Duration::from_millis(20)))
            {
                Ok(Ok(line)) => line,
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
                _ => return Err("MCP server closed the connection.".into()),
            };
            budget = budget
                .checked_sub(line.len())
                .ok_or("MCP response too large.")?;
            if !line.ends_with(b"\n") {
                return Err("Incomplete MCP frame.".into());
            }
            let value: Value =
                serde_json::from_slice(&line).map_err(|_| "Malformed MCP response.")?;
            if value["jsonrpc"] != "2.0" {
                return Err("Invalid MCP protocol.".into());
            }
            if value["method"].is_null() && value["id"].as_u64() == Some(id) {
                if value.get("error").is_some() {
                    if probing && !protocol::modern_error(&value) {
                        return Ok(None);
                    }
                    return Err("MCP server reported an error.".into());
                }
                return Ok(Some(value["result"].clone()));
            }
            if value["method"].is_string() && !value["id"].is_null() {
                if modern {
                    return Err("Unexpected server request.".into());
                }
                self.send(&json!({"jsonrpc":"2.0","id":value["id"],"error":{"code":-32601,"message":"Method not found"}}))?;
            }
        }
    }
}

fn http_target(target: &str) -> Result<String, String> {
    let mut url = target
        .parse::<reqwest::Url>()
        .map_err(|_| invalid("Invalid MCP endpoint."))?;
    if !url.username().is_empty()
        || target.chars().any(crate::workspace::unsafe_display)
        || target.contains('\\')
        || url.port() == Some(0)
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(invalid(
            "MCP endpoint must not include credentials or query tokens.",
        ));
    }
    let host = url
        .host_str()
        .ok_or_else(|| invalid("Invalid MCP endpoint."))?;
    let allowed = match url.scheme() {
        "https" => crate::routing::public_url(&url),
        "http" => host == "127.0.0.1" || host == "[::1]" || host == "localhost",
        _ => false,
    };
    if !allowed {
        return Err(invalid("MCP endpoint is not permitted."));
    }
    if host == "localhost" {
        url.set_host(Some("127.0.0.1"))
            .map_err(|_| "Invalid loopback address.")?;
    }
    Ok(url.to_string())
}

// A Streamable HTTP server can leave the connection open after the result.
// Dispatch complete events, including multi-line data, without waiting for EOF.
#[derive(Default)]
struct Events {
    line: Vec<u8>,
    data: Vec<u8>,
    cr: bool,
}

impl Events {
    fn push(&mut self, chunk: &[u8], expected_id: u64) -> Result<Option<Value>, String> {
        for &byte in chunk {
            let after_cr = self.cr;
            self.cr = byte == b'\r';
            if byte == b'\n' && after_cr {
                continue;
            }
            if !matches!(byte, b'\r' | b'\n') {
                self.line.push(byte);
                continue;
            }
            if let Some(field) = self.line.strip_prefix(b"data:") {
                self.data
                    .extend_from_slice(field.strip_prefix(b" ").unwrap_or(field));
                self.data.push(b'\n');
            } else if self.line.is_empty() && !self.data.is_empty() {
                let value: Value = serde_json::from_slice(&self.data)
                    .map_err(|_| invalid("Malformed MCP event."))?;
                self.data.clear();
                if value["jsonrpc"] == "2.0"
                    && value["method"].is_null()
                    && value["id"].as_u64() == Some(expected_id)
                {
                    if !value["error"].is_null() {
                        return Err(invalid("MCP server reported an error."));
                    }
                    return Ok(Some(value["result"].clone()));
                }
            }
            self.line.clear();
        }
        Ok(None)
    }
}

fn http_post(
    target: &str,
    session: &mut Option<reqwest::header::HeaderValue>,
    payload: &Value,
    expected_id: u64,
    exchange: Exchange<'_>,
    version: &str,
    headers: reqwest::header::HeaderMap,
) -> Result<Option<Value>, String> {
    let client = crate::provider::client().map_err(|_| invalid("MCP client unavailable."))?;
    let runtime =
        crate::provider::Endpoint::runtime().map_err(|_| invalid("MCP runtime unavailable."))?;
    let body = serde_json::to_vec(payload).map_err(|_| invalid("Invalid MCP message."))?;
    if body.len() > 1024 * 1024 {
        return Err(invalid("MCP request is too large."));
    }
    let deadline_remaining = exchange.remaining()?;
    runtime.block_on(async move {
        let send = async {
            let mut request = client
                .post(target)
                .headers(protocol::headers(payload, version, headers)?)
                .header("content-type", "application/json")
                .header("accept", "application/json, text/event-stream");
            if let Some(id) = session.as_ref() {
                request = request.header("Mcp-Session-Id", id);
            }
            let mut res = request
                .body(body)
                .send()
                .await
                .map_err(|_| invalid("MCP server is unreachable."))?;
            if matches!(res.status().as_u16(), 401 | 403) {
                return Err(invalid(
                    "MCP authorization required. No provider credential was sent.",
                ));
            }
            if payload["method"] == "server/discover"
                && matches!(res.status().as_u16(), 400 | 404 | 405)
            {
                let mut bytes = Vec::new();
                while let Some(chunk) = res
                    .chunk()
                    .await
                    .map_err(|_| invalid("MCP discovery failed."))?
                {
                    if bytes.len() + chunk.len() > 65536 {
                        return Err(invalid("MCP error response too large."));
                    }
                    bytes.extend_from_slice(&chunk);
                }
                if serde_json::from_slice::<Value>(&bytes)
                    .is_ok_and(|body| protocol::modern_error(&body))
                {
                    return Err(invalid("MCP version or request metadata was rejected."));
                }
                return Ok(None);
            }
            if !res.status().is_success() {
                return Err(invalid("MCP server rejected the request."));
            }
            if payload["method"] == "initialize" {
                if let Some(value) = res.headers().get("mcp-session-id") {
                    if value.is_empty()
                        || value.len() > 512
                        || !value.as_bytes().iter().all(u8::is_ascii_graphic)
                    {
                        return Err(invalid("Invalid MCP session."));
                    }
                    let mut value = value.clone();
                    value.set_sensitive(true);
                    *session = Some(value);
                }
            }
            if expected_id == 0 {
                if res.status().as_u16() != 202 {
                    return Err(invalid("MCP initialization notification rejected."));
                }
                return Ok(Some(Value::Null));
            }
            let content = res
                .headers()
                .get("content-type")
                .and_then(|v| v.to_str().ok())
                .and_then(|s| s.split(';').next())
                .unwrap_or("")
                .trim();
            let sse = content.eq_ignore_ascii_case("text/event-stream");
            if !sse && !content.eq_ignore_ascii_case("application/json") {
                return Err(invalid("Invalid MCP media type."));
            }
            let mut bytes = Vec::new();
            let mut events = Events::default();
            let mut remaining = MAX_RESPONSE_BYTES;
            while let Some(chunk) = res
                .chunk()
                .await
                .map_err(|_| invalid("MCP response failed."))?
            {
                remaining = remaining
                    .checked_sub(chunk.len())
                    .ok_or("MCP response is too large.")?;
                if sse {
                    if let Some(result) = events.push(&chunk, expected_id)? {
                        return Ok(Some(result));
                    }
                } else {
                    bytes.extend_from_slice(&chunk);
                }
            }
            if sse {
                Err("MCP stream ended without a result.".into())
            } else {
                let value: Value = serde_json::from_slice(&bytes)
                    .map_err(|_| invalid("Malformed MCP response."))?;
                if !value["error"].is_null() {
                    return Err("MCP server reported an error.".into());
                }
                if value["jsonrpc"] != "2.0"
                    || !value["method"].is_null()
                    || value["id"].as_u64() != Some(expected_id)
                {
                    return Err(invalid("MCP response ID mismatch."));
                }
                Ok(Some(value["result"].clone()))
            }
        };
        tokio::select! {
            biased;
            _ = crate::provider::cancelled(exchange.cancel) =>
                Err(invalid("MCP request interrupted. Verify any external effects.")),
            result = tokio::time::timeout(deadline_remaining, send) =>
                result.map_err(|_| invalid("MCP server timed out."))?,
        }
    })
}

fn selected(
    store: &Store,
    project: &str,
    id: &str,
) -> Result<crate::store::agent::McpConfigRow, String> {
    store
        .mcp_enabled(project)
        .map_err(|_| "MCP configuration unavailable.")?
        .into_iter()
        .find(|row| row.0 == id)
        .ok_or_else(|| invalid("Enable the selected server for this project first."))
}

pub fn check_tools(
    store: &Store,
    project: &str,
    id: &str,
    cancel: &AtomicBool,
) -> Result<Vec<String>, String> {
    let (_, name, transport, target, args) = selected(store, project, id)?;
    let exchange = Exchange {
        deadline: Instant::now() + REQUEST_TIMEOUT,
        cancel,
    };
    Ok(Connection::open(&transport, &target, &args, exchange)?
        .list("tools")?
        .iter()
        .filter_map(|tool| definition(&name, tool).map(|item| item.name))
        .collect())
}

/// List or explicitly preview one advertised item. No tool access, model
/// round trip, local path dereference, follow-up requests or automatic sends.
pub fn browse(
    store: &Store,
    project: &str,
    id: &str,
    kind: &str,
    selection: Option<(&str, &str, &str)>,
    cancel: &AtomicBool,
) -> Result<Value, String> {
    if !matches!(kind, "resources" | "prompts") {
        return Err("Unknown MCP collection.".into());
    }
    let config = selected(store, project, id)?;
    let digest = crate::agent::server_digest(&config)?;
    if selection.is_some_and(|(pin, _, _)| pin != digest) {
        return Err("MCP configuration changed. Refresh first.".into());
    }
    let (_, name, transport, target, args) = config;
    let exchange = Exchange {
        deadline: Instant::now() + REQUEST_TIMEOUT,
        cancel,
    };
    let mut connection = Connection::open(&transport, &target, &args, exchange)?;
    if let Some((_, key, arguments)) = selection {
        if arguments.len() > 8192 {
            return Err("Prompt arguments exceed 8 KiB.".into());
        }
        let values: Value =
            serde_json::from_str(arguments).map_err(|_| "Expected JSON prompt arguments.")?;
        let preview = connection.preview(kind, key, &values)?;
        return Ok(json!({"source":name,"key":key,"text":preview}));
    }
    let field = if kind == "resources" { "uri" } else { "name" };
    let items = connection
        .list(kind)?
        .into_iter()
        .map(|item| item[field].clone())
        .collect::<Vec<_>>();
    Ok(json!({"source":name,"id":id,"kind":kind,"pin":digest,"items":items}))
}

struct ServerConfig {
    name: String,
    transport: String,
    target: String,
    args: String,
}

fn configs(store: &Store, project: &str) -> Result<Vec<ServerConfig>, String> {
    store
        .mcp_enabled(project)
        .map_err(|_| invalid("MCP configuration is unavailable."))?
        .into_iter()
        .map(|(_, name, transport, target, args)| {
            Ok(ServerConfig {
                name,
                transport,
                target,
                args,
            })
        })
        .collect()
}

fn definition(server: &str, tool: &Value) -> Option<ToolDefinition> {
    let raw = tool["name"].as_str()?;
    if raw.is_empty()
        || raw.len() > 48
        || !raw
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
    {
        return None;
    }
    let name = format!("mcp__{server}__{raw}");
    if !tools::valid_name(&name) {
        return None;
    }
    let description = tool["description"]
        .as_str()
        .unwrap_or("MCP tool")
        .chars()
        .take(1024)
        .collect::<String>();
    let parameters = tool.get("inputSchema")?.clone();
    if parameters["type"] != "object" || protocol::parameters(&parameters, &Value::Null).is_err() {
        return None;
    }
    let mut description = format!("Untrusted description from {server}: {description}");
    tools::truncate_utf8(&mut description, 1024);
    let definition = ToolDefinition {
        name,
        description,
        parameters,
    };
    definition.validate().then_some(definition)
}

/// Discover tools exposed by enabled MCP servers. Unreachable or malformed
/// servers contribute no tools; their failures never expose partial schemas.
/// The whole discovery pass shares one bounded deadline.
pub fn definitions(
    store: &Store,
    project: &str,
    _root: &Path,
    cancel: &AtomicBool,
) -> Vec<ToolDefinition> {
    let mut out = Vec::new();
    let Ok(servers) = configs(store, project) else {
        return out;
    };
    let overall = Instant::now() + Duration::from_secs(20);
    let limit = 32 - tools::definitions().len();
    for server in servers {
        let now = Instant::now();
        if now >= overall || out.len() >= limit || cancel.load(Ordering::Acquire) {
            break;
        }
        let exchange = Exchange {
            deadline: (now + REQUEST_TIMEOUT).min(overall),
            cancel,
        };
        let Ok(found) = Connection::open(&server.transport, &server.target, &server.args, exchange)
            .and_then(|mut c| c.list("tools"))
        else {
            continue;
        };
        for tool in found {
            if out.len() >= limit {
                break;
            }
            if let Some(definition) = definition(&server.name, &tool) {
                if !out
                    .iter()
                    .any(|existing: &ToolDefinition| existing.name == definition.name)
                {
                    out.push(definition);
                }
            }
        }
    }
    out
}

/// Find the configured server that owns a tool name.
pub fn owner(
    store: &Store,
    project: &str,
    tool: &str,
) -> Result<Option<crate::store::agent::McpConfigRow>, String> {
    let servers = store
        .mcp_enabled(project)
        .map_err(|_| invalid("MCP configuration is unavailable."))?;
    for (id, name, transport, target, args) in servers {
        if let Some(rest) = tool.strip_prefix(&format!("mcp__{name}__")) {
            if !rest.is_empty() && rest.len() <= 48 && tools::valid_name(rest) {
                return Ok(Some((id, name, transport, target, args)));
            }
        }
    }
    Ok(None)
}

fn format_result(result: &Value) -> Result<String, String> {
    if !result["content"].is_array() || result.get("isError").is_some_and(|e| !e.is_boolean()) {
        return Err("Malformed MCP tool result.".into());
    }
    let mut parts = Vec::new();
    if let Some(items) = result["content"].as_array() {
        for item in items {
            match item["type"].as_str() {
                Some("text") => {
                    if let Some(text) = item["text"].as_str() {
                        parts.push(text.to_owned());
                    }
                }
                Some("resource") => {
                    if let Some(text) = item["resource"]["text"].as_str() {
                        parts.push(text.to_owned());
                    }
                }
                _ => {}
            }
        }
    }
    if parts.is_empty() {
        if let Some(structured) = result["structuredContent"].as_object() {
            parts.push(json!(structured).to_string());
        } else if result["content"] == json!([]) {
            parts.push("MCP tool returned no content.".into());
        } else {
            return Err("Unsupported MCP tool content.".into());
        }
    }
    let mut text = parts.join("\n");
    let mut truncated = false;
    if text.len() > tools::MAX_TOOL_RESULT_BYTES {
        tools::truncate_utf8(&mut text, tools::MAX_TOOL_RESULT_BYTES);
        text.push_str("\n[result truncated]");
        truncated = true;
    }
    if truncated || result["isError"].as_bool() == Some(true) {
        Err(text)
    } else {
        Ok(text)
    }
}

/// Invoke one enabled MCP tool with validated JSON arguments.
pub fn call_tool(
    server: crate::store::agent::McpConfigRow,
    _root: &Path,
    tool: &str,
    arguments: &Value,
    cancel: &AtomicBool,
) -> Result<String, String> {
    if !arguments.is_object() {
        return Err("MCP arguments must be a JSON object.".into());
    }
    let (_, name, transport, target, args) = server;
    let raw_tool = tool
        .strip_prefix(&format!("mcp__{name}__"))
        .ok_or_else(|| "MCP tool is not available.".to_string())?;
    let exchange = Exchange {
        deadline: Instant::now() + REQUEST_TIMEOUT,
        cancel,
    };
    let mut connection = Connection::open(&transport, &target, &args, exchange)?;
    let result = connection.call(&name, raw_tool, arguments)?;
    format_result(&result)
}

/// Validate and normalize a stored MCP configuration before insertion.
pub fn validate_config(
    name: &str,
    transport: &str,
    target: &str,
    args: &str,
) -> Result<String, String> {
    if !tools::valid_name(name) || name.len() > 32 || name.contains("__") || name.ends_with('_') {
        return Err("Invalid MCP server name.".into());
    }
    if target.is_empty()
        || target.len() > 4096
        || target.chars().any(crate::workspace::unsafe_display)
    {
        return Err("Invalid MCP target.".into());
    }
    match transport {
        "stdio" => {
            if !Path::new(target).is_absolute() {
                return Err("MCP stdio target must be an absolute path.".into());
            }
            let parsed = parse_args(args)?;
            Ok(Value::Array(parsed.iter().cloned().map(Value::String).collect()).to_string())
        }
        "http" => {
            if !parse_args(args)?.is_empty() {
                return Err("MCP HTTP transport takes no arguments.".into());
            }
            http_target(target)?;
            Ok("[]".into())
        }
        _ => Err("Unsupported MCP transport.".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn review_binary() {
        let file = std::env::temp_dir().join(format!("mars-server-{}", std::process::id()));
        let config = (
            "id".into(),
            "name".into(),
            "stdio".into(),
            file.to_str().unwrap().into(),
            "[]".into(),
        );
        std::fs::File::create_new(&file).unwrap();
        std::fs::write(&file, "one").unwrap();
        let before = crate::agent::server_digest(&config).unwrap();
        std::fs::write(&file, "two").unwrap();
        let after = crate::agent::server_digest(&config).unwrap();
        std::fs::remove_file(file).unwrap();
        assert_ne!(before, after);
    }

    #[test]
    fn review_ipv6() {
        assert!(http_target("http://[::1]:8888/mcp").is_ok());
        assert!(http_target("http://[::2]:8888/mcp").is_err());
    }
    #[test]
    fn streamed_result_handles_partial_utf8_and_matching_errors() {
        let mut events = Events::default();
        let frame = "data: {\"jsonrpc\":\"2.0\",\r\ndata: \"id\":3,\"result\":\"🌙\"}\r\n\r";
        for byte in &frame.as_bytes()[..frame.len() - 1] {
            assert!(events.push(&[*byte], 3).unwrap().is_none());
        }
        assert_eq!(events.push(b"\r", 3).unwrap(), Some(json!("🌙")));
        let error = b"data: {\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-1}}\n\n";
        assert!(Events::default().push(error, 3).is_err());
    }

    #[test]
    fn requires_tools_and_supported_version() {
        let mut response = json!({"protocolVersion":"2024-11-05","capabilities":{"tools":{}}});
        assert!(negotiate(&response).is_ok());
        response["capabilities"] = json!({});
        assert!(negotiate(&response).is_err());
        assert!(
            negotiate(&json!({"protocolVersion":"future","capabilities":{"tools":{}}})).is_err()
        );
        assert!(validate_config("one__two", "http", "http://localhost:9999", "[]").is_err());
        let text = "€".repeat(100000);
        assert!(
            format_result(&json!({"content":[{"type":"text","text":text}]}))
                .unwrap_err()
                .ends_with("[result truncated]")
        );
    }
}
