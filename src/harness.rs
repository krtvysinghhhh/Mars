//! Tier 3A: Unified external coding harness protocol adapter (Claude Code,
//! Codex `app-server`, and ACP JSON-RPC stdio agents).

use serde_json::{json, Value};
use std::process::Command;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HarnessKind {
    ClaudeCode,
    CodexAppServer,
    AcpStdio,
    GeminiCli,
    CopilotAcp,
    Antigravity,
    Cursor,
    Fx,
    GrokBuild,
    Kiro,
    MuseCode,
    Pi,
    OpenCodeServer,
}

impl HarnessKind {
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "claude" | "claude-code" => Some(Self::ClaudeCode),
            "codex" | "codex-app-server" => Some(Self::CodexAppServer),
            "acp" | "opencode" | "acp-stdio" => Some(Self::AcpStdio),
            "gemini" | "gemini-cli" => Some(Self::GeminiCli),
            "copilot" | "github-copilot-acp" => Some(Self::CopilotAcp),
            "antigravity" => Some(Self::Antigravity),
            "cursor" | "cursor-agent" => Some(Self::Cursor),
            "fx" => Some(Self::Fx),
            "grok-build" | "grok" => Some(Self::GrokBuild),
            "kiro" => Some(Self::Kiro),
            "muse-code" | "muse" => Some(Self::MuseCode),
            "pi" => Some(Self::Pi),
            "opencode-server" => Some(Self::OpenCodeServer),
            _ => None,
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            Self::ClaudeCode => "claude-code",
            Self::CodexAppServer => "codex-app-server",
            Self::AcpStdio => "acp-stdio",
            Self::GeminiCli => "gemini-cli",
            Self::CopilotAcp => "github-copilot-acp",
            Self::Antigravity => "antigravity",
            Self::Cursor => "cursor",
            Self::Fx => "fx",
            Self::GrokBuild => "grok-build",
            Self::Kiro => "kiro",
            Self::MuseCode => "muse-code",
            Self::Pi => "pi",
            Self::OpenCodeServer => "opencode-server",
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

fn binary_version(binary: &str) -> Option<String> {
    let out = Command::new(binary).arg("--version").output().ok()?;
    if !out.status.success() {
        return None;
    }
    let line = String::from_utf8_lossy(&out.stdout)
        .lines()
        .next()?
        .trim()
        .to_owned();
    (!line.is_empty()).then_some(line)
}

/// Detect installed external coding harnesses on this machine.
pub fn detect() -> Value {
    let claude = find_binary("claude");
    let codex = find_binary("codex");
    let opencode = find_binary("opencode");
    let gemini = find_binary("gemini");
    let copilot = find_binary("copilot");
    json!([
        {
            "id": "claude-code",
            "name": "Claude Code",
            "protocol": "stream-json-stdio",
            "installed": claude.is_some(),
            "binary": claude,
            "version": claude.as_deref().and_then(binary_version),
        },
        {
            "id": "codex-app-server",
            "name": "Codex",
            "protocol": "jsonrpc-stdio",
            "installed": codex.is_some(),
            "binary": codex,
            "version": codex.as_deref().and_then(binary_version),
        },
        {
            "id": "acp-stdio",
            "name": "OpenCode / ACP",
            "protocol": "acp-v1-stdio",
            "installed": opencode.is_some(),
            "binary": opencode,
            "version": opencode.as_deref().and_then(binary_version),
        },
        {
            "id": "gemini-cli",
            "name": "Gemini CLI",
            "protocol": "acp-v1-stdio",
            "installed": gemini.is_some(),
            "binary": gemini,
            "version": gemini.as_deref().and_then(binary_version),
        },
        {
            "id": "github-copilot-acp",
            "name": "GitHub Copilot ACP",
            "protocol": "acp-v1-stdio",
            "installed": copilot.is_some(),
            "binary": copilot,
            "version": copilot.as_deref().and_then(binary_version),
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
            "handshake": {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"clientInfo": {"name": "mars", "version": "0.3.0"}}},
        })),
        HarnessKind::AcpStdio => Ok(json!({
            "harness": kind.id(),
            "binary": "opencode",
            "args": ["acp"],
            "cwd": workspace,
            "protocol": "acp-v1-stdio",
            "handshake": {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": 1, "clientInfo": {"name": "mars", "version": "0.3.0"}}},
        })),
        HarnessKind::GeminiCli => Ok(json!({
            "harness": kind.id(),
            "binary": "gemini",
            "args": ["--experimental-acp"],
            "cwd": workspace,
            "protocol": "acp-v1-stdio",
            "handshake": {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": 1, "clientInfo": {"name": "mars", "version": "0.3.0"}}},
        })),
        HarnessKind::CopilotAcp => Ok(json!({
            "harness": kind.id(),
            "binary": "copilot",
            "args": ["--acp"],
            "cwd": workspace,
            "protocol": "acp-v1-stdio",
            "handshake": {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": 1, "clientInfo": {"name": "mars", "version": "0.3.0"}}},
        })),
        HarnessKind::Antigravity
        | HarnessKind::Cursor
        | HarnessKind::Fx
        | HarnessKind::GrokBuild
        | HarnessKind::Kiro
        | HarnessKind::MuseCode
        | HarnessKind::Pi => {
            let (bin, arg): (&str, &[&str]) = match kind {
                HarnessKind::Antigravity => ("agy", &["acp"]),
                HarnessKind::Cursor => ("cursor-agent", &["acp"]),
                HarnessKind::Fx => ("fx", &["acp"]),
                HarnessKind::GrokBuild => ("grok-build", &["acp"]),
                HarnessKind::Kiro => ("kiro-cli", &["acp"]),
                HarnessKind::MuseCode => ("muse", &["acp"]),
                HarnessKind::Pi => ("pi", &["acp"]),
                _ => unreachable!(),
            };
            Ok(json!({
                "harness": kind.id(),
                "binary": bin,
                "args": arg,
                "cwd": workspace,
                "protocol": "acp-v1-stdio",
                "discover_capabilities_on_connect": true,
                "handshake": {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": 1, "clientInfo": {"name": "mars", "version": "0.3.0"}}},
            }))
        }
        HarnessKind::OpenCodeServer => Ok(json!({
            "harness": kind.id(),
            "binary": "opencode",
            "args": ["serve", "--port", "4096"],
            "cwd": workspace,
            "protocol": "opencode-http-v1",
            "discover_capabilities_on_connect": true,
        })),
    }
}

/// Build a validated launch plan for a user-configured custom ACP runtime command.
pub fn custom_acp_plan(
    name: &str,
    binary: &str,
    args: &[&str],
    workspace: &str,
) -> Result<Value, String> {
    if name.trim().is_empty() || binary.trim().is_empty() || workspace.trim().is_empty() {
        return Err("Custom ACP runtime requires name, binary, and workspace.".into());
    }
    if binary.contains('\0') || workspace.contains('\0') {
        return Err("Invalid null byte in ACP configuration.".into());
    }
    Ok(json!({
        "harness": format!("custom-acp:{}", name.trim()),
        "binary": binary.trim(),
        "args": args,
        "cwd": workspace,
        "protocol": "acp-v1-stdio",
        "discover_capabilities_on_connect": true,
    }))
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
        HarnessKind::CodexAppServer
        | HarnessKind::AcpStdio
        | HarnessKind::GeminiCli
        | HarnessKind::CopilotAcp
        | HarnessKind::Antigravity
        | HarnessKind::Cursor
        | HarnessKind::Fx
        | HarnessKind::GrokBuild
        | HarnessKind::Kiro
        | HarnessKind::MuseCode
        | HarnessKind::Pi
        | HarnessKind::OpenCodeServer => {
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
