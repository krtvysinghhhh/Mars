//! Bundled and ETag-synced model capability metadata plus provider/model sampler sanitization.
//!
//! Live provider `/models` responses always take precedence over bundled defaults;
//! this registry fills in missing context windows, capabilities, supported reasoning
//! efforts, and reference USD/1M-token rates so every provider works seamlessly.

use super::{client, network, Error, Format};
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::time::Duration;

const MODELS_DEV_URL: &str = "https://models.dev/api.json";
const MAX_MODELS_DEV_BYTES: usize = 8 * 1024 * 1024;
const MAX_SAMPLER_JSON_BYTES: usize = 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SamplerProfile {
    Standard,
    StrictReasoning,
    AnthropicExclusive,
    OpenAIStandard,
    GeminiStandard,
    LocalFull,
}

#[derive(Clone, Copy, Debug)]
pub struct ModelSpec {
    pub prefix: &'static str,
    pub context: u64,
    pub output: u64,
    pub tools: bool,
    pub image: bool,
    pub pdf: bool,
    pub reasoning: bool,
    pub structured: bool,
    pub prompt_caching: bool,
    pub efforts: &'static [&'static str],
    pub cost_input: f64,
    pub cost_output: f64,
    pub cost_cache_read: f64,
    pub cost_cache_write: f64,
    pub sampler: SamplerProfile,
}

const EFFORTS_CLAUDE: &[&str] = &["none", "minimal", "low", "medium", "high", "max"];
const EFFORTS_OPENAI: &[&str] = &["minimal", "low", "medium", "high", "xhigh"];
const EFFORTS_GEMINI: &[&str] = &["none", "minimal", "low", "medium", "high"];
const EFFORTS_BASIC: &[&str] = &["low", "medium", "high"];
const EFFORTS_NONE: &[&str] = &[];

/// Ordered most-specific prefix first so e.g. `gpt-5-mini` matches before `gpt-5`.
const SPECS: &[ModelSpec] = &[
    // Anthropic Claude 4.x & 3.x
    ModelSpec {
        prefix: "claude-opus-4-6",
        context: 200_000,
        output: 32_768,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_CLAUDE,
        cost_input: 15.0,
        cost_output: 75.0,
        cost_cache_read: 1.5,
        cost_cache_write: 18.75,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    ModelSpec {
        prefix: "claude-sonnet-4-6",
        context: 200_000,
        output: 16_384,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_CLAUDE,
        cost_input: 3.0,
        cost_output: 15.0,
        cost_cache_read: 0.3,
        cost_cache_write: 3.75,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    ModelSpec {
        prefix: "claude-opus-4",
        context: 200_000,
        output: 32_000,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_CLAUDE,
        cost_input: 15.0,
        cost_output: 75.0,
        cost_cache_read: 1.5,
        cost_cache_write: 18.75,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    ModelSpec {
        prefix: "claude-sonnet-4",
        context: 200_000,
        output: 16_384,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_CLAUDE,
        cost_input: 3.0,
        cost_output: 15.0,
        cost_cache_read: 0.3,
        cost_cache_write: 3.75,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    ModelSpec {
        prefix: "claude-haiku-4",
        context: 200_000,
        output: 8_192,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_CLAUDE,
        cost_input: 1.0,
        cost_output: 5.0,
        cost_cache_read: 0.1,
        cost_cache_write: 1.25,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    ModelSpec {
        prefix: "claude-3-7-sonnet",
        context: 200_000,
        output: 16_384,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_CLAUDE,
        cost_input: 3.0,
        cost_output: 15.0,
        cost_cache_read: 0.3,
        cost_cache_write: 3.75,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    ModelSpec {
        prefix: "claude-3-5-sonnet",
        context: 200_000,
        output: 8_192,
        tools: true,
        image: true,
        pdf: true,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 3.0,
        cost_output: 15.0,
        cost_cache_read: 0.3,
        cost_cache_write: 3.75,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    ModelSpec {
        prefix: "claude-3-5-haiku",
        context: 200_000,
        output: 8_192,
        tools: true,
        image: true,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 0.8,
        cost_output: 4.0,
        cost_cache_read: 0.08,
        cost_cache_write: 1.0,
        sampler: SamplerProfile::AnthropicExclusive,
    },
    // OpenAI GPT-5, o-series & GPT-4.x
    ModelSpec {
        prefix: "gpt-5-nano",
        context: 400_000,
        output: 128_000,
        tools: true,
        image: true,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_OPENAI,
        cost_input: 0.05,
        cost_output: 0.4,
        cost_cache_read: 0.005,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "gpt-5-mini",
        context: 400_000,
        output: 128_000,
        tools: true,
        image: true,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_OPENAI,
        cost_input: 0.25,
        cost_output: 2.0,
        cost_cache_read: 0.025,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "gpt-5",
        context: 400_000,
        output: 128_000,
        tools: true,
        image: true,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_OPENAI,
        cost_input: 1.25,
        cost_output: 10.0,
        cost_cache_read: 0.125,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "o4-mini",
        context: 200_000,
        output: 100_000,
        tools: true,
        image: true,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 1.1,
        cost_output: 4.4,
        cost_cache_read: 0.275,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "o3-mini",
        context: 200_000,
        output: 100_000,
        tools: true,
        image: false,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 1.1,
        cost_output: 4.4,
        cost_cache_read: 0.55,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "o3",
        context: 200_000,
        output: 100_000,
        tools: true,
        image: true,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 2.0,
        cost_output: 8.0,
        cost_cache_read: 0.5,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "o1",
        context: 200_000,
        output: 100_000,
        tools: true,
        image: true,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 15.0,
        cost_output: 60.0,
        cost_cache_read: 7.5,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "gpt-4.1-nano",
        context: 1_047_576,
        output: 32_768,
        tools: true,
        image: true,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 0.1,
        cost_output: 0.4,
        cost_cache_read: 0.025,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::OpenAIStandard,
    },
    ModelSpec {
        prefix: "gpt-4.1-mini",
        context: 1_047_576,
        output: 32_768,
        tools: true,
        image: true,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 0.4,
        cost_output: 1.6,
        cost_cache_read: 0.1,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::OpenAIStandard,
    },
    ModelSpec {
        prefix: "gpt-4.1",
        context: 1_047_576,
        output: 32_768,
        tools: true,
        image: true,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 2.0,
        cost_output: 8.0,
        cost_cache_read: 0.5,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::OpenAIStandard,
    },
    ModelSpec {
        prefix: "gpt-4o-mini",
        context: 128_000,
        output: 16_384,
        tools: true,
        image: true,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 0.15,
        cost_output: 0.6,
        cost_cache_read: 0.075,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::OpenAIStandard,
    },
    ModelSpec {
        prefix: "gpt-4o",
        context: 128_000,
        output: 16_384,
        tools: true,
        image: true,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 2.5,
        cost_output: 10.0,
        cost_cache_read: 1.25,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::OpenAIStandard,
    },
    // Google Gemini 2.5 & 2.0
    ModelSpec {
        prefix: "gemini-2.5-pro",
        context: 1_048_576,
        output: 65_536,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_GEMINI,
        cost_input: 1.25,
        cost_output: 10.0,
        cost_cache_read: 0.31,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::GeminiStandard,
    },
    ModelSpec {
        prefix: "gemini-2.5-flash-lite",
        context: 1_048_576,
        output: 65_536,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_GEMINI,
        cost_input: 0.1,
        cost_output: 0.4,
        cost_cache_read: 0.025,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::GeminiStandard,
    },
    ModelSpec {
        prefix: "gemini-2.5-flash",
        context: 1_048_576,
        output: 65_536,
        tools: true,
        image: true,
        pdf: true,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_GEMINI,
        cost_input: 0.3,
        cost_output: 2.5,
        cost_cache_read: 0.075,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::GeminiStandard,
    },
    ModelSpec {
        prefix: "gemini-2.0-flash",
        context: 1_048_576,
        output: 8_192,
        tools: true,
        image: true,
        pdf: true,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 0.1,
        cost_output: 0.4,
        cost_cache_read: 0.025,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::GeminiStandard,
    },
    // DeepSeek
    ModelSpec {
        prefix: "deepseek-reasoner",
        context: 128_000,
        output: 65_536,
        tools: true,
        image: false,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 0.55,
        cost_output: 2.19,
        cost_cache_read: 0.14,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "deepseek-r1",
        context: 128_000,
        output: 32_768,
        tools: true,
        image: false,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 0.55,
        cost_output: 2.19,
        cost_cache_read: 0.14,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "deepseek-chat",
        context: 128_000,
        output: 8_192,
        tools: true,
        image: false,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 0.27,
        cost_output: 1.1,
        cost_cache_read: 0.07,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    // xAI Grok
    ModelSpec {
        prefix: "grok-4",
        context: 256_000,
        output: 32_768,
        tools: true,
        image: true,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 3.0,
        cost_output: 15.0,
        cost_cache_read: 0.75,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    ModelSpec {
        prefix: "grok-3-mini",
        context: 131_072,
        output: 16_384,
        tools: true,
        image: false,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_BASIC,
        cost_input: 0.3,
        cost_output: 0.5,
        cost_cache_read: 0.075,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::StrictReasoning,
    },
    ModelSpec {
        prefix: "grok-3",
        context: 131_072,
        output: 16_384,
        tools: true,
        image: false,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: true,
        efforts: EFFORTS_NONE,
        cost_input: 3.0,
        cost_output: 15.0,
        cost_cache_read: 0.75,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    // Groq / Llama / Qwen / Mistral / Cohere / Perplexity
    ModelSpec {
        prefix: "llama-3.3-70b",
        context: 128_000,
        output: 32_768,
        tools: true,
        image: false,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: false,
        efforts: EFFORTS_NONE,
        cost_input: 0.59,
        cost_output: 0.79,
        cost_cache_read: 0.0,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    ModelSpec {
        prefix: "mistral-large",
        context: 128_000,
        output: 16_384,
        tools: true,
        image: false,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: false,
        efforts: EFFORTS_NONE,
        cost_input: 2.0,
        cost_output: 6.0,
        cost_cache_read: 0.0,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    ModelSpec {
        prefix: "devstral",
        context: 128_000,
        output: 16_384,
        tools: true,
        image: false,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: false,
        efforts: EFFORTS_NONE,
        cost_input: 0.1,
        cost_output: 0.3,
        cost_cache_read: 0.0,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    ModelSpec {
        prefix: "codestral",
        context: 256_000,
        output: 16_384,
        tools: true,
        image: false,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: false,
        efforts: EFFORTS_NONE,
        cost_input: 0.3,
        cost_output: 0.9,
        cost_cache_read: 0.0,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    ModelSpec {
        prefix: "command-a",
        context: 256_000,
        output: 8_192,
        tools: true,
        image: false,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: false,
        efforts: EFFORTS_BASIC,
        cost_input: 2.5,
        cost_output: 10.0,
        cost_cache_read: 0.0,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    ModelSpec {
        prefix: "sonar-reasoning",
        context: 128_000,
        output: 8_192,
        tools: false,
        image: false,
        pdf: false,
        reasoning: true,
        structured: true,
        prompt_caching: false,
        efforts: EFFORTS_BASIC,
        cost_input: 2.0,
        cost_output: 8.0,
        cost_cache_read: 0.0,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
    ModelSpec {
        prefix: "sonar",
        context: 128_000,
        output: 8_192,
        tools: false,
        image: false,
        pdf: false,
        reasoning: false,
        structured: true,
        prompt_caching: false,
        efforts: EFFORTS_NONE,
        cost_input: 1.0,
        cost_output: 1.0,
        cost_cache_read: 0.0,
        cost_cache_write: 0.0,
        sampler: SamplerProfile::Standard,
    },
];

/// Strip `provider/` prefix (as used by OpenRouter, Together, Fireworks, etc.)
/// and `:variant` suffix so bundled specs match across aggregators.
fn normalized_model_name(model_id: &str) -> String {
    let tail = model_id.rsplit('/').next().unwrap_or(model_id);
    let base = tail.split(':').next().unwrap_or(tail);
    base.to_ascii_lowercase()
}

pub fn lookup(model_id: &str) -> Option<&'static ModelSpec> {
    let key = normalized_model_name(model_id);
    SPECS.iter().find(|spec| {
        key == spec.prefix
            || key.strip_prefix(spec.prefix).is_some_and(|rest| {
                rest.starts_with('-') || rest.starts_with('.') || rest.starts_with('@')
            })
    })
}

pub fn sampler_profile(format: Format, url: &str, model_id: &str) -> SamplerProfile {
    if url.starts_with("http://127.0.0.1:") {
        return SamplerProfile::LocalFull;
    }
    if let Some(spec) = lookup(model_id) {
        return spec.sampler;
    }
    match format {
        Format::Claude => SamplerProfile::AnthropicExclusive,
        Format::Gemini => SamplerProfile::GeminiStandard,
        Format::Responses => SamplerProfile::OpenAIStandard,
        Format::Bedrock => SamplerProfile::Standard,
        Format::Chat if url == "https://api.openai.com/v1/chat/completions" => {
            SamplerProfile::OpenAIStandard
        }
        Format::Chat => SamplerProfile::Standard,
    }
}

/// Merge bundled metadata into a live provider's catalog entry without ever
/// overwriting fields the provider explicitly advertised.
pub fn enrich_metadata(model_id: &str, metadata: &mut Map<String, Value>) {
    let Some(spec) = lookup(model_id) else {
        return;
    };
    metadata
        .entry("context")
        .or_insert_with(|| Value::from(spec.context));
    metadata
        .entry("output")
        .or_insert_with(|| Value::from(spec.output));
    if spec.tools {
        metadata.entry("tools").or_insert(Value::Bool(true));
    }
    if spec.image {
        metadata.entry("image").or_insert(Value::Bool(true));
    }
    if spec.pdf {
        metadata.entry("pdf").or_insert(Value::Bool(true));
    }
    if spec.reasoning {
        metadata.entry("reasoning").or_insert(Value::Bool(true));
    }
    if spec.structured {
        metadata.entry("structured").or_insert(Value::Bool(true));
    }
    if spec.prompt_caching {
        metadata
            .entry("prompt_caching")
            .or_insert(Value::Bool(true));
    }
    if !spec.efforts.is_empty() {
        metadata
            .entry("efforts")
            .or_insert_with(|| json!(spec.efforts));
    }
    if spec.cost_input > 0.0 {
        metadata
            .entry("cost_input")
            .or_insert_with(|| json!(spec.cost_input));
    }
    if spec.cost_output > 0.0 {
        metadata
            .entry("cost_output")
            .or_insert_with(|| json!(spec.cost_output));
    }
    if spec.cost_cache_read > 0.0 {
        metadata
            .entry("cost_cache_read")
            .or_insert_with(|| json!(spec.cost_cache_read));
    }
    if spec.cost_cache_write > 0.0 {
        metadata
            .entry("cost_cache_write")
            .or_insert_with(|| json!(spec.cost_cache_write));
    }
}

/// Optional validated sampling parameters forwarded from `--samplers=<json>`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct SamplerParams {
    pub temperature: Option<f64>,
    pub top_p: Option<f64>,
    pub top_k: Option<u32>,
    pub presence_penalty: Option<f64>,
    pub frequency_penalty: Option<f64>,
    pub seed: Option<u64>,
}

impl SamplerParams {
    pub fn parse(raw: &str) -> Result<Self, Error> {
        if raw.len() > MAX_SAMPLER_JSON_BYTES {
            return Err(Error::Invalid);
        }
        let value: Value = serde_json::from_str(raw).map_err(|_| Error::Invalid)?;
        let map = value.as_object().ok_or(Error::Invalid)?;
        let mut out = Self::default();
        for (key, val) in map {
            match key.as_str() {
                "temperature" => {
                    let v = val.as_f64().ok_or(Error::Invalid)?;
                    if !v.is_finite() || !(0.0..=2.0).contains(&v) {
                        return Err(Error::Invalid);
                    }
                    out.temperature = Some(v);
                }
                "top_p" => {
                    let v = val.as_f64().ok_or(Error::Invalid)?;
                    if !v.is_finite() || !(0.0..=1.0).contains(&v) {
                        return Err(Error::Invalid);
                    }
                    out.top_p = Some(v);
                }
                "top_k" => {
                    let v = val.as_u64().ok_or(Error::Invalid)?;
                    if !(1..=500).contains(&v) {
                        return Err(Error::Invalid);
                    }
                    out.top_k = Some(v as u32);
                }
                "presence_penalty" => {
                    let v = val.as_f64().ok_or(Error::Invalid)?;
                    if !v.is_finite() || !(-2.0..=2.0).contains(&v) {
                        return Err(Error::Invalid);
                    }
                    out.presence_penalty = Some(v);
                }
                "frequency_penalty" => {
                    let v = val.as_f64().ok_or(Error::Invalid)?;
                    if !v.is_finite() || !(-2.0..=2.0).contains(&v) {
                        return Err(Error::Invalid);
                    }
                    out.frequency_penalty = Some(v);
                }
                "seed" => {
                    let v = val.as_u64().ok_or(Error::Invalid)?;
                    out.seed = Some(v);
                }
                _ => return Err(Error::Invalid),
            }
        }
        Ok(out)
    }

    /// Inject only the sampling parameters supported by `format`, `url`, `model`,
    /// and whether extended reasoning/thinking is active on this request.
    pub fn apply(
        &self,
        body: &mut Value,
        format: Format,
        url: &str,
        model: &str,
        thinking_active: bool,
    ) {
        let profile = sampler_profile(format, url, model);
        match profile {
            SamplerProfile::StrictReasoning => {
                // Reasoning-only models (o1/o3/o4/gpt-5/grok-3-mini/deepseek-reasoner)
                // reject temperature/top_p/penalties with HTTP 400.
                if let Some(seed) = self.seed {
                    if format == Format::Chat {
                        body["seed"] = json!(seed);
                    }
                }
            }
            SamplerProfile::AnthropicExclusive => {
                // Anthropic rejects temperature/top_p when extended thinking is enabled,
                // and rejects requests that supply both temperature and top_p simultaneously.
                if !thinking_active {
                    if let Some(t) = self.temperature {
                        body["temperature"] = json!(t);
                    } else if let Some(p) = self.top_p {
                        body["top_p"] = json!(p);
                    }
                    if let Some(k) = self.top_k {
                        body["top_k"] = json!(k);
                    }
                }
            }
            SamplerProfile::GeminiStandard => {
                if !body["generationConfig"].is_object() {
                    body["generationConfig"] = json!({});
                }
                if let Some(t) = self.temperature {
                    body["generationConfig"]["temperature"] = json!(t);
                }
                if let Some(p) = self.top_p {
                    body["generationConfig"]["topP"] = json!(p);
                }
                if let Some(k) = self.top_k {
                    body["generationConfig"]["topK"] = json!(k);
                }
                if let Some(seed) = self.seed {
                    if let Ok(s) = i32::try_from(seed) {
                        body["generationConfig"]["seed"] = json!(s);
                    }
                }
            }
            SamplerProfile::OpenAIStandard => {
                if let Some(t) = self.temperature {
                    body["temperature"] = json!(t);
                }
                if let Some(p) = self.top_p {
                    body["top_p"] = json!(p);
                }
                if format == Format::Chat {
                    if let Some(pp) = self.presence_penalty {
                        body["presence_penalty"] = json!(pp);
                    }
                    if let Some(fp) = self.frequency_penalty {
                        body["frequency_penalty"] = json!(fp);
                    }
                    if let Some(seed) = self.seed {
                        body["seed"] = json!(seed);
                    }
                }
            }
            SamplerProfile::Standard | SamplerProfile::LocalFull => {
                if let Some(t) = self.temperature {
                    body["temperature"] = json!(t);
                }
                if let Some(p) = self.top_p {
                    body["top_p"] = json!(p);
                }
                if profile == SamplerProfile::LocalFull {
                    if let Some(k) = self.top_k {
                        body["top_k"] = json!(k);
                    }
                }
                if let Some(pp) = self.presence_penalty {
                    body["presence_penalty"] = json!(pp);
                }
                if let Some(fp) = self.frequency_penalty {
                    body["frequency_penalty"] = json!(fp);
                }
                if let Some(seed) = self.seed {
                    body["seed"] = json!(seed);
                }
            }
        }
    }
}

/// Sync `https://models.dev/api.json` into `cache_dir` using ETag revalidation
/// and Mars's SSRF-safe HTTP client. Returns JSON status summary.
pub fn sync_models_dev(cache_dir: &Path) -> Result<Value, Error> {
    let parsed = reqwest::Url::parse(MODELS_DEV_URL).map_err(|_| Error::Invalid)?;
    if !crate::routing::public_url(&parsed) {
        return Err(Error::Invalid);
    }
    if !cache_dir.is_dir() {
        return Err(Error::Invalid);
    }
    let cache_path = cache_dir.join("models-dev.json");
    let etag_path = cache_dir.join("models-dev.etag");
    let existing_etag = fs::read_to_string(&etag_path)
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty() && s.len() <= 256 && s.bytes().all(|b| b.is_ascii_graphic()));

    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| Error::Network)?;

    let (status_code, new_etag, body) = rt.block_on(async {
        let mut req = client()?
            .get(parsed)
            .timeout(Duration::from_secs(20))
            .header(reqwest::header::USER_AGENT, "mars-core/0.2");
        if let Some(ref etag) = existing_etag {
            req = req.header(reqwest::header::IF_NONE_MATCH, etag);
        }
        let mut resp = req.send().await.map_err(network)?;
        let code = resp.status().as_u16();
        if code == 304 {
            return Ok::<_, Error>((304u16, existing_etag.clone(), Vec::new()));
        }
        if code != 200 {
            return Err(Error::Http(code, None));
        }
        let etag = resp
            .headers()
            .get(reqwest::header::ETAG)
            .and_then(|v| v.to_str().ok())
            .map(str::trim)
            .filter(|s| !s.is_empty() && s.len() <= 256 && s.bytes().all(|b| b.is_ascii_graphic()))
            .map(ToOwned::to_owned);
        let mut buf = Vec::new();
        while let Some(chunk) = resp.chunk().await.map_err(network)? {
            if chunk.len() > MAX_MODELS_DEV_BYTES.saturating_sub(buf.len()) {
                return Err(Error::Oversize);
            }
            buf.extend_from_slice(&chunk);
        }
        Ok((200u16, etag, buf))
    })?;

    if status_code == 304 {
        return Ok(json!({"status": "not_modified", "cached": cache_path.is_file()}));
    }

    let raw: Value = serde_json::from_slice(&body).map_err(|_| Error::Protocol)?;
    let compact = extract_models_dev_index(&raw)?;
    let serialized = serde_json::to_vec(&compact).map_err(|_| Error::Invalid)?;
    write_atomic_private(&cache_path, &serialized)?;
    if let Some(etag) = new_etag {
        write_atomic_private(&etag_path, etag.as_bytes())?;
    }
    Ok(json!({
        "status": "updated",
        "models": compact.len(),
        "bytes": serialized.len()
    }))
}

fn extract_models_dev_index(raw: &Value) -> Result<BTreeMap<String, Value>, Error> {
    let providers = raw.as_object().ok_or(Error::Protocol)?;
    let mut index = BTreeMap::new();
    for (_provider_id, provider_val) in providers {
        let Some(models) = provider_val["models"].as_object() else {
            continue;
        };
        for (model_id, row) in models {
            let mut meta = Map::new();
            if let Some(ctx) = row["limit"]["context"]
                .as_u64()
                .filter(|n| (1..=1_000_000_000).contains(n))
            {
                meta.insert("context".into(), Value::from(ctx));
            }
            if let Some(out) = row["limit"]["output"]
                .as_u64()
                .filter(|n| (1..=1_000_000_000).contains(n))
            {
                meta.insert("output".into(), Value::from(out));
            }
            if let Some(v) = row["tool_call"].as_bool() {
                meta.insert("tools".into(), Value::Bool(v));
            }
            if let Some(v) = row["reasoning"].as_bool() {
                meta.insert("reasoning".into(), Value::Bool(v));
            }
            if let Some(v) = row["structured_output"].as_bool() {
                meta.insert("structured".into(), Value::Bool(v));
            }
            if let Some(inputs) = row["modalities"]["input"].as_array() {
                if inputs.iter().any(|v| v == "image") {
                    meta.insert("image".into(), Value::Bool(true));
                }
                if inputs.iter().any(|v| v == "pdf") {
                    meta.insert("pdf".into(), Value::Bool(true));
                }
            }
            for (src, dst) in [
                ("input", "cost_input"),
                ("output", "cost_output"),
                ("cache_read", "cost_cache_read"),
                ("cache_write", "cost_cache_write"),
            ] {
                if let Some(v) = row["cost"][src]
                    .as_f64()
                    .filter(|v| v.is_finite() && *v >= 0.0 && *v <= 10_000.0)
                {
                    meta.insert(dst.into(), json!(v));
                }
            }
            if !meta.is_empty() {
                index
                    .entry(normalized_model_name(model_id))
                    .or_insert(Value::Object(meta));
            }
            if index.len() >= 4096 {
                break;
            }
        }
        if index.len() >= 4096 {
            break;
        }
    }
    Ok(index)
}

fn write_atomic_private(path: &Path, bytes: &[u8]) -> Result<(), Error> {
    let parent = path.parent().ok_or(Error::Invalid)?;
    let tmp = parent.join(format!(
        ".mars-sync-{}-{}.tmp",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0)
    ));
    #[cfg(unix)]
    {
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        let mut f = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&tmp)
            .map_err(|_| Error::Integrity)?;
        f.write_all(bytes).map_err(|_| Error::Integrity)?;
        f.sync_all().map_err(|_| Error::Integrity)?;
    }
    #[cfg(not(unix))]
    {
        fs::write(&tmp, bytes).map_err(|_| Error::Integrity)?;
    }
    fs::rename(&tmp, path).map_err(|_| {
        let _ = fs::remove_file(&tmp);
        Error::Integrity
    })
}

/// Export bundled reference specs as JSON for UI / diagnostics.
pub fn bundled_summary() -> Value {
    let entries: Vec<Value> = SPECS
        .iter()
        .map(|s| {
            json!({
                "prefix": s.prefix,
                "context": s.context,
                "output": s.output,
                "tools": s.tools,
                "image": s.image,
                "pdf": s.pdf,
                "reasoning": s.reasoning,
                "prompt_caching": s.prompt_caching,
                "efforts": s.efforts,
                "cost_input": s.cost_input,
                "cost_output": s.cost_output,
            })
        })
        .collect();
    Value::Array(entries)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn enrich_fills_gaps_without_overwriting_provider_metadata() {
        let mut meta = Map::new();
        meta.insert("context".into(), Value::from(123_456u64));
        enrich_metadata("anthropic/claude-sonnet-4-5:beta", &mut meta);
        assert_eq!(meta["context"], 123_456);
        assert_eq!(meta["tools"], true);
        assert_eq!(meta["pdf"], true);
        assert_eq!(meta["prompt_caching"], true);
        assert!(meta["efforts"].as_array().unwrap().contains(&json!("high")));
        assert_eq!(meta["cost_input"], 3.0);
    }

    #[test]
    fn sampler_sanitization_respects_reasoning_and_anthropic_exclusions() {
        let params = SamplerParams::parse(
            r#"{"temperature":0.7,"top_p":0.9,"top_k":40,"presence_penalty":0.5,"seed":42}"#,
        )
        .unwrap();

        // Strict reasoning model drops temperature, top_p, top_k, penalties; keeps seed on Chat.
        let mut o3 = json!({"model":"o3"});
        params.apply(
            &mut o3,
            Format::Chat,
            "https://api.openai.com/v1/chat/completions",
            "o3",
            true,
        );
        assert!(o3.get("temperature").is_none());
        assert!(o3.get("top_p").is_none());
        assert!(o3.get("top_k").is_none());
        assert!(o3.get("presence_penalty").is_none());
        assert_eq!(o3["seed"], 42);

        // Anthropic without thinking keeps temperature, drops top_p (mutual exclusion).
        let mut claude = json!({"model":"claude-sonnet-4-5"});
        params.apply(
            &mut claude,
            Format::Claude,
            "https://api.anthropic.com/v1/messages",
            "claude-sonnet-4-5",
            false,
        );
        assert_eq!(claude["temperature"], 0.7);
        assert!(claude.get("top_p").is_none());
        assert_eq!(claude["top_k"], 40);

        // Anthropic WITH thinking drops temperature, top_p, and top_k.
        let mut claude_think = json!({"model":"claude-sonnet-4-5"});
        params.apply(
            &mut claude_think,
            Format::Claude,
            "https://api.anthropic.com/v1/messages",
            "claude-sonnet-4-5",
            true,
        );
        assert!(claude_think.get("temperature").is_none());
        assert!(claude_think.get("top_p").is_none());
        assert!(claude_think.get("top_k").is_none());

        // Gemini nests under generationConfig.
        let mut gemini = json!({});
        params.apply(
            &mut gemini,
            Format::Gemini,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro",
            "gemini-2.5-pro",
            false,
        );
        assert_eq!(gemini["generationConfig"]["temperature"], 0.7);
        assert_eq!(gemini["generationConfig"]["topP"], 0.9);
        assert_eq!(gemini["generationConfig"]["topK"], 40);

        // Local llama.cpp gets full samplers.
        let mut local = json!({});
        params.apply(
            &mut local,
            Format::Chat,
            "http://127.0.0.1:8080/v1/chat/completions",
            "qwen",
            false,
        );
        assert_eq!(local["temperature"], 0.7);
        assert_eq!(local["top_p"], 0.9);
        assert_eq!(local["top_k"], 40);
        assert_eq!(local["presence_penalty"], 0.5);
    }

    #[test]
    fn sampler_rejects_out_of_range_and_unknown_fields() {
        assert_eq!(
            SamplerParams::parse(r#"{"temperature":2.5}"#),
            Err(Error::Invalid)
        );
        assert_eq!(
            SamplerParams::parse(r#"{"top_p":-0.1}"#),
            Err(Error::Invalid)
        );
        assert_eq!(
            SamplerParams::parse(r#"{"unknown":1}"#),
            Err(Error::Invalid)
        );
    }

    #[test]
    fn extract_models_dev_parses_compact_index() {
        let raw = json!({
            "anthropic": {
                "models": {
                    "claude-sonnet-4-6": {
                        "limit": {"context": 200000, "output": 16384},
                        "tool_call": true,
                        "reasoning": true,
                        "modalities": {"input": ["text", "image", "pdf"]},
                        "cost": {"input": 3.0, "output": 15.0, "cache_read": 0.3}
                    }
                }
            }
        });
        let idx = extract_models_dev_index(&raw).unwrap();
        let entry = &idx["claude-sonnet-4-6"];
        assert_eq!(entry["context"], 200000);
        assert_eq!(entry["tools"], true);
        assert_eq!(entry["pdf"], true);
        assert_eq!(entry["cost_cache_read"], 0.3);
    }
}
