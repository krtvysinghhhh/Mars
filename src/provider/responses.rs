//! Explicit Responses API text adapter. No hosted conversation or tool state.
use super::{Error, Value};

pub(super) fn event(v: &Value, emit: &mut impl FnMut(&str)) -> Result<bool, Error> {
    let kind = v["type"].as_str().ok_or(Error::Protocol)?;
    match kind {
        "response.output_text.delta" => {
            emit(v["delta"].as_str().ok_or(Error::Protocol)?);
        }
        "response.completed" => {
            let response = &v["response"];
            if response["status"] != "completed" || !response["error"].is_null() {
                return Err(Error::Provider);
            }
            let items = response["output"].as_array().ok_or(Error::Protocol)?;
            for item in items {
                check_item(item)?;
            }
            return Ok(true);
        }
        "response.output_item.added" | "response.output_item.done" => check_item(&v["item"])?,
        "response.incomplete" => {
            return Err(
                match v["response"]["incomplete_details"]["reason"].as_str() {
                    Some("max_output_tokens") => Error::Truncated,
                    _ => Error::Provider,
                },
            );
        }
        "response.failed" | "response.refusal.delta" | "response.refusal.done" | "error" => {
            return Err(Error::Provider);
        }
        "response.function_call_arguments.delta" | "response.function_call_arguments.done" => {
            return Err(Error::ToolRequested);
        }
        // Lifecycle, reasoning, annotations and repeated full-text snapshots
        // never enter the visible transcript.
        _ if kind.starts_with("response.") => {}
        _ => return Err(Error::Protocol),
    }
    Ok(false)
}

fn check_item(item: &Value) -> Result<(), Error> {
    match item["type"].as_str() {
        Some("reasoning") => Ok(()),
        Some("message") => {
            if let Some(parts) = item["content"].as_array() {
                if parts.iter().any(|part| part["type"] == "refusal") {
                    return Err(Error::Provider);
                }
            }
            Ok(())
        }
        Some(_) => Err(Error::ToolRequested),
        None => Err(Error::Protocol),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::provider::{payload, Endpoint, Format, Parser};
    use serde_json::json;
    use std::sync::atomic::AtomicBool;

    #[test]
    fn request_is_stateless_and_uses_only_selected_history() {
        let ep = Endpoint::named("openai-responses", "test").unwrap();
        assert_eq!(ep.url, "https://api.openai.com/v1/responses");
        let history = [("one".into(), "two".into())];
        let (body, _) = payload(ep.format, "test", "three", &history, &[], None).unwrap();
        assert_eq!(body["store"], false);
        assert_eq!(body["stream"], true);
        assert_eq!(body["input"][1]["role"], "assistant");
        assert_eq!(body["input"][2]["content"], "three");
        assert!(body.get("previous_response_id").is_none());
        assert!(body.get("tools").is_none());
    }

    #[test]
    fn fragmented_events_meter_once_and_never_repeat_snapshots() {
        let mut parser = Parser::default();
        let cancel = AtomicBool::new(false);
        let mut text = String::new();
        let mut done = false;
        for event in [
            json!({"type":"response.created"}),
            json!({"type":"response.reasoning_summary_text.delta","delta":"private"}),
            json!({"type":"response.output_text.delta","delta":"hello 🌙"}),
            json!({"type":"response.output_text.done","text":"hello 🌙"}),
            json!({"type":"response.completed","response":{
                "status":"completed","output":[{"type":"message"}],
                "usage":{"input_tokens":6,"output_tokens":4,"total_tokens":10,
                         "input_tokens_details":{"cached_tokens":3}}
            }}),
        ] {
            let line = format!("data: {event}\n\n");
            for byte in line.as_bytes().chunks(1) {
                assert!(!done);
                let mut collect = |s: &str| text.push_str(s);
                done = parser
                    .push(byte, Format::Responses, &cancel, &mut collect)
                    .unwrap();
            }
        }
        assert!(done);
        assert_eq!(text, "hello 🌙");
        assert_eq!(parser.usage.total, Some(10));
        assert_eq!(parser.usage.cache_read, Some(3));
    }

    #[test]
    fn incomplete_tool_and_refusal_are_never_successful() {
        let mut emit = |_: &str| panic!("unexpected output");
        let partial = json!({"type":"response.incomplete","response":{
            "incomplete_details":{"reason":"max_output_tokens"}
        }});
        assert_eq!(event(&partial, &mut emit), Err(Error::Truncated));
        let tool = json!({"type":"response.output_item.added","item":{"type":"function_call"}});
        assert_eq!(event(&tool, &mut emit), Err(Error::ToolRequested));
        for typ in ["response.failed", "error", "response.refusal.delta"] {
            let failure = json!({"type":typ,"delta":"private"});
            assert_eq!(event(&failure, &mut emit), Err(Error::Provider));
        }
    }
}
