//! Cross-process file-locked OAuth refresh coordinator and provider OAuth
//! descriptors (OpenRouter PKCE, ChatGPT/Codex, GitHub Copilot, Claude, Google AI).

use super::{client, network, Endpoint, Error};
use serde_json::{json, Value};
use std::fs;
#[cfg(unix)]
use std::fs::File;
use std::path::Path;
use std::time::Duration;

const MAX_OAUTH_BYTES: usize = 16_384;

fn validate_oauth_url(raw: &str, allow_loopback: bool) -> Result<reqwest::Url, Error> {
    let parsed = raw.parse::<reqwest::Url>().map_err(|_| Error::Invalid)?;
    if allow_loopback && raw.starts_with("http://127.0.0.1:") {
        return Ok(parsed);
    }
    if crate::routing::public_url(&parsed) {
        return Ok(parsed);
    }
    Err(Error::Invalid)
}

fn post_form_json(url: &str, form: &[(&str, &str)], allow_loopback: bool) -> Result<Value, Error> {
    let parsed = validate_oauth_url(url, allow_loopback)?;
    Endpoint::runtime()?.block_on(async {
        let res = client()?
            .post(parsed)
            .header("accept", "application/json")
            .timeout(Duration::from_secs(15))
            .form(form)
            .send()
            .await
            .map_err(network)?;
        let status = res.status().as_u16();
        let mut res = res;
        let mut data = zeroize::Zeroizing::new(Vec::new());
        while let Some(chunk) = res.chunk().await.map_err(network)? {
            if chunk.len() > MAX_OAUTH_BYTES - data.len() {
                return Err(Error::Oversize);
            }
            data.extend_from_slice(&chunk);
        }
        let body: Value = serde_json::from_slice(&data).map_err(|_| Error::Protocol)?;
        if !(200..300).contains(&status) {
            if let Some(err) = body["error"].as_str() {
                return match err {
                    "authorization_pending" | "slow_down" => Ok(body),
                    "expired_token" => Err(Error::Timeout),
                    "access_denied" | "invalid_client" | "invalid_grant" => {
                        Err(Error::Http(401, None))
                    }
                    _ => Err(Error::Http(status, None)),
                };
            }
            return Err(Error::Http(status, None));
        }
        Ok(body)
    })
}

pub fn request_device_code(
    device_url: &str,
    client_id: &str,
    scope: &str,
    allow_loopback: bool,
) -> Result<Value, Error> {
    if client_id.is_empty() || scope.is_empty() {
        return Err(Error::Invalid);
    }
    let body = post_form_json(
        device_url,
        &[("client_id", client_id), ("scope", scope)],
        allow_loopback,
    )?;
    if body["device_code"].as_str().unwrap_or("").is_empty()
        || body["user_code"].as_str().unwrap_or("").is_empty()
    {
        return Err(Error::Protocol);
    }
    Ok(body)
}

pub fn poll_device_token(
    token_url: &str,
    client_id: &str,
    device_code: &str,
    allow_loopback: bool,
) -> Result<Value, Error> {
    if client_id.is_empty() || device_code.is_empty() {
        return Err(Error::Invalid);
    }
    let body = post_form_json(
        token_url,
        &[
            ("client_id", client_id),
            ("device_code", device_code),
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
        ],
        allow_loopback,
    )?;
    if let Some(err) = body["error"].as_str() {
        return match err {
            "authorization_pending" => Ok(json!({"status": "pending"})),
            "slow_down" => Ok(json!({"status": "slow_down"})),
            "expired_token" => Err(Error::Timeout),
            "access_denied" => Err(Error::Http(401, None)),
            _ => Err(Error::Protocol),
        };
    }
    if body["access_token"].as_str().unwrap_or("").is_empty() {
        return Err(Error::Protocol);
    }
    Ok(body)
}

pub fn exchange_pkce_code(
    token_url: &str,
    client_id: &str,
    code: &str,
    verifier: &str,
    redirect_uri: &str,
    allow_loopback: bool,
) -> Result<Value, Error> {
    if client_id.is_empty() || code.is_empty() || verifier.is_empty() || redirect_uri.is_empty() {
        return Err(Error::Invalid);
    }
    let body = post_form_json(
        token_url,
        &[
            ("grant_type", "authorization_code"),
            ("client_id", client_id),
            ("code", code),
            ("code_verifier", verifier),
            ("redirect_uri", redirect_uri),
        ],
        allow_loopback,
    )?;
    if body["access_token"].as_str().unwrap_or("").is_empty() {
        return Err(Error::Protocol);
    }
    Ok(body)
}

pub fn refresh_oauth_token(
    lock_dir: &Path,
    integration_id: &str,
    token_url: &str,
    client_id: &str,
    refresh_token: &str,
    allow_loopback: bool,
) -> Result<Value, String> {
    if client_id.is_empty() || refresh_token.is_empty() {
        return Err("Invalid OAuth refresh parameters.".into());
    }
    with_refresh_lock(lock_dir, integration_id, || {
        let body = post_form_json(
            token_url,
            &[
                ("grant_type", "refresh_token"),
                ("client_id", client_id),
                ("refresh_token", refresh_token),
            ],
            allow_loopback,
        )
        .map_err(|e| e.describe())?;
        if body["access_token"].as_str().unwrap_or("").is_empty() {
            return Err("Malformed OAuth refresh response.".into());
        }
        Ok(body)
    })
}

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

#[cfg(not(unix))]
pub fn with_refresh_lock<T>(
    lock_dir: &Path,
    integration_id: &str,
    work: impl FnOnce() -> Result<T, String>,
) -> Result<T, String> {
    if integration_id.is_empty()
        || !integration_id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
    {
        return Err("Invalid OAuth integration ID.".into());
    }
    fs::create_dir_all(lock_dir).map_err(|_| "Cannot create OAuth lock directory.")?;
    work()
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
