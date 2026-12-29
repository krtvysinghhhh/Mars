//! Typed tool definitions, calls and results shared by agent providers and
//! the permission-bound executor. Arguments are always validated JSON.
use serde_json::{json, Value};

pub const MAX_TOOL_CALLS_PER_STEP: usize = 8;
pub const MAX_TOOL_CALLS_PER_RUN: usize = 32;
pub const MAX_TOOL_ARGUMENT_BYTES: usize = 65536;
pub const MAX_TOOL_RESULT_BYTES: usize = 262144;
pub const MAX_TOOL_NAME: usize = 64;
pub const MAX_TOOL_SCHEMA_BYTES: usize = 32768;

#[derive(Debug, Clone, PartialEq)]
pub struct ToolDefinition {
    pub name: String,
    pub description: String,
    pub parameters: Value,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToolCall {
    pub id: String,
    pub name: String,
    pub arguments: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToolResult {
    pub call_id: String,
    pub name: String,
    pub content: String,
    pub is_error: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Permission {
    Delegate,
    Read,
    Write,
    Execute,
    External,
}

impl ToolDefinition {
    pub fn validate(&self) -> bool {
        valid_name(&self.name)
            && !self.description.is_empty()
            && self.description.len() <= 1024
            && self.parameters.is_object()
            && serde_json::to_vec(&self.parameters)
                .map(|bytes| bytes.len() <= MAX_TOOL_SCHEMA_BYTES)
                .unwrap_or(false)
    }
    pub fn schema_bytes(&self) -> usize {
        serde_json::to_vec(&json!({
            "name": self.name,
            "description": self.description,
            "parameters": self.parameters
        }))
        .map(|bytes| bytes.len())
        .unwrap_or(MAX_TOOL_SCHEMA_BYTES)
    }
    pub fn schema_bytes_all(tools: &[ToolDefinition]) -> usize {
        tools.iter().map(Self::schema_bytes).sum()
    }
}

pub fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= MAX_TOOL_NAME
        && name.bytes().enumerate().all(|(i, b)| {
            b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || (i > 0 && b == b'-')
        })
}

pub fn valid_call_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.' | b':'))
}

impl ToolCall {
    pub fn validate(&self) -> Result<Value, String> {
        if !valid_call_id(&self.id) {
            return Err("Invalid tool call ID".into());
        }
        if !valid_name(&self.name) {
            return Err("Unknown or invalid tool name".into());
        }
        if self.arguments.len() > MAX_TOOL_ARGUMENT_BYTES {
            return Err("Tool arguments are too large".into());
        }
        let value: Value = if self.arguments.trim().is_empty() {
            json!({})
        } else {
            serde_json::from_str(&self.arguments).map_err(|_| "Tool arguments must be JSON")?
        };
        if !value.is_object() {
            return Err("Tool arguments must be a JSON object".into());
        }
        Ok(value)
    }
    pub fn digest(&self) -> String {
        use sha2::{Digest, Sha256};
        let mut hash = Sha256::new();
        hash.update(self.name.as_bytes());
        hash.update([0]);
        hash.update(self.arguments.as_bytes());
        crate::policy::hex(&hash.finalize())
    }
}

pub(crate) fn truncate_utf8(text: &mut String, limit: usize) {
    let mut end = limit.min(text.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text.truncate(end);
}

impl ToolResult {
    pub fn bounded(mut self) -> Self {
        if self.content.len() > MAX_TOOL_RESULT_BYTES {
            truncate_utf8(&mut self.content, MAX_TOOL_RESULT_BYTES);
            self.content.push_str("\n[result truncated]");
            self.is_error = true;
        }
        self
    }
    pub fn error(call: &ToolCall, message: impl Into<String>) -> Self {
        Self {
            call_id: call.id.clone(),
            name: call.name.clone(),
            content: message.into(),
            is_error: true,
        }
        .bounded()
    }
}

pub fn permission(name: &str) -> Option<Permission> {
    match name {
        "delegate" => Some(Permission::Delegate),
        "list_dir" | "read_file" | "search_text" => Some(Permission::Read),
        "write_file" | "edit_file" => Some(Permission::Write),
        "run_command" => Some(Permission::Execute),
        _ if name.starts_with("mcp__") => Some(Permission::External),
        _ => None,
    }
}

pub fn definitions() -> Vec<ToolDefinition> {
    vec![
        ToolDefinition {
            name: "delegate".into(),
            description: "Delegate a focused research question to an isolated child using the same model. No chat history, commands, external tools, writes or further delegation. At most two parallel tasks; four reads per child.".into(),
            parameters: json!({"type":"object","properties":{"task":{"type":"string","maxLength":4096}},"required":["task"],"additionalProperties":false}),
        },
        ToolDefinition {
            name: "list_dir".into(),
            description: "List regular entries in a workspace-relative directory. Hidden and sensitive names are omitted.".into(),
            parameters: json!({
                "type": "object",
                "properties": {"path": {"type": "string", "description": "Workspace-relative directory, empty for root"}},
                "additionalProperties": false
            }),
        },
        ToolDefinition {
            name: "read_file".into(),
            description: "Read a bounded UTF-8 text file inside the workspace.".into(),
            parameters: json!({
                "type": "object",
                "properties": {"path": {"type": "string"}},
                "required": ["path"],
                "additionalProperties": false
            }),
        },
        ToolDefinition {
            name: "search_text".into(),
            description: "Search UTF-8 text files inside a workspace-relative directory for a literal string.".into(),
            parameters: json!({
                "type": "object",
                "properties": {
                    "path": {"type": "string"},
                    "query": {"type": "string"},
                    "max_results": {"type": "integer", "minimum": 1, "maximum": 100}
                },
                "required": ["query"],
                "additionalProperties": false
            }),
        },
        ToolDefinition {
            name: "write_file".into(),
            description: "Create or replace a UTF-8 text file inside the workspace. Requires explicit approval of the previewed diff.".into(),
            parameters: json!({
                "type": "object",
                "properties": {
                    "path": {"type": "string"},
                    "content": {"type": "string"}
                },
                "required": ["path", "content"],
                "additionalProperties": false
            }),
        },
        ToolDefinition {
            name: "edit_file".into(),
            description: "Apply a targeted exact or line-fuzzy search-and-replace edit to an existing UTF-8 workspace file, preserving CRLF and BOM. Requires explicit approval of the previewed diff.".into(),
            parameters: json!({
                "type": "object",
                "properties": {
                    "path": {"type": "string"},
                    "old_text": {"type": "string"},
                    "new_text": {"type": "string"},
                    "replace_all": {"type": "boolean"}
                },
                "required": ["path", "old_text", "new_text"],
                "additionalProperties": false
            }),
        },
        ToolDefinition {
            name: "run_command".into(),
            description: "macOS sandbox, approval per call. /usr/bin/wc, /usr/bin/head, /usr/bin/tail or /bin/cat take exactly one workspace-relative text file as input via stdin. /bin/echo takes text, /bin/sleep takes integer seconds. No writes, network, shell or subprocesses.".into(),
            parameters: json!({
                "type": "object",
                "properties": {
                    "program": {"type": "string"},
                    "args": {"type": "array", "items": {"type": "string"}, "maxItems": 64},
                    "timeout_seconds": {"type": "integer", "minimum": 1, "maximum": 60}
                },
                "required": ["program"],
                "additionalProperties": false
            }),
        },
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn definitions_are_bounded_and_unique() {
        let tools = definitions();
        let mut names: Vec<_> = tools.iter().map(|tool| tool.name.as_str()).collect();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), tools.len());
        assert!(tools.iter().all(ToolDefinition::validate));
        assert!(ToolDefinition::schema_bytes_all(&tools) <= MAX_TOOL_SCHEMA_BYTES * tools.len());
    }

    #[test]
    fn calls_require_strict_object_arguments() {
        let valid = ToolCall {
            id: "call-1".into(),
            name: "read_file".into(),
            arguments: r#"{"path":"src/main.rs"}"#.into(),
        };
        assert_eq!(valid.validate().unwrap()["path"], "src/main.rs");
        for (id, name, args) in [
            ("bad id", "read_file", "{}"),
            ("call-1", "Read File", "{}"),
            ("call-1", "read_file", "[]"),
            ("call-1", "read_file", "not json"),
        ] {
            let call = ToolCall {
                id: id.into(),
                name: name.into(),
                arguments: args.into(),
            };
            assert!(call.validate().is_err(), "{id} {name} {args}");
        }
        let call = ToolCall {
            id: "call-1".into(),
            name: "read_file".into(),
            arguments: "{}".into(),
        };
        assert_eq!(call.digest(), call.digest());
        assert_ne!(
            call.digest(),
            ToolCall {
                arguments: "{\"a\":1}".into(),
                ..call
            }
            .digest()
        );
        let huge = ToolResult {
            call_id: "call-1".into(),
            name: "read_file".into(),
            content: "x".repeat(MAX_TOOL_RESULT_BYTES + 10),
            is_error: false,
        }
        .bounded();
        assert!(huge.is_error && huge.content.len() <= MAX_TOOL_RESULT_BYTES + 64);
    }
}
