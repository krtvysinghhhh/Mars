//! Bounded non-streaming text completion. No tools or implicit retries.
use super::{
    cancelled, checked, client, network, payload, Content, Endpoint, Error, Format, Value, LIMIT,
};
use std::sync::atomic::{AtomicBool, Ordering};

impl Endpoint {
    pub fn complete(
        &self,
        model: &str,
        key: &str,
        content: Content<'_>,
        cancel: &AtomicBool,
    ) -> Result<String, Error> {
        if cancel.load(Ordering::Acquire) {
            return Err(Error::Cancelled);
        }
        let _permit = LIMIT.try_acquire().map_err(|_| Error::Busy)?;
        let (mut body, _) = payload(
            self.format,
            model,
            content.prompt,
            content.history,
            content.images,
            self.limits.as_ref(),
        )?;
        self.configure(&mut body, false, model, !content.history.is_empty());
        let url = self
            .url
            .replace(":streamGenerateContent?alt=sse", ":generateContent")
            .replace("/converse-stream", "/converse");
        let request = if self.format == Format::Bedrock {
            let bytes = serde_json::to_vec(&body).map_err(|_| Error::Invalid)?;
            let ep = self.clone_for_url(url);
            ep.sign_bedrock_request(client()?.post(&ep.url), key, &bytes)?
                .body(bytes)
        } else {
            self.authenticate(client()?.post(url), key)?.json(&body)
        };
        drop(body);
        Self::runtime()?.block_on(async {
            let transfer = async {
                let mut response = checked(request.send().await.map_err(network)?).await?;
                let mut data = Vec::new();
                while let Some(chunk) = response.chunk().await.map_err(network)? {
                    if chunk.len() > 2_097_152 - data.len() {
                        return Err(Error::Oversize);
                    }
                    data.extend_from_slice(&chunk);
                }
                let parsed = serde_json::from_slice(&data).map_err(|_| Error::Protocol)?;
                text(self.format, &parsed)
            };
            tokio::select! {
                biased;
                _=cancelled(cancel)=>Err(Error::Cancelled),
                r=transfer=>r
            }
        })
    }
}

fn text(format: Format, body: &Value) -> Result<String, Error> {
    if !body["error"].is_null() {
        return Err(super::provider_error(&body["error"]));
    }
    let mut output = String::new();
    let mut append = |value: &Value| -> Result<(), Error> {
        let part = value.as_str().ok_or(Error::Protocol)?;
        if part.len() > 262144 - output.len() {
            return Err(Error::Oversize);
        }
        output.push_str(part);
        Ok(())
    };
    let end = |reason: &Value, allowed: &[&str]| match reason.as_str() {
        Some(s) if allowed.contains(&s) => Ok(()),
        Some(
            "length" | "max_tokens" | "MAX_TOKENS" | "incomplete" | "model_context_window_exceeded",
        ) => Err(Error::Truncated),
        Some("tool_calls" | "function_call" | "tool_use") => Err(Error::ToolRequested),
        Some(_) => Err(Error::Provider),
        None => Err(Error::Protocol),
    };
    match format {
        Format::Chat => {
            let choice = &body["choices"][0];
            end(&choice["finish_reason"], &["stop"])?;
            let message = &choice["message"];
            if !message["function_call"].is_null() || !message["tool_calls"].is_null() {
                return Err(Error::ToolRequested);
            }
            if !message["refusal"].is_null() {
                return Err(Error::Provider);
            }
            append(&message["content"])?;
        }
        Format::Claude => {
            end(&body["stop_reason"], &["end_turn", "stop_sequence"])?;
            for part in body["content"].as_array().ok_or(Error::Protocol)? {
                match part["type"].as_str() {
                    Some("text") => append(&part["text"])?,
                    Some("thinking" | "redacted_thinking") => (),
                    _ => return Err(Error::ToolRequested),
                }
            }
        }
        Format::Gemini => {
            let choice = &body["candidates"][0];
            end(&choice["finishReason"], &["STOP"])?;
            for part in choice["content"]["parts"]
                .as_array()
                .ok_or(Error::Protocol)?
            {
                if ["functionCall", "executableCode", "codeExecutionResult"]
                    .iter()
                    .any(|k| !part[*k].is_null())
                {
                    return Err(Error::ToolRequested);
                }
                if part["thought"] != true {
                    append(&part["text"])?;
                }
            }
        }
        Format::Bedrock => {
            end(
                body.pointer("/stopReason").unwrap_or(&Value::Null),
                &["end_turn", "stop_sequence"],
            )?;
            for part in body
                .pointer("/output/message/content")
                .and_then(Value::as_array)
                .ok_or(Error::Protocol)?
            {
                if !part["toolUse"].is_null() {
                    return Err(Error::ToolRequested);
                }
                if !part["text"].is_null() {
                    append(&part["text"])?;
                }
            }
        }
        Format::Responses => {
            end(&body["status"], &["completed"])?;
            for item in body["output"].as_array().ok_or(Error::Protocol)? {
                match item["type"].as_str() {
                    Some("reasoning") => continue,
                    Some("message") if item["role"] == "assistant" => (),
                    _ => return Err(Error::ToolRequested),
                }
                for part in item["content"].as_array().ok_or(Error::Protocol)? {
                    if part["type"] != "output_text" {
                        return Err(Error::Provider);
                    }
                    append(&part["text"])?;
                }
            }
        }
    }
    if output.trim().is_empty() {
        return Err(Error::Empty);
    }
    Ok(output)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn standard_text_requires_completed_results_and_suppresses_reasoning() {
        for (format, body) in [
            (
                Format::Chat,
                json!({"choices":[{"finish_reason":"stop","message":{"content":"yes"}}]}),
            ),
            (
                Format::Gemini,
                json!({"candidates":[{"finishReason":"STOP","content":{"parts":[{"thought":true,"text":"hidden"},{"text":"yes"}]}}]}),
            ),
            (
                Format::Claude,
                json!({"stop_reason":"end_turn","content":[{"type":"thinking"},{"type":"text","text":"yes"}]}),
            ),
            (
                Format::Responses,
                json!({"status":"completed","output":[{"type":"reasoning"},{"role":"assistant","type":"message","content":[{"type":"output_text","text":"yes"}]}]}),
            ),
        ] {
            assert_eq!(text(format, &body).unwrap(), "yes");
            assert_eq!(text(format, &json!({})), Err(Error::Protocol));
            assert_eq!(
                text(format, &json!({"error":{"message":"secret"}})),
                Err(Error::Provider)
            );
        }
        assert_eq!(
            text(
                Format::Chat,
                &json!({"choices":[{"finish_reason":"stop","message":{"content":"x","tool_calls":[{}]}}]})
            ),
            Err(Error::ToolRequested)
        );
        assert_eq!(
            text(Format::Responses, &json!({"status":"incomplete"})),
            Err(Error::Truncated)
        );
        assert_eq!(
            text(Format::Claude, &json!({"stop_reason":"tool_use"})),
            Err(Error::ToolRequested)
        );
    }

    #[test]
    fn openai_budget_is_route_specific_and_standard_has_no_stream_options() {
        for (id, field) in [
            ("openai", "max_completion_tokens"),
            ("groq", "max_tokens"),
            ("perplexity-orchestrator", "max_tokens"),
        ] {
            let mut body = json!({"max_tokens":16,"stream":true});
            let ep = Endpoint::named(id, "a").unwrap();
            ep.configure(&mut body, false, "a", false);
            assert_eq!(body[field], 16);
            assert_eq!(body["stream"], false);
            assert!(body.get("stream_options").is_none());
            assert_eq!(body.get("max_tokens").is_none(), id == "openai");
        }
    }

    #[test]
    fn retry_header_is_numeric_only() {
        let mut headers = reqwest::header::HeaderMap::new();
        headers.insert("retry-after", "secret".parse().unwrap());
        assert_eq!(super::super::retry_after(&headers), None);
        assert!(Error::Quota.describe().contains("quota"));
    }
}
