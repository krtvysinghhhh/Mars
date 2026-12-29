//! Tier 3A: Unified external coding harness protocol adapter (Claude Code,
//! Codex `app-server`, and ACP JSON-RPC stdio agents).

use serde_json::{json, Value};
use std::process::Command;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HarnessKind {
    ClaudeCode,
    CodexAppServer,
    AcpStdio,
}

impl HarnessKind {
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "claude" | "claude-code" => Some(Self::ClaudeCode),
            "codex" | "codex-app-server" => Some(Self::CodexAppServer),
            "acp" | "opencode" => Some(Self::AcpStdio),
            _ => None,
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            Self::ClaudeCode => "claude-code",
            Self::CodexAppServer => "codex-app-server",
            Self::AcpStdio => "acp-stdio",
        }
    }
}

fn find_binary(name: &str) -> Option<String> {
    let out = Command::new("which").arg(name).output().ok()?;
    if !out.status.success() {
        return None;
    }
    let path = String::from_utf8_lossy(&out.stdout).trim().to_owned();
    (!path.is_empty()).then_some(path)
}

/// Detect installed external coding harnesses on this machine.
pub fn detect() -> Value {
    let claude = find_binary("claude");
    let codex = find_binary("codex");
    let opencode = find_binary("opencode");
    json!([
        {
            "id": "claude-code",
            "name": "Claude Code",
            "protocol": "stream-json-stdio",
            "installed": claude.is_some(),
            "binary": claude,
        },
        {
            "id": "codex-app-server",
            "name": "Codex",
            "protocol": "jsonrpc-stdio",
            "installed": codex.is_some(),
            "binary": codex,
        },
        {
            "id": "acp-stdio",
            "name": "OpenCode / ACP",
            "protocol": "acp-v1-stdio",
            "installed": opencode.is_some(),
            "binary": opencode,
        }
    ])
}

/// Build a structured launch & protocol handshake plan for an external harness.
pub fn launch_plan(kind: HarnessKind, workspace: &str, mode: &str) -> Result<Value, String> {
    if workspace.is_empty() || workspace.contains('\0') {
        return Err("Invalid workspace path.".into());
    }
    match kind {
        HarnessKind::ClaudeCode => {
            let perm = match mode {
                "plan" => "plan",
                "full-access" => "bypassPermissions",
                "auto-edits" => "acceptEdits",
                _ => "default",
            };
            Ok(json!({
                "harness": kind.id(),
                "binary": "claude",
                "args": ["--output-format", "stream-json", "--input-format", "stream-json", "--permission-mode", perm],
                "cwd": workspace,
                "protocol": "stream-json-stdio",
            }))
        }
        HarnessKind::CodexAppServer => Ok(json!({
            "harness": kind.id(),
            "binary": "codex",
            "args": ["app-server"],
            "cwd": workspace,
            "protocol": "jsonrpc-stdio",
            "handshake": {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"clientInfo": {"name": "mars", "version": "0.2.0"}}},
        })),
        HarnessKind::AcpStdio => Ok(json!({
            "harness": kind.id(),
            "binary": "opencode",
            "args": ["acp"],
            "cwd": workspace,
            "protocol": "acp-v1-stdio",
            "handshake": {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": 1, "clientInfo": {"name": "mars", "version": "0.2.0"}}},
        })),
    }
}

/// Normalize a raw JSON line from Claude Code, Codex, or ACP into a uniform Mars event.
pub fn normalize_event(kind: HarnessKind, raw_line: &str) -> Result<Value, String> {
    let val: Value = serde_json::from_str(raw_line).map_err(|_| "Malformed harness JSON.")?;
    match kind {
        HarnessKind::ClaudeCode => {
            let kind_str = val["type"].as_str().unwrap_or("unknown");
            match kind_str {
                "assistant" => Ok(json!({"event": "text", "payload": val["message"]})),
                "result" => {
                    Ok(json!({"event": "turn_completed", "is_error": val["is_error"] == true}))
                }
                _ => Ok(json!({"event": kind_str, "raw": val})),
            }
        }
        HarnessKind::CodexAppServer | HarnessKind::AcpStdio => {
            if let Some(method) = val["method"].as_str() {
                let mapped = match method {
                    "item/agentMessage/delta" | "session/update" => "text_delta",
                    "item/commandExecution/requestApproval"
                    | "item/fileChange/requestApproval"
                    | "session/request_permission" => "approval_request",
                    "turn/completed" => "turn_completed",
                    other => other,
                };
                Ok(json!({"event": mapped, "id": val["id"], "params": val["params"]}))
            } else {
                Ok(
                    json!({"event": "rpc_response", "id": val["id"], "result": val["result"], "error": val["error"]}),
                )
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn harness_plan_and_event_normalization_cover_all_protocols() {
        let claude = launch_plan(HarnessKind::ClaudeCode, "/tmp/ws", "plan").unwrap();
        assert_eq!(claude["args"][5], "plan");

        let codex = launch_plan(HarnessKind::CodexAppServer, "/tmp/ws", "default").unwrap();
        assert_eq!(codex["handshake"]["method"], "initialize");

        let ev = normalize_event(
            HarnessKind::CodexAppServer,
            r#"{"jsonrpc":"2.0","id":9,"method":"item/commandExecution/requestApproval","params":{"cmd":"cargo test"}}"#,
        )
        .unwrap();
        assert_eq!(ev["event"], "approval_request");
    }
}
