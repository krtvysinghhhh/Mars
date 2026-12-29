//! Mars as a workspace-confined MCP Server (JSON-RPC 2.0 over stdio).
//!
//! Exposes Mars's safe `list_dir`, `read_file`, `search_text`, and `git_status`
//! tools (and opt-in `edit_file` when `allow_write` is true) to external MCP
//! clients like Claude Code, Cursor, or OpenCode.

use crate::{git_actions, workspace};
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};
use std::path::Path;

pub fn handle_request(workspace_root: &Path, allow_write: bool, req: &Value) -> Option<Value> {
    let id = req.get("id").cloned();
    let method = req["method"].as_str()?;
    let reply = |result: Value| -> Option<Value> {
        id.clone()
            .map(|i| json!({"jsonrpc": "2.0", "id": i, "result": result}))
    };
    let error = |code: i64, msg: &str| -> Option<Value> {
        id.clone()
            .map(|i| json!({"jsonrpc": "2.0", "id": i, "error": {"code": code, "message": msg}}))
    };

    match method {
        "initialize" => reply(json!({
            "protocolVersion": "2025-03-26",
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "mars-mcp-server", "version": "0.2.0"}
        })),
        "notifications/initialized" => None,
        "tools/list" => {
            let mut tools = vec![
                json!({
                    "name": "list_dir",
                    "description": "List files in a workspace-relative directory.",
                    "inputSchema": {"type": "object", "properties": {"path": {"type": "string"}}}
                }),
                json!({
                    "name": "read_file",
                    "description": "Read a bounded UTF-8 file inside the workspace.",
                    "inputSchema": {"type": "object", "properties": {"path": {"type": "string"}}, "required": ["path"]}
                }),
                json!({
                    "name": "search_text",
                    "description": "Search UTF-8 text inside workspace files.",
                    "inputSchema": {"type": "object", "properties": {"query": {"type": "string"}}, "required": ["query"]}
                }),
                json!({
                    "name": "git_status",
                    "description": "Inspect local Git branch and working-tree status.",
                    "inputSchema": {"type": "object", "properties": {}}
                }),
            ];
            if allow_write {
                tools.push(json!({
                    "name": "edit_file",
                    "description": "Apply a targeted search-and-replace edit inside the workspace.",
                    "inputSchema": {
                        "type": "object",
                        "properties": {
                            "path": {"type": "string"},
                            "old_text": {"type": "string"},
                            "new_text": {"type": "string"}
                        },
                        "required": ["path", "old_text", "new_text"]
                    }
                }));
            }
            reply(json!({"tools": tools}))
        }
        "tools/call" => {
            let name = req["params"]["name"].as_str().unwrap_or("");
            let args = &req["params"]["arguments"];
            let res: Result<String, String> = match name {
                "list_dir" => {
                    let p = args["path"].as_str().unwrap_or("");
                    workspace::list_dir(workspace_root, p).map(|v| v.join("\n"))
                }
                "read_file" => {
                    let p = args["path"].as_str().unwrap_or("");
                    workspace::read_file(workspace_root, p)
                }
                "search_text" => {
                    let q = args["query"].as_str().unwrap_or("");
                    workspace::search_text(workspace_root, q, "", 30).map(|v| v.join("\n"))
                }
                "git_status" => git_actions::status(workspace_root).map(|v| v.to_string()),
                "edit_file" if allow_write => {
                    let p = args["path"].as_str().unwrap_or("");
                    let old = args["old_text"].as_str().unwrap_or("");
                    let new = args["new_text"].as_str().unwrap_or("");
                    workspace::patch::apply_edit(workspace_root, p, old, new, false)
                        .map(|v| v.to_string())
                }
                _ => Err("Unknown or disallowed tool.".into()),
            };
            match res {
                Ok(text) => {
                    reply(json!({"content": [{"type": "text", "text": text}], "isError": false}))
                }
                Err(msg) => {
                    reply(json!({"content": [{"type": "text", "text": msg}], "isError": true}))
                }
            }
        }
        _ => error(-32601, "Method not found"),
    }
}

/// Serve JSON-RPC 2.0 MCP requests line-by-line on stdio until EOF.
pub fn serve_stdio(workspace_root: &Path, allow_write: bool) -> Result<(), String> {
    let text = workspace_root.to_str().ok_or("Invalid workspace path.")?;
    let root = workspace::canonical_root(text).map_err(|_| "Invalid workspace directory.")?;
    let stdin = io::stdin();
    let mut stdout = io::stdout().lock();
    for line in stdin.lock().lines() {
        let Ok(raw) = line else { break };
        if raw.trim().is_empty() {
            continue;
        }
        if raw.len() > 2 * 1024 * 1024 {
            continue;
        }
        if let Ok(req) = serde_json::from_str::<Value>(&raw) {
            if let Some(resp) = handle_request(&root, allow_write, &req) {
                let _ = writeln!(stdout, "{resp}");
                let _ = stdout.flush();
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mcp_server_lists_readonly_vs_write_tools() {
        let tmp = std::env::temp_dir();
        let ro = handle_request(
            &tmp,
            false,
            &json!({"jsonrpc":"2.0","id":1,"method":"tools/list"}),
        )
        .unwrap();
        assert_eq!(ro["result"]["tools"].as_array().unwrap().len(), 4);

        let rw = handle_request(
            &tmp,
            true,
            &json!({"jsonrpc":"2.0","id":2,"method":"tools/list"}),
        )
        .unwrap();
        assert_eq!(rw["result"]["tools"].as_array().unwrap().len(), 5);
    }
}
