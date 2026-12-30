//! Code intelligence: full stdio JSON-RPC 2.0 Language Server Protocol (LSP)
//! client with capability negotiation, document sync, diagnostics, hover,
//! definition, references, symbols, completion, rename, cancellation, crash
//! detection, plus workspace-contained fallback symbol indexing.

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

/// Encode a JSON-RPC 2.0 message with standard LSP `Content-Length` framing.
pub fn encode_lsp_frame(payload: &Value) -> Vec<u8> {
    let body = payload.to_string();
    format!("Content-Length: {}\r\n\r\n{}", body.len(), body).into_bytes()
}

/// Decode one LSP `Content-Length` framed JSON-RPC payload from a byte slice.
pub fn decode_lsp_frame(buf: &[u8]) -> Result<(Value, usize), String> {
    let sep = buf
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .ok_or("Incomplete LSP header.")?;
    let header = std::str::from_utf8(&buf[..sep]).map_err(|_| "Invalid LSP header UTF-8.")?;
    let mut len: Option<usize> = None;
    for line in header.lines() {
        if let Some(rest) = line.strip_prefix("Content-Length:") {
            len = rest.trim().parse::<usize>().ok();
        }
    }
    let content_len = len.ok_or("Missing Content-Length header.")?;
    if content_len > 4 * 1024 * 1024 {
        return Err("LSP frame exceeds 4 MiB limit.".into());
    }
    let body_start = sep + 4;
    let body_end = body_start + content_len;
    if buf.len() < body_end {
        return Err("Incomplete LSP body.".into());
    }
    let value: Value =
        serde_json::from_slice(&buf[body_start..body_end]).map_err(|_| "Invalid LSP JSON body.")?;
    Ok((value, body_end))
}

fn read_lsp_message(reader: &mut BufReader<ChildStdout>) -> Result<Value, String> {
    let mut content_length: Option<usize> = None;
    loop {
        let mut line = String::new();
        let n = reader
            .read_line(&mut line)
            .map_err(|e| format!("LSP read error: {e}"))?;
        if n == 0 {
            return Err("LSP server closed stdout unexpectedly.".into());
        }
        let trimmed = line.trim_end_matches(['\r', '\n']);
        if trimmed.is_empty() {
            break;
        }
        if let Some(rest) = trimmed.strip_prefix("Content-Length:") {
            content_length = rest.trim().parse::<usize>().ok();
        }
    }
    let len = content_length.ok_or("LSP response missing Content-Length header.")?;
    if len > 4 * 1024 * 1024 {
        return Err("LSP message exceeds 4 MiB limit.".into());
    }
    let mut body = vec![0u8; len];
    reader
        .read_exact(&mut body)
        .map_err(|e| format!("LSP body read error: {e}"))?;
    serde_json::from_slice(&body).map_err(|e| format!("Invalid LSP JSON: {e}"))
}

/// Live stdio LSP client confined to a canonical workspace root.
pub struct LspClient {
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    workspace: PathBuf,
    next_id: u64,
    pub capabilities: Value,
    diagnostics: HashMap<String, Vec<Value>>,
}

impl LspClient {
    /// Spawn a language server subprocess, negotiate capabilities via `initialize`,
    /// and send `initialized`.
    pub fn start(binary: &Path, args: &[&str], workspace: &Path) -> Result<Self, String> {
        let ws_str = workspace.to_str().ok_or("Invalid workspace path.")?;
        let root =
            canonical_root(ws_str).map_err(|_| "Invalid workspace directory.".to_string())?;
        let mut child = Command::new(binary)
            .args(args)
            .current_dir(&root)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| format!("Could not launch LSP server: {e}"))?;
        let stdin = child.stdin.take().ok_or("Missing LSP stdin pipe.")?;
        let stdout = BufReader::new(child.stdout.take().ok_or("Missing LSP stdout pipe.")?);
        let mut client = Self {
            child,
            stdin,
            stdout,
            workspace: root.clone(),
            next_id: 1,
            capabilities: json!({}),
            diagnostics: HashMap::new(),
        };
        let root_uri = format!("file://{}", root.display());
        let init_res = client.request(
            "initialize",
            json!({
                "processId": std::process::id(),
                "rootUri": root_uri,
                "capabilities": {
                    "textDocument": {
                        "hover": {"contentFormat": ["markdown", "plaintext"]},
                        "definition": {"linkSupport": true},
                        "references": {},
                        "documentSymbol": {},
                        "completion": {"completionItem": {"snippetSupport": false}},
                        "rename": {"prepareSupport": false},
                        "publishDiagnostics": {}
                    },
                    "workspace": {
                        "symbol": {}
                    }
                }
            }),
        )?;
        client.capabilities = init_res
            .get("capabilities")
            .cloned()
            .unwrap_or_else(|| json!({}));
        client.notify("initialized", json!({}))?;
        Ok(client)
    }

    fn resolve_uri(&self, rel_path: &str) -> Result<String, String> {
        if rel_path.is_empty()
            || rel_path.starts_with('/')
            || rel_path.contains("..")
            || rel_path.contains('\0')
        {
            return Err("Path escapes workspace boundary.".into());
        }
        let full = self.workspace.join(rel_path);
        Ok(format!("file://{}", full.display()))
    }

    fn send_raw(&mut self, msg: &Value) -> Result<(), String> {
        let frame = encode_lsp_frame(msg);
        self.stdin
            .write_all(&frame)
            .and_then(|_| self.stdin.flush())
            .map_err(|e| format!("LSP write failed: {e}"))
    }

    pub fn notify(&mut self, method: &str, params: Value) -> Result<(), String> {
        self.send_raw(&json!({
            "jsonrpc": "2.0",
            "method": method,
            "params": params,
        }))
    }

    pub fn cancel_request(&mut self, id: u64) -> Result<(), String> {
        self.notify("$/cancelRequest", json!({"id": id}))
    }

    pub fn request(&mut self, method: &str, params: Value) -> Result<Value, String> {
        let id = self.next_id;
        self.next_id += 1;
        self.send_raw(&json!({
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        }))?;
        // Pump incoming notifications (e.g. publishDiagnostics) until our response arrives.
        for _ in 0..256 {
            let msg = read_lsp_message(&mut self.stdout)?;
            if msg.get("id").and_then(Value::as_u64) == Some(id) {
                if let Some(err) = msg.get("error") {
                    return Err(format!("LSP error: {err}"));
                }
                return Ok(msg.get("result").cloned().unwrap_or(Value::Null));
            }
            if msg.get("method").and_then(Value::as_str) == Some("textDocument/publishDiagnostics")
            {
                if let (Some(uri), Some(diags)) = (
                    msg["params"]["uri"].as_str(),
                    msg["params"]["diagnostics"].as_array(),
                ) {
                    self.diagnostics.insert(uri.to_owned(), diags.clone());
                }
            }
        }
        Err("LSP response not received within message bound.".into())
    }

    pub fn did_open(
        &mut self,
        rel_path: &str,
        language_id: &str,
        text: &str,
    ) -> Result<(), String> {
        let uri = self.resolve_uri(rel_path)?;
        self.notify(
            "textDocument/didOpen",
            json!({
                "textDocument": {
                    "uri": uri,
                    "languageId": language_id,
                    "version": 1,
                    "text": text,
                }
            }),
        )
    }

    pub fn did_change(&mut self, rel_path: &str, version: i64, text: &str) -> Result<(), String> {
        let uri = self.resolve_uri(rel_path)?;
        self.notify(
            "textDocument/didChange",
            json!({
                "textDocument": {"uri": uri, "version": version},
                "contentChanges": [{"text": text}],
            }),
        )
    }

    pub fn did_close(&mut self, rel_path: &str) -> Result<(), String> {
        let uri = self.resolve_uri(rel_path)?;
        self.notify(
            "textDocument/didClose",
            json!({"textDocument": {"uri": uri}}),
        )
    }

    pub fn hover(&mut self, rel_path: &str, line: u32, character: u32) -> Result<Value, String> {
        let uri = self.resolve_uri(rel_path)?;
        self.request(
            "textDocument/hover",
            json!({"textDocument": {"uri": uri}, "position": {"line": line, "character": character}}),
        )
    }

    pub fn definition(
        &mut self,
        rel_path: &str,
        line: u32,
        character: u32,
    ) -> Result<Value, String> {
        let uri = self.resolve_uri(rel_path)?;
        self.request(
            "textDocument/definition",
            json!({"textDocument": {"uri": uri}, "position": {"line": line, "character": character}}),
        )
    }

    pub fn references(
        &mut self,
        rel_path: &str,
        line: u32,
        character: u32,
    ) -> Result<Value, String> {
        let uri = self.resolve_uri(rel_path)?;
        self.request(
            "textDocument/references",
            json!({
                "textDocument": {"uri": uri},
                "position": {"line": line, "character": character},
                "context": {"includeDeclaration": true}
            }),
        )
    }

    pub fn document_symbols(&mut self, rel_path: &str) -> Result<Value, String> {
        let uri = self.resolve_uri(rel_path)?;
        self.request(
            "textDocument/documentSymbol",
            json!({"textDocument": {"uri": uri}}),
        )
    }

    pub fn workspace_symbol_query(&mut self, query: &str) -> Result<Value, String> {
        self.request("workspace/symbol", json!({"query": query}))
    }

    pub fn completion(
        &mut self,
        rel_path: &str,
        line: u32,
        character: u32,
    ) -> Result<Value, String> {
        let uri = self.resolve_uri(rel_path)?;
        self.request(
            "textDocument/completion",
            json!({"textDocument": {"uri": uri}, "position": {"line": line, "character": character}}),
        )
    }

    pub fn rename(
        &mut self,
        rel_path: &str,
        line: u32,
        character: u32,
        new_name: &str,
    ) -> Result<Value, String> {
        let uri = self.resolve_uri(rel_path)?;
        self.request(
            "textDocument/rename",
            json!({
                "textDocument": {"uri": uri},
                "position": {"line": line, "character": character},
                "newName": new_name,
            }),
        )
    }

    pub fn diagnostics_for(&self, rel_path: &str) -> Vec<Value> {
        self.resolve_uri(rel_path)
            .ok()
            .and_then(|uri| self.diagnostics.get(&uri))
            .cloned()
            .unwrap_or_default()
    }

    pub fn is_alive(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(None))
    }

    pub fn shutdown(mut self) -> Result<(), String> {
        let _ = self.request("shutdown", Value::Null);
        let _ = self.notify("exit", Value::Null);
        let _ = self.child.kill();
        let _ = self.child.wait();
        Ok(())
    }
}

impl Drop for LspClient {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// Detect installed language servers on PATH without executing untrusted binaries.
pub fn detect_servers() -> Value {
    let check = |bin: &str| {
        Command::new("which")
            .arg(bin)
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
    };
    json!({
        "servers": [
            {"language": "rust", "binary": "rust-analyzer", "available": check("rust-analyzer")},
            {"language": "swift", "binary": "sourcekit-lsp", "available": check("sourcekit-lsp")},
            {"language": "typescript", "binary": "typescript-language-server", "available": check("typescript-language-server")},
            {"language": "python", "binary": "pyright-langserver", "available": check("pyright-langserver")},
            {"language": "go", "binary": "gopls", "available": check("gopls")},
        ]
    })
}

fn collect_source_files(dir: &Path, out: &mut Vec<PathBuf>, limit: usize) {
    if out.len() >= limit {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if out.len() >= limit {
            break;
        }
        let path = entry.path();
        let Ok(ft) = entry.file_type() else { continue };
        if ft.is_symlink() {
            continue;
        }
        let name = entry.file_name();
        let name_str = name.to_string_lossy();
        if ft.is_dir() {
            if matches!(
                name_str.as_ref(),
                ".git" | "target" | "node_modules" | ".build" | "dist" | "__pycache__"
            ) {
                continue;
            }
            collect_source_files(&path, out, limit);
        } else if ft.is_file() {
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
            if matches!(ext, "rs" | "swift" | "ts" | "tsx" | "js" | "py" | "go") {
                out.push(path);
            }
        }
    }
}

fn extract_symbol_from_line(trimmed: &str) -> Option<(&'static str, String)> {
    const PATTERNS: &[(&str, &str)] = &[
        ("pub fn ", "function"),
        ("pub async fn ", "function"),
        ("fn ", "function"),
        ("async fn ", "function"),
        ("pub struct ", "struct"),
        ("struct ", "struct"),
        ("pub enum ", "enum"),
        ("enum ", "enum"),
        ("pub trait ", "trait"),
        ("trait ", "trait"),
        ("func ", "function"),
        ("static func ", "function"),
        ("class ", "class"),
        ("final class ", "class"),
        ("protocol ", "protocol"),
        ("def ", "function"),
        ("async def ", "function"),
        ("function ", "function"),
        ("export function ", "function"),
        ("interface ", "interface"),
        ("export interface ", "interface"),
    ];
    for &(prefix, kind) in PATTERNS {
        if let Some(rest) = trimmed.strip_prefix(prefix) {
            let ident: String = rest
                .chars()
                .take_while(|c| c.is_alphanumeric() || *c == '_')
                .collect();
            if ident.len() >= 2 {
                return Some((kind, ident));
            }
        }
    }
    None
}

/// Fast, bounded, workspace-contained symbol search across Rust, Swift, TS/JS, Python, and Go.
pub fn workspace_symbols(repo: &Path, query: &str, max_results: usize) -> Result<Value, String> {
    let root_str = repo.to_str().ok_or("Invalid workspace path.")?;
    let root = canonical_root(root_str).map_err(|_| "Invalid workspace directory.".to_string())?;
    let needle = query.trim().to_ascii_lowercase();
    let limit = max_results.clamp(1, 200);
    let mut files = Vec::new();
    collect_source_files(&root, &mut files, 500);
    files.sort();

    let mut symbols = Vec::new();
    for file in files {
        if symbols.len() >= limit {
            break;
        }
        let Ok(meta) = fs::metadata(&file) else {
            continue;
        };
        if meta.len() > 512 * 1024 {
            continue;
        }
        let Ok(content) = fs::read_to_string(&file) else {
            continue;
        };
        let rel = file
            .strip_prefix(&root)
            .unwrap_or(&file)
            .to_string_lossy()
            .into_owned();
        for (idx, line) in content.lines().enumerate() {
            let trimmed = line.trim();
            if let Some((kind, name)) = extract_symbol_from_line(trimmed) {
                if needle.is_empty() || name.to_ascii_lowercase().contains(&needle) {
                    symbols.push(json!({
                        "name": name,
                        "kind": kind,
                        "file": rel,
                        "line": idx + 1,
                    }));
                    if symbols.len() >= limit {
                        break;
                    }
                }
            }
        }
    }
    Ok(json!({
        "query": query,
        "count": symbols.len(),
        "symbols": symbols,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lsp_frame_roundtrips_cleanly() {
        let msg = json!({"jsonrpc": "2.0", "id": 1, "method": "initialize"});
        let encoded = encode_lsp_frame(&msg);
        let (decoded, consumed) = decode_lsp_frame(&encoded).unwrap();
        assert_eq!(decoded, msg);
        assert_eq!(consumed, encoded.len());
    }

    #[test]
    fn workspace_symbols_indexes_rust_and_swift_definitions() {
        let dir = std::env::temp_dir().join(format!(
            "mars-lsp-sym-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("sample.rs"),
            "pub struct TokenCounter {}\npub fn count_tokens() -> usize { 0 }\n",
        )
        .unwrap();
        std::fs::write(
            dir.join("view.swift"),
            "struct ChatHeader {}\nfunc renderHeader() {}\n",
        )
        .unwrap();

        let res = workspace_symbols(&dir, "token", 50).unwrap();
        assert_eq!(res["count"], 2);
        let swift = workspace_symbols(&dir, "Header", 50).unwrap();
        assert_eq!(swift["count"], 2);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn live_stdio_lsp_client_negotiates_syncs_diagnostics_and_queries() {
        let dir = std::env::temp_dir().join(format!(
            "mars-lsp-live-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let server_py = dir.join("mini_lsp.py");
        std::fs::write(
            &server_py,
            r#"import json, sys
def send(obj):
    raw = json.dumps(obj).encode("utf-8")
    sys.stdout.buffer.write(f"Content-Length: {len(raw)}\r\n\r\n".encode("ascii") + raw)
    sys.stdout.buffer.flush()
def recv():
    length = None
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            return None
        s = line.decode("ascii").strip()
        if not s:
            break
        if s.startswith("Content-Length:"):
            length = int(s.split(":", 1)[1].strip())
    return json.loads(sys.stdin.buffer.read(length).decode("utf-8"))
while True:
    msg = recv()
    if msg is None:
        break
    m = msg.get("method")
    mid = msg.get("id")
    if m == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"capabilities": {"hoverProvider": True, "definitionProvider": True, "referencesProvider": True, "renameProvider": True}}})
    elif m == "textDocument/didOpen":
        uri = msg["params"]["textDocument"]["uri"]
        send({"jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": {"uri": uri, "diagnostics": [{"severity": 1, "message": "unused variable x"}]}})
    elif m == "textDocument/hover":
        send({"jsonrpc": "2.0", "id": mid, "result": {"contents": "fn hello() -> ()"}})
    elif m == "textDocument/definition":
        send({"jsonrpc": "2.0", "id": mid, "result": {"uri": msg["params"]["textDocument"]["uri"], "range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 5}}}})
    elif m == "textDocument/references":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"uri": msg["params"]["textDocument"]["uri"]}]})
    elif m == "textDocument/completion":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"label": "hello_world"}]})
    elif m == "textDocument/documentSymbol":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"name": "hello", "kind": 12}]})
    elif m == "workspace/symbol":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"name": "hello", "kind": 12}]})
    elif m == "textDocument/rename":
        send({"jsonrpc": "2.0", "id": mid, "result": {"changes": {msg["params"]["textDocument"]["uri"]: [{"newText": msg["params"]["newName"]}]}}})
    elif m == "shutdown":
        send({"jsonrpc": "2.0", "id": mid, "result": None})
    elif m == "exit":
        break
"#,
        )
        .unwrap();

        let mut client =
            LspClient::start(Path::new("python3"), &[server_py.to_str().unwrap()], &dir).unwrap();
        assert_eq!(client.capabilities["hoverProvider"], true);
        assert!(client.is_alive());
        assert!(client.did_open("../escape.rs", "rust", "").is_err());

        client
            .did_open("main.rs", "rust", "fn hello() { let x = 1; }")
            .unwrap();
        let hover = client.hover("main.rs", 0, 3).unwrap();
        assert_eq!(hover["contents"], "fn hello() -> ()");
        assert_eq!(client.diagnostics_for("main.rs").len(), 1);
        assert_eq!(
            client.diagnostics_for("main.rs")[0]["message"],
            "unused variable x"
        );
        let def = client.definition("main.rs", 0, 3).unwrap();
        assert!(def["uri"].as_str().unwrap().ends_with("main.rs"));
        let refs = client.references("main.rs", 0, 3).unwrap();
        assert_eq!(refs.as_array().unwrap().len(), 1);
        let comp = client.completion("main.rs", 0, 5).unwrap();
        assert_eq!(comp[0]["label"], "hello_world");
        let doc_syms = client.document_symbols("main.rs").unwrap();
        assert_eq!(doc_syms[0]["name"], "hello");
        let ws_syms = client.workspace_symbol_query("hel").unwrap();
        assert_eq!(ws_syms[0]["name"], "hello");
        let ren = client.rename("main.rs", 0, 3, "greet").unwrap();
        assert!(ren["changes"].is_object());
        client.did_change("main.rs", 2, "fn greet() {}").unwrap();
        client.did_close("main.rs").unwrap();
        client.shutdown().unwrap();

        let _ = std::fs::remove_dir_all(dir);
    }
}
