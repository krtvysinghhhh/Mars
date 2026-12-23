//! Manual, first-page model discovery. No prompts or project data are sent.
use super::{client, network, Endpoint, Error, Format, Value, LIMIT};
use std::{collections::BTreeSet, time::Duration};

const MAX_BYTES: usize = 2 * 1024 * 1024;

impl Endpoint {
    fn catalog_url(&self) -> Result<String, Error> {
        let prefix = match self.format {
            Format::Chat => self.url.strip_suffix("/chat/completions"),
            Format::Claude => self.url.strip_suffix("/messages"),
            Format::Gemini => self.url.rsplit_once("/models/").map(|(prefix, _)| prefix),
        }
        .ok_or(Error::Invalid)?;
        Ok(format!("{prefix}/models"))
    }
    pub fn models(&self, key: &str) -> Result<Vec<String>, Error> {
        let _permit = LIMIT.try_acquire().map_err(|_| Error::Busy)?;
        Self::runtime()?.block_on(async {
            let req = client()?
                .get(self.catalog_url()?)
                .timeout(Duration::from_secs(15));
            let mut res = self.authenticate(req, key)?.send().await.map_err(network)?;
            if !res.status().is_success() {
                return Err(Error::Http(res.status().as_u16()));
            }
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
            parse(self.format, &data)
        })
    }
}

fn parse(format: Format, data: &[u8]) -> Result<Vec<String>, Error> {
    let body: Value = serde_json::from_slice(data).map_err(|_| Error::Protocol)?;
    let gemini = format == Format::Gemini;
    let rows = body[if gemini { "models" } else { "data" }]
        .as_array()
        .ok_or(Error::Protocol)?;
    if rows.len() > 4096 {
        return Err(Error::Oversize);
    }
    let mut ids = BTreeSet::new();
    for row in rows {
        let id = if gemini {
            let methods = row["supportedGenerationMethods"]
                .as_array()
                .ok_or(Error::Protocol)?;
            if !methods.iter().any(|s| s == "generateContent") {
                continue;
            }
            row["name"].as_str().and_then(|s| s.strip_prefix("models/"))
        } else {
            row["id"].as_str()
        }
        .ok_or(Error::Protocol)?;
        if Endpoint::named(if gemini { "gemini" } else { "openai" }, id).is_ok() {
            ids.insert(id.to_owned());
            if ids.len() > 1024 {
                return Err(Error::Oversize);
            }
        }
    }
    Ok(ids.into_iter().collect())
}

#[test]
fn catalog_routes_and_formats() {
    for (provider, url) in [
        (
            "gemini",
            "https://generativelanguage.googleapis.com/v1beta/models",
        ),
        ("anthropic", "https://api.anthropic.com/v1/models"),
        ("openrouter", "https://openrouter.ai/api/v1/models"),
    ] {
        let ep = Endpoint::named(provider, "catalog").unwrap();
        assert_eq!(ep.catalog_url().unwrap(), url);
        assert_eq!(ep.models(""), Err(Error::Invalid));
    }
    assert_eq!(parse(Format::Gemini,br#"{"models":[{"name":"models/one","supportedGenerationMethods":["generateContent"]},{"name":"models/two","supportedGenerationMethods":["embedContent"]}]}"#).unwrap(),["one"]);
    assert_eq!(
        parse(Format::Claude, br#"{"data":[{"id":"claude-example"}]}"#).unwrap(),
        ["claude-example"]
    );
    assert_eq!(
        parse(Format::Chat, br#"{"data":[{}]}"#),
        Err(Error::Protocol)
    );
}
