//! Built-in provider catalog table and manifest serialization.

use super::*;

pub(super) struct Provider {
    pub(super) id: &'static str,
    pub(super) name: &'static str,
    pub(super) category: &'static str,
    pub(super) format: Format,
    pub(super) url: &'static str,
}

macro_rules! providers {
    ($(($id:literal, $name:literal, $cat:literal, $format:ident, $url:literal)),+ $(,)?) => {
        pub(super) const PROVIDERS: &[Provider] = &[$(Provider {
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
