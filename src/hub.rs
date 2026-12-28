//! Hugging Face model discovery and hardware compatibility estimates.
//! Metadata is reported exactly as published; absent values stay null.
use serde_json::{json, Value};
use std::time::Duration;

const MAX_BYTES: usize = 2 * 1024 * 1024;
const API: &str = "https://huggingface.co/api/models";

fn valid_repo(repo: &str) -> bool {
    let parts: Vec<&str> = repo.split('/').collect();
    parts.len() == 2
        && parts.iter().all(|p| {
            !p.is_empty()
                && p.len() <= 96
                && *p != ".."
                && p.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
        })
}

fn runtime() -> Result<tokio::runtime::Runtime, String> {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "runtime unavailable".to_string())
}

async fn get_json(url: reqwest::Url) -> Result<Value, String> {
    let client = reqwest::Client::builder()
        .no_proxy()
        .dns_resolver(std::sync::Arc::new(crate::routing::PublicDns))
        .connect_timeout(Duration::from_secs(10))
        .read_timeout(Duration::from_secs(30))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(|_| "network unavailable".to_string())?;
    let mut response = client
        .get(url)
        .send()
        .await
        .map_err(|_| "connection failed".to_string())?;
    if !response.status().is_success() {
        return Err(format!("HTTP {}", response.status().as_u16()));
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|_| "response interrupted".to_string())?
    {
        if chunk.len() > MAX_BYTES - bytes.len() {
            return Err("response too large".to_string());
        }
        bytes.extend_from_slice(&chunk);
    }
    serde_json::from_slice(&bytes).map_err(|_| "malformed response".to_string())
}

pub fn search(query: &str) -> Result<String, String> {
    if query.len() > 200 || query.chars().any(|c| c.is_control()) {
        return Err("invalid search".to_string());
    }
    let mut url = reqwest::Url::parse(API).map_err(|_| "invalid endpoint".to_string())?;
    url.query_pairs_mut()
        .append_pair("search", query)
        .append_pair("pipeline_tag", "text-generation")
        .append_pair("sort", "downloads")
        .append_pair("direction", "-1")
        .append_pair("limit", "30");
    let rows = runtime()?.block_on(get_json(url))?;
    let list = rows.as_array().ok_or("malformed response")?;
    let out: Vec<Value> = list
        .iter()
        .filter_map(|row| {
            let id = row["id"].as_str()?;
            let license = row["tags"]
                .as_array()
                .and_then(|tags| {
                    tags.iter()
                        .filter_map(|t| t.as_str())
                        .find_map(|t| t.strip_prefix("license:"))
                })
                .map(str::to_owned);
            Some(json!({
                "id": id,
                "author": id.split('/').next(),
                "downloads": row["downloads"].as_u64(),
                "likes": row["likes"].as_u64(),
                "pipeline": row["pipeline_tag"].as_str(),
                "license": license,
                "tags": row["tags"].as_array().map(|t| {
                    t.iter().filter_map(|x| x.as_str().map(str::to_owned)).filter(|x| {
                        !(x.contains(':') && !x.starts_with("license:"))
                    }).collect::<Vec<_>>()
                }),
            }))
        })
        .collect();
    serde_json::to_string(&out).map_err(|_| "encoding failed".to_string())
}

/// Rough parameter count (billions) parsed from a name such as `…-2B-…`.
pub fn params_billions(text: &str) -> Option<f64> {
    let bytes = text.as_bytes();
    for i in 1..bytes.len() {
        if bytes[i] != b'B' {
            continue;
        }
        let mut start = i;
        while start > 0 && (bytes[start - 1].is_ascii_digit() || bytes[start - 1] == b'.') {
            start -= 1;
        }
        if start == i || start == 0 && false {
            continue;
        }
        if start > 0 && !matches!(bytes[start - 1], b'-' | b'_' | b'/' | b'x') {
            continue;
        }
        if let Ok(value) = text[start..i].parse::<f64>() {
            if (0.05..=1000.0).contains(&value) {
                return Some(value);
            }
        }
    }
    None
}

pub fn detail(repo: &str) -> Result<String, String> {
    if !valid_repo(repo) {
        return Err("invalid repository".to_string());
    }
    let mut url = reqwest::Url::parse(&format!("{API}/{repo}"))
        .map_err(|_| "invalid endpoint".to_string())?;
    url.query_pairs_mut().append_pair("blobs", "true");
    let row = runtime()?.block_on(get_json(url))?;
    let card = &row["cardData"];
    let license = card["license"].as_str().map(str::to_owned).or_else(|| {
        row["tags"].as_array().and_then(|tags| {
            tags.iter()
                .filter_map(|t| t.as_str())
                .find_map(|t| t.strip_prefix("license:").map(str::to_owned))
        })
    });
    let mut files: Vec<Value> = row["siblings"]
        .as_array()
        .map(|list| {
            list.iter()
                .filter_map(|s| {
                    let name = s["rfilename"].as_str()?;
                    if !name.to_ascii_lowercase().ends_with(".gguf") {
                        return None;
                    }
                    Some(json!({
                        "name": name,
                        "size": s["size"].as_u64(),
                        "sha256": s["lfs"]["sha256"].as_str(),
                        "params_b": params_billions(name),
                    }))
                })
                .collect()
        })
        .unwrap_or_default();
    files.sort_by_key(|f| f["size"].as_u64().unwrap_or(u64::MAX));
    let out = json!({
        "id": row["id"].as_str(),
        "author": repo.split('/').next(),
        "pipeline": row["pipeline_tag"].as_str().or(card["pipeline_tag"].as_str()),
        "license": license,
        "description": card["description"].as_str(),
        "params_b": params_billions(repo),
        "files": files,
    });
    serde_json::to_string(&out).map_err(|_| "encoding failed".to_string())
}

/// Conservative footprint estimate: weights + KV heuristic + runtime reserve.
pub fn compat(weights: u64, memory: u64, available: u64, context: u64) -> Value {
    let reserve = 1_200_000_000u64;
    let kv_per_token = if weights > 20_000_000_000 {
        196_608
    } else {
        98_304
    };
    let kv = context.saturating_mul(kv_per_token);
    let estimate = weights.saturating_add(kv).saturating_add(reserve);
    let category = if weights > available && available > 0 {
        "not_recommended"
    } else if memory == 0 {
        "unknown"
    } else if u128::from(estimate) * 100 <= u128::from(memory) * 55 {
        "recommended"
    } else if u128::from(estimate) * 100 <= u128::from(memory) * 75 {
        "compatible"
    } else if u128::from(estimate) * 100 <= u128::from(memory) * 95 {
        "limited"
    } else {
        "not_recommended"
    };
    json!({"category": category, "estimate_bytes": estimate, "kv_bytes": kv, "reserve_bytes": reserve})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saturated_estimate_cannot_wrap_into_a_recommendation() {
        assert_eq!(
            compat(u64::MAX, u64::MAX, 0, u64::MAX)["category"],
            "not_recommended"
        );
    }

    #[test]
    fn repo_validation_and_params() {
        assert!(valid_repo("unsloth/Qwen3.5-2B-GGUF"));
        assert!(!valid_repo("https://evil/x"));
        assert!(!valid_repo("../x"));
        assert!(!valid_repo("a/b/c"));
        assert_eq!(params_billions("Qwen3.5-2B-GGUF"), Some(2.0));
        assert_eq!(params_billions("model-35B-A3B"), Some(35.0));
        assert_eq!(params_billions("Q8_0"), None);
    }

    #[test]
    fn compat_scales_with_memory() {
        let small = compat(1_200_000_000, 8_000_000_000, 100_000_000_000, 4096);
        assert_eq!(small["category"], "recommended");
        let huge = compat(40_000_000_000, 8_000_000_000, 100_000_000_000, 8192);
        assert_eq!(huge["category"], "not_recommended");
        let no_space = compat(1_000_000_000, 8_000_000_000, 10, 4096);
        assert_eq!(no_space["category"], "not_recommended");
        assert_eq!(compat(1, 0, 0, 4096)["category"], "unknown");
    }
}
