//! Built-in loopback OpenAI + Anthropic (`/v1/messages`) compatible API server.
//!
//! Uses pure `tokio::net::TcpListener` with zero extra crate dependencies.
//! Supports Bearer / `x-api-key` auth, CORS preflight, `/health`, `/v1/models`,
//! `/v1/chat/completions`, and bidirectional Anthropic `/v1/messages` translation.

use crate::provider::{Content, Endpoint};
use serde_json::{json, Value};
use std::sync::atomic::AtomicBool;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

const MAX_HTTP_BYTES: usize = 512 * 1024;

#[derive(Clone)]
pub struct ApiServerConfig {
    pub port: u16,
    pub upstream_provider: String,
    pub upstream_model: String,
    pub upstream_key: String,
    pub api_key: Option<String>,
    pub cors: bool,
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

pub type PromptHistory = (String, Vec<(String, String)>);

/// Convert an Anthropic `/v1/messages` request body into a normalized prompt + history.
pub fn anthropic_to_prompt(body: &Value) -> Result<PromptHistory, &'static str> {
    let messages = body["messages"]
        .as_array()
        .ok_or("Missing messages array")?;
    if messages.is_empty() {
        return Err("Empty messages array");
    }
    let mut system_prefix = String::new();
    if let Some(sys) = body["system"].as_str() {
        system_prefix.push_str(sys);
        system_prefix.push_str("\n\n");
    }
    let extract_text = |val: &Value| -> String {
        if let Some(s) = val.as_str() {
            return s.to_owned();
        }
        if let Some(arr) = val.as_array() {
            return arr
                .iter()
                .filter_map(|p| {
                    if p["type"] == "text" {
                        p["text"].as_str()
                    } else {
                        None
                    }
                })
                .collect::<Vec<_>>()
                .join("\n");
        }
        String::new()
    };
    let mut history = Vec::new();
    let mut pending_user: Option<String> = None;
    for (idx, msg) in messages.iter().enumerate() {
        let role = msg["role"].as_str().unwrap_or("");
        let text = extract_text(&msg["content"]);
        if idx + 1 == messages.len() {
            let prompt = format!("{system_prefix}{text}");
            return Ok((prompt, history));
        }
        if role == "user" {
            pending_user = Some(text);
        } else if role == "assistant" {
            if let Some(u) = pending_user.take() {
                history.push((u, text));
            }
        }
    }
    Err("Last message must be user")
}

/// Format an assistant reply into an Anthropic `/v1/messages` response payload.
pub fn format_anthropic_response(model: &str, reply: &str) -> Value {
    json!({
        "id": "msg_mars_local",
        "type": "message",
        "role": "assistant",
        "model": model,
        "content": [{"type": "text", "text": reply}],
        "stop_reason": "end_turn",
        "usage": {"input_tokens": 0, "output_tokens": reply.len().div_ceil(4)}
    })
}

/// Format an assistant reply into an OpenAI `/v1/chat/completions` response payload.
pub fn format_openai_response(model: &str, reply: &str) -> Value {
    json!({
        "id": "chatcmpl-mars-local",
        "object": "chat.completion",
        "model": model,
        "choices": [{
            "index": 0,
            "message": {"role": "assistant", "content": reply},
            "finish_reason": "stop"
        }],
        "usage": {"prompt_tokens": 0, "completion_tokens": reply.len().div_ceil(4), "total_tokens": reply.len().div_ceil(4)}
    })
}

/// Start the loopback OpenAI + Anthropic HTTP proxy server until cancelled.
pub fn serve(cfg: ApiServerConfig) -> Result<(), String> {
    if cfg.port < 1024 {
        return Err("Local API server port must be >= 1024.".into());
    }
    Endpoint::named(&cfg.upstream_provider, &cfg.upstream_model)
        .map_err(|_| "Invalid upstream provider or model.")?;

    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .map_err(|_| "Cannot start local API server runtime.")?;

    rt.block_on(async move {
        let listener = TcpListener::bind(("127.0.0.1", cfg.port))
            .await
            .map_err(|_| format!("Cannot bind 127.0.0.1:{}", cfg.port))?;
        eprintln!(
            "{}",
            json!({
                "status": "listening",
                "url": format!("http://127.0.0.1:{}", cfg.port),
                "upstream": cfg.upstream_provider,
                "model": cfg.upstream_model,
            })
        );
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                continue;
            };
            let cfg_clone = cfg.clone();
            tokio::spawn(async move {
                let _ = handle_connection(stream, cfg_clone).await;
            });
        }
    })
}

async fn handle_connection(mut stream: TcpStream, cfg: ApiServerConfig) -> std::io::Result<()> {
    let mut buf = vec![0u8; 4096];
    let mut data = Vec::new();
    let header_end;
    loop {
        let n = stream.read(&mut buf).await?;
        if n == 0 {
            return Ok(());
        }
        if data.len() + n > MAX_HTTP_BYTES {
            write_json(
                &mut stream,
                413,
                &json!({"error":"Payload too large"}),
                cfg.cors,
            )
            .await?;
            return Ok(());
        }
        data.extend_from_slice(&buf[..n]);
        if let Some(pos) = data.windows(4).position(|w| w == b"\r\n\r\n") {
            header_end = pos + 4;
            break;
        }
    }
    let header_str = String::from_utf8_lossy(&data[..header_end]).into_owned();
    let mut lines = header_str.lines();
    let request_line = lines.next().unwrap_or("");
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let path = parts.next().unwrap_or("");

    let mut content_length = 0usize;
    let mut auth_header: Option<String> = None;
    let mut x_api_key: Option<String> = None;
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            let kl = k.trim().to_ascii_lowercase();
            let val = v.trim();
            if kl == "content-length" {
                content_length = val.parse().unwrap_or(0);
            } else if kl == "authorization" {
                auth_header = Some(val.to_owned());
            } else if kl == "x-api-key" {
                x_api_key = Some(val.to_owned());
            }
        }
    }
    if content_length > MAX_HTTP_BYTES {
        write_json(
            &mut stream,
            413,
            &json!({"error":"Payload too large"}),
            cfg.cors,
        )
        .await?;
        return Ok(());
    }
    while data.len() < header_end + content_length {
        let n = stream.read(&mut buf).await?;
        if n == 0 {
            break;
        }
        data.extend_from_slice(&buf[..n]);
    }
    let body_bytes = &data[header_end..(header_end + content_length).min(data.len())];

    if method == "OPTIONS" {
        let resp = format!(
            "HTTP/1.1 204 No Content\r\n{}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            cors_headers(cfg.cors)
        );
        stream.write_all(resp.as_bytes()).await?;
        return Ok(());
    }

    if path == "/health" && method == "GET" {
        write_json(&mut stream, 200, &json!({"status":"ok"}), cfg.cors).await?;
        return Ok(());
    }

    if let Some(ref expected) = cfg.api_key {
        let supplied = auth_header
            .as_deref()
            .and_then(|h| h.strip_prefix("Bearer "))
            .or(x_api_key.as_deref())
            .unwrap_or("");
        if !constant_time_eq(supplied.as_bytes(), expected.as_bytes()) {
            write_json(&mut stream, 401, &json!({"error":"Unauthorized"}), cfg.cors).await?;
            return Ok(());
        }
    }

    match (method, path) {
        ("GET", "/v1/models") => {
            write_json(
                &mut stream,
                200,
                &json!({"object":"list","data":[{"id": cfg.upstream_model, "object":"model"}]}),
                cfg.cors,
            )
            .await?;
        }
        ("POST", "/v1/chat/completions") => {
            let Ok(req_json) = serde_json::from_slice::<Value>(body_bytes) else {
                write_json(&mut stream, 400, &json!({"error":"Invalid JSON"}), cfg.cors).await?;
                return Ok(());
            };
            let Ok((prompt, history)) = anthropic_to_prompt(&req_json) else {
                write_json(
                    &mut stream,
                    400,
                    &json!({"error":"Invalid messages"}),
                    cfg.cors,
                )
                .await?;
                return Ok(());
            };
            let model = req_json["model"]
                .as_str()
                .filter(|s| !s.is_empty())
                .unwrap_or(&cfg.upstream_model)
                .to_owned();
            let cfg_task = cfg.clone();
            let reply = tokio::task::spawn_blocking(move || {
                let ep = Endpoint::named(&cfg_task.upstream_provider, &model)
                    .map_err(|e| e.describe())?;
                let cancel = AtomicBool::new(false);
                ep.complete(
                    &model,
                    &cfg_task.upstream_key,
                    Content {
                        prompt: &prompt,
                        history: &history,
                        images: &[],
                    },
                    &cancel,
                )
                .map_err(|e| e.describe())
                .map(|text| (model, text))
            })
            .await
            .unwrap_or_else(|_| Err("Worker panicked".into()));
            match reply {
                Ok((m, text)) => {
                    write_json(
                        &mut stream,
                        200,
                        &format_openai_response(&m, &text),
                        cfg.cors,
                    )
                    .await?;
                }
                Err(msg) => {
                    write_json(&mut stream, 502, &json!({"error": msg}), cfg.cors).await?;
                }
            }
        }
        ("POST", "/v1/messages") => {
            let Ok(req_json) = serde_json::from_slice::<Value>(body_bytes) else {
                write_json(&mut stream, 400, &json!({"error":"Invalid JSON"}), cfg.cors).await?;
                return Ok(());
            };
            let Ok((prompt, history)) = anthropic_to_prompt(&req_json) else {
                write_json(
                    &mut stream,
                    400,
                    &json!({"error":"Invalid messages"}),
                    cfg.cors,
                )
                .await?;
                return Ok(());
            };
            let model = req_json["model"]
                .as_str()
                .filter(|s| !s.is_empty())
                .unwrap_or(&cfg.upstream_model)
                .to_owned();
            let cfg_task = cfg.clone();
            let reply = tokio::task::spawn_blocking(move || {
                let ep = Endpoint::named(&cfg_task.upstream_provider, &model)
                    .map_err(|e| e.describe())?;
                let cancel = AtomicBool::new(false);
                ep.complete(
                    &model,
                    &cfg_task.upstream_key,
                    Content {
                        prompt: &prompt,
                        history: &history,
                        images: &[],
                    },
                    &cancel,
                )
                .map_err(|e| e.describe())
                .map(|text| (model, text))
            })
            .await
            .unwrap_or_else(|_| Err("Worker panicked".into()));
            match reply {
                Ok((m, text)) => {
                    write_json(
                        &mut stream,
                        200,
                        &format_anthropic_response(&m, &text),
                        cfg.cors,
                    )
                    .await?;
                }
                Err(msg) => {
                    write_json(&mut stream, 502, &json!({"error": msg}), cfg.cors).await?;
                }
            }
        }
        _ => {
            write_json(&mut stream, 404, &json!({"error":"Not found"}), cfg.cors).await?;
        }
    }
    Ok(())
}

fn cors_headers(cors: bool) -> &'static str {
    if cors {
        "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Authorization, Content-Type, x-api-key, anthropic-version\r\n"
    } else {
        ""
    }
}

async fn write_json(
    stream: &mut TcpStream,
    code: u16,
    body: &Value,
    cors: bool,
) -> std::io::Result<()> {
    let payload = serde_json::to_vec(body).unwrap_or_else(|_| b"{}".to_vec());
    let reason = match code {
        200 => "OK",
        400 => "Bad Request",
        401 => "Unauthorized",
        404 => "Not Found",
        413 => "Payload Too Large",
        502 => "Bad Gateway",
        _ => "Error",
    };
    let head = format!(
        "HTTP/1.1 {code} {reason}\r\nContent-Type: application/json\r\n{}Content-Length: {}\r\nConnection: close\r\n\r\n",
        cors_headers(cors),
        payload.len()
    );
    stream.write_all(head.as_bytes()).await?;
    stream.write_all(&payload).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn anthropic_translation_handles_system_and_blocks() {
        let req = json!({
            "system": "Be concise.",
            "messages": [
                {"role": "user", "content": "hi"},
                {"role": "assistant", "content": [{"type":"text","text":"hello"}]},
                {"role": "user", "content": [{"type":"text","text":"status?"}]}
            ]
        });
        let (prompt, history) = anthropic_to_prompt(&req).unwrap();
        assert!(prompt.starts_with("Be concise."));
        assert!(prompt.ends_with("status?"));
        assert_eq!(history.len(), 1);
        assert_eq!(history[0], ("hi".to_owned(), "hello".to_owned()));
        assert_eq!(
            format_anthropic_response("m", "ok")["stop_reason"],
            "end_turn"
        );
        assert_eq!(
            format_openai_response("m", "ok")["choices"][0]["message"]["content"],
            "ok"
        );
    }
}
