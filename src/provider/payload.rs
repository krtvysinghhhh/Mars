//! Request payload construction, prompt-cache marking, media reservation, and history formatting.

use super::*;

pub(super) fn media_reserve(
    format: Format,
    media: &[ImageInput],
    limits: Option<&Limits>,
) -> Result<u64, Error> {
    let mut total = 0usize;
    let mut tokens = 0u64;
    if media.len() > 4 {
        return Err(Error::Oversize);
    }
    for part in media {
        total = total.saturating_add(part.data.len());
        if part.data.is_empty() || part.data.len() > MAX_IMAGE_BYTES || total > MAX_IMAGE_TOTAL {
            return Err(Error::Oversize);
        }
        if part.mime == "application/pdf" {
            if format != Format::Claude
                || limits.is_none_or(|l| l.pdf != Some(true) || l.input.or(l.context).is_none())
            {
                return Err(Error::UnsupportedDocument);
            }
            if crate::image::sniff(&part.data) != Some(part.mime) {
                return Err(Error::Invalid);
            }
            tokens += 32768;
        } else {
            if !limits.is_some_and(Limits::permits_image)
                || crate::image::code_from_mime(part.mime).is_none()
            {
                return Err(Error::UnsupportedImage);
            }
            tokens += match format {
                Format::Claude => 4096,
                Format::Gemini => 8192,
                _ => 8192,
            };
        }
    }
    Ok(tokens)
}

// When enabled, include at most one short extract of a relevant older
// exchange. Never change roles or replace a recent pair to make it fit.
pub(super) fn extract(history: &[(String, String)], prompt: &str) -> Option<(String, String)> {
    let words: Vec<_> = prompt
        .split_whitespace()
        .filter(|s| s.len() >= 4 && s.len() <= 64)
        .take(12)
        .map(str::to_ascii_lowercase)
        .collect();
    let pair = history.iter().rev().find(|(question, _)| {
        let lower = question.to_ascii_lowercase();
        words.iter().any(|w| lower.contains(w))
    })?;
    let excerpt = |text: &str| {
        format!(
            "[Earlier excerpt] {}",
            text.chars().take(96).collect::<String>()
        )
    };
    Some((excerpt(&pair.0), excerpt(&pair.1)))
}

/// Attach ephemeral prompt cache breakpoints (max 4, Anthropic & OpenRouter Claude).
/// Skips one-shot requests with no history and no tools to avoid paying cache-write
/// overhead with zero chance of a subsequent cache hit.
pub(super) fn apply_prompt_cache(
    body: &mut Value,
    format: Format,
    url: &str,
    model: &str,
    multi_turn: bool,
) {
    let is_openrouter_claude = url == "https://openrouter.ai/api/v1/chat/completions"
        && model.to_ascii_lowercase().starts_with("anthropic/");
    if format != Format::Claude && !is_openrouter_claude {
        return;
    }
    let has_tools = body["tools"].as_array().is_some_and(|t| !t.is_empty());
    if !multi_turn && !has_tools {
        return;
    }
    let marker = json!({"type": "ephemeral"});
    let mut placed = 0usize;
    if let Some(tools) = body.get_mut("tools").and_then(Value::as_array_mut) {
        if let Some(last_tool) = tools.last_mut().and_then(Value::as_object_mut) {
            last_tool.insert("cache_control".into(), marker.clone());
            placed += 1;
        }
    }
    if let Some(messages) = body.get_mut("messages").and_then(Value::as_array_mut) {
        // Place breakpoints on up to the last two non-final messages so stable
        // conversation history prefixes stay cached across turns.
        let len = messages.len();
        let candidates: Vec<usize> = if len >= 3 {
            vec![len - 2, len - 3]
        } else if len == 2 {
            vec![0]
        } else {
            vec![]
        };
        for idx in candidates {
            if placed >= 4 {
                break;
            }
            if mark_message_cacheable(&mut messages[idx], &marker) {
                placed += 1;
            }
        }
    }
}

pub(super) fn mark_message_cacheable(message: &mut Value, marker: &Value) -> bool {
    let Some(content) = message.get_mut("content") else {
        return false;
    };
    match content {
        Value::String(text) if !text.is_empty() => {
            let owned = std::mem::take(text);
            *content = json!([{"type": "text", "text": owned, "cache_control": marker}]);
            true
        }
        Value::Array(blocks) => {
            if let Some(last) = blocks.last_mut().and_then(Value::as_object_mut) {
                last.insert("cache_control".into(), marker.clone());
                true
            } else {
                false
            }
        }
        _ => false,
    }
}

pub(super) fn payload(
    format: Format,
    model: &str,
    prompt: &str,
    history: &[(String, String)],
    images: &[ImageInput],
    limits: Option<&Limits>,
) -> Result<(Value, Option<Plan>), Error> {
    if prompt.len() > 262144 || images.len() > 4 {
        return Err(Error::Oversize);
    }
    if limits.is_some_and(|l| !l.supports_text(false)) {
        return Err(Error::UnsupportedModality);
    }
    let media = media_reserve(format, images, limits)?;
    let (mut selected, mut plan) = plan_with_media(history, prompt.len(), 0, media, limits)
        .map_err(|_| Error::ContextOverflow)?;
    let summary;
    if plan.dropped_pairs > 0 && limits.is_some_and(|l| l.summarize == Some(true)) {
        summary = extract(&history[..plan.dropped_pairs], prompt);
        if let Some(ref pair) = summary {
            let extra = pair.0.len() + pair.1.len();
            let role_cost = if limits.is_some_and(|l| l.margin.is_some()) {
                24
            } else {
                0
            };
            let result =
                plan_with_media(history, prompt.len() + extra + role_cost, 0, media, limits);
            if let Ok((_, mut adjusted)) = result {
                if adjusted.history_pairs == selected.len()
                    && selected.len() < crate::context::MAX_HISTORY_PAIRS
                    && adjusted.history_bytes + extra <= crate::context::MAX_HISTORY_BYTES
                {
                    adjusted.summary_pairs = 1;
                    adjusted.input_bytes -= role_cost;
                    adjusted.input_tokens_estimate =
                        crate::context::estimate_tokens(adjusted.input_bytes);
                    adjusted.history_bytes += extra;
                    selected.insert(0, pair);
                    plan = adjusted;
                }
            }
        }
    }
    let mut messages = Vec::new();
    let message = |reply: bool, text: &str| match format {
        Format::Gemini => json!({"role":if reply{"model"}else{"user"},"parts":[{"text":text}]}),
        Format::Bedrock => {
            json!({"role":if reply{"assistant"}else{"user"},"content":[{"text":text}]})
        }
        _ => json!({"role":if reply{"assistant"}else{"user"},"content":text}),
    };
    for (user, assistant) in selected {
        messages.push(message(false, user));
        messages.push(message(true, assistant));
    }
    if images.is_empty() {
        messages.push(message(false, prompt));
    } else {
        // Move each base64 string into its final JSON slot. Serializing a
        // collection through json! here would clone the entire media payload.
        let mut parts = Vec::with_capacity(images.len() + 1);
        match format {
            Format::Chat => parts.push(json!({"type":"text","text":prompt})),
            Format::Responses => parts.push(json!({"type":"input_text","text":prompt})),
            _ => {}
        }
        for image in images {
            let mime = image.mime;
            let mut part = match format {
                Format::Chat => json!({"type":"image_url","image_url":{}}),
                Format::Responses => json!({"type":"input_image"}),
                Format::Claude => {
                    json!({"type":if mime=="application/pdf" {"document"}else{"image"},"source":{"type":"base64","media_type":mime}})
                }
                Format::Gemini => json!({"inline_data":{"mime_type":mime}}),
                Format::Bedrock => {
                    let fmt = mime.strip_prefix("image/").unwrap_or("png");
                    json!({"image":{"format":fmt,"source":{}}})
                }
            };
            let data = encode(&image.data);
            match format {
                Format::Chat => {
                    part["image_url"]["url"] = Value::String(format!("data:{mime};base64,{data}"))
                }
                Format::Responses => {
                    part["image_url"] = Value::String(format!("data:{mime};base64,{data}"))
                }
                Format::Claude => part["source"]["data"] = Value::String(data),
                Format::Gemini => part["inline_data"]["data"] = Value::String(data),
                Format::Bedrock => part["image"]["source"]["bytes"] = Value::String(data),
            }
            parts.push(part);
        }
        match format {
            Format::Claude => parts.push(json!({"type":"text","text":prompt})),
            Format::Gemini | Format::Bedrock => parts.push(json!({"text":prompt})),
            _ => {}
        }
        let mut last = json!({"role":"user"});
        last[if format == Format::Gemini {
            "parts"
        } else {
            "content"
        }] = Value::Array(parts);
        messages.push(last);
    }
    let output = limits.and_then(|v| v.output.or_else(|| v.margin.map(|_| v.output_reserve())));
    let mut body = match format {
        Format::Gemini | Format::Bedrock => json!({}),
        Format::Responses => json!({"model":model,"stream":true,"store":false}),
        _ => json!({"model":model,"stream":true}),
    };
    let field = match format {
        Format::Gemini => "contents",
        Format::Responses => "input",
        _ => "messages",
    };
    body[field] = Value::Array(messages);
    if format == Format::Claude {
        body["max_tokens"] = json!(limits.map(Limits::output_reserve).unwrap_or(2048));
    } else if format == Format::Bedrock {
        let cap = output.unwrap_or(2048);
        body["inferenceConfig"] = json!({"maxTokens": cap});
    } else if let Some(limit) = output {
        match format {
            Format::Responses => body["max_output_tokens"] = json!(limit),
            Format::Gemini => body["generationConfig"] = json!({"maxOutputTokens":limit}),
            _ => body["max_tokens"] = json!(limit),
        }
    }
    Ok((body, limits.map(|_| plan)))
}

pub(super) fn call_arguments(call: &ToolCall) -> String {
    if call.arguments.trim().is_empty() {
        "{}".into()
    } else {
        call.arguments.clone()
    }
}

pub(super) fn parsed_arguments(call: &ToolCall) -> Value {
    serde_json::from_str(&call_arguments(call))
        .ok()
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({}))
}

pub(crate) fn transcript_bytes(messages: &[TurnMessage]) -> usize {
    let mut total = 0usize;
    for message in messages {
        match message {
            TurnMessage::User(text) => total = total.saturating_add(text.len()),
            TurnMessage::Assistant { text, calls } => {
                total = total.saturating_add(text.len());
                for call in calls {
                    total = total
                        .saturating_add(call.id.len() + call.name.len() + call.arguments.len());
                }
            }
            TurnMessage::ToolResults(results) => {
                for result in results {
                    total = total.saturating_add(
                        result.call_id.len() + result.name.len() + result.content.len() + 16,
                    );
                }
            }
        }
    }
    total
}

/// Build an explicit, stateless tool-enabled request. Tool schemas and the
/// current tool transcript both count against the advertised context budget.
pub(super) fn payload_agent(
    format: Format,
    model: &str,
    messages: &[TurnMessage],
    history: &[(String, String)],
    tools: &[ToolDefinition],
    limits: Option<&Limits>,
) -> Result<(Value, Option<Plan>), Error> {
    if messages.is_empty() || messages.len() > 64 {
        return Err(Error::Invalid);
    }
    if tools.is_empty() || tools.len() > 32 || limits.is_none_or(|value| value.tools != Some(true))
    {
        return Err(Error::UnsupportedTools);
    }
    let mut seen = std::collections::BTreeSet::new();
    for tool in tools {
        if !tool.validate() || !seen.insert(tool.name.as_str()) {
            return Err(Error::Invalid);
        }
    }
    for message in messages {
        match message {
            TurnMessage::User(text) => {
                if text.len() > 262144 {
                    return Err(Error::Oversize);
                }
            }
            TurnMessage::Assistant { text, calls } => {
                if text.len() > 262144 || calls.len() > tools::MAX_TOOL_CALLS_PER_STEP {
                    return Err(Error::Oversize);
                }
                for call in calls {
                    call.validate().map_err(|_| Error::Invalid)?;
                }
            }
            TurnMessage::ToolResults(results) => {
                if results.len() > tools::MAX_TOOL_CALLS_PER_STEP {
                    return Err(Error::Oversize);
                }
                for result in results {
                    if result.content.len() > tools::MAX_TOOL_RESULT_BYTES + 64 {
                        return Err(Error::Oversize);
                    }
                }
            }
        }
    }
    let schema_bytes = ToolDefinition::schema_bytes_all(tools);
    let transcript = transcript_bytes(messages);
    let (selected, plan) = plan_history(history, transcript, schema_bytes, limits)
        .map_err(|_| Error::ContextOverflow)?;
    let items = match format {
        Format::Chat => {
            let mut items = chat_history(selected);
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":text}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        if calls.is_empty() {
                            items.push(json!({"role":"assistant","content":text}));
                        } else {
                            let calls: Vec<Value> = calls
                                .iter()
                                .map(|call| {
                                    json!({
                                        "id": call.id,
                                        "type": "function",
                                        "function": {
                                            "name": call.name,
                                            "arguments": call_arguments(call)
                                        }
                                    })
                                })
                                .collect();
                            let content = if text.is_empty() {
                                Value::Null
                            } else {
                                json!(text)
                            };
                            let mut msg = json!({
                                "role": "assistant",
                                "content": content,
                                "tool_calls": calls
                            });
                            let lower_model = model.to_ascii_lowercase();
                            if lower_model.contains("deepseek-reasoner")
                                || lower_model.contains("deepseek-r1")
                                || lower_model.contains("kimi-k")
                                || lower_model.contains("mimo")
                            {
                                msg["reasoning_content"] = json!(" ");
                            }
                            items.push(msg);
                        }
                    }
                    TurnMessage::ToolResults(results) => {
                        for result in results {
                            items.push(json!({
                                "role": "tool",
                                "tool_call_id": result.call_id,
                                "content": result.content
                            }));
                        }
                    }
                }
            }
            items
        }
        Format::Claude => {
            let mut items = chat_history(selected);
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":text}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        if calls.is_empty() {
                            items.push(json!({"role":"assistant","content":text}));
                        } else {
                            let mut blocks = Vec::new();
                            if !text.is_empty() {
                                blocks.push(json!({"type":"text","text":text}));
                            }
                            for call in calls {
                                blocks.push(json!({
                                    "type": "tool_use",
                                    "id": call.id,
                                    "name": call.name,
                                    "input": parsed_arguments(call)
                                }));
                            }
                            items.push(json!({"role":"assistant","content":blocks}));
                        }
                    }
                    TurnMessage::ToolResults(results) => {
                        let blocks: Vec<Value> = results
                            .iter()
                            .map(|result| {
                                let mut block = json!({
                                    "type": "tool_result",
                                    "tool_use_id": result.call_id,
                                    "content": result.content
                                });
                                if result.is_error {
                                    block["is_error"] = json!(true);
                                }
                                block
                            })
                            .collect();
                        items.push(json!({"role":"user","content":blocks}));
                    }
                }
            }
            items
        }
        Format::Gemini => {
            let mut items: Vec<Value> = selected
                .iter()
                .flat_map(|(user, assistant)| {
                    [
                        json!({"role":"user","parts":[{"text":user}]}),
                        json!({"role":"model","parts":[{"text":assistant}]}),
                    ]
                })
                .collect();
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","parts":[{"text":text}]}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        let mut parts = Vec::new();
                        if !text.is_empty() {
                            parts.push(json!({"text":text}));
                        }
                        for call in calls {
                            parts.push(json!({
                                "functionCall": {
                                    "name": call.name,
                                    "args": parsed_arguments(call)
                                }
                            }));
                        }
                        items.push(json!({"role":"model","parts":parts}));
                    }
                    TurnMessage::ToolResults(results) => {
                        let parts: Vec<Value> = results
                            .iter()
                            .map(|result| {
                                let mut response = serde_json::Map::new();
                                response.insert("content".into(), json!(result.content));
                                if result.is_error {
                                    response.insert("is_error".into(), json!(true));
                                }
                                json!({
                                    "functionResponse": {
                                        "name": result.name,
                                        "response": Value::Object(response)
                                    }
                                })
                            })
                            .collect();
                        items.push(json!({"role":"user","parts":parts}));
                    }
                }
            }
            items
        }
        Format::Bedrock => {
            let mut items: Vec<Value> = selected
                .iter()
                .flat_map(|(user, assistant)| {
                    [
                        json!({"role":"user","content":[{"text":user}]}),
                        json!({"role":"assistant","content":[{"text":assistant}]}),
                    ]
                })
                .collect();
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":[{"text":text}]}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        let mut parts = Vec::new();
                        if !text.is_empty() {
                            parts.push(json!({"text":text}));
                        }
                        for call in calls {
                            parts.push(json!({
                                "toolUse": {
                                    "toolUseId": call.id,
                                    "name": call.name,
                                    "input": parsed_arguments(call)
                                }
                            }));
                        }
                        items.push(json!({"role":"assistant","content":parts}));
                    }
                    TurnMessage::ToolResults(results) => {
                        let parts: Vec<Value> = results
                            .iter()
                            .map(|result| {
                                json!({
                                    "toolResult": {
                                        "toolUseId": result.call_id,
                                        "content": [{"text": result.content}]
                                    }
                                })
                            })
                            .collect();
                        items.push(json!({"role":"user","content":parts}));
                    }
                }
            }
            items
        }
        Format::Responses => {
            let mut items: Vec<Value> = Vec::new();
            for (user, assistant) in selected {
                items.push(json!({"role":"user","content":user}));
                items.push(json!({"role":"assistant","content":assistant}));
            }
            for message in messages {
                match message {
                    TurnMessage::User(text) => {
                        items.push(json!({"role":"user","content":text}));
                    }
                    TurnMessage::Assistant { text, calls } => {
                        if !text.is_empty() {
                            items.push(json!({"role":"assistant","content":text}));
                        }
                        for call in calls {
                            items.push(json!({
                                "type": "function_call",
                                "call_id": call.id,
                                "name": call.name,
                                "arguments": call_arguments(call)
                            }));
                        }
                    }
                    TurnMessage::ToolResults(results) => {
                        for result in results {
                            items.push(json!({
                                "type": "function_call_output",
                                "call_id": result.call_id,
                                "output": result.content
                            }));
                        }
                    }
                }
            }
            items
        }
    };
    let output = limits.and_then(|value| {
        value
            .output
            .or_else(|| value.margin.map(|_| value.output_reserve()))
    });
    let body = match format {
        Format::Chat => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "type": "function",
                        "function": {
                            "name": tool.name,
                            "description": tool.description,
                            "parameters": tool.parameters
                        }
                    })
                })
                .collect();
            let mut body = json!({
                "model": model,
                "stream": true,
                "messages": items,
                "tools": tools
            });
            if let Some(limit) = output {
                body["max_tokens"] = json!(limit);
            }
            body
        }
        Format::Claude => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "name": tool.name,
                        "description": tool.description,
                        "input_schema": tool.parameters
                    })
                })
                .collect();
            let claude_output = limits.map(Limits::output_reserve).unwrap_or(2048);
            json!({
                "model": model,
                "stream": true,
                "messages": items,
                "max_tokens": claude_output,
                "tools": tools
            })
        }
        Format::Gemini => {
            let declarations: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parameters
                    })
                })
                .collect();
            let mut body = json!({
                "contents": items,
                "tools": [{"functionDeclarations": declarations}]
            });
            if let Some(limit) = output {
                body["generationConfig"] = json!({"maxOutputTokens": limit});
            }
            body
        }
        Format::Bedrock => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "toolSpec": {
                            "name": tool.name,
                            "description": tool.description,
                            "inputSchema": {"json": tool.parameters}
                        }
                    })
                })
                .collect();
            let mut body = json!({
                "messages": items,
                "toolConfig": {"tools": tools}
            });
            if let Some(limit) = output {
                body["inferenceConfig"] = json!({"maxTokens": limit});
            }
            body
        }
        Format::Responses => {
            let tools: Vec<Value> = tools
                .iter()
                .map(|tool| {
                    json!({
                        "type": "function",
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parameters
                    })
                })
                .collect();
            let mut body = json!({
                "model": model,
                "stream": true,
                "store": false,
                "input": items,
                "tools": tools
            });
            if let Some(limit) = output {
                body["max_output_tokens"] = json!(limit);
            }
            body
        }
    };
    Ok((body, limits.map(|_| plan)))
}

pub(super) fn chat_history(selected: Vec<&(String, String)>) -> Vec<Value> {
    let mut items = Vec::with_capacity(selected.len() * 2);
    for (user, assistant) in selected {
        items.push(json!({"role":"user","content":user}));
        items.push(json!({"role":"assistant","content":assistant}));
    }
    items
}
