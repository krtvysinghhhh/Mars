//! Manual, bounded model discovery. No prompts or project data are sent.
use super::{checked, client, network, Endpoint, Error, Format, Value, LIMIT};
use std::{collections::BTreeMap, time::Duration};

const MAX_BYTES: usize = 2 * 1024 * 1024;
const OPENROUTER_MODELS: &str = "https://openrouter.ai/api/v1/models";
const COHERE_MODELS: &str = "https://api.cohere.com/v1/models?endpoint=chat";
const OPENCODE_MODELS: &str = "https://opencode.ai/inference/v1/models";

impl Endpoint {
    fn catalog_url(&self) -> Result<String, Error> {
        if self.url == "https://opencode.ai/inference/openai/v1/chat/completions" {
            return Ok(OPENCODE_MODELS.into());
        }
        if self.url == "https://api.cohere.ai/compatibility/v1/chat/completions" {
            return Ok(COHERE_MODELS.into());
        }
        if self.url == "https://api.kilo.ai/api/gateway/chat/completions" {
            return Ok("https://api.kilo.ai/api/gateway/models".into());
        }
        let clean = self.url.split('?').next().unwrap_or(&self.url);
        let prefix = match self.format {
            Format::Responses => clean.strip_suffix("/responses"),
            Format::Chat => clean.strip_suffix("/chat/completions"),
            Format::Claude => clean.strip_suffix("/messages"),
            Format::Gemini => clean.rsplit_once("/models/").map(|(prefix, _)| prefix),
            Format::Bedrock => return Err(Error::Invalid),
        }
        .ok_or(Error::Invalid)?;
        Ok(format!("{prefix}/models"))
    }
    pub fn models(&self, key: &str) -> Result<Vec<String>, Error> {
        self.model_info(key)
            .map(|records| records.into_keys().collect())
    }

    pub fn model_info(&self, key: &str) -> Result<BTreeMap<String, Value>, Error> {
        self.discover(Some(key))
    }

    /// Public discovery never receives a key or grants verified capabilities.
    pub fn public_openrouter_ids() -> Result<Vec<String>, Error> {
        let endpoint = Self::named("openrouter", "catalog")?;
        Ok(endpoint.discover(None)?.into_keys().collect())
    }

    pub fn public_opencode_ids() -> Result<Vec<String>, Error> {
        let endpoint = Self::named("opencode", "catalog")?;
        Ok(endpoint.discover(None)?.into_keys().collect())
    }

    fn discover(&self, key: Option<&str>) -> Result<BTreeMap<String, Value>, Error> {
        let _permit = LIMIT.try_acquire().map_err(|_| Error::Busy)?;
        Self::runtime()?.block_on(async {
            let deadline = tokio::time::Instant::now() + Duration::from_secs(30);
            let mut retries = 0;
            let url = self.catalog_url()?;
            if url == OPENCODE_MODELS && key.is_some() {
                return Err(Error::Invalid);
            }
            if key.is_none() && url != OPENROUTER_MODELS && url != OPENCODE_MODELS {
                return Err(Error::Invalid);
            }
            // OpenRouter's model list is public. Check the selected key at the
            // same origin first and never return account metadata to the UI.
            if url == OPENROUTER_MODELS && key.is_some() {
                let mut bytes = tokio::time::timeout_at(
                    deadline,
                    self.catalog_read("https://openrouter.ai/api/v1/key", key, &mut retries),
                )
                .await
                .map_err(|_| Error::Timeout)??;
                let valid = valid_router_key(&bytes);
                zeroize::Zeroize::zeroize(&mut bytes);
                if !valid {
                    return Err(Error::Protocol);
                }
            }
            // Gemini defaults to only 50 records; keep pageSize fixed for
            // every cursor and avoid exhausting the bounded page budget.
            let url = if self.format == Format::Gemini {
                format!("{url}?pageSize=100")
            } else {
                url
            };
            let mut pages = Pages::default();
            let mut next = Some(url.clone());
            while let Some(target) = next {
                let data = tokio::time::timeout_at(
                    deadline,
                    self.catalog_read(&target, key, &mut retries),
                )
                .await
                .map_err(|_| Error::Timeout)??;
                next = pages.add(self.format, &data, &url)?;
            }
            Ok(pages.models)
        })
    }

    fn catalog_request(
        &self,
        url: &str,
        key: Option<&str>,
    ) -> Result<reqwest::RequestBuilder, Error> {
        let req = client()?.get(url).timeout(Duration::from_secs(15));
        match key {
            Some(key) => self.authenticate(req, key),
            None if url == OPENCODE_MODELS => Ok(req),
            None if url.split('?').next() == Some(OPENROUTER_MODELS) => Ok(req),
            None => Err(Error::Invalid),
        }
    }

    // One shared retry allowance for the credential check and ALL pages.
    async fn catalog_read(
        &self,
        url: &str,
        key: Option<&str>,
        retries: &mut u8,
    ) -> Result<Vec<u8>, Error> {
        loop {
            let error = match self.catalog_get(url, key).await {
                Ok(data) => return Ok(data),
                Err(error) => error,
            };
            let Some(delay) = retry_delay(&error, *retries) else {
                return Err(error);
            };
            *retries += 1;
            tokio::time::sleep(delay).await;
        }
    }

    async fn catalog_get(&self, url: &str, key: Option<&str>) -> Result<Vec<u8>, Error> {
        let mut res = checked(
            self.catalog_request(url, key)?
                .send()
                .await
                .map_err(network)?,
        )
        .await?;
        if res.content_length().is_some_and(|n| n > MAX_BYTES as u64) {
            return Err(Error::Oversize);
        }
        let mut data = Vec::new();
        while let Some(chunk) = res.chunk().await.map_err(network)? {
            if chunk.len() > MAX_BYTES - data.len() {
                return Err(Error::Oversize);
            }
            data.extend_from_slice(&chunk);
        }
        Ok(data)
    }
}

fn retry_delay(error: &Error, used: u8) -> Option<Duration> {
    if used >= 2 {
        return None;
    }
    let backoff = Duration::from_millis(300 << used);
    match error {
        Error::Connect | Error::Timeout | Error::Network => Some(backoff),
        Error::Http(429 | 502..=504, Some(value)) => {
            let seconds = value.parse::<u64>().ok()?;
            (seconds <= 5).then(|| backoff.max(Duration::from_secs(seconds)))
        }
        Error::Http(502..=504, None) => Some(backoff),
        _ => None,
    }
}

#[test]
fn bounded_get_retries_respect_limits_and_never_replay_auth_or_quota_failures() {
    assert_eq!(
        retry_delay(&Error::Connect, 0),
        Some(Duration::from_millis(300))
    );
    assert_eq!(
        retry_delay(&Error::Timeout, 1),
        Some(Duration::from_millis(600))
    );
    assert_eq!(
        retry_delay(&Error::Http(429, Some("2".into())), 0),
        Some(Duration::from_secs(2))
    );
    assert_eq!(retry_delay(&Error::Http(503, None), 2), None);
    for error in [
        Error::Http(401, None),
        Error::Http(403, None),
        Error::Http(429, None),
        Error::Http(429, Some("90".into())),
        Error::Quota,
        Error::Cancelled,
        Error::Protocol,
        Error::Oversize,
    ] {
        assert_eq!(retry_delay(&error, 0), None);
    }
}

#[test]
fn public_catalog_is_fixed_keyless_and_separate_from_account_checks() {
    let endpoint = Endpoint::named("openrouter", "catalog").unwrap();
    let req = endpoint
        .catalog_request(OPENROUTER_MODELS, None)
        .unwrap()
        .build()
        .unwrap();
    assert!(req.headers().get("authorization").is_none());
    assert!(req.body().is_none());
    assert!(endpoint
        .catalog_request("https://openrouter.ai/api/v1/key", None)
        .is_err());
    assert!(endpoint
        .catalog_request(OPENROUTER_MODELS, Some(""))
        .is_err());
    assert_eq!(
        Endpoint::named("openai", "catalog").unwrap().discover(None),
        Err(Error::Invalid)
    );
}

fn valid_router_key(data: &[u8]) -> bool {
    serde_json::from_slice::<Value>(data)
        .is_ok_and(|body| matches!(body["data"]["label"].as_str(), Some(s) if !s.is_empty()))
}

#[test]
fn router_key_response_requires_account_data() {
    assert!(valid_router_key(br#"{"data":{"label":"fixture"}}"#));
    for bad in ["", "{}", "null", r#"{"data":[]}"#, r#"{"error":"x"}"#] {
        assert!(!valid_router_key(bad.as_bytes()));
    }
}

#[derive(Default)]
struct Pages {
    models: BTreeMap<String, Value>,
    cursors: std::collections::BTreeSet<String>,
    bytes: usize,
}

impl Pages {
    fn add(&mut self, format: Format, data: &[u8], base: &str) -> Result<Option<String>, Error> {
        self.bytes += data.len();
        if self.bytes > MAX_BYTES * 2 {
            return Err(Error::Oversize);
        }
        let mut body: Value = serde_json::from_slice(data).map_err(|_| Error::Protocol)?;
        if base == OPENCODE_MODELS {
            // Console exposes several incompatible APIs. The public metadata
            // may select rows but must never control the destination.
            let rows = body["data"].as_array_mut().ok_or(Error::Protocol)?;
            rows.retain(|row| {
                row["type"] == "chat"
                    && row["api"]["chat-completions"]["base_url"]
                        == "https://opencode.ai/inference/openai/v1"
            });
        }
        if base == COHERE_MODELS {
            let rows = body["models"].as_array().ok_or(Error::Protocol)?;
            if rows.len() > 1000 {
                return Err(Error::Oversize);
            }
            body["data"] = Value::Array(
                rows.iter()
                    .filter_map(|row| {
                        let name = row["name"].as_str()?;
                        Some(serde_json::json!({"id":name, "context_length":row["context_length"]}))
                    })
                    .collect(),
            );
        }
        for (id, info) in records(format, &body)? {
            self.models.entry(id).or_insert(info);
            if self.models.len() > 1024 {
                return Err(Error::Oversize);
            }
        }
        let (field, token) = match format {
            Format::Chat if base == COHERE_MODELS => match &body["next_page_token"] {
                Value::Null => return Ok(None),
                Value::String(s) if s.is_empty() => return Ok(None),
                token => ("page_token", token),
            },
            // Follow only explicit cursor metadata. Never trust a server-
            // supplied next URL with the selected provider credential.
            Format::Chat | Format::Responses => match &body["has_more"] {
                Value::Null | Value::Bool(false) => return Ok(None),
                Value::Bool(true) => ("after", &body["last_id"]),
                _ => return Err(Error::Protocol),
            },
            Format::Gemini if body["nextPageToken"].is_null() || body["nextPageToken"] == "" => {
                return Ok(None);
            }
            Format::Gemini => ("pageToken", &body["nextPageToken"]),
            Format::Claude => match &body["has_more"] {
                Value::Null | Value::Bool(false) => return Ok(None),
                Value::Bool(true) => ("after_id", &body["last_id"]),
                _ => return Err(Error::Protocol),
            },
            Format::Bedrock => return Ok(None),
        };
        let cursor = token.as_str().ok_or(Error::Protocol)?;
        if cursor.is_empty() || cursor.len() > 2048 || cursor.chars().any(char::is_control) {
            return Err(Error::Protocol);
        }
        if !self.cursors.insert(cursor.into()) {
            return Err(Error::Protocol);
        }
        if self.cursors.len() >= 16 {
            return Err(Error::Oversize);
        }
        // Ignore provider-supplied links. Only a query value may change.
        let mut next = reqwest::Url::parse(base).map_err(|_| Error::Invalid)?;
        next.query_pairs_mut().append_pair(field, cursor);
        Ok(Some(next.into()))
    }
}

#[test]
fn console_public_chat_catalog_excludes_other_protocols() {
    let mut pages = Pages::default();
    let data = br#"{"data":[{"id":"one","type":"chat","api":{"chat-completions":{"base_url":"https://opencode.ai/inference/openai/v1"}}},
        {"id":"two","type":"chat","api":{"messages":{}}},{"id":"three","type":"speech"}]}"#;
    pages.add(Format::Chat, data, OPENCODE_MODELS).unwrap();
    assert_eq!(pages.models.into_keys().collect::<Vec<_>>(), ["one"]);
    let endpoint = Endpoint::named("opencode", "catalog").unwrap();
    assert!(endpoint.model_info("not-a-real-key").is_err());
}

#[test]
fn cohere_uses_the_chat_catalog_and_preserves_its_filter() {
    let endpoint = Endpoint::named("cohere", "catalog").unwrap();
    let base = endpoint.catalog_url().unwrap();
    let mut pages = Pages::default();
    let first =
        br#"{"models":[{"name":"command-r","context_length":128000},{}],"next_page_token":"a&b"}"#;
    assert_eq!(
        pages.add(endpoint.format, first, &base).unwrap().unwrap(),
        "https://api.cohere.com/v1/models?endpoint=chat&page_token=a%26b"
    );
    assert_eq!(pages.models["command-r"]["context"], 128000);
    assert_eq!(
        Endpoint::named("sambanova", "catalog")
            .unwrap()
            .catalog_url()
            .unwrap(),
        "https://api.sambanova.ai/v1/models"
    );
}

#[test]
fn gemini_discovery_preserves_generation_models_across_sparse_pages() {
    let endpoint = Endpoint::named("gemini", "catalog").unwrap();
    let base = format!("{}?pageSize=100", endpoint.catalog_url().unwrap());
    let mut pages = Pages::default();
    let first = br#"{"models":[null,{},{"name":"models/embed","supportedGenerationMethods":["embedContent"]},
        {"name":"models/gemini-2.5-flash","supportedGenerationMethods":["generateContent","countTokens"],"inputTokenLimit":1048576},
        {"name":"models/invalid/path","supportedGenerationMethods":["generateContent"]}],
        "nextPageToken":"a+b/="}"#;
    let next = pages.add(Format::Gemini, first, &base).unwrap().unwrap();
    assert_eq!(next, format!("{base}&pageToken=a%2Bb%2F%3D"));
    let last = br#"{"models":[{"name":"models/gemini-2.5-pro","supportedGenerationMethods":["generateContent"],"outputTokenLimit":null}]}"#;
    assert_eq!(pages.add(Format::Gemini, last, &base), Ok(None));
    assert_eq!(pages.models.len(), 2);
    assert_eq!(pages.models["gemini-2.5-flash"]["input"], 1048576);
    assert_eq!(pages.models["gemini-2.5-pro"]["context"], 1_048_576);
    assert_eq!(pages.models["gemini-2.5-pro"]["tools"], true);
    assert_eq!(pages.models["gemini-2.5-pro"]["reasoning"], true);
    for id in pages.models.keys() {
        let route = Endpoint::named("gemini", id).unwrap();
        assert_eq!(
            route.url,
            format!(
                "{}/{id}:streamGenerateContent?alt=sse",
                endpoint.catalog_url().unwrap()
            )
        );
    }
}

#[test]
fn discovery_is_origin_bound_and_atomic() {
    let base = "https://api.anthropic.com/v1/models";
    let mut pages = Pages::default();
    let page = br#"{"data":[{"id":"a"}],"has_more":true,"last_id":"a&b=1"}"#;
    for format in [Format::Chat, Format::Responses] {
        let mut batch = Pages::default();
        assert_eq!(
            batch.add(format, page, base).unwrap().unwrap(),
            format!("{base}?after=a%26b%3D1")
        );
        assert_eq!(batch.add(format, page, base), Err(Error::Protocol));
    }
    let url = pages.add(Format::Claude, page, base).unwrap().unwrap();
    assert_eq!(url, format!("{base}?after_id=a%26b%3D1"));
    let last = br#"{"data":[{"id":"a"},{"id":"b"}],"has_more":false}"#;
    assert_eq!(pages.add(Format::Claude, last, base), Ok(None));
    assert_eq!(pages.models.len(), 2);
    assert_eq!(pages.add(Format::Claude, page, base), Err(Error::Protocol));
    let gem = br#"{"models":[],"nextPageToken":"abc+/="}"#;
    let url = pages.add(Format::Gemini, gem, base).unwrap().unwrap();
    assert_eq!(url, format!("{base}?pageToken=abc%2B%2F%3D"));
    let broken = br#"{"data":[],"has_more":true}"#;
    assert_eq!(
        pages.add(Format::Claude, broken, base),
        Err(Error::Protocol)
    );
    pages.bytes = MAX_BYTES * 2;
    assert_eq!(pages.add(Format::Claude, last, base), Err(Error::Oversize));
}

#[cfg(test)]
fn parse(format: Format, data: &[u8]) -> Result<BTreeMap<String, Value>, Error> {
    let body: Value = serde_json::from_slice(data).map_err(|_| Error::Protocol)?;
    records(format, &body)
}

/// Filter out specialized non-chat models (embeddings, image/video/audio
/// generation, live/realtime, computer-use, research agents, TTS, moderation)
/// that reject ordinary text chat requests with HTTP 400.
pub fn is_chat_compatible(format: Format, id: &str) -> bool {
    let name = id.to_ascii_lowercase();
    if format == Format::Gemini {
        const BLOCKED_GEMINI: &[&str] = &[
            "antigravity",
            "deep-research",
            "computer-use",
            "robotics",
            "live-",
            "native-audio",
            "image",
            "imagen",
            "veo",
            "tts",
            "embedding",
            "aqa",
            "learnlm",
        ];
        if BLOCKED_GEMINI.iter().any(|needle| name.contains(needle)) {
            return false;
        }
    }
    const BLOCKED_PREFIXES: &[&str] = &[
        "text-embedding-",
        "embedding-",
        "whisper-",
        "dall-e-",
        "gpt-image-",
        "tts-",
        "omni-moderation-",
        "text-moderation-",
        "sora-",
        "gpt-realtime",
        "gpt-4o-realtime",
        "gpt-4o-audio",
    ];
    if BLOCKED_PREFIXES.iter().any(|p| name.starts_with(p)) {
        return false;
    }
    if name.contains("rerank") || (name.contains("embed") && !name.contains("chat")) {
        return false;
    }
    true
}

fn records(format: Format, body: &Value) -> Result<BTreeMap<String, Value>, Error> {
    let gemini = format == Format::Gemini;
    let rows = body[if gemini { "models" } else { "data" }]
        .as_array()
        .ok_or(Error::Protocol)?;
    if rows.len() > 4096 {
        return Err(Error::Oversize);
    }
    let mut ids = BTreeMap::new();
    for row in rows {
        // Ignore explicitly incompatible models. Absence of metadata does
        // not imply that inference access has been granted.
        if row["capabilities"]["completion_chat"].as_bool() == Some(false)
            || row["architecture"]["output_modalities"]
                .as_array()
                .is_some_and(|outputs| !outputs.iter().any(|v| v == "text"))
        {
            continue;
        }
        let id = if gemini {
            let Some(methods) = row["supportedGenerationMethods"].as_array() else {
                continue;
            };
            if !methods.iter().any(|s| s == "generateContent") {
                continue;
            }
            match row["name"].as_str().and_then(|s| s.strip_prefix("models/")) {
                Some(id) => id,
                None => continue,
            }
        } else {
            match row["id"].as_str() {
                Some(id) => id,
                None => continue,
            }
        };
        if !is_chat_compatible(format, id) {
            continue;
        }
        if Endpoint::named(if gemini { "gemini" } else { "openai" }, id).is_ok() {
            // Do not forward arbitrary descriptions, URLs or nested account data.
            let mut metadata = serde_json::Map::new();
            for (field, key) in [
                ("context_length", "context"),
                ("inputTokenLimit", "input"),
                ("outputTokenLimit", "output"),
                ("max_output_tokens", "output"),
            ] {
                if let Some(n) = row[field]
                    .as_u64()
                    .filter(|n| (1..=1_000_000_000).contains(n))
                {
                    metadata.insert(key.into(), Value::from(n));
                }
            }
            if format == Format::Claude {
                for (field, key) in [("max_input_tokens", "input"), ("max_tokens", "output")] {
                    if let Some(n) = row[field]
                        .as_u64()
                        .filter(|n| (1..=1_000_000_000).contains(n))
                    {
                        metadata.insert(key.into(), n.into());
                    }
                }
                for (field, key) in [
                    ("image_input", "image"),
                    ("pdf_input", "pdf"),
                    ("structured_outputs", "structured"),
                    ("thinking", "reasoning"),
                ] {
                    if let Some(supported) = row["capabilities"][field]["supported"].as_bool() {
                        metadata.insert(key.into(), supported.into());
                    }
                }
            }
            if let Some(value) = row["capabilities"]["streaming"].as_bool() {
                metadata.insert("streaming".into(), value.into());
            }
            for (field, key) in [
                ("input_modalities", "input"),
                ("output_modalities", "output"),
            ] {
                if let Some(values) = row["architecture"][field].as_array() {
                    for modality in ["text", "audio"] {
                        if values.iter().any(|v| v == modality) {
                            metadata.insert(format!("{modality}_{key}"), true.into());
                        }
                    }
                }
            }
            if let Some(fields) = row["supported_parameters"].as_array() {
                for (field, key) in [
                    ("tools", "tools"),
                    ("reasoning", "reasoning"),
                    ("structured_outputs", "structured"),
                ] {
                    if fields.iter().any(|v| v == field) {
                        metadata.insert(key.into(), Value::Bool(true));
                    }
                }
            }
            if let Some(levels) = row["reasoning"]["supported_efforts"].as_array() {
                let allowed: Vec<_> = super::EFFORTS
                    .iter()
                    .filter(|level| levels.iter().any(|v| v.as_str() == Some(**level)))
                    .collect();
                if !allowed.is_empty() {
                    metadata.insert("efforts".into(), serde_json::json!(allowed));
                }
            }
            if let Some(inputs) = row["architecture"]["input_modalities"].as_array() {
                for field in ["image", "file"] {
                    if inputs.iter().any(|v| v == field) {
                        metadata.insert(field.into(), Value::Bool(true));
                    }
                }
            }
            super::registry::enrich_metadata(id, &mut metadata);
            ids.entry(id.to_owned()).or_insert(Value::Object(metadata));
            if ids.len() > 1024 {
                return Err(Error::Oversize);
            }
        }
    }
    Ok(ids)
}

#[test]
fn incompatible_models_are_filtered_before_publication() {
    let body = serde_json::json!({"data":[
        {"id":"embed","capabilities":{"completion_chat":false}},
        {"id":"video","architecture":{"output_modalities":["video"]}},
        {"id":"text-plus","architecture":{"output_modalities":["text","image"]}},
        {"id":"unknown"}
    ]});
    let result = records(Format::Chat, &body).unwrap();
    let ids: Vec<_> = result.into_keys().collect();
    assert_eq!(ids, ["text-plus", "unknown"]);
}

#[test]
fn catalog_routes_and_formats() {
    for (provider, url) in [
        (
            "gemini",
            "https://generativelanguage.googleapis.com/v1beta/models",
        ),
        ("anthropic", "https://api.anthropic.com/v1/models"),
        ("openai-responses", "https://api.openai.com/v1/models"),
        ("openrouter", "https://openrouter.ai/api/v1/models"),
        ("cerebras", "https://api.cerebras.ai/v1/models"),
        ("nvidia", "https://integrate.api.nvidia.com/v1/models"),
        ("perplexity", "https://api.perplexity.ai/models"),
        (
            "perplexity-orchestrator",
            "https://api.perplexity.ai/orchestrator/v1/models",
        ),
        (
            "https://models.example.com/v1",
            "https://models.example.com/v1/models",
        ),
    ] {
        let ep = Endpoint::named(provider, "catalog").unwrap();
        assert_eq!(ep.catalog_url().unwrap(), url);
        assert_eq!(ep.models(""), Err(Error::Invalid));
    }
    assert_eq!(parse(Format::Gemini,br#"{"models":[{"name":"models/one","supportedGenerationMethods":["generateContent"]},{"name":"models/two","supportedGenerationMethods":["embedContent"]}]}"#).unwrap().into_keys().collect::<Vec<_>>(),["one"]);
    assert_eq!(parse(Format::Gemini,br#"{"models":[{"supportedGenerationMethods":["generateContent"]},{"name":"models/one"}]}"#).unwrap().into_keys().collect::<Vec<_>>(),Vec::<String>::new());
    assert_eq!(
        parse(Format::Claude, br#"{"data":[{"id":"claude-example"}]}"#)
            .unwrap()
            .into_keys()
            .collect::<Vec<_>>(),
        ["claude-example"]
    );
    assert_eq!(
        parse(Format::Chat, br#"{"data":[{}]}"#)
            .unwrap()
            .into_keys()
            .collect::<Vec<_>>(),
        Vec::<String>::new()
    );
}

#[test]
fn only_expose_explicit_catalog_metadata() {
    let rows = parse(Format::Chat,br#"{"data":[{"id":"model","context_length":8192,"max_output_tokens":-1,"supported_parameters":["tools","reasoning"],"architecture":{"input_modalities":["image"]},"token":"not-for-ui"},{"id":"bare"}]}"#).unwrap();
    assert_eq!(
        rows["model"],
        serde_json::json!({"context":8192,"tools":true,"reasoning":true,"image":true})
    );
    assert_eq!(rows["bare"], serde_json::json!({}));
}

#[test]
fn only_list_explicit_known_efforts() {
    let input = br#"{"data":[{"id":"a","reasoning":{"supported_efforts":["high","bad","high"]}},{"id":"b"}]}"#;
    let rows = parse(Format::Chat, input).unwrap();
    assert_eq!(rows["a"]["efforts"], serde_json::json!(["high"]));
    assert!(rows["b"].get("efforts").is_none());
}

#[test]
fn claude_capabilities_are_explicit_and_protocol_scoped() {
    let data=br#"{"data":[{"id":"one","max_input_tokens":50000,"max_tokens":4096,"capabilities":{"image_input":{"supported":false},"pdf_input":{"supported":true},"server_tools":{"supported":true}}}]}"#;
    assert_eq!(
        parse(Format::Claude, data).unwrap()["one"],
        serde_json::json!({"input":50000,"output":4096,"image":false,"pdf":true})
    );
    assert_eq!(
        parse(Format::Chat, data).unwrap()["one"],
        serde_json::json!({})
    );
}

#[test]
fn filters_specialized_non_chat_models() {
    let gemini = br#"{"models":[
        {"name":"models/gemini-2.5-flash","supportedGenerationMethods":["generateContent"]},
        {"name":"models/antigravity-preview-05-2026","supportedGenerationMethods":["generateContent"]},
        {"name":"models/deep-research-preview-04-2026","supportedGenerationMethods":["generateContent"]},
        {"name":"models/gemini-2.5-flash-preview-tts","supportedGenerationMethods":["generateContent"]},
        {"name":"models/imagen-3.0-generate-002","supportedGenerationMethods":["generateContent"]}
    ]}"#;
    let parsed_gemini = parse(Format::Gemini, gemini).unwrap();
    assert_eq!(
        parsed_gemini.into_keys().collect::<Vec<_>>(),
        ["gemini-2.5-flash"]
    );

    let openai = br#"{"data":[
        {"id":"gpt-4o"},
        {"id":"text-embedding-3-small"},
        {"id":"whisper-1"},
        {"id":"dall-e-3"},
        {"id":"tts-1"},
        {"id":"omni-moderation-latest"}
    ]}"#;
    let parsed_openai = parse(Format::Chat, openai).unwrap();
    assert_eq!(parsed_openai.into_keys().collect::<Vec<_>>(), ["gpt-4o"]);
}
