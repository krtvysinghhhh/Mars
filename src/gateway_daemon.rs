//! Live outbound messaging gateway dispatcher for Telegram, Slack, Discord,
//! and WhatsApp Cloud using Mars's SSRF-safe `PublicDns` HTTPS client.

use crate::gateway::{outbound_envelope, parse_delivery_target, Platform};
use crate::routing::PublicDns;
use serde_json::{json, Value};
use std::sync::Arc;
use std::time::Duration;

/// Send a single message through the official platform HTTPS API.
/// The bot token is never logged or returned in errors.
pub fn send_message(target: &str, token: &str, message: &str) -> Result<Value, String> {
    if token.trim().is_empty()
        || token.len() > 2048
        || !token.as_bytes().iter().all(u8::is_ascii_graphic)
    {
        return Err("Invalid gateway bot token.".into());
    }
    let (platform, chat_id) = parse_delivery_target(target)?;
    let env = outbound_envelope(platform, &chat_id, message)?;
    let payload = env["payload"].clone();
    let client = reqwest::Client::builder()
        .no_proxy()
        .dns_resolver(Arc::new(PublicDns))
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(8))
        .timeout(Duration::from_secs(15))
        .build()
        .map_err(|_| "Cannot create gateway HTTP client.")?;

    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "Cannot create gateway runtime.")?;

    rt.block_on(async move {
        let req = match platform {
            Platform::Telegram => client
                .post(format!("https://api.telegram.org/bot{token}/sendMessage"))
                .json(&payload),
            Platform::Slack => client
                .post("https://slack.com/api/chat.postMessage")
                .bearer_auth(token)
                .json(&payload),
            Platform::Discord => client
                .post(format!(
                    "https://discord.com/api/v10/channels/{chat_id}/messages"
                ))
                .header("Authorization", format!("Bot {token}"))
                .json(&payload),
            Platform::WhatsAppCloud => {
                let (phone_id, bearer) = token
                    .split_once(':')
                    .ok_or("WhatsApp Cloud token must be '<phone_id>:<bearer>'.")?;
                client
                    .post(format!(
                        "https://graph.facebook.com/v21.0/{phone_id}/messages"
                    ))
                    .bearer_auth(bearer)
                    .json(&payload)
            }
        };
        let resp = req
            .send()
            .await
            .map_err(|_| "Gateway network request failed.")?;
        let status = resp.status().as_u16();
        Ok(json!({
            "platform": platform.as_str(),
            "chat_id": chat_id,
            "http_status": status,
            "delivered": (200..300).contains(&status),
        }))
    })
}
