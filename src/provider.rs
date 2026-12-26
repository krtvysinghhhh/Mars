//! Explicit-destination streaming for text and image input parts.
use crate::context::{plan_history, BudgetError, Limits, Plan};
use crate::image::{encode, ImageInput, MAX_IMAGE_BYTES, MAX_IMAGE_TOTAL};
use serde_json::{json, Value};
use std::{
    io::BufRead,
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};
#[derive(Debug, PartialEq)]
pub enum Error {
    Invalid,
    Network,
    Connect,
    Busy,
    Integrity,
    Timeout,
    Http(u16, Option<String>),
    Oversize,
    Interrupted,
    Truncated,
    ToolRequested,
    Empty,
    UnsupportedImage,
    ContextOverflow,
    Cancelled,
    Provider,
    Protocol,
}
impl Error {
    /// Actionable, secret-free description for logs and the user interface.
    /// Provider response bodies are never echoed here.
    pub fn describe(&self) -> String {
        match self {
            Error::Invalid => "Invalid provider, model, or configuration.".into(),
            Error::Connect => {
                "Could not connect. Check that the provider or local server is running and reachable."
                    .into()
            }
            Error::Network => "Network failure. Check the connection and retry.".into(),
            Error::Busy => "Too many concurrent requests. Wait for a response to finish.".into(),
            Error::Integrity => "Stored data failed its integrity check.".into(),
            Error::Timeout => "Request timed out. Retry when the provider is responsive.".into(),
            Error::Http(401 | 403, _) => {
                "Authentication failed. Check or replace the provider key in Settings.".into()
            }
            Error::Http(404, _) => {
                "Model or endpoint not found. Refresh the model list or check the model ID.".into()
            }
            Error::Http(429, retry) => match retry {
                Some(after) if !after.is_empty() => {
                    format!("Rate limited. Retry after {after}; the request was not resent automatically.")
                }
                _ => "Rate limited. Wait before retrying; the request was not resent automatically.".into(),
            },
            Error::Http(code, _) if *code >= 500 => {
                format!("Provider server error (HTTP {code}). Retry later.")
            }
            Error::Http(code, _) => format!("Provider rejected the request (HTTP {code})."),
            Error::Oversize => "Request or response exceeds the size limit. Shorten the prompt.".into(),
            Error::UnsupportedImage => {
                "This model does not advertise image input. Choose a vision model or extract text locally."
                    .into()
            }
            Error::ContextOverflow => {
                "The conversation does not fit in this model's advertised context window. Shorten the prompt, remove attachments or start a new conversation."
                    .into()
            }
            Error::Interrupted => "The provider stream ended unexpectedly. Inspect the recovered draft.".into(),
            Error::Cancelled => "Generation cancelled.".into(),
            Error::Truncated => "The output limit was reached. Ask for a shorter response.".into(),
            Error::ToolRequested => "Tool call requested. No tool was run.".into(),
            Error::Empty => "No visible response. Check the model and its output limits.".into(),
            Error::Provider => "The provider reported an error during generation.".into(),
            Error::Protocol => "Malformed provider response. Retry or choose another model.".into(),
        }
    }
}
fn retry_after(headers: &reqwest::header::HeaderMap) -> Option<String> {
    let value = headers.get(reqwest::header::RETRY_AFTER)?.to_str().ok()?;
    let value = value.trim();
    if !value.is_empty()
        && value.len() <= 32
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b' ')
    {
        Some(value.to_owned())
    } else {
        None
    }
}
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Format {
    Chat,
    Responses,
    Claude,
    Gemini,
}
const EFFORTS: [&str; 7] = ["none", "minimal", "low", "medium", "high", "xhigh", "max"];

pub struct Endpoint {
    url: String,
    effort: Option<String>,
    format: Format,
    limits: Option<Limits>,
}

/// Explicit prompt, text history and bounded image parts for one request.
pub struct Content<'a> {
    pub prompt: &'a str,
    pub history: &'a [(String, String)],
    pub images: &'a [ImageInput],
}
static LIMIT: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(4);
mod catalog;
mod responses;

impl Endpoint {
    fn runtime() -> Result<&'static tokio::runtime::Runtime, Error> {
        if tokio::runtime::Handle::try_current().is_ok() {
            return Err(Error::Invalid);
        }
        static RUNTIME: std::sync::OnceLock<tokio::runtime::Runtime> = std::sync::OnceLock::new();
        let rt = RUNTIME.get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
                .expect("runtime")
        });
        Ok(rt)
    }

    fn authenticate(
        &self,
        req: reqwest::RequestBuilder,
        key: &str,
    ) -> Result<reqwest::RequestBuilder, Error> {
        if self.is_local() != key.is_empty() {
            return Err(Error::Invalid);
        }
        if self.is_local() {
            return Ok(req);
        }
        if key.len() > 8192 || !key.as_bytes().iter().all(u8::is_ascii_graphic) {
            return Err(Error::Invalid);
        }
        let header = if matches!(self.format, Format::Chat | Format::Responses) {
            reqwest::header::HeaderValue::from_str(&format!("Bearer {key}"))
        } else {
            reqwest::header::HeaderValue::from_str(key)
        };
        let mut secret = header.map_err(|_| Error::Invalid)?;
        secret.set_sensitive(true);
        Ok(match self.format {
            Format::Claude => req
                .header("x-api-key", secret)
                .header("anthropic-version", "2023-06-01"),
            Format::Gemini => req.header("x-goog-api-key", secret),
            Format::Chat | Format::Responses => req.header("authorization", secret),
        })
    }

    pub fn named(name: &str, model: &str) -> Result<Self, Error> {
        if model.is_empty()
            || model.len() > 256
            || !model
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_.:/".contains(&b))
            || model.contains("..")
        {
            return Err(Error::Invalid);
        }
        let mut format = Format::Chat;
        let url = match name {
            base if base.starts_with("https://") => {
                // Use only a canonical public v1 base. Never accept an arbitrary
                // path, credentials or query tokens in a persisted route.
                let parsed = base.parse::<reqwest::Url>().map_err(|_| Error::Invalid)?;
                if parsed.as_str() != base
                    || parsed.path() != "/v1"
                    || !crate::routing::public_url(&parsed)
                    || base.contains(['@', '#', '?'])
                {
                    return Err(Error::Invalid);
                }
                return Self::custom(&format!("{base}/chat/completions"));
            }
            port if port.starts_with("local:") => {
                return Self::local(port[6..].parse().map_err(|_| Error::Invalid)?)
            }
            "anthropic" => {
                format = Format::Claude;
                "https://api.anthropic.com/v1/messages".into()
            }
            "gemini" if !model.contains(['/', ':']) => {
                format = Format::Gemini;
                format!("https://generativelanguage.googleapis.com/v1beta/models/{model}:streamGenerateContent?alt=sse")
            }
            "openai-responses" => {
                format = Format::Responses;
                "https://api.openai.com/v1/responses".into()
            }
            "openai" => "https://api.openai.com/v1/chat/completions".into(),
            "xai" => "https://api.x.ai/v1/chat/completions".into(),
            "groq" => "https://api.groq.com/openai/v1/chat/completions".into(),
            "mistral" => "https://api.mistral.ai/v1/chat/completions".into(),
            "deepseek" => "https://api.deepseek.com/chat/completions".into(),
            "openrouter" => "https://openrouter.ai/api/v1/chat/completions".into(),
            "local" | "llama.cpp" => return Self::local(8080),
            "ollama" => return Self::local(11434),
            "lmstudio" => return Self::local(1234),
            "together" => "https://api.together.xyz/v1/chat/completions".into(),
            "fireworks" => "https://api.fireworks.ai/inference/v1/chat/completions".into(),
            "huggingface" => "https://router.huggingface.co/v1/chat/completions".into(),
            "cerebras" => "https://api.cerebras.ai/v1/chat/completions".into(),
            "nvidia" => "https://integrate.api.nvidia.com/v1/chat/completions".into(),
            "perplexity-orchestrator" => {
                "https://api.perplexity.ai/orchestrator/v1/chat/completions".into()
            }
            "perplexity" => "https://api.perplexity.ai/chat/completions".into(),
            _ => return Err(Error::Invalid),
        };
        Ok(Self {
            url,
            format,
            effort: None,
            limits: None,
        })
    }
    pub fn local(port: u16) -> Result<Self, Error> {
        if port == 0 {
            return Err(Error::Invalid);
        }
        Ok(Self {
            url: format!("http://127.0.0.1:{port}/v1/chat/completions"),
            format: Format::Chat,
            effort: None,
            limits: None,
        })
    }
    pub fn custom(url: &str) -> Result<Self, Error> {
        let uri = url.parse::<reqwest::Url>().map_err(|_| Error::Invalid)?;
        if !crate::routing::public_url(&uri) || url.contains(['@', '#', '?']) {
            return Err(Error::Invalid);
        }
        Ok(Self {
            url: uri.to_string(),
            format: Format::Chat,
            effort: None,
            limits: None,
        })
    }
    /// Attach explicitly advertised model limits and capabilities.
    pub fn with_limits(mut self, limits: Option<Limits>) -> Self {
        self.limits = limits;
        self
    }
    /// Image input is permitted only when the selected model advertises it.
    pub fn supports_images(&self) -> bool {
        self.limits.as_ref().is_some_and(Limits::permits_image)
    }
    pub fn with_effort(mut self, effort: Option<&str>) -> Result<Self, Error> {
        if let Some(value) = effort {
            if self.url != "https://openrouter.ai/api/v1/chat/completions" {
                return Err(Error::Invalid);
            }
            if !EFFORTS.contains(&value) {
                return Err(Error::Invalid);
            }
            self.effort = Some(value.to_owned());
        }
        Ok(self)
    }
    pub fn is_local(&self) -> bool {
        self.url.starts_with("http://127.0.0.1:")
    }
    pub fn stream(
        &self,
        model: &str,
        key: &str,
        prompt: &str,
        cancel: &AtomicBool,
        emit: impl FnMut(&str),
    ) -> Result<(), Error> {
        self.stream_with_history(model, key, prompt, &[], cancel, emit)
    }
    pub fn stream_with_history(
        &self,
        model: &str,
        key: &str,
        prompt: &str,
        history: &[(String, String)],
        cancel: &AtomicBool,
        emit: impl FnMut(&str),
    ) -> Result<(), Error> {
        self.stream_metered(model, key, prompt, history, cancel, emit)
            .map(|_| ())
    }
    pub fn stream_metered(
        &self,
        model: &str,
        key: &str,
        prompt: &str,
        history: &[(String, String)],
        cancel: &AtomicBool,
        emit: impl FnMut(&str),
    ) -> Result<Usage, Error> {
        self.stream_metered_parts(
            model,
            key,
            Content {
                prompt,
                history,
                images: &[],
            },
            cancel,
            emit,
        )
        .map(|(usage, _)| usage)
    }
    /// Stream with optional bounded image parts and return reported usage plus
    /// the local context plan (estimates only, never reported provider usage).
    pub fn stream_metered_parts(
        &self,
        model: &str,
        key: &str,
        content: Content<'_>,
        cancel: &AtomicBool,
        emit: impl FnMut(&str),
    ) -> Result<(Usage, Option<Plan>), Error> {
        Self::runtime()?.block_on(self.send(model, key, content, cancel, emit))
    }
    pub async fn stream_async(
        &self,
        model: &str,
        key: &str,
        prompt: &str,
        cancel: &AtomicBool,
        emit: impl FnMut(&str),
    ) -> Result<(), Error> {
        self.send(
            model,
            key,
            Content {
                prompt,
                history: &[],
                images: &[],
            },
            cancel,
            emit,
        )
        .await
        .map(|_| ())
    }
    async fn send(
        &self,
        model: &str,
        key: &str,
        content: Content<'_>,
        cancel: &AtomicBool,
        mut emit: impl FnMut(&str),
    ) -> Result<(Usage, Option<Plan>), Error> {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        if content.prompt.len() > 262144 {
            return Err(Error::Oversize);
        }
        let _permit = LIMIT.try_acquire().map_err(|_| Error::Busy)?;
        let req = self.authenticate(client()?.post(&self.url), key)?;
        let (mut body, plan) = payload(
            self.format,
            model,
            content.prompt,
            content.history,
            content.images,
            self.limits.as_ref(),
        )?;
        if let Some(effort) = &self.effort {
            body["reasoning"] = json!({"effort":effort});
        }
        if self.url == "https://api.openai.com/v1/chat/completions" {
            body["stream_options"] = json!({"include_usage":true});
        }
        let transfer = async {
            let mut res = req.json(&body).send().await.map_err(network)?;
            if !res.status().is_success() {
                let status = res.status().as_u16();
                let retry = retry_after(res.headers());
                return Err(Error::Http(status, retry));
            }
            let mut parser = Parser::default();
            let mut visible = false;
            let mut forward = |text: &str| {
                visible |= !text.trim().is_empty();
                emit(text);
            };
            while let Some(chunk) = res.chunk().await.map_err(network)? {
                if parser.push(&chunk, self.format, cancel, &mut forward)? {
                    return visible.then_some((parser.usage, plan)).ok_or(Error::Empty);
                }
            }
            parser.finish(self.format, cancel, &mut forward)?;
            visible.then_some((parser.usage, plan)).ok_or(Error::Empty)
        };
        tokio::select! {
          biased;
          _=cancelled(cancel)=>Err(Error::Cancelled),
          r=transfer=>r
        }
    }
}
async fn cancelled(flag: &AtomicBool) {
    while !flag.load(Ordering::Acquire) {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}
fn network(e: reqwest::Error) -> Error {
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
    fn observe(&mut self, format: Format, event: &Value) {
        let (usage, input, output, total) = match format {
            Format::Chat => (
                &event["usage"],
                "prompt_tokens",
                "completion_tokens",
                "total_tokens",
            ),
            Format::Responses => {
                let u = &event["response"]["usage"];
                self.cache_read = u["input_tokens_details"]["cached_tokens"]
                    .as_u64()
                    .or(self.cache_read);
                (u, "input_tokens", "output_tokens", "total_tokens")
            }
            Format::Gemini => (
                &event["usageMetadata"],
                "promptTokenCount",
                "candidatesTokenCount",
                "totalTokenCount",
            ),
            Format::Claude => {
                let u = event.pointer("/message/usage").unwrap_or(&event["usage"]);
                self.cache_read = u["cache_read_input_tokens"].as_u64().or(self.cache_read);
                self.cache_write = u["cache_creation_input_tokens"]
                    .as_u64()
                    .or(self.cache_write);
                (u, "input_tokens", "output_tokens", "total_tokens")
            }
        };
        self.input = usage[input].as_u64().or(self.input);
        self.output = usage[output].as_u64().or(self.output);
        self.total = usage[total].as_u64().or(self.total);
    }
}

#[derive(Default)]
struct Parser {
    usage: Usage,
    line: Vec<u8>,
    data: String,
    total: usize,
    cr: bool,
    started: bool,
}
impl Parser {
    fn push(
        &mut self,
        bytes: &[u8],
        format: Format,
        cancel: &AtomicBool,
        emit: &mut impl FnMut(&str),
    ) -> Result<bool, Error> {
        for &byte in bytes {
            self.total += 1;
            if self.total > 8 * 1024 * 1024 {
                return Err(Error::Oversize);
            }
            if self.cr && byte == 10 {
                self.cr = false;
                continue;
            }
            self.cr = byte == 13;
            if byte == 10 || byte == 13 {
                if cancel.load(Ordering::Acquire) {
                    return Err(Error::Cancelled);
                }
                if self.line(format, emit)? {
                    return Ok(true);
                }
            } else {
                if self.line.len() >= 65536 {
                    return Err(Error::Oversize);
                }
                self.line.push(byte);
            }
        }
        Ok(false)
    }
    fn line(&mut self, format: Format, emit: &mut impl FnMut(&str)) -> Result<bool, Error> {
        let mut line = std::str::from_utf8(&self.line).map_err(|_| Error::Protocol)?;
        if !self.started {
            line = line
                .strip_prefix(char::from_u32(0xfeff).unwrap())
                .unwrap_or(line);
            self.started = true
        }
        if line.is_empty() && !self.data.is_empty() {
            let done = dispatch(format, self.data.trim(), emit, &mut self.usage)?;
            self.data.clear();
            return Ok(done);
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
    fn finish(
        &mut self,
        format: Format,
        cancel: &AtomicBool,
        emit: &mut impl FnMut(&str),
    ) -> Result<(), Error> {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        if !self.line.is_empty() {
            self.line(format, emit)?;
        }
        if !self.data.is_empty() && dispatch(format, self.data.trim(), emit, &mut self.usage)? {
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
fn dispatch(
    format: Format,
    data: &str,
    emit: &mut impl FnMut(&str),
    usage: &mut Usage,
) -> Result<bool, Error> {
    if data == "[DONE]" && format == Format::Chat {
        return Ok(true);
    }
    let v: Value = serde_json::from_str(data).map_err(|_| Error::Protocol)?;
    if !v["error"].is_null() {
        return Err(Error::Provider);
    }
    // Some compatible endpoints omit the terminal finish reason. A tool
    // payload must never be accepted as a successful text answer, even when
    // mixed with text. Never forward names, arguments or tool outputs.
    let tool = match format {
        Format::Responses => false,
        Format::Chat => {
            let delta = &v["choices"][0]["delta"];
            !delta["function_call"].is_null()
                || delta["tool_calls"]
                    .as_array()
                    .is_some_and(|a| !a.is_empty())
        }
        Format::Claude => matches!(
            v["content_block"]["type"].as_str(),
            Some("tool_use" | "server_tool_use" | "mcp_tool_use")
        ),
        Format::Gemini => {
            let content = &v["candidates"][0]["content"];
            content["parts"].as_array().is_some_and(|parts| {
                parts.iter().any(|p| {
                    !p["functionCall"].is_null()
                        || !p["executableCode"].is_null()
                        || !p["codeExecutionResult"].is_null()
                })
            })
        }
    };
    if tool {
        return Err(Error::ToolRequested);
    }
    usage.observe(format, &v);
    let text = match format {
        Format::Responses => return responses::event(&v, emit),
        Format::Chat => v.pointer("/choices/0/delta/content"),
        Format::Claude if v["type"] == "message_stop" => return Ok(true),
        Format::Claude => v.pointer("/delta/text"),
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
    };
    if let Some(t) = text.and_then(Value::as_str) {
        emit(t)
    }
    // An end marker after a truncated or tool-only result must not turn a
    // partial answer into a completed history entry.
    let reason = match format {
        Format::Chat => v.pointer("/choices/0/finish_reason"),
        Format::Claude => v.pointer("/delta/stop_reason"),
        Format::Gemini | Format::Responses => None,
    };
    match reason.and_then(Value::as_str) {
        Some("length" | "max_tokens" | "model_context_window_exceeded") => Err(Error::Truncated),
        Some("tool_calls" | "function_call" | "tool_use") => Err(Error::ToolRequested),
        Some("content_filter" | "error" | "refusal") => Err(Error::Provider),
        _ => Ok(false),
    }
}

/// Build a provider request body from explicit parts. Unsupported image
/// input and unknown context limits fail closed instead of being guessed.
fn payload(
    format: Format,
    model: &str,
    prompt: &str,
    history: &[(String, String)],
    images: &[ImageInput],
    limits: Option<&Limits>,
) -> Result<(Value, Option<Plan>), Error> {
    if prompt.len() > 262144 || images.len() > 4 {
        return Err(Error::Oversize);
    }
    if !images.is_empty() {
        if !limits.is_some_and(Limits::permits_image) {
            return Err(Error::UnsupportedImage);
        }
        let mut total = 0usize;
        for image in images {
            if image.data.is_empty() || image.data.len() > MAX_IMAGE_BYTES {
                return Err(Error::Oversize);
            }
            total = total.saturating_add(image.data.len());
        }
        if total > MAX_IMAGE_TOTAL {
            return Err(Error::Oversize);
        }
    }
    let (selected, plan) =
        plan_history(history, prompt.len(), 0, limits).map_err(|error| match error {
            BudgetError::ContextOverflow => Error::ContextOverflow,
        })?;
    let mut messages = Vec::new();
    let message = |reply: bool, text: &str| {
        if format == Format::Gemini {
            json!({"role":if reply{"model"}else{"user"},"parts":[{"text":text}]})
        } else {
            json!({"role":if reply{"assistant"}else{"user"},"content":text})
        }
    };
    for (user, assistant) in selected {
        messages.push(message(false, user));
        messages.push(message(true, assistant));
    }
    let encoded: Vec<(&str, String)> = images
        .iter()
        .map(|image| (image.mime, encode(&image.data)))
        .collect();
    messages.push(match format {
        Format::Chat if !encoded.is_empty() => {
            let mut parts = vec![json!({"type":"text","text":prompt})];
            for (mime, data) in &encoded {
                parts.push(json!({
                    "type": "image_url",
                    "image_url": {"url": format!("data:{mime};base64,{data}")}
                }));
            }
            json!({"role":"user","content":parts})
        }
        Format::Claude if !encoded.is_empty() => {
            let mut parts = Vec::new();
            for (mime, data) in &encoded {
                parts.push(json!({
                    "type": "image",
                    "source": {"type": "base64", "media_type": mime, "data": data}
                }));
            }
            parts.push(json!({"type": "text", "text": prompt}));
            json!({"role": "user", "content": parts})
        }
        Format::Gemini if !encoded.is_empty() => {
            let mut parts = Vec::new();
            for (mime, data) in &encoded {
                parts.push(json!({"inline_data": {"mime_type": mime, "data": data}}));
            }
            parts.push(json!({"text": prompt}));
            json!({"role": "user", "parts": parts})
        }
        Format::Responses if !encoded.is_empty() => {
            let mut parts = vec![json!({"type":"input_text","text":prompt})];
            for (mime, data) in &encoded {
                parts.push(json!({
                    "type": "input_image",
                    "image_url": format!("data:{mime};base64,{data}")
                }));
            }
            json!({"role":"user","content":parts})
        }
        _ => message(false, prompt),
    });
    let output = limits.and_then(|value| value.output);
    let claude_output = limits.map(Limits::output_reserve).unwrap_or(2048);
    let body = match format {
        Format::Responses => {
            let mut body = json!({"model":model,"stream":true,"store":false,"input":messages});
            if let Some(limit) = output {
                body["max_output_tokens"] = json!(limit);
            }
            body
        }
        Format::Gemini => {
            let mut body = json!({"contents":messages});
            if let Some(limit) = output {
                body["generationConfig"] = json!({"maxOutputTokens": limit});
            }
            body
        }
        Format::Claude => json!({
            "model": model,
            "stream": true,
            "messages": messages,
            "max_tokens": claude_output
        }),
        Format::Chat => {
            let mut body = json!({"model":model,"stream":true,"messages":messages});
            if let Some(limit) = output {
                body["max_tokens"] = json!(limit);
            }
            body
        }
    };
    Ok((body, limits.map(|_| plan)))
}
#[test]
fn provider_history_roles() {
    let history = [("first".into(), "answer".into())];
    let (gemini, report) = payload(Format::Gemini, "id", "next", &history, &[], None).unwrap();
    assert_eq!(
        gemini,
        json!({"contents":[{"role":"user","parts":[{"text":"first"}]},{"role":"model","parts":[{"text":"answer"}]},{"role":"user","parts":[{"text":"next"}]}]})
    );
    assert!(report.is_none());
    let (claude, _) = payload(Format::Claude, "id", "next", &history, &[], None).unwrap();
    assert_eq!(
        claude["messages"][1],
        json!({"role":"assistant","content":"answer"})
    );
    assert_eq!(claude["max_tokens"], 2048);
    // The default history budget is still bounded; oversized input is refused.
    let long = vec![("first".repeat(1000), "answer".repeat(1000)); 13];
    let (bounded, _) = payload(Format::Chat, "id", "next", &long, &[], None).unwrap();
    assert!(bounded["messages"].as_array().unwrap().len() <= 25);
    assert_eq!(
        payload(Format::Chat, "id", &"x".repeat(262145), &[], &[], None),
        Err(Error::Oversize)
    );
}

#[test]
fn context_limits_drive_history_and_output_payload() {
    let history: Vec<_> = (0..6)
        .map(|i| (format!("question-{i}"), format!("answer-{i}")))
        .collect();
    // 32 tokens - 16 reserved = 64 input bytes; the 7-byte prompt leaves 57
    // bytes, enough for the newest three 18-byte pairs only.
    let limits = Limits {
        context: Some(32),
        output: Some(16),
        ..Limits::default()
    };
    let (body, plan) = payload(
        Format::Chat,
        "model",
        "current",
        &history,
        &[],
        Some(&limits),
    )
    .unwrap();
    let plan = plan.unwrap();
    assert_eq!(plan.dropped_pairs, 3);
    assert_eq!(plan.limit_tokens, Some(32));
    assert_eq!(plan.output_reserved, 16);
    let messages = body["messages"].as_array().unwrap();
    assert_eq!(messages.last().unwrap()["content"], "current");
    assert_eq!(messages.len() - 1, plan.history_pairs * 2);
    // Only the newest history pairs survive, in original order.
    let first_kept = messages[0]["content"].as_str().unwrap();
    let index: usize = first_kept
        .strip_prefix("question-")
        .unwrap()
        .parse()
        .unwrap();
    assert_eq!(index + plan.history_pairs, 6);
    assert_eq!(body["max_tokens"], 16);
    // Claude uses the advertised output limit as max_tokens.
    let (claude, _) = payload(Format::Claude, "model", "current", &[], &[], Some(&limits)).unwrap();
    assert_eq!(claude["max_tokens"], 16);
    // An absent output limit reserves half the window and is never invented
    // as an explicit limit for protocols that do not require one.
    let no_output = Limits {
        context: Some(64),
        ..Limits::default()
    };
    let (claude, _) = payload(
        Format::Claude,
        "model",
        "current",
        &[],
        &[],
        Some(&no_output),
    )
    .unwrap();
    assert_eq!(claude["max_tokens"], 32);
    let (chat, _) = payload(Format::Chat, "model", "current", &[], &[], Some(&no_output)).unwrap();
    assert!(chat.get("max_tokens").is_none());
    // A prompt that cannot fit is an explicit error, never silently dropped.
    assert_eq!(
        payload(
            Format::Chat,
            "model",
            &"x".repeat(200),
            &[],
            &[],
            Some(&limits)
        ),
        Err(Error::ContextOverflow)
    );
}

#[test]
fn image_payloads_require_advertised_support_per_protocol() {
    let image = ImageInput {
        mime: "image/png",
        data: vec![0x89, b'P', b'N', b'G'],
    };
    let allowed = Limits {
        image: Some(true),
        ..Limits::default()
    };
    for (format, expected) in [
        (
            Format::Chat,
            json!({"type":"image_url","image_url":{"url":format!("data:image/png;base64,{}", encode(&image.data))}}),
        ),
        (
            Format::Claude,
            json!({"type":"image","source":{"type":"base64","media_type":"image/png","data":encode(&image.data)}}),
        ),
        (
            Format::Gemini,
            json!({"inline_data":{"mime_type":"image/png","data":encode(&image.data)}}),
        ),
        (
            Format::Responses,
            json!({"type":"input_image","image_url":format!("data:image/png;base64,{}", encode(&image.data))}),
        ),
    ] {
        let (body, _) = payload(
            format,
            "vision",
            "describe",
            &[],
            std::slice::from_ref(&image),
            Some(&allowed),
        )
        .unwrap();
        let items = match format {
            Format::Gemini => &body["contents"][0]["parts"],
            Format::Responses => &body["input"][0]["content"],
            _ => &body["messages"][0]["content"],
        };
        let items = items.as_array().unwrap();
        assert!(items.contains(&expected), "{format:?}");
        assert!(part_text(items), "{format:?}");
    }
    for limits in [None, Some(&Limits::default())] {
        for format in [
            Format::Chat,
            Format::Claude,
            Format::Gemini,
            Format::Responses,
        ] {
            assert_eq!(
                payload(
                    format,
                    "text",
                    "describe",
                    &[],
                    std::slice::from_ref(&image),
                    limits
                ),
                Err(Error::UnsupportedImage)
            );
        }
    }
    // Empty or oversized image payloads are rejected even with support.
    let empty = ImageInput {
        mime: "image/png",
        data: vec![],
    };
    assert_eq!(
        payload(
            Format::Chat,
            "vision",
            "x",
            &[],
            std::slice::from_ref(&empty),
            Some(&allowed)
        ),
        Err(Error::Oversize)
    );
}

#[cfg(test)]
fn part_text(items: &[Value]) -> bool {
    items.iter().any(|part| {
        part.get("type").and_then(Value::as_str) == Some("text") || part.get("text").is_some()
    })
}

#[test]
fn error_descriptions_are_actionable_and_secret_free() {
    assert!(Error::Http(401, None)
        .describe()
        .contains("Authentication failed"));
    assert!(Error::Http(403, None)
        .describe()
        .contains("Authentication failed"));
    assert!(Error::Http(404, None).describe().contains("not found"));
    let limited = Error::Http(429, Some("30".into())).describe();
    assert!(limited.contains("Rate limited") && limited.contains("30"));
    assert!(Error::Http(502, None).describe().contains("502"));
    assert!(Error::Connect.describe().contains("Could not connect"));
    assert!(Error::Timeout.describe().contains("timed out"));
    // Untrusted Retry-After values with markup are dropped, not echoed.
    assert_eq!(retry_after(&reqwest::header::HeaderMap::new()), None);
    let mut headers = reqwest::header::HeaderMap::new();
    headers.insert(
        reqwest::header::RETRY_AFTER,
        reqwest::header::HeaderValue::from_static("<script>alert(1)</script>"),
    );
    assert_eq!(retry_after(&headers), None);
}

#[test]
fn named_openai_compatible_providers_route() {
    for (provider, url) in [
        ("cerebras", "https://api.cerebras.ai/v1/chat/completions"),
        (
            "nvidia",
            "https://integrate.api.nvidia.com/v1/chat/completions",
        ),
        ("perplexity", "https://api.perplexity.ai/chat/completions"),
        (
            "perplexity-orchestrator",
            "https://api.perplexity.ai/orchestrator/v1/chat/completions",
        ),
    ] {
        let ep = Endpoint::named(provider, "model-x").unwrap();
        assert_eq!(ep.url, url, "{provider}");
        assert_eq!(ep.format, Format::Chat);
    }
}

#[test]
fn reported_usage_is_cumulative_and_separate_from_text() {
    let mut usage = Usage::default();
    usage.observe(Format::Claude,&json!({"message":{"usage":{"input_tokens":14,"output_tokens":1,"cache_read_input_tokens":6}}}));
    usage.observe(Format::Claude, &json!({"usage":{"output_tokens":10}}));
    usage.observe(Format::Claude, &json!({"usage":{"output_tokens":15}}));
    assert_eq!(
        (usage.input, usage.output, usage.cache_read),
        (Some(14), Some(15), Some(6))
    );
    let mut gemini = Usage::default();
    gemini.observe(Format::Gemini,&json!({"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5,"totalTokenCount":18}}));
    assert_eq!(
        (gemini.input, gemini.output, gemini.total),
        (Some(10), Some(5), Some(18))
    );
    let mut chat = Usage::default();
    chat.observe(
        Format::Chat,
        &json!({"usage":{"prompt_tokens":"999","completion_tokens":-1}}),
    );
    assert_eq!(chat, Usage::default());
    chat.observe(
        Format::Chat,
        &json!({"usage":{"prompt_tokens":10,"completion_tokens":4,"total_tokens":14},"choices":[]}),
    );
    assert_eq!(
        (chat.input, chat.output, chat.total),
        (Some(10), Some(4), Some(14))
    );
}

#[test]
fn effort_stays_on_selected_protocol() {
    for provider in ["openrouter", "gemini", "local:8080", "anthropic"] {
        let endpoint = Endpoint::named(provider, "model").unwrap();
        assert!(endpoint.effort.is_none());
        let configured = endpoint.with_effort(Some("medium"));
        assert_eq!(configured.is_ok(), provider == "openrouter");
    }
    assert!(Endpoint::named("openrouter", "model")
        .unwrap()
        .with_effort(Some("invalid"))
        .is_err());
}

#[test]
fn tool_payloads_without_finish_reasons_do_not_emit_or_complete() {
    let mut usage = Usage::default();
    for (format, value) in [
        (
            Format::Chat,
            json!({"choices":[{"delta":{"content":"hidden","tool_calls":[{}]}}]}),
        ),
        (
            Format::Claude,
            json!({"content_block":{"type":"tool_use","name":"private"}}),
        ),
        (
            Format::Gemini,
            json!({"candidates":[{"content":{"parts":[{"text":"hidden"},{"functionCall":{}}]}}]}),
        ),
    ] {
        let mut emit = |_: &str| panic!("unexpected tool output");
        let result = dispatch(format, &value.to_string(), &mut emit, &mut usage);
        assert_eq!(result, Err(Error::ToolRequested));
    }
}

#[test]
fn terminated_generations_are_not_successes() {
    let mut usage = Usage::default();
    let mut text = String::new();
    for (format, value, expected) in [
        (
            Format::Claude,
            json!({"delta":{"stop_reason":"tool_use"}}),
            Error::ToolRequested,
        ),
        (
            Format::Chat,
            json!({"choices":[{"finish_reason":"length","delta":{"content":"partial"}}]}),
            Error::Truncated,
        ),
        (
            Format::Gemini,
            json!({"candidates":[{"finishReason":"MAX_TOKENS"}]}),
            Error::Truncated,
        ),
    ] {
        let data = value.to_string();
        let mut collect = |s: &str| text.push_str(s);
        let result = dispatch(format, &data, &mut collect, &mut usage);
        assert_eq!(result, Err(expected));
    }
    assert_eq!(text, "partial");
}

#[test]
fn credentials_are_sensitive_and_bound_to_the_protocol() {
    let token = "test-only-credential";
    let client = client().unwrap();
    let headers = ["authorization", "x-api-key", "x-goog-api-key"];
    for (id, expected) in [
        ("anthropic", "x-api-key"),
        ("gemini", "x-goog-api-key"),
        ("openai", "authorization"),
        ("openai-responses", "authorization"),
        ("perplexity-orchestrator", "authorization"),
        ("openrouter", "authorization"),
        ("https://example.org/v1", "authorization"),
    ] {
        let ep = Endpoint::named(id, "model").unwrap();
        let request = ep.authenticate(client.post(&ep.url), token).unwrap();
        let built = request.build().unwrap();
        assert!(!built.url().as_str().contains(token));
        assert!(!format!("{built:?}").contains(token));
        for name in headers {
            assert_eq!(built.headers().contains_key(name), name == expected);
        }
        let value = &built.headers()[expected];
        assert!(value.is_sensitive());
        if expected == "authorization" {
            assert_eq!(value, "Bearer test-only-credential");
        } else {
            assert_eq!(value, token);
        }
        assert!(ep.authenticate(client.get(&ep.url), "").is_err());
        assert!(ep.authenticate(client.get(&ep.url), "a\nb").is_err());
    }
    let local = Endpoint::local(8080).unwrap();
    assert!(local.authenticate(client.get(&local.url), token).is_err());
}
