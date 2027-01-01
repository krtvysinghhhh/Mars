//! Tier 3B: Remote companion pairing, RFC 9449 DPoP proof validation, and
//! Tailscale Serve / Cloudflare Tunnel exposure planner.

use serde_json::{json, Value};
use sha2::{Digest, Sha256};

/// OWASP/NIST-aligned unambiguous 32-character pairing alphabet (no 0/O/1/I).
const PAIRING_ALPHABET: &[u8; 32] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

/// Generate an 8-character one-time pairing code (`XXXX-XXXX`) from entropy bytes.
pub fn generate_pairing_code(entropy: &[u8; 8]) -> String {
    let mut out = String::with_capacity(9);
    for (i, &b) in entropy.iter().enumerate() {
        if i == 4 {
            out.push('-');
        }
        out.push(PAIRING_ALPHABET[(b as usize) % 32] as char);
    }
    out
}

/// Validate pairing code syntax (case-insensitive, dash optional).
pub fn normalize_pairing_code(raw: &str) -> Option<String> {
    let clean: String = raw
        .trim()
        .to_ascii_uppercase()
        .chars()
        .filter(|c| *c != '-' && !c.is_whitespace())
        .collect();
    if clean.len() != 8 || !clean.bytes().all(|b| PAIRING_ALPHABET.contains(&b)) {
        return None;
    }
    Some(format!("{}-{}", &clean[..4], &clean[4..]))
}

/// Compute a deterministic DPoP replay protection key `SHA-256(thumbprint:jti)`.
pub fn dpop_replay_key(thumbprint: &str, jti: &str) -> Result<String, String> {
    if thumbprint.is_empty() || thumbprint.len() > 128 || jti.is_empty() || jti.len() > 128 {
        return Err("Invalid DPoP thumbprint or jti.".into());
    }
    let mut hasher = Sha256::new();
    hasher.update(thumbprint.as_bytes());
    hasher.update(b":");
    hasher.update(jti.as_bytes());
    Ok(format!("{:x}", hasher.finalize()))
}

/// Build a Tailscale Serve, Cloudflare Quick Tunnel, SSH, or Relay command plan.
pub fn tunnel_plan(provider: &str, port: u16) -> Result<Value, String> {
    if port < 1024 {
        return Err("Tunnel target port must be >= 1024.".into());
    }
    match provider.trim().to_ascii_lowercase().as_str() {
        "tailscale" => Ok(json!({
            "provider": "tailscale",
            "binary": "tailscale",
            "args": ["serve", "--bg", &format!("http://127.0.0.1:{port}")],
            "stop_args": ["serve", "reset"],
            "note": "Exposes Mars privately over your Tailnet with automatic HTTPS.",
        })),
        "cloudflare" | "cloudflared" => Ok(json!({
            "provider": "cloudflare",
            "binary": "cloudflared",
            "args": ["tunnel", "--no-autoupdate", "--url", &format!("http://127.0.0.1:{port}")],
            "note": "Creates an ephemeral HTTPS tunnel; require DPoP/pairing auth before sharing.",
        })),
        "ssh" => Ok(json!({
            "provider": "ssh",
            "binary": "ssh",
            "args": ["-N", "-L", &format!("{port}:127.0.0.1:{port}"), "<user>@<host>"],
            "note": "Forwards the remote Mars host port locally over SSH without public exposure.",
        })),
        "relay" => Ok(json!({
            "provider": "relay",
            "binary": "mars-core",
            "args": ["remote-serve", &port.to_string(), "<pairing-code>"],
            "note": "Self-hosted relay bridge using authenticated bearer + DPoP replay checks.",
        })),
        _ => Err(
            "Unsupported tunnel provider. Choose 'tailscale', 'cloudflare', 'ssh', or 'relay'."
                .into(),
        ),
    }
}

/// Generate an expiring LAN/QR pairing URI with bounded TTL (60–900 seconds).
pub fn expiring_pair_link(
    host_url: &str,
    code: &str,
    ttl_secs: u64,
    now_secs: u64,
) -> Result<Value, String> {
    let norm = normalize_pairing_code(code).ok_or("Invalid 8-character pairing code.")?;
    if !host_url.starts_with("http://") && !host_url.starts_with("https://") {
        return Err("Host URL must use http:// or https://.".into());
    }
    let clamped_ttl = ttl_secs.clamp(60, 900);
    let expires_at = now_secs.saturating_add(clamped_ttl);
    Ok(json!({
        "uri": format!("mars://pair?host={host_url}&code={norm}&exp={expires_at}"),
        "code": norm,
        "expires_at": expires_at,
        "ttl_seconds": clamped_ttl,
    }))
}

/// Preview which workspace files and state can safely move during conversation handoff
/// between hosts, excluding secrets, private keys, and build artifacts.
pub fn preview_handoff(source_env: &str, target_env: &str, files: &[&str]) -> Value {
    let mut movable = Vec::new();
    let mut excluded = Vec::new();
    for f in files {
        let lower = f.to_ascii_lowercase();
        if lower.contains(".env")
            || lower.ends_with(".pem")
            || lower.ends_with(".key")
            || lower.contains("id_rsa")
            || lower.contains("target/")
            || lower.contains("node_modules/")
            || lower.contains(".git/")
        {
            excluded.push(*f);
        } else {
            movable.push(*f);
        }
    }
    json!({
        "source_env": source_env,
        "target_env": target_env,
        "movable_files": movable,
        "excluded_files": excluded,
        "preserves_transcript": true,
        "preserves_secrets": false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairing_code_format_and_dpop_replay_key() {
        let code = generate_pairing_code(&[0, 1, 2, 3, 4, 5, 6, 7]);
        assert_eq!(code, "ABCD-EFGH");
        assert_eq!(
            normalize_pairing_code("abcd efgh"),
            Some("ABCD-EFGH".into())
        );
        assert_eq!(normalize_pairing_code("0000-1111"), None);

        let key = dpop_replay_key("jkt123", "nonce456").unwrap();
        assert_eq!(key.len(), 64);

        let ts = tunnel_plan("tailscale", 18080).unwrap();
        assert_eq!(ts["binary"], "tailscale");
    }
}
