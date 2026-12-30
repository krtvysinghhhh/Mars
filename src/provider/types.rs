//! Typed core abstractions for the unified Mars cloud provider engine.

use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

pub use crate::tools::{ToolCall, ToolDefinition, ToolResult};

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ProviderId(pub String);

impl ProviderId {
    pub fn new(id: impl Into<String>) -> Self {
        Self(id.into())
    }
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProviderCategory {
    MajorDirect,
    CloudInference,
    Enterprise,
    Gateway,
    RegionalVariant,
    SubscriptionAgent,
    Custom,
}

impl ProviderCategory {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::MajorDirect => "major_direct",
            Self::CloudInference => "cloud_inference",
            Self::Enterprise => "enterprise",
            Self::Gateway => "gateway",
            Self::RegionalVariant => "regional_variant",
            Self::SubscriptionAgent => "subscription_agent",
            Self::Custom => "custom",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AuthenticationMethod {
    ApiKeyBearer,
    ApiKeyAnthropic,
    ApiKeyGoogle,
    ApiKeyAzure,
    OAuthPkce,
    OAuthDeviceCode,
    OAuthClientCredentials,
    AwsSigV4,
    GoogleAdc,
    AzureEntra,
    RuntimeManaged,
    LocalOptional,
}

impl AuthenticationMethod {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::ApiKeyBearer => "bearer",
            Self::ApiKeyAnthropic => "x-api-key",
            Self::ApiKeyGoogle => "x-goog-api-key",
            Self::ApiKeyAzure => "api-key",
            Self::OAuthPkce => "oauth-pkce",
            Self::OAuthDeviceCode => "oauth-device-code",
            Self::OAuthClientCredentials => "oauth-client-credentials",
            Self::AwsSigV4 => "aws-sigv4",
            Self::GoogleAdc => "gcp-adc",
            Self::AzureEntra => "azure-entra",
            Self::RuntimeManaged => "runtime-managed",
            Self::LocalOptional => "local-optional",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CredentialReference {
    pub keychain_service: String,
    pub account_address: String,
    pub slot: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProviderAccount {
    pub id: ProviderId,
    pub label: String,
    pub slot: String,
    pub auth_method: AuthenticationMethod,
    pub credential: CredentialReference,
    pub region: Option<String>,
    pub project: Option<String>,
    pub deployment: Option<String>,
    pub enterprise_domain: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ProviderCapabilities {
    pub streaming: bool,
    pub tool_calling: bool,
    pub vision: bool,
    pub reasoning: bool,
    pub structured_outputs: bool,
    pub prompt_caching: bool,
    pub model_discovery: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProviderDescriptor {
    pub id: ProviderId,
    pub name: String,
    pub category: ProviderCategory,
    pub protocol: String,
    pub auth_method: AuthenticationMethod,
    pub discovery_method: String,
    pub default_base_url: String,
    pub capabilities: ProviderCapabilities,
    pub requires_region: bool,
    pub requires_project: bool,
    pub requires_deployment: bool,
    pub requires_account_id: bool,
    pub supports_pkce: bool,
    pub supports_device_code: bool,
}

impl ProviderDescriptor {
    pub fn to_json(&self) -> Value {
        json!({
            "id": self.id.0,
            "name": self.name,
            "category": self.category.as_str(),
            "protocol": self.protocol,
            "auth": self.auth_method.as_str(),
            "discovery": self.discovery_method,
            "streaming": self.capabilities.streaming,
            "pkce": self.supports_pkce,
            "device_code": self.supports_device_code,
            "requires_region": self.requires_region,
            "requires_project": self.requires_project,
            "requires_deployment": self.requires_deployment,
            "requires_account_id": self.requires_account_id,
        })
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ModelCapabilities {
    pub context_window: Option<u64>,
    pub max_output: Option<u64>,
    pub tools: Option<bool>,
    pub parallel_tools: Option<bool>,
    pub structured_outputs: Option<bool>,
    pub vision: Option<bool>,
    pub audio: Option<bool>,
    pub pdf: Option<bool>,
    pub reasoning: Option<bool>,
    pub supported_efforts: Vec<String>,
    pub temperature_supported: Option<bool>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ModelOrigin {
    CatalogKnown,
    AccountDiscovered,
    ManuallyConfigured,
    LiveVerified,
    Retired,
    Unavailable,
}

impl ModelOrigin {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::CatalogKnown => "catalog_known",
            Self::AccountDiscovered => "account_discovered",
            Self::ManuallyConfigured => "manual",
            Self::LiveVerified => "live_verified",
            Self::Retired => "retired",
            Self::Unavailable => "unavailable",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ModelDescriptor {
    pub id: String,
    pub display_name: String,
    pub provider_id: ProviderId,
    pub origin: ModelOrigin,
    pub capabilities: ModelCapabilities,
    pub cost_input_per_m: Option<f64>,
    pub cost_output_per_m: Option<f64>,
    pub cost_cache_read_per_m: Option<f64>,
    pub cost_cache_write_per_m: Option<f64>,
}

#[derive(Clone, Debug, Default)]
pub struct ModelCatalog {
    pub provider_id: String,
    pub models: BTreeMap<String, ModelDescriptor>,
    pub etag: Option<String>,
    pub fetched_unix: Option<u64>,
}

#[derive(Clone, Debug)]
pub struct InferenceRequest {
    pub provider_id: ProviderId,
    pub model_id: String,
    pub prompt: String,
    pub history: Vec<(String, String)>,
    pub effort: Option<String>,
    pub stream: bool,
    pub tools: Vec<ToolDefinition>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UsageReport {
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
    pub cached_tokens: Option<u64>,
    pub reasoning_tokens: Option<u64>,
    pub finish_reason: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum InferenceEvent {
    TextDelta(String),
    ReasoningDelta(String),
    ToolCallDelta {
        index: usize,
        id: Option<String>,
        name: Option<String>,
        arguments_delta: String,
    },
    ToolCalls(Vec<ToolCall>),
    Usage(UsageReport),
    Refusal(String),
    Finished {
        reason: Option<String>,
    },
    Failed(ProviderError),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProviderError {
    pub kind: String,
    pub message: String,
    pub http_status: Option<u16>,
    pub retry_after_secs: Option<u64>,
    pub retryable: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProviderHealth {
    pub provider_id: ProviderId,
    pub reachable: bool,
    pub authenticated: bool,
    pub model_count: usize,
    pub latency_ms: Option<u64>,
    pub last_error: Option<String>,
}

#[derive(Clone, Debug, Default)]
pub struct CancellationHandle {
    flag: Arc<AtomicBool>,
}

impl CancellationHandle {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn cancel(&self) {
        self.flag.store(true, Ordering::Release);
    }
    pub fn is_cancelled(&self) -> bool {
        self.flag.load(Ordering::Acquire)
    }
    pub fn as_atomic(&self) -> &AtomicBool {
        &self.flag
    }
}
