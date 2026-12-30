//! Cross-process file-locked OAuth refresh coordinator and provider OAuth
//! descriptors (OpenRouter PKCE, ChatGPT/Codex, GitHub Copilot, Claude, Google AI).

use serde_json::{json, Value};
use std::fs::{self, File};
use std::path::Path;

/// Acquire a cross-process exclusive advisory lock (`flock`) around a single-use
/// OAuth token refresh so concurrent Mars windows/helpers never race and burn
/// a rotated refresh token.
#[cfg(unix)]
pub fn with_refresh_lock<T>(
    lock_dir: &Path,
    integration_id: &str,
    work: impl FnOnce() -> Result<T, String>,
) -> Result<T, String> {
    use std::os::unix::io::AsRawFd;
    if integration_id.is_empty()
        || !integration_id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
    {
        return Err("Invalid OAuth integration ID.".into());
    }
    fs::create_dir_all(lock_dir).map_err(|_| "Cannot create OAuth lock directory.")?;
    let lock_path = lock_dir.join(format!("oauth-refresh-{integration_id}.lock"));
    let file = File::options()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&lock_path)
        .map_err(|_| "Cannot open OAuth refresh lock.")?;
    // SAFETY: valid open file descriptor for advisory flock.
    let rc = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX) };
    if rc != 0 {
        return Err("Could not acquire OAuth refresh lock.".into());
    }
    let result = work();
    // SAFETY: release lock before closing fd.
    unsafe {
        libc::flock(file.as_raw_fd(), libc::LOCK_UN);
    }
    result
}

/// Official OAuth & Cloud Identity provider descriptors for Settings UI.
pub fn oauth_providers() -> Value {
    json!([
        {
            "id": "openrouter",
            "name": "OpenRouter",
            "flow": "pkce-loopback",
            "authorize_url": "https://openrouter.ai/auth",
            "token_url": "https://openrouter.ai/api/v1/auth/keys",
        },
        {
            "id": "openai-codex",
            "name": "ChatGPT / Codex",
            "flow": "pkce-loopback",
            "authorize_url": "https://auth.openai.com/oauth/authorize",
            "token_url": "https://auth.openai.com/oauth/token",
        },
        {
            "id": "github-copilot",
            "name": "GitHub Copilot",
            "flow": "device-code",
            "device_url": "https://github.com/login/device/code",
            "token_url": "https://github.com/login/oauth/access_token",
            "client_id": "Iv1.b507a08c87ecfe98",
            "scope": "read:user",
        },
        {
            "id": "github-copilot-enterprise",
            "name": "GitHub Copilot Enterprise",
            "flow": "device-code",
            "device_url_template": "https://{domain}/login/device/code",
            "token_url_template": "https://{domain}/login/oauth/access_token",
            "client_id": "Iv1.b507a08c87ecfe98",
            "scope": "read:user",
        },
        {
            "id": "nous",
            "name": "Nous Portal",
            "flow": "device-code",
            "device_url": "https://portal.nousresearch.com/oauth/device/code",
            "token_url": "https://portal.nousresearch.com/oauth/token",
            "client_id": "hermes-cli",
            "scope": "inference:invoke",
        },
        {
            "id": "minimax-oauth",
            "name": "MiniMax OAuth",
            "flow": "device-code",
            "device_url": "https://api.minimax.io/oauth/code",
            "token_url": "https://api.minimax.io/oauth/token",
            "client_id": "78257093-7e40-4613-99e0-527b14b39113",
            "scope": "group_id profile model.completion",
        },
        {
            "id": "qwen-oauth",
            "name": "Qwen OAuth",
            "flow": "device-code",
            "device_url": "https://chat.qwen.ai/api/v1/oauth2/device/code",
            "token_url": "https://chat.qwen.ai/api/v1/oauth2/token",
            "client_id": "f0304373b74a44d2b584a3fb70ca9e56",
            "scope": "openid profile email model.completion",
        },
        {
            "id": "xai-oauth",
            "name": "xAI Grok OAuth",
            "flow": "device-code",
            "device_url": "https://auth.x.ai/oauth2/device/code",
            "token_url": "https://auth.x.ai/oauth2/token",
            "client_id": "b1a00492-073a-47ea-816f-4c329264a828",
            "scope": "openid profile email offline_access grok-cli:access api:access",
        },
        {
            "id": "google-vertex",
            "name": "Google Vertex AI",
            "flow": "adc-token",
            "endpoint_template": "https://{region}-aiplatform.googleapis.com/v1/projects/{project}/locations/{region}/publishers/google/models/{model}:streamGenerateContent",
        },
        {
            "id": "amazon-bedrock",
            "name": "AWS Bedrock Converse",
            "flow": "sigv4",
            "endpoint_template": "https://bedrock-runtime.{region}.amazonaws.com/model/{model}/converse-stream",
        },
        {
            "id": "azure-openai",
            "name": "Azure OpenAI / Foundry",
            "flow": "azure-entra-or-key",
            "endpoint_template": "https://{resource}.openai.azure.com/openai/deployments/{deployment}/chat/completions?api-version=2024-10-21",
        }
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn refresh_lock_serializes_and_rejects_bad_ids() {
        let dir = std::env::temp_dir().join(format!("mars-oauthlock-{}", std::process::id()));
        let val = with_refresh_lock(&dir, "openrouter", || Ok(42)).unwrap();
        assert_eq!(val, 42);
        assert!(with_refresh_lock(&dir, "../evil", || Ok(1)).is_err());
        let _ = fs::remove_dir_all(&dir);
    }
}
