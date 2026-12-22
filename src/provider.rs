//! Text-only streaming. Caller chooses the destination explicitly.
use serde_json::{json, Value};
use std::{
    io::{BufRead, BufReader, Read},
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};
#[derive(Debug, PartialEq)]
pub enum Error {
    Invalid,
    Network,
    Http(u16),
    Oversize,
    Interrupted,
    Cancelled,
    Provider,
    Protocol,
}
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Format {
    Chat,
    Claude,
    Gemini,
}
pub struct Endpoint {
    url: String,
    format: Format,
}
impl Endpoint {
    pub fn named(name: &str, model: &str) -> Result<Self, Error> {
        if model.is_empty()
            || model.len() > 256
            || !model
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_.:/".contains(&b))
            || model.contains("..")
        {
            return Err(Error::Invalid);
        }
        let mut format = Format::Chat;
        let url = match name {
            "anthropic" => {
                format = Format::Claude;
                "https://api.anthropic.com/v1/messages".into()
            }
            "gemini" if !model.contains(['/', ':']) => {
                format = Format::Gemini;
                format!("https://generativelanguage.googleapis.com/v1beta/models/{model}:streamGenerateContent?alt=sse")
            }
            "openai" => "https://api.openai.com/v1/chat/completions".into(),
            "xai" => "https://api.x.ai/v1/chat/completions".into(),
            "groq" => "https://api.groq.com/openai/v1/chat/completions".into(),
            "mistral" => "https://api.mistral.ai/v1/chat/completions".into(),
            "deepseek" => "https://api.deepseek.com/chat/completions".into(),
            "openrouter" => "https://openrouter.ai/api/v1/chat/completions".into(),
            "local" => return Self::local(8080),
            _ => return Err(Error::Invalid),
        };
        Ok(Self { url, format })
    }
    pub fn local(port: u16) -> Result<Self, Error> {
        if port == 0 {
            return Err(Error::Invalid);
        }
        Ok(Self {
            url: format!("http://127.0.0.1:{port}/v1/chat/completions"),
            format: Format::Chat,
        })
    }
    pub fn custom(url: &str) -> Result<Self, Error> {
        let uri = url.parse::<ureq::http::Uri>().map_err(|_| Error::Invalid)?;
        if uri.scheme_str() != Some("https")
            || uri.host().is_none()
            || url.contains(['@', '#', '?'])
        {
            return Err(Error::Invalid);
        }
        Ok(Self {
            url: url.into(),
            format: Format::Chat,
        })
    }
    pub fn stream(
        &self,
        model: &str,
        key: &str,
        prompt: &str,
        cancel: &AtomicBool,
        emit: impl FnMut(&str),
    ) -> Result<(), Error> {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        if prompt.len() > 262144 {
            return Err(Error::Oversize);
        }
        let local = self.url.starts_with("http://127.0.0.1:");
        if local != key.is_empty() {
            return Err(Error::Invalid);
        }
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .proxy(None)
            .max_redirects(0)
            .timeout_global(Some(Duration::from_secs(90)))
            .build()
            .into();
        let mut req = agent.post(&self.url);
        let mut body =
            json!({"model":model,"stream":true,"messages":[{"role":"user","content":prompt}]});
        match self.format {
            Format::Claude => {
                req = req
                    .header("x-api-key", key)
                    .header("anthropic-version", "2023-06-01");
                body["max_tokens"] = json!(2048);
            }
            Format::Gemini => {
                req = req.header("x-goog-api-key", key);
                body = json!({"contents":[{"role":"user","parts":[{"text":prompt}]}]});
            }
            Format::Chat if !local => req = req.header("Authorization", format!("Bearer {key}")),
            _ => (),
        }
        let res = req.send_json(body).map_err(|e| match e {
            ureq::Error::StatusCode(code) => Error::Http(code),
            _ => Error::Network,
        })?;
        if !res.status().is_success() {
            return Err(Error::Http(res.status().as_u16()));
        }
        decode(
            self.format,
            BufReader::new(res.into_body().into_reader()),
            cancel,
            emit,
        )
    }
}
pub fn decode(
    format: Format,
    mut reader: impl BufRead,
    cancel: &AtomicBool,
    mut emit: impl FnMut(&str),
) -> Result<(), Error> {
    let mut total = 0;
    let mut line = String::new();
    loop {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        line.clear();
        let n = reader
            .by_ref()
            .take(65537)
            .read_line(&mut line)
            .map_err(|_| Error::Interrupted)?;
        if n == 0 {
            return Err(Error::Interrupted);
        }
        total += n;
        if n > 65536 || total > 8 * 1024 * 1024 {
            return Err(Error::Oversize);
        }
        let Some(data) = line.strip_prefix("data:") else {
            continue;
        };
        let data = data.trim();
        if data == "[DONE]" && format == Format::Chat {
            return Ok(());
        }
        let v: Value = serde_json::from_str(data).map_err(|_| Error::Protocol)?;
        if v.get("error").is_some() {
            return Err(Error::Provider);
        }
        let text = match format {
            Format::Chat => v.pointer("/choices/0/delta/content"),
            Format::Claude if v["type"] == "message_stop" => return Ok(()),
            Format::Claude => v.pointer("/delta/text"),
            Format::Gemini => {
                if let Some(parts) = v
                    .pointer("/candidates/0/content/parts")
                    .and_then(Value::as_array)
                {
                    for part in parts {
                        if part["thought"] != true {
                            if let Some(t) = part["text"].as_str() {
                                emit(t)
                            }
                        }
                    }
                }
                if let Some(reason) = v
                    .pointer("/candidates/0/finishReason")
                    .and_then(Value::as_str)
                {
                    return if reason == "STOP" {
                        Ok(())
                    } else {
                        Err(Error::Provider)
                    };
                }
                None
            }
        };
        if let Some(t) = text.and_then(Value::as_str) {
            emit(t)
        }
    }
}
