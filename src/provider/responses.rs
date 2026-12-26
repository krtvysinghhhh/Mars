//! Explicit Responses API adapter. No hosted conversation or provider tools.
use super::{Error, ToolBucket, Value};

pub(super) fn event(
    v: &Value,
    emit: &mut impl FnMut(&str),
    tools: &mut ToolBucket,
    allow_tools: bool,
) -> Result<bool, Error> {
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
                check_item(item, tools, allow_tools, true)?;
            }
            return Ok(true);
        }
        "response.output_item.added" | "response.output_item.done" => {
            check_item(
                &v["item"],
                tools,
                allow_tools,
                kind == "response.output_item.done",
            )?;
        }
        "response.function_call_arguments.delta" => {
            if !allow_tools {
                return Err(Error::ToolRequested);
            }
            let item_id = v["item_id"].as_str().ok_or(Error::Protocol)?;
            let delta = v["delta"].as_str().ok_or(Error::Protocol)?;
            let slot = tools.responses_slot(item_id)?;
            if slot.arguments.len() + delta.len() > crate::tools::MAX_TOOL_ARGUMENT_BYTES {
                return Err(Error::Oversize);
            }
            slot.arguments.push_str(delta);
        }
        "response.function_call_arguments.done" => {
            if !allow_tools {
                return Err(Error::ToolRequested);
            }
            let item_id = v["item_id"].as_str().ok_or(Error::Protocol)?;
            if let Some(arguments) = v["arguments"].as_str().filter(|text| !text.is_empty()) {
                if arguments.len() > crate::tools::MAX_TOOL_ARGUMENT_BYTES {
                    return Err(Error::Oversize);
                }
                let slot = tools.responses_slot(item_id)?;
                slot.arguments = arguments.to_owned();
            }
        }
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
        // Lifecycle, reasoning, annotations and repeated full-text snapshots
        // never enter the visible transcript.
        _ if kind.starts_with("response.") => {}
        _ => return Err(Error::Protocol),
    }
    Ok(false)
}

fn check_item(
    item: &Value,
    tools: &mut ToolBucket,
    allow_tools: bool,
    done: bool,
) -> Result<(), Error> {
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
        Some("function_call") => {
            if !allow_tools {
                return Err(Error::ToolRequested);
            }
            let key = item["id"].as_str().ok_or(Error::Protocol)?;
            tools.responses_item(
                key,
                item["call_id"].as_str(),
                item["name"].as_str(),
                item["arguments"].as_str(),
                done,
            )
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
        assert_eq!(
            event(&partial, &mut emit, &mut ToolBucket::default(), false),
            Err(Error::Truncated)
        );
        let tool = json!({"type":"response.output_item.added","item":{"type":"function_call"}});
        assert_eq!(
            event(&tool, &mut emit, &mut ToolBucket::default(), false),
            Err(Error::ToolRequested)
        );
        for typ in ["response.failed", "error", "response.refusal.delta"] {
            let failure = json!({"type":typ,"delta":"private"});
            assert_eq!(
                event(&failure, &mut emit, &mut ToolBucket::default(), false),
                Err(Error::Provider)
            );
        }
    }

    #[test]
    fn streamed_function_call_arguments_are_assembled_once() {
        let mut parser = Parser::tooled();
        let cancel = AtomicBool::new(false);
        let mut text = String::new();
        let mut done = false;
        for event in [
            json!({"type":"response.output_item.added","item":{
                "type":"function_call","id":"fc_1","call_id":"call_1",
                "name":"read_file","arguments":""}}),
            json!({"type":"response.function_call_arguments.delta","item_id":"fc_1","delta":"{\"path\":"}),
            json!({"type":"response.function_call_arguments.delta","item_id":"fc_1","delta":"\"a.txt\"}"}),
            json!({"type":"response.output_item.done","item":{
                "type":"function_call","id":"fc_1","call_id":"call_1",
                "name":"read_file","arguments":"{\"path\":\"a.txt\"}"}}),
            json!({"type":"response.completed","response":{
                "status":"completed","output":[{"type":"function_call","id":"fc_1",
                "call_id":"call_1","name":"read_file","arguments":"{\"path\":\"a.txt\"}"}]}}),
        ] {
            let line = format!("data: {event}\n\n");
            for byte in line.as_bytes() {
                let mut collect = |s: &str| text.push_str(s);
                done = parser
                    .push(
                        std::slice::from_ref(byte),
                        Format::Responses,
                        &cancel,
                        &mut collect,
                    )
                    .unwrap()
                    || done;
            }
        }
        assert!(done && text.is_empty());
        let calls = parser.tools.take().unwrap();
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].id, "call_1");
        assert_eq!(calls[0].name, "read_file");
        assert_eq!(calls[0].arguments, "{\"path\":\"a.txt\"}");
    }
}
