//! MCP OAuth 2.1 PKCE helper and smart keyword tool routing.

use crate::tools::ToolDefinition;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

fn base64url(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = *chunk.get(1).unwrap_or(&0) as u32;
        let b2 = *chunk.get(2).unwrap_or(&0) as u32;
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((n >> 6) & 63) as usize] as char);
        }
        if chunk.len() > 2 {
            out.push(TABLE[(n & 63) as usize] as char);
        }
    }
    out
}

/// Generate a PKCE S256 (verifier, challenge) pair from 32 random/entropy bytes.
pub fn pkce_pair(entropy: &[u8; 32]) -> (String, String) {
    let verifier = base64url(entropy);
    let mut hasher = Sha256::new();
    hasher.update(verifier.as_bytes());
    let challenge = base64url(&hasher.finalize());
    (verifier, challenge)
}

/// Derive the RFC 9728 OAuth protected resource metadata URL for an HTTPS MCP server.
pub fn protected_resource_metadata_url(server_url: &str) -> Result<String, String> {
    let parsed = reqwest::Url::parse(server_url).map_err(|_| "Invalid MCP server URL.")?;
    if !crate::routing::public_url(&parsed) {
        return Err("OAuth discovery requires a public HTTPS MCP server URL.".into());
    }
    let origin = parsed.origin().ascii_serialization();
    Ok(format!("{origin}/.well-known/oauth-protected-resource"))
}

/// Score and select the top `max_tools` MCP tools most relevant to `prompt`,
/// preventing prompt/KV-cache bloat when many MCP servers are configured.
pub fn route_tools(
    prompt: &str,
    tools: &[ToolDefinition],
    max_tools: usize,
) -> Vec<ToolDefinition> {
    if tools.len() <= max_tools {
        return tools.to_vec();
    }
    let terms: Vec<String> = prompt
        .to_ascii_lowercase()
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|w| w.len() >= 3)
        .map(ToOwned::to_owned)
        .collect();

    let mut scored: Vec<(usize, usize)> = tools
        .iter()
        .enumerate()
        .map(|(idx, tool)| {
            let hay = format!(
                "{} {}",
                tool.name.to_ascii_lowercase(),
                tool.description.to_ascii_lowercase()
            );
            let score: usize = terms
                .iter()
                .map(|t| {
                    if tool.name.to_ascii_lowercase().contains(t) {
                        3
                    } else if hay.contains(t) {
                        1
                    } else {
                        0
                    }
                })
                .sum();
            (idx, score)
        })
        .collect();

    scored.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    scored
        .into_iter()
        .take(max_tools)
        .map(|(idx, _)| tools[idx].clone())
        .collect()
}

/// Build an OAuth 2.1 authorization URL with PKCE S256 for an MCP server.
pub fn authorization_url(
    auth_endpoint: &str,
    client_id: &str,
    redirect_uri: &str,
    scope: &str,
    state: &str,
    challenge: &str,
) -> Result<Value, String> {
    let mut url = reqwest::Url::parse(auth_endpoint).map_err(|_| "Invalid auth endpoint.")?;
    if !crate::routing::public_url(&url) {
        return Err("Authorization endpoint must be a public HTTPS URL.".into());
    }
    url.query_pairs_mut()
        .append_pair("response_type", "code")
        .append_pair("client_id", client_id)
        .append_pair("redirect_uri", redirect_uri)
        .append_pair("scope", scope)
        .append_pair("state", state)
        .append_pair("code_challenge", challenge)
        .append_pair("code_challenge_method", "S256");
    Ok(json!({
        "url": url.as_str(),
        "state": state,
        "challenge_method": "S256",
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pkce_s256_produces_url_safe_challenge() {
        let (verifier, challenge) = pkce_pair(&[7u8; 32]);
        assert!(verifier.len() >= 43);
        assert!(challenge.len() >= 43);
        assert!(!challenge.contains('+') && !challenge.contains('/') && !challenge.contains('='));
    }

    #[test]
    fn smart_router_prioritizes_matching_mcp_tools() {
        let tools = vec![
            ToolDefinition {
                name: "mcp__github__list_prs".into(),
                description: "List pull requests in a repository".into(),
                parameters: json!({"type":"object"}),
            },
            ToolDefinition {
                name: "mcp__slack__post_message".into(),
                description: "Post a message to a Slack channel".into(),
                parameters: json!({"type":"object"}),
            },
            ToolDefinition {
                name: "mcp__linear__create_issue".into(),
                description: "Create a Linear issue ticket".into(),
                parameters: json!({"type":"object"}),
            },
        ];
        let picked = route_tools("check open pull requests on github", &tools, 1);
        assert_eq!(picked.len(), 1);
        assert_eq!(picked[0].name, "mcp__github__list_prs");
    }
}
