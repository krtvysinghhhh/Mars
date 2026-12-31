//! Enterprise protocol adapters and credential signers:
//! - AWS SigV4 (pure Rust via sha2) + Amazon Bedrock Converse/ConverseStream binary EventStream
//! - Google Vertex AI (ADC / OAuth2 Bearer, Gemini & Anthropic-on-Vertex endpoints)
//! - Azure OpenAI & Azure AI Foundry (deployment URL + api-key / Entra Bearer)
//! - SAP AI Core (OAuth2 Bearer + AI-Resource-Group)

use super::{Error, Format};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::PathBuf;

/// Pure-Rust HMAC-SHA256 (RFC 2104) using `sha2::Sha256`.
pub fn hmac_sha256(key: &[u8], data: &[u8]) -> [u8; 32] {
    const BLOCK: usize = 64;
    let mut k_pad = [0u8; BLOCK];
    if key.len() > BLOCK {
        let hashed = Sha256::digest(key);
        k_pad[..32].copy_from_slice(&hashed);
    } else {
        k_pad[..key.len()].copy_from_slice(key);
    }
    let mut ipad = [0x36u8; BLOCK];
    let mut opad = [0x5cu8; BLOCK];
    for i in 0..BLOCK {
        ipad[i] ^= k_pad[i];
        opad[i] ^= k_pad[i];
    }
    let mut inner = Sha256::new();
    inner.update(ipad);
    inner.update(data);
    let inner_hash = inner.finalize();

    let mut outer = Sha256::new();
    outer.update(opad);
    outer.update(inner_hash);
    outer.finalize().into()
}

fn hex_lower(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AwsCredentials {
    pub access_key_id: String,
    pub secret_access_key: String,
    pub session_token: Option<String>,
    pub region: String,
}

impl AwsCredentials {
    /// Parse explicit JSON credentials or `AKIA...:SECRET[:TOKEN][@region]` format.
    pub fn parse(raw: &str, default_region: &str) -> Result<Self, Error> {
        let trimmed = raw.trim();
        if trimmed.starts_with('{') {
            let v: Value = serde_json::from_str(trimmed).map_err(|_| Error::Invalid)?;
            let access_key_id = v["access_key_id"]
                .as_str()
                .or_else(|| v["accessKeyId"].as_str())
                .unwrap_or("")
                .trim()
                .to_owned();
            let secret_access_key = v["secret_access_key"]
                .as_str()
                .or_else(|| v["secretAccessKey"].as_str())
                .unwrap_or("")
                .trim()
                .to_owned();
            if access_key_id.is_empty() || secret_access_key.is_empty() {
                return Err(Error::Invalid);
            }
            let session_token = v["session_token"]
                .as_str()
                .or_else(|| v["sessionToken"].as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned);
            let region = v["region"]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or(default_region)
                .to_owned();
            return Ok(Self {
                access_key_id,
                secret_access_key,
                session_token,
                region,
            });
        }
        // Compact colon-delimited form: access_key:secret_key[:session_token]
        let parts: Vec<&str> = trimmed.splitn(3, ':').collect();
        if parts.len() >= 2 && !parts[0].is_empty() && !parts[1].is_empty() {
            return Ok(Self {
                access_key_id: parts[0].to_owned(),
                secret_access_key: parts[1].to_owned(),
                session_token: parts
                    .get(2)
                    .filter(|s| !s.is_empty())
                    .map(|s| (*s).to_owned()),
                region: default_region.to_owned(),
            });
        }
        Err(Error::Invalid)
    }

    /// Resolve from standard AWS environment variables or `~/.aws/credentials` profile.
    pub fn from_default_chain(
        profile: Option<&str>,
        region_override: Option<&str>,
    ) -> Option<Self> {
        let region = region_override
            .map(str::to_owned)
            .or_else(|| std::env::var("AWS_REGION").ok())
            .or_else(|| std::env::var("AWS_DEFAULT_REGION").ok())
            .unwrap_or_else(|| "us-east-1".to_owned());

        if let (Ok(ak), Ok(sk)) = (
            std::env::var("AWS_ACCESS_KEY_ID"),
            std::env::var("AWS_SECRET_ACCESS_KEY"),
        ) {
            if !ak.trim().is_empty() && !sk.trim().is_empty() {
                return Some(Self {
                    access_key_id: ak.trim().to_owned(),
                    secret_access_key: sk.trim().to_owned(),
                    session_token: std::env::var("AWS_SESSION_TOKEN")
                        .ok()
                        .filter(|s| !s.is_empty()),
                    region,
                });
            }
        }
        let home = std::env::var_os("HOME").map(PathBuf::from)?;
        let creds_text = fs::read_to_string(home.join(".aws/credentials")).ok()?;
        let target = format!("[{}]", profile.unwrap_or("default"));
        let mut in_section = false;
        let (mut ak, mut sk, mut st) = (None, None, None);
        for line in creds_text.lines().map(str::trim) {
            if line.starts_with('[') && line.ends_with(']') {
                in_section = line == target;
                continue;
            }
            if !in_section || line.is_empty() || line.starts_with('#') || line.starts_with(';') {
                continue;
            }
            if let Some((k, v)) = line.split_once('=') {
                match k.trim() {
                    "aws_access_key_id" => ak = Some(v.trim().to_owned()),
                    "aws_secret_access_key" => sk = Some(v.trim().to_owned()),
                    "aws_session_token" => st = Some(v.trim().to_owned()),
                    _ => {}
                }
            }
        }
        Some(Self {
            access_key_id: ak?,
            secret_access_key: sk?,
            session_token: st,
            region,
        })
    }
}

pub struct SigV4Request<'a> {
    pub method: &'a str,
    pub host: &'a str,
    pub canonical_uri: &'a str,
    pub canonical_query: &'a str,
    pub service: &'a str,
    pub body: &'a [u8],
    pub amz_date: &'a str, // YYYYMMDDTHHMMSSZ
}

/// Sign an HTTP request with AWS Signature Version 4.
/// Returns `(authorization, amz_date, payload_sha256, session_token)`.
pub fn sign_aws_sigv4(
    req: &SigV4Request<'_>,
    creds: &AwsCredentials,
) -> Result<(String, String, String, Option<String>), Error> {
    let method = req.method;
    let host = req.host;
    let canonical_uri = req.canonical_uri;
    let canonical_query = req.canonical_query;
    let service = req.service;
    let body = req.body;
    let amz_date = req.amz_date;
    if amz_date.len() < 16 || !amz_date.is_ascii() {
        return Err(Error::Invalid);
    }
    let date_stamp = &amz_date[..8];
    let payload_hash = hex_lower(&Sha256::digest(body));

    let mut canonical_headers =
        format!("host:{host}\nx-amz-content-sha256:{payload_hash}\nx-amz-date:{amz_date}\n");
    let mut signed_headers = String::from("host;x-amz-content-sha256;x-amz-date");
    if let Some(token) = &creds.session_token {
        canonical_headers.push_str(&format!("x-amz-security-token:{token}\n"));
        signed_headers.push_str(";x-amz-security-token");
    }

    let canonical_request = format!(
        "{method}\n{canonical_uri}\n{canonical_query}\n{canonical_headers}\n{signed_headers}\n{payload_hash}"
    );
    let canonical_request_hash = hex_lower(&Sha256::digest(canonical_request.as_bytes()));
    let scope = format!("{date_stamp}/{}/{service}/aws4_request", creds.region);
    let string_to_sign = format!("AWS4-HMAC-SHA256\n{amz_date}\n{scope}\n{canonical_request_hash}");

    let k_date = hmac_sha256(
        format!("AWS4{}", creds.secret_access_key).as_bytes(),
        date_stamp.as_bytes(),
    );
    let k_region = hmac_sha256(&k_date, creds.region.as_bytes());
    let k_service = hmac_sha256(&k_region, service.as_bytes());
    let k_signing = hmac_sha256(&k_service, b"aws4_request");
    let signature = hex_lower(&hmac_sha256(&k_signing, string_to_sign.as_bytes()));

    let authorization = format!(
        "AWS4-HMAC-SHA256 Credential={}/{scope}, SignedHeaders={signed_headers}, Signature={signature}",
        creds.access_key_id
    );
    Ok((
        authorization,
        amz_date.to_owned(),
        payload_hash,
        creds.session_token.clone(),
    ))
}

/// Format current UTC timestamp as `YYYYMMDDTHHMMSSZ` without external crates.
pub fn utc_amz_date_now() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    format_unix_amz_date(secs)
}

pub fn format_unix_amz_date(secs: u64) -> String {
    let days = (secs / 86_400) as i64;
    let rem = secs % 86_400;
    let hour = rem / 3600;
    let min = (rem % 3600) / 60;
    let sec = rem % 60;
    // Civil from days (Howard Hinnant's algorithm)
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = y + if m <= 2 { 1 } else { 0 };
    format!("{year:04}{m:02}{d:02}T{hour:02}{min:02}{sec:02}Z")
}

/// Standard IEEE 802.3 CRC-32 (used by AWS EventStream prelude & message CRCs).
pub fn crc32_ieee(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xffff_ffff;
    for &byte in data {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

/// Encode a single AWS EventStream binary frame with valid prelude & message CRCs.
pub fn encode_bedrock_eventstream_frame(event_type: &str, payload: &[u8]) -> Vec<u8> {
    // Header: ":event-type" (11 bytes) + type 7 (string) + len (2B BE) + value
    let mut headers = Vec::new();
    let name = b":event-type";
    headers.push(name.len() as u8);
    headers.extend_from_slice(name);
    headers.push(7u8); // string
    headers.extend_from_slice(&(event_type.len() as u16).to_be_bytes());
    headers.extend_from_slice(event_type.as_bytes());

    let total_len = (12 + headers.len() + payload.len() + 4) as u32;
    let headers_len = headers.len() as u32;
    let mut frame = Vec::with_capacity(total_len as usize);
    frame.extend_from_slice(&total_len.to_be_bytes());
    frame.extend_from_slice(&headers_len.to_be_bytes());
    let prelude_crc = crc32_ieee(&frame[..8]);
    frame.extend_from_slice(&prelude_crc.to_be_bytes());
    frame.extend_from_slice(&headers);
    frame.extend_from_slice(payload);
    let msg_crc = crc32_ieee(&frame);
    frame.extend_from_slice(&msg_crc.to_be_bytes());
    frame
}

/// Decode AWS binary EventStream frames from Amazon Bedrock `converse-stream`.
/// Verifies prelude & message IEEE CRC-32 when non-zero CRCs are present.
/// Returns `(events, remaining_bytes)` where each event is a parsed JSON payload.
pub fn parse_bedrock_eventstream(buffer: &[u8]) -> Result<(Vec<Value>, usize), Error> {
    let mut events = Vec::new();
    let mut offset = 0usize;
    while buffer.len().saturating_sub(offset) >= 16 {
        let total_len = u32::from_be_bytes([
            buffer[offset],
            buffer[offset + 1],
            buffer[offset + 2],
            buffer[offset + 3],
        ]) as usize;
        let headers_len = u32::from_be_bytes([
            buffer[offset + 4],
            buffer[offset + 5],
            buffer[offset + 6],
            buffer[offset + 7],
        ]) as usize;
        let prelude_crc = u32::from_be_bytes([
            buffer[offset + 8],
            buffer[offset + 9],
            buffer[offset + 10],
            buffer[offset + 11],
        ]);
        if !(16..=4 * 1024 * 1024).contains(&total_len) {
            return Err(Error::Protocol);
        }
        if prelude_crc != 0 && prelude_crc != crc32_ieee(&buffer[offset..offset + 8]) {
            return Err(Error::Protocol);
        }
        if buffer.len() - offset < total_len {
            break;
        }
        let msg_crc = u32::from_be_bytes([
            buffer[offset + total_len - 4],
            buffer[offset + total_len - 3],
            buffer[offset + total_len - 2],
            buffer[offset + total_len - 1],
        ]);
        if msg_crc != 0 && msg_crc != crc32_ieee(&buffer[offset..offset + total_len - 4]) {
            return Err(Error::Protocol);
        }
        // Prelude (12 bytes) + headers_len + payload + message CRC (4 bytes)
        let payload_start = offset + 12 + headers_len;
        let payload_end = offset + total_len - 4;
        if payload_start > payload_end {
            return Err(Error::Protocol);
        }
        let payload = &buffer[payload_start..payload_end];
        if !payload.is_empty() {
            let val: Value = serde_json::from_slice(payload).map_err(|_| Error::Protocol)?;
            events.push(val);
        }
        offset += total_len;
    }
    Ok((events, offset))
}

/// Incremental AWS Bedrock ConverseStream binary EventStream processor.
#[derive(Default)]
pub struct BedrockStreamDecoder {
    buffer: Vec<u8>,
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
    pub total_tokens: Option<u64>,
    pub cache_read_tokens: Option<u64>,
    pub cache_write_tokens: Option<u64>,
    pub stop_reason: Option<String>,
    pub active_tool: Option<(String, String, String)>, // (id, name, args_json)
    pub completed_tools: Vec<(String, String, String)>,
}

impl BedrockStreamDecoder {
    pub fn push(&mut self, chunk: &[u8], emit: &mut impl FnMut(&str)) -> Result<bool, Error> {
        if self.buffer.len().saturating_add(chunk.len()) > 8 * 1024 * 1024 {
            return Err(Error::Oversize);
        }
        self.buffer.extend_from_slice(chunk);
        let (events, consumed) = parse_bedrock_eventstream(&self.buffer)?;
        if consumed > 0 {
            self.buffer.drain(..consumed);
        }
        for ev in events {
            if !ev["message"].is_null() && ev["contentBlockDelta"].is_null() {
                return Err(Error::Provider);
            }
            if let Some(t) = ev
                .pointer("/contentBlockDelta/delta/text")
                .and_then(Value::as_str)
            {
                emit(t);
            }
            if let Some(start) = ev.pointer("/contentBlockStart/start/toolUse") {
                if let (Some(id), Some(name)) =
                    (start["toolUseId"].as_str(), start["name"].as_str())
                {
                    self.active_tool = Some((id.to_owned(), name.to_owned(), String::new()));
                }
            }
            if let Some(delta_args) = ev
                .pointer("/contentBlockDelta/delta/toolUse/input")
                .and_then(Value::as_str)
            {
                if let Some((_, _, ref mut args)) = self.active_tool {
                    if args.len().saturating_add(delta_args.len()) > 262_144 {
                        return Err(Error::Oversize);
                    }
                    args.push_str(delta_args);
                }
            }
            if !ev["contentBlockStop"].is_null() {
                if let Some(tool) = self.active_tool.take() {
                    self.completed_tools.push(tool);
                }
            }
            if let Some(u) = ev.pointer("/metadata/usage") {
                if !u.is_null() {
                    self.input_tokens = u["inputTokens"].as_u64().or(self.input_tokens);
                    self.output_tokens = u["outputTokens"].as_u64().or(self.output_tokens);
                    self.total_tokens = u["totalTokens"].as_u64().or(self.total_tokens);
                    self.cache_read_tokens = u["cacheReadInputTokens"]
                        .as_u64()
                        .or(self.cache_read_tokens);
                    self.cache_write_tokens = u["cacheWriteInputTokens"]
                        .as_u64()
                        .or(self.cache_write_tokens);
                }
            }
            if let Some(reason) = ev
                .pointer("/messageStop/stopReason")
                .and_then(Value::as_str)
            {
                self.stop_reason = Some(reason.to_owned());
                return match reason {
                    "end_turn" | "stop_sequence" => Ok(true),
                    "max_tokens" => Err(Error::Truncated),
                    "tool_use" => Ok(false),
                    "content_filtered" | "guardrail_intervened" => Err(Error::Provider),
                    _ => Ok(true),
                };
            }
        }
        Ok(false)
    }

    pub fn finish(&self) -> Result<(), Error> {
        if !self.buffer.is_empty() {
            return Err(Error::Protocol);
        }
        Ok(())
    }
}

/// Build an Amazon Bedrock Converse / ConverseStream request body.
pub fn bedrock_converse_payload(
    prompt: &str,
    history: &[(String, String)],
    max_tokens: u64,
) -> Value {
    let mut messages = Vec::with_capacity(history.len() + 1);
    for (role, text) in history {
        let mapped_role = if role == "assistant" {
            "assistant"
        } else {
            "user"
        };
        messages.push(json!({"role": mapped_role, "content": [{"text": text}]}));
    }
    messages.push(json!({"role": "user", "content": [{"text": prompt}]}));
    json!({
        "messages": messages,
        "inferenceConfig": {
            "maxTokens": max_tokens.max(1)
        }
    })
}

/// Resolve enterprise endpoint URLs for parameterized providers.
pub fn enterprise_url(
    provider: &str,
    model: &str,
    param1: &str,
    param2: &str,
) -> Result<(String, Format), Error> {
    let valid_seg = |s: &str| {
        !s.is_empty()
            && s.len() <= 128
            && s.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
            && !s.contains("..")
    };
    match provider {
        "amazon-bedrock" => {
            if !valid_seg(param1) {
                return Err(Error::Invalid);
            }
            Ok((
                format!(
                    "https://bedrock-runtime.{param1}.amazonaws.com/model/{model}/converse-stream"
                ),
                Format::Bedrock,
            ))
        }
        "amazon-bedrock-mantle" => {
            if !valid_seg(param1) {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://bedrock-mantle.{param1}.api.aws/v1/chat/completions"),
                Format::Chat,
            ))
        }
        "google-vertex" => {
            if !valid_seg(param1) || !valid_seg(param2) {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://{param2}-aiplatform.googleapis.com/v1/projects/{param1}/locations/{param2}/publishers/google/models/{model}:streamGenerateContent?alt=sse"),
                Format::Gemini,
            ))
        }
        "google-vertex-anthropic" => {
            if !valid_seg(param1) || !valid_seg(param2) {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://{param2}-aiplatform.googleapis.com/v1/projects/{param1}/locations/{param2}/publishers/anthropic/models/{model}:streamRawPredict"),
                Format::Claude,
            ))
        }
        "azure-openai" => {
            if !valid_seg(param1) || !valid_seg(param2) {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://{param1}.openai.azure.com/openai/deployments/{param2}/chat/completions?api-version=2024-10-21"),
                Format::Chat,
            ))
        }
        "azure-ai-foundry" => {
            if !valid_seg(param1) {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://{param1}.services.ai.azure.com/models/chat/completions?api-version=2024-05-01-preview"),
                Format::Chat,
            ))
        }
        "cloudflare-workers-ai" => {
            if !valid_seg(param1) {
                return Err(Error::Invalid);
            }
            Ok((
                format!(
                    "https://api.cloudflare.com/client/v4/accounts/{param1}/ai/v1/chat/completions"
                ),
                Format::Chat,
            ))
        }
        "cloudflare-ai-gateway" => {
            if !valid_seg(param1) || !valid_seg(param2) {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://gateway.ai.cloudflare.com/v1/{param1}/{param2}/compat/chat/completions"),
                Format::Chat,
            ))
        }
        "databricks" => {
            if !valid_seg(param1) || !param1.contains('.') {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://{param1}/serving-endpoints/chat/completions"),
                Format::Chat,
            ))
        }
        "github-copilot-enterprise" => {
            if !valid_seg(param1) || !param1.contains('.') {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://copilot-api.{param1}/chat/completions"),
                Format::Chat,
            ))
        }
        "sap-ai-core" => {
            if !valid_seg(param1) || !valid_seg(param2) {
                return Err(Error::Invalid);
            }
            Ok((
                format!("https://api.ai.prod.{param1}.aws.ml.hana.ondemand.com/v2/inference/deployments/{param2}/chat/completions"),
                Format::Chat,
            ))
        }
        _ => Err(Error::Invalid),
    }
}
