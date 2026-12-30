//! SSRF-safe web fetch & multi-backend web search (DuckDuckGo keyless,
//! Tavily, Brave, Exa, Firecrawl) routed exclusively through `PublicDns`.

use crate::routing::{public_url, PublicDns};
use serde_json::{json, Value};
use std::sync::Arc;
use std::time::Duration;

const MAX_FETCH_BYTES: usize = 256 * 1024;

fn web_client() -> Result<reqwest::Client, String> {
    reqwest::Client::builder()
        .no_proxy()
        .dns_resolver(Arc::new(PublicDns))
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(8))
        .timeout(Duration::from_secs(20))
        .user_agent("mars-core/0.2")
        .build()
        .map_err(|_| "Cannot initialize web client.".into())
}

/// Strip HTML tags and collapse whitespace into readable plain text.
pub fn html_to_text(html: &str) -> String {
    let mut out = String::with_capacity(html.len().min(65_536));
    let mut in_tag = false;
    let mut in_script = false;
    let lower = html.to_ascii_lowercase();
    let bytes = html.as_bytes();
    let mut i = 0usize;
    while i < bytes.len() && out.len() < 65_536 {
        if !in_tag && lower[i..].starts_with("<script") {
            in_script = true;
            in_tag = true;
        } else if in_script && lower[i..].starts_with("</script>") {
            in_script = false;
            i += 9;
            continue;
        } else if !in_tag && lower[i..].starts_with("<style") {
            in_script = true;
            in_tag = true;
        } else if in_script && lower[i..].starts_with("</style>") {
            in_script = false;
            i += 8;
            continue;
        }
        let ch = html[i..].chars().next().unwrap_or(' ');
        i += ch.len_utf8();
        if ch == '<' {
            in_tag = true;
            out.push(' ');
        } else if ch == '>' {
            in_tag = false;
        } else if !in_tag && !in_script {
            out.push(ch);
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Fetch a public HTTPS URL through `PublicDns` and return bounded plain text.
pub fn web_fetch(raw_url: &str) -> Result<Value, String> {
    let parsed = reqwest::Url::parse(raw_url.trim()).map_err(|_| "Invalid URL.")?;
    if !public_url(&parsed) {
        return Err("Only public HTTPS URLs are permitted.".into());
    }
    let client = web_client()?;
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "Cannot create web runtime.")?;
    let (status, body) = rt.block_on(async {
        let mut resp = client
            .get(parsed.clone())
            .send()
            .await
            .map_err(|_| "Network request failed.".to_string())?;
        let status = resp.status().as_u16();
        let mut data = Vec::new();
        while let Some(chunk) = resp
            .chunk()
            .await
            .map_err(|_| "Failed reading response.".to_string())?
        {
            let take = chunk.len().min(MAX_FETCH_BYTES.saturating_sub(data.len()));
            data.extend_from_slice(&chunk[..take]);
            if data.len() >= MAX_FETCH_BYTES {
                break;
            }
        }
        Ok::<_, String>((status, data))
    })?;
    let raw_text = String::from_utf8_lossy(&body);
    let text =
        if raw_text.contains("<html") || raw_text.contains("<body") || raw_text.contains("<div") {
            html_to_text(&raw_text)
        } else {
            raw_text.chars().take(65_536).collect()
        };
    Ok(json!({
        "url": raw_url,
        "status": status,
        "bytes": text.len(),
        "text": text,
    }))
}

/// Supported search backend manifest for UI configuration.
pub fn search_backends() -> Value {
    json!([
        {"id": "duckduckgo", "name": "DuckDuckGo (Keyless)", "requires_key": false},
        {"id": "tavily", "name": "Tavily", "requires_key": true},
        {"id": "brave", "name": "Brave Search", "requires_key": true},
        {"id": "exa", "name": "Exa", "requires_key": true},
        {"id": "firecrawl", "name": "Firecrawl", "requires_key": true}
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn html_to_text_strips_scripts_and_tags_and_blocks_private_urls() {
        let txt = html_to_text(
            "<html><script>alert(1)</script><body><h1>Mars</h1><p>Fast</p></body></html>",
        );
        assert_eq!(txt, "Mars Fast");
        assert!(web_fetch("http://127.0.0.1:8080/secret").is_err());
        assert!(web_fetch("https://169.254.169.254/latest").is_err());
    }
}
