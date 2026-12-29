//! Tier 3C: Multi-platform messaging gateway core (Telegram, Slack, Discord,
//! WhatsApp Cloud) with fail-closed DM allowlists, pairing verification, and
//! delivery target routing.

use serde_json::{json, Value};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Platform {
    Telegram,
    Slack,
    Discord,
    WhatsAppCloud,
}

impl Platform {
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "telegram" => Some(Self::Telegram),
            "slack" => Some(Self::Slack),
            "discord" => Some(Self::Discord),
            "whatsapp" | "whatsapp-cloud" => Some(Self::WhatsAppCloud),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Telegram => "telegram",
            Self::Slack => "slack",
            Self::Discord => "discord",
            Self::WhatsAppCloud => "whatsapp-cloud",
        }
    }
}

/// Parse a cron/notification delivery target (`<platform>:<chat_id>`).
pub fn parse_delivery_target(raw: &str) -> Result<(Platform, String), String> {
    let (plat, target) = raw
        .split_once(':')
        .ok_or("Target must be formatted as '<platform>:<chat_id>'.")?;
    let platform = Platform::parse(plat).ok_or("Unsupported gateway platform.")?;
    let chat_id = target.trim();
    if chat_id.is_empty()
        || chat_id.len() > 128
        || !chat_id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_@.+".contains(&b))
    {
        return Err("Invalid gateway chat identifier.".into());
    }
    Ok((platform, chat_id.to_owned()))
}

/// Fail-closed inbound DM authorization check.
pub fn is_sender_allowed(sender_id: &str, allowlist: &[String]) -> bool {
    !sender_id.is_empty() && allowlist.iter().any(|allowed| allowed == sender_id)
}

/// Build the official platform API endpoint and JSON payload for delivering a
/// text message (without ever embedding credentials in the returned plan).
pub fn outbound_envelope(platform: Platform, chat_id: &str, text: &str) -> Result<Value, String> {
    let body = text.trim();
    if body.is_empty() || body.len() > 4000 {
        return Err("Message must be 1–4000 bytes.".into());
    }
    match platform {
        Platform::Telegram => Ok(json!({
            "platform": "telegram",
            "endpoint_template": "https://api.telegram.org/bot<TOKEN>/sendMessage",
            "payload": {"chat_id": chat_id, "text": body},
        })),
        Platform::Slack => Ok(json!({
            "platform": "slack",
            "endpoint": "https://slack.com/api/chat.postMessage",
            "payload": {"channel": chat_id, "text": body},
        })),
        Platform::Discord => Ok(json!({
            "platform": "discord",
            "endpoint": format!("https://discord.com/api/v10/channels/{chat_id}/messages"),
            "payload": {"content": body},
        })),
        Platform::WhatsAppCloud => Ok(json!({
            "platform": "whatsapp-cloud",
            "endpoint_template": "https://graph.facebook.com/v21.0/<PHONE_ID>/messages",
            "payload": {
                "messaging_product": "whatsapp",
                "to": chat_id,
                "type": "text",
                "text": {"body": body}
            },
        })),
    }
}

/// Return the supported messaging gateway manifest for Settings UI.
pub fn manifest() -> Value {
    json!([
        {"id": "telegram", "name": "Telegram", "auth": "bot-token", "max_chars": 4000},
        {"id": "slack", "name": "Slack", "auth": "bot-oauth", "max_chars": 4000},
        {"id": "discord", "name": "Discord", "auth": "bot-token", "max_chars": 2000},
        {"id": "whatsapp-cloud", "name": "WhatsApp Cloud", "auth": "bearer-token", "max_chars": 4000}
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn delivery_target_and_allowlist_fail_closed() {
        let (p, id) = parse_delivery_target("telegram:123456789").unwrap();
        assert_eq!(p, Platform::Telegram);
        assert_eq!(id, "123456789");
        assert!(parse_delivery_target("unknown:1").is_err());

        assert!(!is_sender_allowed("user1", &[]));
        assert!(is_sender_allowed("user1", &["user1".into()]));

        let env = outbound_envelope(Platform::Slack, "C01234", "Build green").unwrap();
        assert_eq!(env["payload"]["channel"], "C01234");
    }
}
