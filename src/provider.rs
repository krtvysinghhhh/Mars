//! Explicit-destination streaming for text and image input parts.
use crate::context::{plan_history, plan_with_media, Limits, Plan};
use crate::image::{encode, ImageInput, MAX_IMAGE_BYTES, MAX_IMAGE_TOTAL};
use crate::tools::{self, ToolCall, ToolDefinition, ToolResult};
use serde_json::{json, Value};
use std::{
    io::BufRead,
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};
mod error;
pub use error::Error;
use error::{checked, provider_error, retry_after};
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Format {
    Chat,
    Responses,
    Claude,
    Gemini,
    Bedrock,
}

pub use manifest::provider_manifest;
const EFFORTS: [&str; 7] = ["none", "minimal", "low", "medium", "high", "xhigh", "max"];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum AuthDialect {
    Standard,
    Azure,
    Vertex,
    Copilot,
    SapAiCore,
}

pub struct Endpoint {
    url: String,
    effort: Option<String>,
    format: Format,
    auth_dialect: AuthDialect,
    limits: Option<Limits>,
    samplers: Option<registry::SamplerParams>,
    prompt_cache: bool,
    simulated: bool,
}

/// Explicit prompt, text history and bounded image parts for one request.
pub struct Content<'a> {
    pub prompt: &'a str,
    pub history: &'a [(String, String)],
    pub images: &'a [ImageInput],
}

/// One bounded turn of a tool-using agent conversation.
#[derive(Debug, Clone, PartialEq)]
pub enum TurnMessage {
    User(String),
    Assistant { text: String, calls: Vec<ToolCall> },
    ToolResults(Vec<ToolResult>),
}

/// Explicit provider inputs for a single agent step. No remote conversation
/// state or provider-hosted tools are referenced.
pub struct AgentContent<'a> {
    pub messages: &'a [TurnMessage],
    pub history: &'a [(String, String)],
    pub tools: &'a [ToolDefinition],
}

/// Bounded text and validated tool calls produced by one agent step.
pub struct AgentTurn {
    pub text: String,
    pub calls: Vec<ToolCall>,
    pub usage: Usage,
    pub plan: Option<Plan>,
}
static LIMIT: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(4);
mod catalog;
mod complete;
pub mod enterprise;
pub mod failover;
mod manifest;
pub mod oauth;
mod payload;
pub mod registry;
mod responses;
mod stream;
#[cfg(test)]
mod tests;
pub mod types;
use manifest::*;
pub(crate) use payload::transcript_bytes;
use payload::*;
pub(crate) use stream::client;
use stream::*;
pub use stream::{decode, Usage};

impl Endpoint {
    pub(crate) fn runtime() -> Result<&'static tokio::runtime::Runtime, Error> {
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
        if !self.simulated && (self.is_local() != key.is_empty()) {
            return Err(Error::Invalid);
        }
        if self.is_local() && !self.simulated {
            return Ok(req);
        }
        if self.format == Format::Bedrock {
            return Ok(req);
        }
        if key.len() > 8192 || !key.as_bytes().iter().all(u8::is_ascii_graphic) {
            return Err(Error::Invalid);
        }
        let is_vertex = self.auth_dialect == AuthDialect::Vertex
            || self.url.contains("-aiplatform.googleapis.com/");
        let is_azure = self.auth_dialect == AuthDialect::Azure
            || self.url.contains(".openai.azure.com/")
            || self.url.contains(".services.ai.azure.com/");
        let use_bearer = (matches!(self.format, Format::Chat | Format::Responses)
            && !(is_azure && !key.starts_with("eyJ")))
            || is_vertex
            || (is_azure && key.starts_with("eyJ"));
        let header = if use_bearer {
            reqwest::header::HeaderValue::from_str(&format!("Bearer {key}"))
        } else {
            reqwest::header::HeaderValue::from_str(key)
        };
        let mut secret = header.map_err(|_| Error::Invalid)?;
        secret.set_sensitive(true);
        if is_azure && !key.starts_with("eyJ") {
            return Ok(req.header("api-key", secret));
        }
        if is_vertex {
            return Ok(req.header("authorization", secret));
        }
        let req = match self.format {
            Format::Claude => req
                .header("x-api-key", secret)
                .header("anthropic-version", "2023-06-01"),
            Format::Gemini => req.header("x-goog-api-key", secret),
            Format::Chat | Format::Responses | Format::Bedrock => {
                req.header("authorization", secret)
            }
        };
        if self.auth_dialect == AuthDialect::SapAiCore {
            return Ok(req.header("ai-resource-group", "default"));
        }
        if self.auth_dialect == AuthDialect::Copilot
            || self.url.contains("githubcopilot.com")
            || self.url.contains("copilot-api.")
        {
            return Ok(req
                .header("editor-version", "Mars/0.3.0")
                .header("copilot-integration-id", "vscode-chat"));
        }
        Ok(req)
    }

    fn sign_bedrock_request(
        &self,
        req: reqwest::RequestBuilder,
        key: &str,
        body_bytes: &[u8],
    ) -> Result<reqwest::RequestBuilder, Error> {
        let parsed = self
            .url
            .parse::<reqwest::Url>()
            .map_err(|_| Error::Invalid)?;
        let host = parsed.host_str().ok_or(Error::Invalid)?;
        let port_suffix = parsed.port().map(|p| format!(":{p}")).unwrap_or_default();
        let host_header = format!("{host}{port_suffix}");
        let region = host
            .strip_prefix("bedrock-runtime.")
            .and_then(|rest| rest.split('.').next())
            .filter(|r| !r.is_empty())
            .unwrap_or("us-east-1");
        let creds = if key == "aws-default-chain" {
            enterprise::AwsCredentials::from_default_chain(None, Some(region))
                .ok_or(Error::Invalid)?
        } else {
            enterprise::AwsCredentials::parse(key, region)?
        };
        let amz_date = enterprise::utc_amz_date_now();
        let (auth, date, payload_hash, token) = enterprise::sign_aws_sigv4(
            &enterprise::SigV4Request {
                method: "POST",
                host: &host_header,
                canonical_uri: parsed.path(),
                canonical_query: parsed.query().unwrap_or(""),
                service: "bedrock",
                body: body_bytes,
                amz_date: &amz_date,
            },
            &creds,
        )?;
        let mut auth_val =
            reqwest::header::HeaderValue::from_str(&auth).map_err(|_| Error::Invalid)?;
        auth_val.set_sensitive(true);
        let mut req = req
            .header("authorization", auth_val)
            .header("x-amz-date", date)
            .header("x-amz-content-sha256", payload_hash)
            .header("content-type", "application/json");
        if let Some(tok) = token {
            let mut tok_val =
                reqwest::header::HeaderValue::from_str(&tok).map_err(|_| Error::Invalid)?;
            tok_val.set_sensitive(true);
            req = req.header("x-amz-security-token", tok_val);
        }
        Ok(req)
    }

    /// Override the target URL with an explicit loopback address for simulated HTTP server tests.
    pub fn with_loopback_test_url(mut self, url: String) -> Result<Self, Error> {
        if !url.starts_with("http://127.0.0.1:") {
            return Err(Error::Invalid);
        }
        self.url = url;
        self.simulated = true;
        Ok(self)
    }

    pub(crate) fn clone_for_url(&self, url: String) -> Self {
        Self {
            url,
            effort: self.effort.clone(),
            format: self.format,
            auth_dialect: self.auth_dialect,
            limits: self.limits.clone(),
            samplers: self.samplers.clone(),
            prompt_cache: self.prompt_cache,
            simulated: self.simulated,
        }
    }

    pub fn named(name: &str, model: &str) -> Result<Self, Error> {
        if model.is_empty()
            || model.len() > 256
            || !model
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_.:/@".contains(&b))
            || model.contains("..")
        {
            return Err(Error::Invalid);
        }
        match name {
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
            rest if rest.starts_with("custom-responses:") => {
                let base = &rest["custom-responses:".len()..];
                let parsed = base.parse::<reqwest::Url>().map_err(|_| Error::Invalid)?;
                if !base.starts_with("https://")
                    || parsed.path() != "/v1"
                    || !crate::routing::public_url(&parsed)
                    || base.contains(['@', '#', '?'])
                {
                    return Err(Error::Invalid);
                }
                return Ok(Self {
                    url: format!("{base}/responses"),
                    format: Format::Responses,
                    auth_dialect: AuthDialect::Standard,
                    effort: None,
                    limits: None,
                    samplers: None,
                    prompt_cache: true,
                    simulated: false,
                });
            }
            rest if rest.starts_with("custom-claude:") => {
                let base = &rest["custom-claude:".len()..];
                let parsed = base.parse::<reqwest::Url>().map_err(|_| Error::Invalid)?;
                if !base.starts_with("https://")
                    || parsed.path() != "/v1"
                    || !crate::routing::public_url(&parsed)
                    || base.contains(['@', '#', '?'])
                {
                    return Err(Error::Invalid);
                }
                return Ok(Self {
                    url: format!("{base}/messages"),
                    format: Format::Claude,
                    auth_dialect: AuthDialect::Standard,
                    effort: None,
                    limits: None,
                    samplers: None,
                    prompt_cache: true,
                    simulated: false,
                });
            }
            rest if rest.starts_with("custom-gemini:") => {
                let base = &rest["custom-gemini:".len()..];
                let parsed = base.parse::<reqwest::Url>().map_err(|_| Error::Invalid)?;
                if !base.starts_with("https://")
                    || parsed.path() != "/v1beta"
                    || !crate::routing::public_url(&parsed)
                    || base.contains(['@', '#', '?'])
                    || model.contains(['/', ':'])
                {
                    return Err(Error::Invalid);
                }
                return Ok(Self {
                    url: format!("{base}/models/{model}:streamGenerateContent?alt=sse"),
                    format: Format::Gemini,
                    auth_dialect: AuthDialect::Standard,
                    effort: None,
                    limits: None,
                    samplers: None,
                    prompt_cache: true,
                    simulated: false,
                });
            }
            param if param.contains('@') => {
                let (base_id, rest) = param.split_once('@').ok_or(Error::Invalid)?;
                let (p1, p2) = rest.split_once('/').unwrap_or((rest, ""));
                let (url, format) = enterprise::enterprise_url(base_id, model, p1, p2)?;
                let auth_dialect = match base_id {
                    "azure-openai" | "azure-ai-foundry" => AuthDialect::Azure,
                    "google-vertex" | "google-vertex-anthropic" => AuthDialect::Vertex,
                    "github-copilot-enterprise" => AuthDialect::Copilot,
                    "sap-ai-core" => AuthDialect::SapAiCore,
                    _ => AuthDialect::Standard,
                };
                return Ok(Self {
                    url,
                    format,
                    auth_dialect,
                    effort: None,
                    limits: None,
                    samplers: None,
                    prompt_cache: true,
                    simulated: false,
                });
            }
            port if port.starts_with("local:") => {
                return Self::local(port[6..].parse().map_err(|_| Error::Invalid)?)
            }
            "local" | "llama.cpp" => return Self::local(8080),
            "ollama" => return Self::local(11434),
            "lmstudio" => return Self::local(1234),
            "vllm" => return Self::local(8000),
            "sglang" => return Self::local(30000),
            _ => {}
        }
        let provider = PROVIDERS
            .iter()
            .find(|p| p.id == name)
            .ok_or(Error::Invalid)?;
        if provider.url.contains('{') {
            return Err(Error::Invalid);
        }
        let format = provider.format;
        let url = if format == Format::Gemini {
            if model.contains(['/', ':']) || model == "." {
                return Err(Error::Invalid);
            }
            format!("{}/{model}:streamGenerateContent?alt=sse", provider.url)
        } else {
            provider.url.to_owned()
        };
        let auth_dialect = match provider.id {
            "azure-openai" | "azure-ai-foundry" => AuthDialect::Azure,
            "google-vertex" | "google-vertex-anthropic" => AuthDialect::Vertex,
            "github-copilot" | "github-copilot-enterprise" => AuthDialect::Copilot,
            _ => AuthDialect::Standard,
        };
        Ok(Self {
            url,
            format,
            auth_dialect,
            effort: None,
            limits: None,
            samplers: None,
            prompt_cache: true,
            simulated: false,
        })
    }
    pub fn local(port: u16) -> Result<Self, Error> {
        if port == 0 {
            return Err(Error::Invalid);
        }
        Ok(Self {
            url: format!("http://127.0.0.1:{port}/v1/chat/completions"),
            format: Format::Chat,
            auth_dialect: AuthDialect::Standard,
            effort: None,
            limits: None,
            samplers: None,
            prompt_cache: false,
            simulated: false,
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
            auth_dialect: AuthDialect::Standard,
            effort: None,
            limits: None,
            samplers: None,
            prompt_cache: true,
            simulated: false,
        })
    }
    /// Attach explicitly advertised model limits and capabilities.
    pub fn with_limits(mut self, limits: Option<Limits>) -> Self {
        self.limits = limits;
        self
    }
    /// Copy this route with a different explicit capability set.
    pub fn with_limits_ref(&self, limits: Option<Limits>) -> Self {
        Self {
            url: self.url.clone(),
            format: self.format,
            auth_dialect: self.auth_dialect,
            effort: self.effort.clone(),
            limits,
            samplers: self.samplers.clone(),
            prompt_cache: self.prompt_cache,
            simulated: self.simulated,
        }
    }
    /// Attach validated sampling parameters (sanitized per provider/model dialect).
    pub fn with_samplers(mut self, samplers: Option<registry::SamplerParams>) -> Self {
        self.samplers = samplers;
        self
    }
    /// Enable or disable automatic ephemeral prompt caching on multi-turn/tool requests.
    pub fn with_prompt_cache(mut self, enabled: bool) -> Self {
        self.prompt_cache = enabled;
        self
    }
    /// Image input is permitted only when the selected model advertises it.
    pub fn supports_images(&self) -> bool {
        self.limits.as_ref().is_some_and(Limits::permits_image)
    }
    /// Validate fixed costs before a local chat appends its user turn.
    pub fn preflight(&self, prompt: &str, media: &[ImageInput]) -> Result<(), Error> {
        let limits = self.limits.as_ref();
        if limits.is_some_and(|l| !l.supports_text(true)) {
            return Err(Error::UnsupportedModality);
        }
        if self.effort.as_deref().is_some_and(|e| e != "none")
            && limits.is_some_and(|l| l.reasoning == Some(false))
        {
            return Err(Error::UnsupportedModality);
        }
        let reserve = media_reserve(self.format, media, limits)?;
        plan_with_media(&[], prompt.len(), 0, reserve, limits)
            .map_err(|_| Error::ContextOverflow)?;
        Ok(())
    }

    pub fn with_effort(mut self, effort: Option<&str>) -> Result<Self, Error> {
        if let Some(value) = effort {
            if !EFFORTS.contains(&value) {
                return Err(Error::Invalid);
            }
            self.effort = Some(value.to_owned());
        }
        Ok(self)
    }
    fn configure(&self, body: &mut Value, streaming: bool, model: &str, multi_turn: bool) {
        let thinking_active = self.apply_reasoning(body);
        if !streaming && !matches!(self.format, Format::Gemini | Format::Bedrock) {
            body["stream"] = false.into();
        }
        if self.url.contains(":streamRawPredict") {
            body["anthropic_version"] = json!("vertex-2023-10-16");
            if let Some(map) = body.as_object_mut() {
                map.remove("model");
            }
        }
        let openai = self.url == "https://api.openai.com/v1/chat/completions";
        if openai {
            if let Some(cap) = body
                .as_object_mut()
                .and_then(|map| map.remove("max_tokens"))
            {
                body["max_completion_tokens"] = cap;
            }
        }
        if streaming
            && (openai || self.url == "https://api.perplexity.ai/orchestrator/v1/chat/completions")
        {
            body["stream_options"] = json!({"include_usage":true});
        }
        if let Some(samplers) = &self.samplers {
            samplers.apply(body, self.format, &self.url, model, thinking_active);
        }
        if self.prompt_cache {
            apply_prompt_cache(body, self.format, &self.url, model, multi_turn);
        }
    }

    /// Map unified reasoning effort levels onto each provider's native protocol dialect.
    /// Returns true when extended thinking/reasoning is actively enabled on this request.
    fn apply_reasoning(&self, body: &mut Value) -> bool {
        let Some(effort) = self.effort.as_deref() else {
            return false;
        };
        if self.url == "https://openrouter.ai/api/v1/chat/completions" {
            body["reasoning"] = json!({"effort": effort});
            return effort != "none";
        }
        match self.format {
            Format::Claude => {
                if effort == "none" {
                    return false;
                }
                let budget: u64 = match effort {
                    "minimal" => 1024,
                    "low" => 2048,
                    "medium" => 8192,
                    "high" => 16384,
                    "xhigh" => 24576,
                    "max" => 32768,
                    _ => 8192,
                };
                body["thinking"] = json!({"type": "enabled", "budget_tokens": budget});
                let current_max = body["max_tokens"].as_u64().unwrap_or(2048);
                if current_max <= budget {
                    body["max_tokens"] = json!(budget + 1024);
                }
                true
            }
            Format::Gemini => {
                let budget: u64 = match effort {
                    "none" => 0,
                    "minimal" => 512,
                    "low" => 1024,
                    "medium" => 8192,
                    "high" => 16384,
                    "xhigh" | "max" => 24576,
                    _ => 8192,
                };
                if !body["generationConfig"].is_object() {
                    body["generationConfig"] = json!({});
                }
                body["generationConfig"]["thinkingConfig"] = json!({"thinkingBudget": budget});
                budget > 0
            }
            Format::Responses => {
                if effort == "none" {
                    return false;
                }
                let mapped = match effort {
                    "minimal" => "low",
                    "max" | "xhigh" => "high",
                    other => other,
                };
                body["reasoning"] = json!({"effort": mapped, "summary": "auto"});
                true
            }
            Format::Chat => {
                if effort == "none" {
                    return false;
                }
                let mapped = match effort {
                    "minimal" => "low",
                    "max" | "xhigh" => "high",
                    other => other,
                };
                body["reasoning_effort"] = json!(mapped);
                true
            }
            Format::Bedrock => false,
        }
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
    /// Run one tool-enabled step using explicit local history. Fails closed
    /// when the selected model does not advertise tools.
    pub fn agent_turn(
        &self,
        model: &str,
        key: &str,
        content: AgentContent<'_>,
        cancel: &AtomicBool,
    ) -> Result<AgentTurn, Error> {
        Self::runtime()?.block_on(self.send_agent(model, key, content, cancel))
    }
    /// Serialize once and share reqwest's immutable body across attempts. A
    /// successful response always leaves this loop, even if its stream later
    /// stalls or ends without a terminal event.
    async fn open_stream(
        &self,
        key: &str,
        body: Value,
        cancel: &AtomicBool,
    ) -> Result<reqwest::Response, Error> {
        let request = if self.format == Format::Bedrock {
            let bytes = serde_json::to_vec(&body).map_err(|_| Error::Invalid)?;
            self.sign_bedrock_request(client()?.post(&self.url), key, &bytes)?
                .body(bytes)
        } else {
            self.authenticate(client()?.post(&self.url), key)?
                .json(&body)
        };
        drop(body);
        let mut used = 0;
        loop {
            if cancel.load(Ordering::Acquire) {
                return Err(Error::Cancelled);
            }
            let attempt = request.try_clone().ok_or(Error::Invalid)?;
            let error = match attempt.send().await {
                Ok(response) => {
                    // Unsupported dates or a malformed retry delay must not
                    // cause a shorter automatic wait than the server asked for.
                    let unknown_delay = response
                        .headers()
                        .contains_key(reqwest::header::RETRY_AFTER)
                        && retry_after(response.headers()).is_none();
                    match checked(response).await {
                        Ok(stream) => return Ok(stream),
                        Err(error) if unknown_delay => return Err(error),
                        Err(error) => error,
                    }
                }
                Err(error) => network(error),
            };
            let Some(delay) = send_retry_delay(&error, used) else {
                return Err(error);
            };
            used += 1;
            // The outer select covers connect, backoff and all stream reads.
            tokio::time::sleep(delay).await;
        }
    }

    async fn send_agent(
        &self,
        model: &str,
        key: &str,
        content: AgentContent<'_>,
        cancel: &AtomicBool,
    ) -> Result<AgentTurn, Error> {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        if self.limits.as_ref().is_some_and(|l| !l.supports_text(true)) {
            return Err(Error::UnsupportedModality);
        }
        if self.limits.as_ref().is_some_and(|l| l.tools == Some(false)) {
            return Err(Error::UnsupportedTools);
        }
        if self.effort.as_deref().is_some_and(|e| e != "none")
            && self
                .limits
                .as_ref()
                .is_some_and(|l| l.reasoning == Some(false))
        {
            return Err(Error::UnsupportedModality);
        }
        let _permit = LIMIT.try_acquire().map_err(|_| Error::Busy)?;
        let (mut body, plan) = payload_agent(
            self.format,
            model,
            content.messages,
            content.history,
            content.tools,
            self.limits.as_ref(),
        )?;
        self.configure(&mut body, true, model, true);
        let transfer = async {
            let mut res = self.open_stream(key, body, cancel).await?;
            if self.format == Format::Bedrock {
                let mut decoder = enterprise::BedrockStreamDecoder::default();
                let mut text = String::new();
                let overflow = std::cell::Cell::new(false);
                let mut forward = |delta: &str| {
                    if text.len() + delta.len() > 262144 {
                        overflow.set(true);
                        return;
                    }
                    text.push_str(delta);
                };
                while let Some(chunk) = res.chunk().await.map_err(network)? {
                    if decoder.push(&chunk, &mut forward)? {
                        break;
                    }
                    if overflow.get() {
                        return Err(Error::Oversize);
                    }
                }
                decoder.finish()?;
                if overflow.get() {
                    return Err(Error::Oversize);
                }
                let mut calls = Vec::new();
                for (id, name, args_str) in decoder.completed_tools {
                    let args = if args_str.trim().is_empty() {
                        "{}".to_owned()
                    } else {
                        args_str
                    };
                    let val: Value = serde_json::from_str(&args).map_err(|_| Error::Protocol)?;
                    if !val.is_object() {
                        return Err(Error::Protocol);
                    }
                    calls.push(ToolCall {
                        id,
                        name,
                        arguments: args,
                    });
                }
                if calls.is_empty() && text.trim().is_empty() {
                    return Err(Error::Empty);
                }
                return Ok(AgentTurn {
                    text,
                    calls,
                    usage: Usage {
                        input: decoder.input_tokens,
                        output: decoder.output_tokens,
                        total: decoder.total_tokens,
                        cache_read: decoder.cache_read_tokens,
                        cache_write: decoder.cache_write_tokens,
                    },
                    plan,
                });
            }
            let mut parser = Parser::tooled();
            let mut text = String::new();
            let overflow = std::cell::Cell::new(false);
            let mut forward = |delta: &str| {
                if text.len() + delta.len() > 262144 {
                    overflow.set(true);
                    return;
                }
                text.push_str(delta);
            };
            let mut done = false;
            while let Some(chunk) = res.chunk().await.map_err(network)? {
                if parser.push(&chunk, self.format, cancel, &mut forward)? {
                    done = true;
                    break;
                }
                if overflow.get() {
                    return Err(Error::Oversize);
                }
            }
            if !done {
                parser.finish(self.format, cancel, &mut forward)?;
            }
            if overflow.get() {
                return Err(Error::Oversize);
            }
            let calls = parser.tools.take()?;
            if calls.is_empty() && text.trim().is_empty() {
                return Err(Error::Empty);
            }
            Ok(AgentTurn {
                text,
                calls,
                usage: parser.usage,
                plan,
            })
        };
        tokio::select! {
          biased;
          _=cancelled(cancel)=>Err(Error::Cancelled),
          _=tokio::time::sleep(STREAM_DEADLINE)=>Err(Error::Timeout),
          r=transfer=>r
        }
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
        if self.limits.as_ref().is_some_and(|l| !l.supports_text(true)) {
            return Err(Error::UnsupportedModality);
        }
        if self.effort.as_deref().is_some_and(|e| e != "none")
            && self
                .limits
                .as_ref()
                .is_some_and(|l| l.reasoning == Some(false))
        {
            return Err(Error::UnsupportedModality);
        }
        let _permit = LIMIT.try_acquire().map_err(|_| Error::Busy)?;
        let (mut body, plan) = payload(
            self.format,
            model,
            content.prompt,
            content.history,
            content.images,
            self.limits.as_ref(),
        )?;
        self.configure(&mut body, true, model, !content.history.is_empty());
        let transfer = async {
            let mut res = self.open_stream(key, body, cancel).await?;
            if self.format == Format::Bedrock {
                let mut decoder = enterprise::BedrockStreamDecoder::default();
                let mut visible = false;
                let mut forward = |text: &str| {
                    visible |= !text.trim().is_empty();
                    emit(text);
                };
                while let Some(chunk) = res.chunk().await.map_err(network)? {
                    if decoder.push(&chunk, &mut forward)? {
                        break;
                    }
                }
                decoder.finish()?;
                if !decoder.completed_tools.is_empty() || decoder.active_tool.is_some() {
                    return Err(Error::ToolRequested);
                }
                let usage = Usage {
                    input: decoder.input_tokens,
                    output: decoder.output_tokens,
                    total: decoder.total_tokens,
                    cache_read: decoder.cache_read_tokens,
                    cache_write: decoder.cache_write_tokens,
                };
                return visible.then_some((usage, plan)).ok_or(Error::Empty);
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
          _=tokio::time::sleep(STREAM_DEADLINE)=>Err(Error::Timeout),
          r=transfer=>r
        }
    }
}
pub(crate) async fn cancelled(flag: &AtomicBool) {
    while !flag.load(Ordering::Acquire) {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}
