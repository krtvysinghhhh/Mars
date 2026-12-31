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
#[derive(Debug, PartialEq)]
pub enum Error {
    Invalid,
    Network,
    Connect,
    Busy,
    Integrity,
    Timeout,
    Http(u16, Option<String>),
    Quota,
    Oversize,
    Interrupted,
    Truncated,
    ToolRequested,
    Empty,
    UnsupportedImage,
    UnsupportedDocument,
    UnsupportedModality,
    UnsupportedTools,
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
            Error::Http(403, _) => "Access denied (403). Check permissions for this account, project or model.".into(),
            Error::Http(401, _) => {
                "Authentication failed (401). Check or replace the provider key in Settings.".into()
            }
            Error::Quota | Error::Http(402, _) => {
                "Provider quota or credit exhausted. Check account limits before retrying.".into()
            }
            Error::Http(404, _) => {
                "Model or endpoint not found. Refresh the model list or check the model ID.".into()
            }
            Error::Http(429, retry) => match retry {
                Some(after) if !after.is_empty() && after.len() <= 9 && after.bytes().all(|b| b.is_ascii_digit()) => {
                    format!("Rate limited. Try again in {after} seconds.")
                }
                _ => "Rate limited. Wait before retrying.".into(),
            },
            Error::Http(503, _) => "The model is temporarily unavailable.".into(),
            Error::Http(code, _) if *code >= 500 => {
                format!("Provider server error (HTTP {code}). Retry later.")
            }
            Error::Http(code, _) => format!("Provider rejected the request (HTTP {code})."),
            Error::Oversize => "Request or response exceeds the size limit. Shorten the prompt.".into(),
            Error::UnsupportedDocument => "Native PDF input requires an explicitly supported Claude model. Use Attach for local text extraction.".into(),
            Error::UnsupportedModality => "This model does not support the requested text or stream mode.".into(),
            Error::UnsupportedImage => {
                "This model does not advertise image input. Choose a vision model or extract text locally."
                    .into()
            }
            Error::UnsupportedTools => {
                "This model does not advertise tool support. Choose a model with explicit tool capability."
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
    // Never reflect arbitrary upstream header values into a diagnostic.
    let seconds = value.trim();
    if seconds.is_empty() || seconds.len() > 9 || !seconds.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(seconds.to_owned())
}

// Provider messages can contain credentials or the entire prompt. Only
// recognize exact codes and return diagnostics written by Mars.
fn provider_error(error: &Value) -> Error {
    for key in ["code", "type"] {
        match error[key].as_str() {
            Some("insufficient_quota" | "billing_hard_limit_reached" | "credits_exhausted") => {
                return Error::Quota
            }
            Some("context_length_exceeded" | "context_window_exceeded") => {
                return Error::ContextOverflow
            }
            Some("invalid_api_key" | "authentication_error") => return Error::Http(401, None),
            Some("model_not_found") => return Error::Http(404, None),
            Some("rate_limit_exceeded" | "rate_limit_error") => return Error::Http(429, None),
            _ => {}
        }
    }
    Error::Provider
}

async fn error_detail(mut response: reqwest::Response) -> Option<Error> {
    let mut data = zeroize::Zeroizing::new(Vec::new());
    while let Some(chunk) = response.chunk().await.ok()? {
        if chunk.len() > 8192 - data.len() {
            return None;
        }
        data.extend_from_slice(&chunk);
    }
    if data.is_empty() {
        return Some(Error::Provider);
    }
    let body = serde_json::from_slice::<Value>(&data).ok()?;
    Some(provider_error(&body["error"]))
}

async fn checked(response: reqwest::Response) -> Result<reqwest::Response, Error> {
    let status = response.status();
    if status.is_success() {
        return Ok(response);
    }
    let retry = retry_after(response.headers());
    if matches!(status.as_u16(), 400 | 422 | 429)
        && response.content_length().is_none_or(|n| n <= 8192)
    {
        match tokio::time::timeout(Duration::from_secs(1), error_detail(response)).await {
            Ok(Some(Error::Provider | Error::Http(429, _))) => {}
            Ok(Some(error)) => return Err(error),
            // Don't resend a 429 if the body was lost or couldn't be
            // inspected. The server may have reported exhausted quota.
            _ if status.as_u16() == 429 => return Err(Error::Http(429, None)),
            _ => {}
        }
    } else if status.as_u16() == 429 {
        return Err(Error::Http(429, None));
    }
    Err(Error::Http(status.as_u16(), retry))
}
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Format {
    Chat,
    Responses,
    Claude,
    Gemini,
    Bedrock,
}

struct Provider {
    id: &'static str,
    name: &'static str,
    category: &'static str,
    format: Format,
    url: &'static str,
}

macro_rules! providers {
    ($(($id:literal, $name:literal, $cat:literal, $format:ident, $url:literal)),+ $(,)?) => {
        const PROVIDERS: &[Provider] = &[$(Provider {
            id: $id, name: $name, category: $cat, format: Format::$format, url: $url,
        }),+];
    };
}

providers! {
    // Major direct providers
    ("anthropic", "Anthropic Claude", "major_direct", Claude, "https://api.anthropic.com/v1/messages"),
    ("openai", "OpenAI", "major_direct", Chat, "https://api.openai.com/v1/chat/completions"),
    ("openai-responses", "OpenAI Responses", "major_direct", Responses, "https://api.openai.com/v1/responses"),
    ("gemini", "Google Gemini", "major_direct", Gemini, "https://generativelanguage.googleapis.com/v1beta/models"),
    ("xai", "xAI Grok", "major_direct", Chat, "https://api.x.ai/v1/chat/completions"),
    ("deepseek", "DeepSeek", "major_direct", Chat, "https://api.deepseek.com/chat/completions"),
    ("mistral", "Mistral", "major_direct", Chat, "https://api.mistral.ai/v1/chat/completions"),
    ("cohere", "Cohere", "major_direct", Chat, "https://api.cohere.ai/compatibility/v1/chat/completions"),
    ("perplexity", "Perplexity", "major_direct", Chat, "https://api.perplexity.ai/chat/completions"),
    ("perplexity-orchestrator", "Perplexity Orchestrator", "major_direct", Chat, "https://api.perplexity.ai/orchestrator/v1/chat/completions"),
    ("zai", "Z.AI", "major_direct", Chat, "https://api.z.ai/api/paas/v4/chat/completions"),
    ("zai-coding-plan", "Z.AI Coding Plan", "regional_variant", Chat, "https://api.z.ai/api/coding/paas/v4/chat/completions"),
    ("zhipuai", "Zhipu AI (China)", "regional_variant", Chat, "https://open.bigmodel.cn/api/paas/v4/chat/completions"),
    ("zhipuai-coding-plan", "Zhipu AI Coding Plan", "regional_variant", Chat, "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions"),
    ("moonshotai", "Moonshot AI / Kimi", "major_direct", Chat, "https://api.moonshot.ai/v1/chat/completions"),
    ("moonshotai-cn", "Moonshot AI / Kimi (China)", "regional_variant", Chat, "https://api.moonshot.cn/v1/chat/completions"),
    ("kimi-coding", "Kimi For Coding (China)", "regional_variant", Chat, "https://api.kimi.com/coding/v1/chat/completions"),
    ("kimi-coding-global", "Kimi For Coding (Global)", "regional_variant", Chat, "https://api.kimi.ai/coding/v1/chat/completions"),
    ("minimax", "MiniMax", "major_direct", Claude, "https://api.minimax.io/anthropic/v1/messages"),
    ("minimax-cn", "MiniMax (China)", "regional_variant", Claude, "https://api.minimax.cn/anthropic/v1/messages"),
    ("minimax-coding-plan", "MiniMax Token Plan", "regional_variant", Claude, "https://api.minimax.io/anthropic/v1/messages"),
    ("minimax-cn-coding-plan", "MiniMax Token Plan (China)", "regional_variant", Claude, "https://api.minimax.cn/anthropic/v1/messages"),
    ("alibaba", "Alibaba Qwen", "major_direct", Chat, "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions"),
    ("alibaba-cn", "Alibaba Qwen (China)", "regional_variant", Chat, "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"),
    ("alibaba-coding-plan", "Alibaba Coding Plan", "regional_variant", Chat, "https://coding-intl.dashscope.aliyuncs.com/v1/chat/completions"),
    ("alibaba-coding-plan-cn", "Alibaba Coding Plan (China)", "regional_variant", Chat, "https://coding.dashscope.aliyuncs.com/v1/chat/completions"),
    ("alibaba-token-plan", "Alibaba Token Plan", "regional_variant", Chat, "https://token-plan.maas.qwencloudapi.com/compatible-mode/v1/chat/completions"),
    ("alibaba-token-plan-cn", "Alibaba Token Plan (China)", "regional_variant", Chat, "https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1/chat/completions"),
    ("xiaomi", "Xiaomi MiMo", "major_direct", Chat, "https://api.xiaomimimo.com/v1/chat/completions"),
    ("xiaomi-token-plan-ams", "Xiaomi Token Plan (Europe)", "regional_variant", Chat, "https://token-plan-ams.xiaomimimo.com/v1/chat/completions"),
    ("xiaomi-token-plan-cn", "Xiaomi Token Plan (China)", "regional_variant", Chat, "https://token-plan-cn.xiaomimimo.com/v1/chat/completions"),
    ("xiaomi-token-plan-sgp", "Xiaomi Token Plan (Singapore)", "regional_variant", Chat, "https://token-plan-sgp.xiaomimimo.com/v1/chat/completions"),
    ("stepfun", "StepFun", "major_direct", Chat, "https://api.stepfun.ai/v1/chat/completions"),
    ("stepfun-cn", "StepFun (China)", "regional_variant", Chat, "https://api.stepfun.com/v1/chat/completions"),
    ("stepfun-step-plan", "StepFun Step Plan", "regional_variant", Chat, "https://api.stepfun.ai/step_plan/v1/chat/completions"),
    ("stepfun-step-plan-cn", "StepFun Step Plan (China)", "regional_variant", Chat, "https://api.stepfun.com/step_plan/v1/chat/completions"),
    ("upstage", "Upstage", "major_direct", Chat, "https://api.upstage.ai/v1/solar/chat/completions"),
    ("arcee", "Arcee AI", "major_direct", Chat, "https://api.arcee.ai/api/v1/chat/completions"),
    ("tencent-tokenhub", "Tencent TokenHub", "major_direct", Chat, "https://tokenhub.tencentmaas.com/v1/chat/completions"),
    ("tencent-token-plan", "Tencent Token Plan", "regional_variant", Chat, "https://tokenhub.tencentmaas.com/plan/v3/chat/completions"),
    ("tencent-token-plan-intl", "Tencent Token Plan (Global)", "regional_variant", Chat, "https://tokenhub-intl.tencentcloudmaas.com/plan/v3/chat/completions"),
    ("tencent-coding-plan", "Tencent Coding Plan (China)", "regional_variant", Chat, "https://api.lkeap.cloud.tencent.com/coding/v3/chat/completions"),
    // Cloud inference platforms
    ("groq", "Groq", "cloud_inference", Chat, "https://api.groq.com/openai/v1/chat/completions"),
    ("cerebras", "Cerebras", "cloud_inference", Chat, "https://api.cerebras.ai/v1/chat/completions"),
    ("together", "Together AI", "cloud_inference", Chat, "https://api.together.xyz/v1/chat/completions"),
    ("fireworks", "Fireworks AI", "cloud_inference", Chat, "https://api.fireworks.ai/inference/v1/chat/completions"),
    ("nvidia", "NVIDIA NIM", "cloud_inference", Chat, "https://integrate.api.nvidia.com/v1/chat/completions"),
    ("huggingface", "Hugging Face", "cloud_inference", Chat, "https://router.huggingface.co/v1/chat/completions"),
    ("deepinfra", "DeepInfra", "cloud_inference", Chat, "https://api.deepinfra.com/v1/openai/chat/completions"),
    ("sambanova", "SambaNova", "cloud_inference", Chat, "https://api.sambanova.ai/v1/chat/completions"),
    ("novita", "NovitaAI", "cloud_inference", Chat, "https://api.novita.ai/openai/chat/completions"),
    ("nebius", "Nebius Token Factory", "cloud_inference", Chat, "https://api.tokenfactory.nebius.com/v1/chat/completions"),
    ("gmicloud", "GMI Cloud", "cloud_inference", Chat, "https://api.gmi-serving.com/v1/chat/completions"),
    ("baseten", "Baseten", "cloud_inference", Chat, "https://inference.baseten.co/v1/chat/completions"),
    ("chutes", "Chutes", "cloud_inference", Chat, "https://llm.chutes.ai/v1/chat/completions"),
    ("siliconflow", "SiliconFlow", "cloud_inference", Chat, "https://api.siliconflow.com/v1/chat/completions"),
    ("siliconflow-cn", "SiliconFlow (China)", "regional_variant", Chat, "https://api.siliconflow.cn/v1/chat/completions"),
    ("ollama-cloud", "Ollama Cloud", "cloud_inference", Chat, "https://ollama.com/v1/chat/completions"),
    ("cloudflare-workers-ai", "Cloudflare Workers AI", "cloud_inference", Chat, "https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1/chat/completions"),
    ("databricks", "Databricks", "cloud_inference", Chat, "https://{host}/serving-endpoints/chat/completions"),
    ("ovhcloud", "OVHcloud AI Endpoints", "cloud_inference", Chat, "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1/chat/completions"),
    ("scaleway", "Scaleway", "cloud_inference", Chat, "https://api.scaleway.ai/v1/chat/completions"),
    ("venice", "Venice AI", "cloud_inference", Chat, "https://api.venice.ai/api/v1/chat/completions"),
    // Enterprise platforms
    ("amazon-bedrock", "Amazon Bedrock", "enterprise", Bedrock, "https://bedrock-runtime.us-east-1.amazonaws.com/model/{model}/converse-stream"),
    ("amazon-bedrock-mantle", "Amazon Bedrock Mantle", "enterprise", Chat, "https://bedrock-mantle.us-east-1.api.aws/v1/chat/completions"),
    ("google-vertex", "Google Vertex AI", "enterprise", Gemini, "https://us-central1-aiplatform.googleapis.com/v1/projects/{project}/locations/{region}/publishers/google/models"),
    ("google-vertex-anthropic", "Google Vertex (Anthropic)", "enterprise", Claude, "https://us-central1-aiplatform.googleapis.com/v1/projects/{project}/locations/{region}/publishers/anthropic/models"),
    ("azure-openai", "Azure OpenAI", "enterprise", Chat, "https://{resource}.openai.azure.com/openai/deployments/{deployment}/chat/completions?api-version=2024-10-21"),
    ("azure-ai-foundry", "Azure AI Foundry", "enterprise", Chat, "https://{resource}.services.ai.azure.com/models/chat/completions?api-version=2024-05-01-preview"),
    ("sap-ai-core", "SAP AI Core", "enterprise", Chat, "https://api.ai.prod.eu-central-1.aws.ml.hana.ondemand.com/v2/inference/deployments/{deployment}/chat/completions"),
    ("github-copilot-enterprise", "GitHub Copilot Enterprise", "enterprise", Chat, "https://copilot-api.{domain}/chat/completions"),
    // Model gateways and routers
    ("openrouter", "OpenRouter", "gateway", Chat, "https://openrouter.ai/api/v1/chat/completions"),
    ("opencode", "OpenCode Zen", "gateway", Chat, "https://opencode.ai/inference/openai/v1/chat/completions"),
    ("opencode-go", "OpenCode Go", "gateway", Chat, "https://opencode.ai/inference/go/openai/v1/chat/completions"),
    ("vercel", "Vercel AI Gateway", "gateway", Chat, "https://ai-gateway.vercel.sh/v1/chat/completions"),
    ("cloudflare-ai-gateway", "Cloudflare AI Gateway", "gateway", Chat, "https://gateway.ai.cloudflare.com/v1/{account_id}/{gateway}/compat/chat/completions"),
    ("kilo", "Kilo Code", "gateway", Chat, "https://api.kilo.ai/api/gateway/chat/completions"),
    ("ramp-router", "Ramp Router", "gateway", Responses, "https://api.router.com/v1/responses"),
    ("requesty", "Requesty", "gateway", Chat, "https://router.requesty.ai/v1/chat/completions"),
    ("helicone", "Helicone", "gateway", Chat, "https://ai-gateway.helicone.ai/v1/chat/completions"),
    ("portkey", "Portkey", "gateway", Chat, "https://api.portkey.ai/v1/chat/completions"),
    ("commandcode", "CommandCode", "gateway", Chat, "https://api.commandcode.ai/provider/v1/chat/completions"),
    ("poe", "Poe", "gateway", Chat, "https://api.poe.com/v1/chat/completions"),
    ("actual", "Actual Computer", "gateway", Chat, "https://api.actual.inc/v1/chat/completions"),
    ("nous", "Nous Portal", "gateway", Chat, "https://inference-api.nousresearch.com/v1/chat/completions"),
    // Authorized subscription & OAuth variants
    ("github-copilot", "GitHub Copilot", "subscription_agent", Chat, "https://api.githubcopilot.com/chat/completions"),
    ("openai-codex", "ChatGPT / Codex OAuth", "subscription_agent", Responses, "https://chatgpt.com/backend-api/codex/responses"),
    ("minimax-oauth", "MiniMax OAuth", "subscription_agent", Claude, "https://api.minimax.io/anthropic/v1/messages"),
    ("qwen-oauth", "Qwen OAuth", "subscription_agent", Chat, "https://portal.qwen.ai/v1/chat/completions"),
    ("xai-oauth", "xAI Grok OAuth", "subscription_agent", Chat, "https://cli-chat-proxy.grok.com/v1/chat/completions"),
}

/// The signed native bundle consumes this projection, never endpoint overrides.
pub fn provider_manifest() -> Value {
    Value::Array(
        PROVIDERS
            .iter()
            .map(|p| {
                let auth = match p.id {
                    "amazon-bedrock" => "aws-sigv4",
                    "google-vertex" | "google-vertex-anthropic" => "gcp-adc",
                    "azure-openai" | "azure-ai-foundry" => "api-key",
                    "github-copilot"
                    | "github-copilot-enterprise"
                    | "nous"
                    | "minimax-oauth"
                    | "qwen-oauth"
                    | "xai-oauth" => "oauth-device-code",
                    "openai-codex" => "oauth-pkce",
                    _ => match p.format {
                        Format::Claude => "x-api-key",
                        Format::Gemini => "x-goog-api-key",
                        _ => "bearer",
                    },
                };
                let discovery = match p.id {
                    "opencode" => "public",
                    "openrouter" => "key-check",
                    "cohere" => "cohere-chat",
                    "gemini" => "generation",
                    "amazon-bedrock"
                    | "google-vertex"
                    | "google-vertex-anthropic"
                    | "azure-openai"
                    | "azure-ai-foundry"
                    | "sap-ai-core"
                    | "cloudflare-workers-ai"
                    | "cloudflare-ai-gateway"
                    | "opencode-go"
                    | "minimax"
                    | "minimax-cn"
                    | "minimax-coding-plan"
                    | "minimax-cn-coding-plan"
                    | "minimax-oauth"
                    | "upstage"
                    | "qwen-oauth"
                    | "perplexity"
                    | "perplexity-orchestrator" => "catalog",
                    _ => "models",
                };
                let device_code = matches!(
                    p.id,
                    "github-copilot"
                        | "github-copilot-enterprise"
                        | "nous"
                        | "minimax-oauth"
                        | "qwen-oauth"
                        | "xai-oauth"
                );
                let requires_region = matches!(
                    p.id,
                    "amazon-bedrock"
                        | "amazon-bedrock-mantle"
                        | "google-vertex"
                        | "google-vertex-anthropic"
                        | "sap-ai-core"
                );
                let requires_project = matches!(
                    p.id,
                    "google-vertex"
                        | "google-vertex-anthropic"
                        | "azure-openai"
                        | "azure-ai-foundry"
                );
                let requires_deployment = matches!(p.id, "azure-openai" | "sap-ai-core");
                let requires_account_id = matches!(
                    p.id,
                    "cloudflare-workers-ai"
                        | "cloudflare-ai-gateway"
                        | "databricks"
                        | "github-copilot-enterprise"
                );
                json!({
                    "id": p.id,
                    "name": p.name,
                    "category": p.category,
                    "protocol": format!("{:?}", p.format),
                    "auth": auth,
                    "streaming": true,
                    "pkce": matches!(p.id, "openrouter" | "openai-codex"),
                    "device_code": device_code,
                    "discovery": discovery,
                    "requires_region": requires_region,
                    "requires_project": requires_project,
                    "requires_deployment": requires_deployment,
                    "requires_account_id": requires_account_id,
                })
            })
            .collect(),
    )
}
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
pub mod oauth;
pub mod registry;
mod responses;
pub mod types;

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
const STREAM_DEADLINE: Duration = Duration::from_secs(90);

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
    fn observe(&mut self, format: Format, event: &Value) {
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
struct Parser {
    usage: Usage,
    line: Vec<u8>,
    data: String,
    total: usize,
    cr: bool,
    started: bool,
    allow_tools: bool,
    tools: ToolBucket,
}
impl Parser {
    fn tooled() -> Self {
        Self {
            allow_tools: true,
            ..Self::default()
        }
    }
    fn push(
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
            line = line
                .strip_prefix(char::from_u32(0xfeff).unwrap())
                .unwrap_or(line);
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
    fn finish(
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
struct ToolSlot {
    key: String,
    id: String,
    name: String,
    arguments: String,
    base: Option<Value>,
}

#[derive(Default)]
struct ToolBucket {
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
    fn responses_item(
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
    fn responses_slot(&mut self, item_id: &str) -> Result<&mut ToolSlot, Error> {
        if let Some(index) = self
            .slots
            .iter()
            .position(|slot| slot.key == item_id || slot.id == item_id)
        {
            return Ok(&mut self.slots[index]);
        }
        self.slot(item_id)
    }
    fn take(&mut self) -> Result<Vec<ToolCall>, Error> {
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
fn dispatch(
    format: Format,
    data: &str,
    emit: &mut impl FnMut(&str),
    usage: &mut Usage,
) -> Result<bool, Error> {
    let mut none = ToolBucket::default();
    dispatch_with(format, data, emit, usage, false, &mut none)
}

fn dispatch_with(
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
fn media_reserve(
    format: Format,
    media: &[ImageInput],
    limits: Option<&Limits>,
) -> Result<u64, Error> {
    let mut total = 0usize;
    let mut tokens = 0u64;
    if media.len() > 4 {
        return Err(Error::Oversize);
    }
    for part in media {
        total = total.saturating_add(part.data.len());
        if part.data.is_empty() || part.data.len() > MAX_IMAGE_BYTES || total > MAX_IMAGE_TOTAL {
            return Err(Error::Oversize);
        }
        if part.mime == "application/pdf" {
            if format != Format::Claude
                || limits.is_none_or(|l| l.pdf != Some(true) || l.input.or(l.context).is_none())
            {
                return Err(Error::UnsupportedDocument);
            }
            if crate::image::sniff(&part.data) != Some(part.mime) {
                return Err(Error::Invalid);
            }
            tokens += 32768;
        } else {
            if !limits.is_some_and(Limits::permits_image)
                || crate::image::code_from_mime(part.mime).is_none()
            {
                return Err(Error::UnsupportedImage);
            }
            tokens += match format {
                Format::Claude => 4096,
                Format::Gemini => 8192,
                _ => 8192,
            };
        }
    }
    Ok(tokens)
}

// When enabled, include at most one short extract of a relevant older
// exchange. Never change roles or replace a recent pair to make it fit.
fn extract(history: &[(String, String)], prompt: &str) -> Option<(String, String)> {
    let words: Vec<_> = prompt
        .split_whitespace()
        .filter(|s| s.len() >= 4 && s.len() <= 64)
        .take(12)
        .map(str::to_ascii_lowercase)
        .collect();
    let pair = history.iter().rev().find(|(question, _)| {
        let lower = question.to_ascii_lowercase();
        words.iter().any(|w| lower.contains(w))
    })?;
    let excerpt = |text: &str| {
        format!(
            "[Earlier excerpt] {}",
            text.chars().take(96).collect::<String>()
        )
    };
    Some((excerpt(&pair.0), excerpt(&pair.1)))
}

/// Attach ephemeral prompt cache breakpoints (max 4, Anthropic & OpenRouter Claude).
/// Skips one-shot requests with no history and no tools to avoid paying cache-write
/// overhead with zero chance of a subsequent cache hit.
fn apply_prompt_cache(body: &mut Value, format: Format, url: &str, model: &str, multi_turn: bool) {
    let is_openrouter_claude = url == "https://openrouter.ai/api/v1/chat/completions"
        && model.to_ascii_lowercase().starts_with("anthropic/");
    if format != Format::Claude && !is_openrouter_claude {
        return;
    }
    let has_tools = body["tools"].as_array().is_some_and(|t| !t.is_empty());
    if !multi_turn && !has_tools {
        return;
    }
    let marker = json!({"type": "ephemeral"});
    let mut placed = 0usize;
    if let Some(tools) = body.get_mut("tools").and_then(Value::as_array_mut) {
        if let Some(last_tool) = tools.last_mut().and_then(Value::as_object_mut) {
            last_tool.insert("cache_control".into(), marker.clone());
            placed += 1;
        }
    }
    if let Some(messages) = body.get_mut("messages").and_then(Value::as_array_mut) {
        // Place breakpoints on up to the last two non-final messages so stable
        // conversation history prefixes stay cached across turns.
        let len = messages.len();
        let candidates: Vec<usize> = if len >= 3 {
            vec![len - 2, len - 3]
        } else if len == 2 {
            vec![0]
        } else {
            vec![]
        };
        for idx in candidates {
            if placed >= 4 {
                break;
            }
            if mark_message_cacheable(&mut messages[idx], &marker) {
                placed += 1;
            }
        }
    }
}

fn mark_message_cacheable(message: &mut Value, marker: &Value) -> bool {
    let Some(content) = message.get_mut("content") else {
        return false;
    };
    match content {
        Value::String(text) if !text.is_empty() => {
            let owned = std::mem::take(text);
            *content = json!([{"type": "text", "text": owned, "cache_control": marker}]);
            true
        }
        Value::Array(blocks) => {
            if let Some(last) = blocks.last_mut().and_then(Value::as_object_mut) {
                last.insert("cache_control".into(), marker.clone());
                true
            } else {
                false
            }
        }
        _ => false,
    }
}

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
    if limits.is_some_and(|l| !l.supports_text(false)) {
        return Err(Error::UnsupportedModality);
    }
    let media = media_reserve(format, images, limits)?;
    let (mut selected, mut plan) = plan_with_media(history, prompt.len(), 0, media, limits)
        .map_err(|_| Error::ContextOverflow)?;
    let summary;
    if plan.dropped_pairs > 0 && limits.is_some_and(|l| l.summarize == Some(true)) {
        summary = extract(&history[..plan.dropped_pairs], prompt);
        if let Some(ref pair) = summary {
            let extra = pair.0.len() + pair.1.len();
            let role_cost = if limits.is_some_and(|l| l.margin.is_some()) {
                24
            } else {
                0
            };
            let result =
                plan_with_media(history, prompt.len() + extra + role_cost, 0, media, limits);
            if let Ok((_, mut adjusted)) = result {
                if adjusted.history_pairs == selected.len()
                    && selected.len() < crate::context::MAX_HISTORY_PAIRS
                    && adjusted.history_bytes + extra <= crate::context::MAX_HISTORY_BYTES
                {
                    adjusted.summary_pairs = 1;
                    adjusted.input_bytes -= role_cost;
                    adjusted.input_tokens_estimate =
                        crate::context::estimate_tokens(adjusted.input_bytes);
                    adjusted.history_bytes += extra;
                    selected.insert(0, pair);
                    plan = adjusted;
                }
            }
        }
    }
    let mut messages = Vec::new();
    let message = |reply: bool, text: &str| match format {
        Format::Gemini => json!({"role":if reply{"model"}else{"user"},"parts":[{"text":text}]}),
        Format::Bedrock => {
            json!({"role":if reply{"assistant"}else{"user"},"content":[{"text":text}]})
        }
        _ => json!({"role":if reply{"assistant"}else{"user"},"content":text}),
    };
    for (user, assistant) in selected {
        messages.push(message(false, user));
        messages.push(message(true, assistant));
    }
    if images.is_empty() {
        messages.push(message(false, prompt));
    } else {
        // Move each base64 string into its final JSON slot. Serializing a
        // collection through json! here would clone the entire media payload.
        let mut parts = Vec::with_capacity(images.len() + 1);
        match format {
            Format::Chat => parts.push(json!({"type":"text","text":prompt})),
            Format::Responses => parts.push(json!({"type":"input_text","text":prompt})),
            _ => {}
        }
        for image in images {
            let mime = image.mime;
            let mut part = match format {
                Format::Chat => json!({"type":"image_url","image_url":{}}),
                Format::Responses => json!({"type":"input_image"}),
                Format::Claude => {
                    json!({"type":if mime=="application/pdf" {"document"}else{"image"},"source":{"type":"base64","media_type":mime}})
                }
                Format::Gemini => json!({"inline_data":{"mime_type":mime}}),
                Format::Bedrock => {
                    let fmt = mime.strip_prefix("image/").unwrap_or("png");
                    json!({"image":{"format":fmt,"source":{}}})
                }
            };
            let data = encode(&image.data);
            match format {
                Format::Chat => {
                    part["image_url"]["url"] = Value::String(format!("data:{mime};base64,{data}"))
                }
                Format::Responses => {
                    part["image_url"] = Value::String(format!("data:{mime};base64,{data}"))
                }
                Format::Claude => part["source"]["data"] = Value::String(data),
                Format::Gemini => part["inline_data"]["data"] = Value::String(data),
                Format::Bedrock => part["image"]["source"]["bytes"] = Value::String(data),
            }
            parts.push(part);
        }
        match format {
            Format::Claude => parts.push(json!({"type":"text","text":prompt})),
            Format::Gemini | Format::Bedrock => parts.push(json!({"text":prompt})),
            _ => {}
        }
        let mut last = json!({"role":"user"});
        last[if format == Format::Gemini {
            "parts"
        } else {
            "content"
        }] = Value::Array(parts);
        messages.push(last);
    }
    let output = limits.and_then(|v| v.output.or_else(|| v.margin.map(|_| v.output_reserve())));
    let mut body = match format {
        Format::Gemini | Format::Bedrock => json!({}),
        Format::Responses => json!({"model":model,"stream":true,"store":false}),
        _ => json!({"model":model,"stream":true}),
    };
    let field = match format {
        Format::Gemini => "contents",
        Format::Responses => "input",
        _ => "messages",
    };
    body[field] = Value::Array(messages);
    if format == Format::Claude {
        body["max_tokens"] = json!(limits.map(Limits::output_reserve).unwrap_or(2048));
    } else if format == Format::Bedrock {
        let cap = output.unwrap_or(2048);
        body["inferenceConfig"] = json!({"maxTokens": cap});
    } else if let Some(limit) = output {
        match format {
            Format::Responses => body["max_output_tokens"] = json!(limit),
            Format::Gemini => body["generationConfig"] = json!({"maxOutputTokens":limit}),
            _ => body["max_tokens"] = json!(limit),
        }
    }
    Ok((body, limits.map(|_| plan)))
}

fn call_arguments(call: &ToolCall) -> String {
    if call.arguments.trim().is_empty() {
        "{}".into()
    } else {
        call.arguments.clone()
    }
}

fn parsed_arguments(call: &ToolCall) -> Value {
    serde_json::from_str(&call_arguments(call))
        .ok()
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}))
}

pub(crate) fn transcript_bytes(messages: &[TurnMessage]) -> usize {
    let mut total = 0usize;
    for message in messages {
        match message {
            TurnMessage::User(text) => total = total.saturating_add(text.len()),
            TurnMessage::Assistant { text, calls } => {
                total = total.saturating_add(text.len());
                for call in calls {
                    total = total
                        .saturating_add(call.id.len() + call.name.len() + call.arguments.len());
                }
            }
            TurnMessage::ToolResults(results) => {
                for result in results {
                    total = total.saturating_add(
                        result.call_id.len() + result.name.len() + result.content.len() + 16,
                    );
                }
            }
        }
    }
    total
}

/// Build an explicit, stateless tool-enabled request. Tool schemas and the
/// current tool transcript both count against the advertised context budget.
fn payload_agent(
    format: Format,
    model: &str,
    messages: &[TurnMessage],
    history: &[(String, String)],
    tools: &[ToolDefinition],
    limits: Option<&Limits>,
) -> Result<(Value, Option<Plan>), Error> {
    if messages.is_empty() || messages.len() > 64 {
        return Err(Error::Invalid);
    }
    if tools.is_empty() || tools.len() > 32 || limits.is_none_or(|value| value.tools != Some(true))
    {
        return Err(Error::UnsupportedTools);
    }
    let mut seen = std::collections::BTreeSet::new();
    for tool in tools {
        if !tool.validate() || !seen.insert(tool.name.as_str()) {
            return Err(Error::Invalid);
        }
    }
    for message in messages {
        match message {
            TurnMessage::User(text) => {
                if text.len() > 262144 {
                    return Err(Error::Oversize);
                }
            }
            TurnMessage::Assistant { text, calls } => {
                if text.len() > 262144 || calls.len() > tools::MAX_TOOL_CALLS_PER_STEP {
                    return Err(Error::Oversize);
                }
                for call in calls {
                    call.validate().map_err(|_| Error::Invalid)?;
                }
            }
            TurnMessage::ToolResults(results) => {
                if results.len() > tools::MAX_TOOL_CALLS_PER_STEP {
                    return Err(Error::Oversize);
                }
                for result in results {
                    if result.content.len() > tools::MAX_TOOL_RESULT_BYTES + 64 {
                        return Err(Error::Oversize);
                    }
                }
            }
        }
    }
    let schema_bytes = ToolDefinition::schema_bytes_all(tools);
    let transcript = transcript_bytes(messages);
    let (selected, plan) = plan_history(history, transcript, schema_bytes, limits)
        .map_err(|_| Error::ContextOverflow)?;
    let items = match format {
        Format::Chat => {
            let mut items = chat_history(selected);
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":text}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        if calls.is_empty() {
                            items.push(json!({"role":"assistant","content":text}));
                        } else {
                            let calls: Vec<Value> = calls
                                .iter()
                                .map(|call| {
                                    json!({
                                        "id": call.id,
                                        "type": "function",
                                        "function": {
                                            "name": call.name,
                                            "arguments": call_arguments(call)
                                        }
                                    })
                                })
                                .collect();
                            let content = if text.is_empty() {
                                Value::Null
                            } else {
                                json!(text)
                            };
                            let mut msg = json!({
                                "role": "assistant",
                                "content": content,
                                "tool_calls": calls
                            });
                            let lower_model = model.to_ascii_lowercase();
                            if lower_model.contains("deepseek-reasoner")
                                || lower_model.contains("deepseek-r1")
                                || lower_model.contains("kimi-k")
                                || lower_model.contains("mimo")
                            {
                                msg["reasoning_content"] = json!(" ");
                            }
                            items.push(msg);
                        }
                    }
                    TurnMessage::ToolResults(results) => {
                        for result in results {
                            items.push(json!({
                                "role": "tool",
                                "tool_call_id": result.call_id,
                                "content": result.content
                            }));
                        }
                    }
                }
            }
            items
        }
        Format::Claude => {
            let mut items = chat_history(selected);
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":text}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        if calls.is_empty() {
                            items.push(json!({"role":"assistant","content":text}));
                        } else {
                            let mut blocks = Vec::new();
                            if !text.is_empty() {
                                blocks.push(json!({"type":"text","text":text}));
                            }
                            for call in calls {
                                blocks.push(json!({
                                    "type": "tool_use",
                                    "id": call.id,
                                    "name": call.name,
                                    "input": parsed_arguments(call)
                                }));
                            }
                            items.push(json!({"role":"assistant","content":blocks}));
                        }
                    }
                    TurnMessage::ToolResults(results) => {
                        let blocks: Vec<Value> = results
                            .iter()
                            .map(|result| {
                                let mut block = json!({
                                    "type": "tool_result",
                                    "tool_use_id": result.call_id,
                                    "content": result.content
                                });
                                if result.is_error {
                                    block["is_error"] = json!(true);
                                }
                                block
                            })
                            .collect();
                        items.push(json!({"role":"user","content":blocks}));
                    }
                }
            }
            items
        }
        Format::Gemini => {
            let mut items: Vec<Value> = selected
                .iter()
                .flat_map(|(user, assistant)| {
                    [
                        json!({"role":"user","parts":[{"text":user}]}),
                        json!({"role":"model","parts":[{"text":assistant}]}),
                    ]
                })
                .collect();
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","parts":[{"text":text}]}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        let mut parts = Vec::new();
                        if !text.is_empty() {
                            parts.push(json!({"text":text}));
                        }
                        for call in calls {
                            parts.push(json!({
                                "functionCall": {
                                    "name": call.name,
                                    "args": parsed_arguments(call)
                                }
                            }));
                        }
                        items.push(json!({"role":"model","parts":parts}));
                    }
                    TurnMessage::ToolResults(results) => {
                        let parts: Vec<Value> = results
                            .iter()
                            .map(|result| {
                                let mut response = serde_json::Map::new();
                                response.insert("content".into(), json!(result.content));
                                if result.is_error {
                                    response.insert("is_error".into(), json!(true));
                                }
                                json!({
                                    "functionResponse": {
                                        "name": result.name,
                                        "response": Value::Object(response)
                                    }
                                })
                            })
                            .collect();
                        items.push(json!({"role":"user","parts":parts}));
                    }
                }
            }
            items
        }
        Format::Bedrock => {
            let mut items: Vec<Value> = selected
                .iter()
                .flat_map(|(user, assistant)| {
                    [
                        json!({"role":"user","content":[{"text":user}]}),
                        json!({"role":"assistant","content":[{"text":assistant}]}),
                    ]
                })
                .collect();
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":[{"text":text}]}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        let mut parts = Vec::new();
                        if !text.is_empty() {
                            parts.push(json!({"text":text}));
                        }
                        for call in calls {
                            parts.push(json!({
                                "toolUse": {
                                    "toolUseId": call.id,
                                    "name": call.name,
                                    "input": parsed_arguments(call)
                                }
                            }));
                        }
                        items.push(json!({"role":"assistant","content":parts}));
                    }
                    TurnMessage::ToolResults(results) => {
                        let parts: Vec<Value> = results
                            .iter()
                            .map(|result| {
                                json!({
                                    "toolResult": {
                                        "toolUseId": result.call_id,
                                        "content": [{"text": result.content}]
                                    }
                                })
                            })
                            .collect();
                        items.push(json!({"role":"user","content":parts}));
                    }
                }
            }
            items
        }
        Format::Responses => {
            let mut items: Vec<Value> = Vec::new();
            for (user, assistant) in selected {
                items.push(json!({"role":"user","content":user}));
                items.push(json!({"role":"assistant","content":assistant}));
            }
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":text}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        if !text.is_empty() {
                            items.push(json!({"role":"assistant","content":text}));
                        }
                        for call in calls {
                            items.push(json!({
                                "type": "function_call",
                                "call_id": call.id,
                                "name": call.name,
                                "arguments": call_arguments(call)
                            }));
                        }
                    }
                    TurnMessage::ToolResults(results) => {
                        for result in results {
                            items.push(json!({
                                "type": "function_call_output",
                                "call_id": result.call_id,
                                "output": result.content
                            }));
                        }
                    }
                }
            }
            items
        }
    };
    let output = limits.and_then(|value| {
        value
            .output
            .or_else(|| value.margin.map(|_| value.output_reserve()))
    });
    let body = match format {
        Format::Chat => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "type": "function",
                        "function": {
                            "name": tool.name,
                            "description": tool.description,
                            "parameters": tool.parameters
                        }
                    })
                })
                .collect();
            let mut body = json!({
                "model": model,
                "stream": true,
                "messages": items,
                "tools": tools
            });
            if let Some(limit) = output {
                body["max_tokens"] = json!(limit);
            }
            body
        }
        Format::Claude => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "name": tool.name,
                        "description": tool.description,
                        "input_schema": tool.parameters
                    })
                })
                .collect();
            let claude_output = limits.map(Limits::output_reserve).unwrap_or(2048);
            json!({
                "model": model,
                "stream": true,
                "messages": items,
                "max_tokens": claude_output,
                "tools": tools
            })
        }
        Format::Gemini => {
            let declarations: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parameters
                    })
                })
                .collect();
            let mut body = json!({
                "contents": items,
                "tools": [{"functionDeclarations": declarations}]
            });
            if let Some(limit) = output {
                body["generationConfig"] = json!({"maxOutputTokens": limit});
            }
            body
        }
        Format::Bedrock => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "toolSpec": {
                            "name": tool.name,
                            "description": tool.description,
                            "inputSchema": {"json": tool.parameters}
                        }
                    })
                })
                .collect();
            let mut body = json!({
                "messages": items,
                "toolConfig": {"tools": tools}
            });
            if let Some(limit) = output {
                body["inferenceConfig"] = json!({"maxTokens": limit});
            }
            body
        }
        Format::Responses => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "type": "function",
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parameters
                    })
                })
                .collect();
            let mut body = json!({
                "model": model,
                "stream": true,
                "store": false,
                "input": items,
                "tools": tools
            });
            if let Some(limit) = output {
                body["max_output_tokens"] = json!(limit);
            }
            body
        }
    };
    Ok((body, limits.map(|_| plan)))
}

fn chat_history(selected: Vec<&(String, String)>) -> Vec<Value> {
    let mut items = Vec::with_capacity(selected.len() * 2);
    for (user, assistant) in selected {
        items.push(json!({"role":"user","content":user}));
        items.push(json!({"role":"assistant","content":assistant}));
    }
    items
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
    assert!(Error::Http(403, None).describe().contains("Access denied"));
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
    assert!(send_retry_delay(&Error::Connect, 0).is_some());
    for ambiguous in [
        Error::Network,
        Error::Timeout,
        Error::Http(502, None),
        Error::Http(504, None),
    ] {
        assert!(send_retry_delay(&ambiguous, 0).is_none());
    }
    assert!(send_retry_delay(&Error::Http(503, None), 0).is_some());
    assert!(send_retry_delay(&Error::Http(503, None), 2).is_none());
    assert_eq!(
        send_retry_delay(&Error::Http(503, Some("3".into())), 0),
        Some(std::time::Duration::from_secs(3))
    );
    assert!(send_retry_delay(&Error::Http(429, Some("90".into())), 0).is_none());
    assert!(send_retry_delay(&Error::Http(401, None), 0).is_none());
    assert!(send_retry_delay(&Error::Quota, 0).is_none());
    assert!(send_retry_delay(&Error::Cancelled, 0).is_none());
    assert_eq!(
        Error::Http(503, None).describe(),
        "The model is temporarily unavailable."
    );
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
        &json!({"usage":{"prompt_tokens_details":{"cached_tokens":9}}}),
    );
    chat.observe(Format::Chat, &json!({"choices":[]}));
    assert_eq!(chat.cache_read, Some(9));
    gemini.observe(
        Format::Gemini,
        &json!({"usageMetadata":{"cachedContentTokenCount":7}}),
    );
    assert_eq!(gemini.cache_read, Some(7));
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
    for provider in [
        "openrouter",
        "gemini",
        "local:8080",
        "anthropic",
        "openai",
        "openai-responses",
    ] {
        let endpoint = Endpoint::named(provider, "model").unwrap();
        assert!(endpoint.effort.is_none());
        let configured = endpoint.with_effort(Some("medium")).unwrap();
        let mut body = json!({"max_tokens": 2048, "stream": true});
        configured.configure(&mut body, true, "model", false);
        match provider {
            "openrouter" => assert_eq!(body["reasoning"]["effort"], "medium"),
            "anthropic" => {
                assert_eq!(body["thinking"]["type"], "enabled");
                assert_eq!(body["thinking"]["budget_tokens"], 8192);
                assert_eq!(body["max_tokens"], 9216);
            }
            "gemini" => assert_eq!(
                body["generationConfig"]["thinkingConfig"]["thinkingBudget"],
                8192
            ),
            "openai-responses" => {
                assert_eq!(body["reasoning"]["effort"], "medium");
                assert_eq!(body["reasoning"]["summary"], "auto");
            }
            _ => assert_eq!(body["reasoning_effort"], "medium"),
        }
    }
    assert!(Endpoint::named("openrouter", "model")
        .unwrap()
        .with_effort(Some("invalid"))
        .is_err());
}

#[test]
fn prompt_cache_marks_multiturn_and_tools_but_skips_one_shot() {
    let claude = Endpoint::named("anthropic", "claude-sonnet-4-6").unwrap();

    // One-shot without history or tools must not add cache_control.
    let mut oneshot = json!({"messages":[{"role":"user","content":"hi"}]});
    claude.configure(&mut oneshot, true, "claude-sonnet-4-6", false);
    assert_eq!(oneshot["messages"][0]["content"], "hi");

    // Multi-turn with tools marks last tool and prior messages.
    let mut multi = json!({
        "tools":[{"name":"read_file","input_schema":{}}],
        "messages":[
            {"role":"user","content":"first"},
            {"role":"assistant","content":"reply"},
            {"role":"user","content":"next"}
        ]
    });
    claude.configure(&mut multi, true, "claude-sonnet-4-6", true);
    assert_eq!(multi["tools"][0]["cache_control"]["type"], "ephemeral");
    assert_eq!(
        multi["messages"][1]["content"][0]["cache_control"]["type"],
        "ephemeral"
    );
    assert_eq!(
        multi["messages"][0]["content"][0]["cache_control"]["type"],
        "ephemeral"
    );
    assert_eq!(multi["messages"][2]["content"], "next");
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

#[test]
fn native_pdf_and_image_reservations_fail_before_upload() {
    let pdf = ImageInput {
        mime: "application/pdf",
        data: b"%PDF-1.7\n%%EOF".to_vec(),
    };
    let photo = ImageInput {
        mime: "image/png",
        data: b"\x89PNG\r\n\x1a\n".to_vec(),
    };
    let media = [pdf, photo];
    let mut limits =
        Limits::parse(r#"{"input":50000,"output":1024,"margin":10,"image":true,"file":true}"#)
            .unwrap();
    assert_eq!(
        payload(Format::Claude, "model", "p", &[], &media, Some(&limits)),
        Err(Error::UnsupportedDocument)
    );
    limits.pdf = Some(true);
    let (body, plan) = payload(Format::Claude, "model", "p", &[], &media, Some(&limits)).unwrap();
    assert_eq!(body["messages"][0]["content"][0]["type"], "document");
    assert_eq!(body["messages"][0]["content"][1]["type"], "image");
    assert_eq!(plan.unwrap().media_tokens, 36864);
    for protocol in [Format::Gemini, Format::Chat, Format::Responses] {
        assert_eq!(
            payload(protocol, "model", "p", &[], &media, Some(&limits)),
            Err(Error::UnsupportedDocument)
        );
    }
    limits.input = Some(35000);
    let ep = Endpoint::named("anthropic", "m")
        .unwrap()
        .with_limits(Some(limits));
    assert_eq!(ep.preflight("p", &media), Err(Error::ContextOverflow));
}

#[test]
fn compacted_excerpts_do_not_evict_recent_turns_or_modify_records() {
    let history = vec![
        ("orchard project".into(), "x".repeat(4000)),
        ("recent".into(), "yes".into()),
    ];
    let original = history.clone();
    let mut limits = Limits::parse(r#"{"input":500,"margin":5,"summarize":true}"#).unwrap();
    let (body, plan) = payload(Format::Chat, "m", "orchard", &history, &[], Some(&limits)).unwrap();
    assert_eq!(plan.unwrap().summary_pairs, 1);
    assert_eq!(
        body["messages"][0]["content"],
        "[Earlier excerpt] orchard project"
    );
    assert_eq!(body["messages"][2]["content"], "recent");
    limits.input = Some(80);
    let (body, plan) = payload(Format::Chat, "m", "orchard", &history, &[], Some(&limits)).unwrap();
    assert_eq!(plan.unwrap().summary_pairs, 0);
    assert_eq!(body["messages"][0]["content"], "recent");
    assert_eq!(history, original);
}
