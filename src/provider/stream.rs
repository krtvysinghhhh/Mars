//! Streaming SSE/JSON/EventStream parser, usage aggregation, tool accumulation, and HTTP dispatch.

use super::*;

pub(super) const STREAM_DEADLINE: Duration = Duration::from_secs(90);

/// A lost response, gateway timeout or reset can mean a POST was already
/// accepted. Only retry connect failures and explicit service refusals.
/// Catalog reads have a separate policy for idempotent GET requests.
pub(crate) fn send_retry_delay(error: &Error, used: u8) -> Option<Duration> {
    if used >= 2 {
        return None;
    }
    let backoff = Duration::from_millis(300 << used);
    let jitter = Duration::from_millis(((used as u64) * 37 + 11) % 120);
    match error {
        Error::Connect => Some(backoff + jitter),
        Error::Http(429 | 503, Some(value)) => {
            let seconds = value.parse::<u64>().ok()?;
            (seconds <= 30).then(|| backoff.max(Duration::from_secs(seconds)))
        }
        Error::Http(503, None) => Some(backoff + jitter),
        _ => None,
    }
}

pub(super) fn network(e: reqwest::Error) -> Error {
    if e.is_timeout() {
        Error::Timeout
    } else if e.is_connect() {
        Error::Connect
    } else {
        Error::Network
    }
}
pub(crate) fn client() -> Result<&'static reqwest::Client, Error> {
    static CLIENT: std::sync::OnceLock<Result<reqwest::Client, reqwest::Error>> =
        std::sync::OnceLock::new();
    CLIENT
        .get_or_init(|| {
            reqwest::Client::builder()
                .no_proxy()
                .retry(reqwest::retry::never())
                .dns_resolver(std::sync::Arc::new(crate::routing::PublicDns))
                .redirect(reqwest::redirect::Policy::none())
                .pool_max_idle_per_host(2)
                .pool_idle_timeout(Duration::from_secs(20))
                .connect_timeout(Duration::from_secs(10))
                .timeout(Duration::from_secs(90))
                .build()
        })
        .as_ref()
        .map_err(|_| Error::Network)
}
/// Only provider-reported numbers. Cache semantics and totals vary by provider.
#[derive(Default, Debug, PartialEq, Eq)]
pub struct Usage {
    pub input: Option<u64>,
    pub output: Option<u64>,
    pub total: Option<u64>,
    pub cache_read: Option<u64>,
    pub cache_write: Option<u64>,
}
impl Usage {
    pub(super) fn observe(&mut self, format: Format, event: &Value) {
        let (usage, input, output, total) = match format {
            Format::Chat => {
                let Some(u) = event.get("usage") else { return };
                self.cache_read = u["prompt_tokens_details"]["cached_tokens"]
                    .as_u64()
                    .or(self.cache_read);
                (u, "prompt_tokens", "completion_tokens", "total_tokens")
            }
            Format::Responses => {
                let u = &event["response"]["usage"];
                self.cache_read = u["input_tokens_details"]["cached_tokens"]
                    .as_u64()
                    .or(self.cache_read);
                (u, "input_tokens", "output_tokens", "total_tokens")
            }
            Format::Gemini => {
                let Some(u) = event.get("usageMetadata") else {
                    return;
                };
                self.cache_read = u["cachedContentTokenCount"].as_u64().or(self.cache_read);
                (
                    u,
                    "promptTokenCount",
                    "candidatesTokenCount",
                    "totalTokenCount",
                )
            }
            Format::Claude => {
                let u = event.pointer("/message/usage").unwrap_or(&event["usage"]);
                self.cache_read = u["cache_read_input_tokens"].as_u64().or(self.cache_read);
                self.cache_write = u["cache_creation_input_tokens"]
                    .as_u64()
                    .or(self.cache_write);
                (u, "input_tokens", "output_tokens", "total_tokens")
            }
            Format::Bedrock => return,
        };
        self.input = usage[input].as_u64().or(self.input);
        self.output = usage[output].as_u64().or(self.output);
        self.total = usage[total].as_u64().or(self.total);
    }
}

#[derive(Default)]
pub(super) struct Parser {
    pub(super) usage: Usage,
    line: Vec<u8>,
    data: String,
    total: usize,
    cr: bool,
    started: bool,
    allow_tools: bool,
    pub(super) tools: ToolBucket,
}
impl Parser {
    pub(super) fn tooled() -> Self {
        Self {
            allow_tools: true,
            ..Self::default()
        }
    }
    pub(super) fn push(
        &mut self,
        bytes: &[u8],
        format: Format,
        cancel: &AtomicBool,
        emit: &mut impl FnMut(&str),
    ) -> Result<bool, Error> {
        let mut remaining = bytes;
        while !remaining.is_empty() {
            if cancel.load(Ordering::Acquire) {
                return Err(Error::Cancelled);
            }
            if self.cr {
                self.cr = false;
                if remaining[0] == b'\n' {
                    self.total += 1;
                    if self.total > 8 * 1024 * 1024 {
                        return Err(Error::Oversize);
                    }
                    remaining = &remaining[1..];
                    continue;
                }
            }
            let n = remaining
                .iter()
                .position(|b| matches!(b, b'\r' | b'\n'))
                .unwrap_or(remaining.len());
            let complete = n < remaining.len();
            self.total += n + usize::from(complete);
            if self.total > 8 * 1024 * 1024 || self.line.len() + n > 65536 {
                return Err(Error::Oversize);
            }
            self.line.extend_from_slice(&remaining[..n]);
            if !complete {
                break;
            }
            self.cr = remaining[n] == b'\r';
            remaining = &remaining[n + 1..];
            if self.line(format, cancel, emit)? {
                return Ok(true);
            }
        }
        Ok(false)
    }
    fn dispatch_pending(
        &mut self,
        format: Format,
        cancel: &AtomicBool,
        emit: &mut impl FnMut(&str),
    ) -> Result<bool, Error> {
        let data = self.data.trim();
        let done = !data.is_empty()
            && dispatch_with(
                format,
                data,
                &mut |delta| {
                    // Several text parts can arrive in one event. The caller can
                    // cancel during any of them, including the final callback.
                    if !cancel.load(Ordering::Acquire) {
                        emit(delta)
                    }
                },
                &mut self.usage,
                self.allow_tools,
                &mut self.tools,
            )?;
        self.data.clear();
        if cancel.load(Ordering::Acquire) {
            Err(Error::Cancelled)
        } else {
            Ok(done)
        }
    }
    fn line(
        &mut self,
        format: Format,
        cancel: &AtomicBool,
        emit: &mut impl FnMut(&str),
    ) -> Result<bool, Error> {
        let mut line = std::str::from_utf8(&self.line).map_err(|_| Error::Protocol)?;
        if !self.started {
            line = line.strip_prefix('\u{feff}').unwrap_or(line);
            self.started = true
        }
        if line.is_empty() && !self.data.is_empty() {
            self.line.clear();
            return self.dispatch_pending(format, cancel, emit);
        }
        let (field, value) = line.split_once(':').unwrap_or((line, ""));
        if field == "data" {
            if self.data.len() + value.len() + 1 > 262144 {
                return Err(Error::Oversize);
            }
            self.data.push_str(value.strip_prefix(' ').unwrap_or(value));
            self.data.push(char::from(10));
        }
        self.line.clear();
        Ok(false)
    }
    pub(super) fn finish(
        &mut self,
        format: Format,
        cancel: &AtomicBool,
        emit: &mut impl FnMut(&str),
    ) -> Result<(), Error> {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        if (!self.line.is_empty() && self.line(format, cancel, emit)?)
            || self.dispatch_pending(format, cancel, emit)?
        {
            Ok(())
        } else {
            Err(Error::Interrupted)
        }
    }
}
pub fn decode(
    format: Format,
    mut reader: impl BufRead,
    cancel: &AtomicBool,
    mut emit: impl FnMut(&str),
) -> Result<(), Error> {
    let mut p = Parser::default();
    let mut buf = [0; 8192];
    loop {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        let n = reader.read(&mut buf).map_err(|_| Error::Interrupted)?;
        if n == 0 {
            return p.finish(format, cancel, &mut emit);
        }
        if p.push(&buf[..n], format, cancel, &mut emit)? {
            return Ok(());
        }
    }
}
pub(super) struct ToolSlot {
    key: String,
    id: String,
    name: String,
    pub(super) arguments: String,
    base: Option<Value>,
}

#[derive(Default)]
pub(super) struct ToolBucket {
    slots: Vec<ToolSlot>,
}

impl ToolBucket {
    fn slot(&mut self, key: &str) -> Result<&mut ToolSlot, Error> {
        if let Some(index) = self.slots.iter().position(|slot| slot.key == key) {
            return Ok(&mut self.slots[index]);
        }
        if self.slots.len() >= tools::MAX_TOOL_CALLS_PER_STEP {
            return Err(Error::Oversize);
        }
        self.slots.push(ToolSlot {
            key: key.to_owned(),
            id: String::new(),
            name: String::new(),
            arguments: String::new(),
            base: None,
        });
        Ok(self.slots.last_mut().expect("slot"))
    }
    fn merge(target: &mut String, value: Option<&str>) -> Result<(), Error> {
        let Some(value) = value.filter(|value| !value.is_empty()) else {
            return Ok(());
        };
        if target.is_empty() {
            *target = value.to_owned();
            Ok(())
        } else if target == value {
            Ok(())
        } else {
            Err(Error::Protocol)
        }
    }
    fn append(target: &mut String, part: &str) -> Result<(), Error> {
        if target.len() + part.len() > tools::MAX_TOOL_ARGUMENT_BYTES {
            return Err(Error::Oversize);
        }
        target.push_str(part);
        Ok(())
    }
    fn chat_fragment(
        &mut self,
        key: &str,
        id: Option<&str>,
        name: Option<&str>,
        arguments: Option<&str>,
    ) -> Result<(), Error> {
        let slot = self.slot(key)?;
        Self::merge(&mut slot.id, id)?;
        Self::merge(&mut slot.name, name)?;
        if let Some(arguments) = arguments {
            Self::append(&mut slot.arguments, arguments)?;
        }
        Ok(())
    }
    fn claude_start(
        &mut self,
        key: &str,
        id: Option<&str>,
        name: Option<&str>,
        input: Option<&Value>,
    ) -> Result<(), Error> {
        let slot = self.slot(key)?;
        Self::merge(&mut slot.id, id)?;
        Self::merge(&mut slot.name, name)?;
        if let Some(value) = input {
            if value.as_object().is_some_and(|object| !object.is_empty()) {
                slot.base = Some(value.clone());
            }
        }
        Ok(())
    }
    fn claude_delta(&mut self, key: &str, part: &str) -> Result<(), Error> {
        let slot = self.slot(key)?;
        Self::append(&mut slot.arguments, part)
    }
    fn complete(&mut self, name: &str, args: &Value) -> Result<(), Error> {
        if self.slots.len() >= tools::MAX_TOOL_CALLS_PER_STEP {
            return Err(Error::Oversize);
        }
        if !args.is_object() {
            return Err(Error::Protocol);
        }
        let arguments = args.to_string();
        if arguments.len() > tools::MAX_TOOL_ARGUMENT_BYTES {
            return Err(Error::Oversize);
        }
        let index = self.slots.len();
        self.slots.push(ToolSlot {
            key: format!("gemini:{index}"),
            id: format!("call_{index}"),
            name: name.to_owned(),
            arguments,
            base: None,
        });
        Ok(())
    }
    pub(super) fn responses_item(
        &mut self,
        key: &str,
        call_id: Option<&str>,
        name: Option<&str>,
        arguments: Option<&str>,
        done: bool,
    ) -> Result<(), Error> {
        let slot = self.slot(key)?;
        Self::merge(&mut slot.id, call_id)?;
        Self::merge(&mut slot.name, name)?;
        if let Some(arguments) = arguments.filter(|arguments| !arguments.is_empty()) {
            if done || slot.arguments.is_empty() {
                if arguments.len() > tools::MAX_TOOL_ARGUMENT_BYTES {
                    return Err(Error::Oversize);
                }
                slot.arguments = arguments.to_owned();
            }
        }
        Ok(())
    }
    pub(super) fn responses_slot(&mut self, item_id: &str) -> Result<&mut ToolSlot, Error> {
        if let Some(index) = self
            .slots
            .iter()
            .position(|slot| slot.key == item_id || slot.id == item_id)
        {
            return Ok(&mut self.slots[index]);
        }
        self.slot(item_id)
    }
    pub(super) fn take(&mut self) -> Result<Vec<ToolCall>, Error> {
        let slots = std::mem::take(&mut self.slots);
        if slots.len() > tools::MAX_TOOL_CALLS_PER_STEP {
            return Err(Error::Oversize);
        }
        let mut calls = Vec::with_capacity(slots.len());
        for (index, slot) in slots.into_iter().enumerate() {
            let id = if slot.id.is_empty() {
                format!("call_{index}")
            } else {
                slot.id
            };
            if !tools::valid_call_id(&id) || !tools::valid_name(&slot.name) {
                return Err(Error::Protocol);
            }
            let mut arguments = slot.arguments;
            if arguments.trim().is_empty() {
                arguments = match &slot.base {
                    Some(value) if value.as_object().is_some_and(|object| !object.is_empty()) => {
                        value.to_string()
                    }
                    _ => "{}".into(),
                };
            }
            if arguments.len() > tools::MAX_TOOL_ARGUMENT_BYTES {
                return Err(Error::Oversize);
            }
            let parsed: Value = serde_json::from_str(&arguments).map_err(|_| Error::Protocol)?;
            if !parsed.is_object() {
                return Err(Error::Protocol);
            }
            calls.push(ToolCall {
                id,
                name: slot.name,
                arguments,
            });
        }
        Ok(calls)
    }
}

#[cfg(test)]
pub(super) fn dispatch(
    format: Format,
    data: &str,
    emit: &mut impl FnMut(&str),
    usage: &mut Usage,
) -> Result<bool, Error> {
    let mut none = ToolBucket::default();
    dispatch_with(format, data, emit, usage, false, &mut none)
}

pub(super) fn dispatch_with(
    format: Format,
    data: &str,
    emit: &mut impl FnMut(&str),
    usage: &mut Usage,
    allow_tools: bool,
    calls: &mut ToolBucket,
) -> Result<bool, Error> {
    if data == "[DONE]" && format == Format::Chat {
        return Ok(true);
    }
    let v: Value = serde_json::from_str(data).map_err(|_| Error::Protocol)?;
    if !v["error"].is_null() {
        return Err(provider_error(&v["error"]));
    }
    if v["type"] == "error" {
        return Err(provider_error(&v));
    }
    if format == Format::Responses {
        if v["type"] == "response.failed" {
            return Err(provider_error(&v["response"]["error"]));
        }
        usage.observe(format, &v);
        return responses::event(&v, emit, calls, allow_tools);
    }
    // A tool payload must never be accepted as a successful text answer when
    // tools were not explicitly requested and advertised. In tool mode, only
    // declared client tools are accumulated; provider-hosted tools fail closed.
    match format {
        Format::Chat => {
            let delta = &v["choices"][0]["delta"];
            if !delta["refusal"].is_null() {
                return Err(Error::Provider);
            }
            let has_tool_delta = !delta["function_call"].is_null()
                || delta["tool_calls"]
                    .as_array()
                    .is_some_and(|list| !list.is_empty());
            if has_tool_delta {
                if !allow_tools {
                    return Err(Error::ToolRequested);
                }
                if let Some(list) = delta["tool_calls"].as_array() {
                    for (position, call) in list.iter().enumerate() {
                        let index = call["index"].as_u64().unwrap_or(position as u64);
                        if index > 64 {
                            return Err(Error::Oversize);
                        }
                        let function = &call["function"];
                        calls.chat_fragment(
                            &format!("chat:{index}"),
                            call["id"].as_str(),
                            function["name"].as_str(),
                            function["arguments"].as_str(),
                        )?;
                    }
                }
                if let Some(function) = delta["function_call"].as_object() {
                    calls.chat_fragment(
                        "chat:legacy",
                        None,
                        function.get("name").and_then(Value::as_str),
                        function.get("arguments").and_then(Value::as_str),
                    )?;
                }
            }
        }
        Format::Claude => {
            let block = &v["content_block"];
            if let Some(kind) = block["type"].as_str() {
                if matches!(kind, "tool_use" | "server_tool_use" | "mcp_tool_use") {
                    if kind != "tool_use" || !allow_tools {
                        return Err(Error::ToolRequested);
                    }
                    let index = v["index"].as_u64().unwrap_or(0);
                    if index > 64 {
                        return Err(Error::Oversize);
                    }
                    calls.claude_start(
                        &format!("claude:{index}"),
                        block["id"].as_str(),
                        block["name"].as_str(),
                        block.get("input"),
                    )?;
                }
            }
            if v["type"] == "content_block_delta" && v["delta"]["type"] == "input_json_delta" {
                if !allow_tools {
                    return Err(Error::ToolRequested);
                }
                let index = v["index"].as_u64().unwrap_or(0);
                if index > 64 {
                    return Err(Error::Oversize);
                }
                let partial = v["delta"]["partial_json"].as_str().ok_or(Error::Protocol)?;
                calls.claude_delta(&format!("claude:{index}"), partial)?;
            }
        }
        Format::Gemini => {
            let mut tool_parts = Vec::new();
            let mut code_execution = false;
            if let Some(parts) = v
                .pointer("/candidates/0/content/parts")
                .and_then(Value::as_array)
            {
                for part in parts {
                    if !part["executableCode"].is_null() || !part["codeExecutionResult"].is_null() {
                        code_execution = true;
                    }
                    if let Some(call) = part["functionCall"].as_object() {
                        tool_parts.push(Value::Object(call.clone()));
                    }
                }
            }
            if code_execution || (!tool_parts.is_empty() && !allow_tools) {
                return Err(Error::ToolRequested);
            }
            for call in tool_parts {
                let name = call["name"].as_str().ok_or(Error::Protocol)?;
                let args = call.get("args").cloned().unwrap_or_else(|| json!({}));
                calls.complete(name, &args)?;
            }
        }
        Format::Responses | Format::Bedrock => unreachable!(),
    }
    usage.observe(format, &v);
    let text = match format {
        Format::Chat => v["choices"][0]["delta"].get("content"),
        Format::Claude if v["type"] == "message_stop" => return Ok(true),
        Format::Claude => v["delta"].get("text"),
        Format::Gemini => {
            if let Some(parts) = v
                .pointer("/candidates/0/content/parts")
                .and_then(Value::as_array)
            {
                for part in parts {
                    if part["thought"] != true {
                        if let Some(t) = part["text"].as_str() {
                            emit(t)
                        }
                    }
                }
            }
            if let Some(reason) = v
                .pointer("/candidates/0/finishReason")
                .and_then(Value::as_str)
            {
                return match reason {
                    "STOP" => Ok(true),
                    "MAX_TOKENS" => Err(Error::Truncated),
                    _ => Err(Error::Provider),
                };
            }
            None
        }
        Format::Responses | Format::Bedrock => unreachable!(),
    };
    if let Some(t) = text.and_then(Value::as_str) {
        emit(t)
    }
    // An end marker after a truncated or tool-only result must not turn a
    // partial answer into a completed history entry.
    let reason = match format {
        Format::Chat => v["choices"][0].get("finish_reason"),
        Format::Claude => v["delta"].get("stop_reason"),
        Format::Gemini | Format::Responses | Format::Bedrock => None,
    };
    match reason.and_then(Value::as_str) {
        Some("length" | "max_tokens" | "model_context_window_exceeded") => Err(Error::Truncated),
        Some("tool_calls" | "function_call" | "tool_use") => {
            if allow_tools {
                Ok(false)
            } else {
                Err(Error::ToolRequested)
            }
        }
        Some("content_filter" | "error" | "refusal") => Err(Error::Provider),
        _ => Ok(false),
    }
}

// Local reservations, not measured provider usage. A PDF may contain
// compressed pages and text, so a byte/4 estimate would be misleading.
