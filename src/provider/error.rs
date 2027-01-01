//! Structured provider error types, retry-after parsing, and error normalization.

use serde_json::Value;
use std::time::Duration;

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
pub(super) fn retry_after(headers: &reqwest::header::HeaderMap) -> Option<String> {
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
pub(super) fn provider_error(error: &Value) -> Error {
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

pub(super) async fn checked(response: reqwest::Response) -> Result<reqwest::Response, Error> {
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
