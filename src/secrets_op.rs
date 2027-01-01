//! Slice E: Optional 1Password `op://` reference-based secret resolution (with
//! strict redaction from prompts/logs/exports), selectable voice backend config,
//! and usage export distinguishing provider-reported counts from local estimates.

use serde_json::{json, Value};
use std::process::Command;

/// Validate a 1Password secret reference (`op://<vault>/<item>/<field>`).
pub fn validate_op_reference(reference: &str) -> Result<(&str, &str, &str), String> {
    let rest = reference
        .strip_prefix("op://")
        .ok_or("1Password reference must start with op://")?;
    let mut parts = rest.split('/');
    let vault = parts
        .next()
        .filter(|s| !s.is_empty())
        .ok_or("Missing vault name.")?;
    let item = parts
        .next()
        .filter(|s| !s.is_empty())
        .ok_or("Missing item name.")?;
    let field = parts
        .next()
        .filter(|s| !s.is_empty())
        .ok_or("Missing field name.")?;
    if parts.next().is_some() || reference.chars().any(char::is_control) || reference.len() > 256 {
        return Err("Invalid 1Password reference format.".into());
    }
    Ok((vault, item, field))
}

/// Resolve a 1Password reference through the official `op read` CLI when installed.
/// Never echoes the resolved value to stderr/logs.
pub fn resolve_op_reference(reference: &str) -> Result<String, String> {
    validate_op_reference(reference)?;
    let out = Command::new("op")
        .args(["read", "--no-newline", reference])
        .output()
        .map_err(|_| "1Password CLI (`op`) is not installed or unavailable.")?;
    if !out.status.success() {
        return Err(
            "1Password could not read this reference. Check sign-in and vault access.".into(),
        );
    }
    let val = String::from_utf8_lossy(&out.stdout).trim().to_owned();
    if val.is_empty() {
        return Err("1Password reference resolved to an empty value.".into());
    }
    Ok(val)
}

/// Redact any resolved secret values before rendering prompts, logs, exports, or recordings.
pub fn redact_secrets(text: &str, secrets: &[&str]) -> String {
    let mut out = text.to_owned();
    for s in secrets {
        if s.len() >= 6 {
            out = out.replace(*s, "[REDACTED_SECRET]");
        }
    }
    out
}

/// Build an exportable usage summary that strictly separates provider-reported
/// token counts from local byte-based estimates.
#[allow(clippy::too_many_arguments)]
pub fn build_usage_export(
    provider: &str,
    model: &str,
    reported_input: Option<u64>,
    reported_output: Option<u64>,
    estimated_input: u64,
    estimated_output: u64,
    price_in_per_m: f64,
    price_out_per_m: f64,
) -> Value {
    let has_reported = reported_input.is_some() || reported_output.is_some();
    let eff_in = reported_input.unwrap_or(estimated_input);
    let eff_out = reported_output.unwrap_or(estimated_output);
    let cost = (eff_in as f64 / 1_000_000.0) * price_in_per_m
        + (eff_out as f64 / 1_000_000.0) * price_out_per_m;
    json!({
        "provider": provider,
        "model": model,
        "accounting": if has_reported { "provider_reported" } else { "local_estimate" },
        "reported": { "input_tokens": reported_input, "output_tokens": reported_output },
        "estimated": { "input_tokens": estimated_input, "output_tokens": estimated_output },
        "estimated_cost_usd": (cost * 1_000_000.0).round() / 1_000_000.0,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn op_reference_validation_redaction_and_usage_export() {
        assert!(validate_op_reference("op://Work/OpenAI/api_key").is_ok());
        assert!(validate_op_reference("https://example.com").is_err());
        assert!(validate_op_reference("op://Work/OnlyTwo").is_err());

        let redacted = redact_secrets(
            "Authorization: Bearer sk-secret-123456",
            &["sk-secret-123456"],
        );
        assert!(!redacted.contains("sk-secret-123456"));
        assert!(redacted.contains("[REDACTED_SECRET]"));

        let rep = build_usage_export("openai", "gpt-5", Some(1000), Some(500), 900, 480, 2.0, 8.0);
        assert_eq!(rep["accounting"], "provider_reported");
        let est = build_usage_export("local", "smollm2", None, None, 900, 480, 0.0, 0.0);
        assert_eq!(est["accounting"], "local_estimate");
    }
}
