use super::*;

#[cfg(test)]
fn part_text(items: &[Value]) -> bool {
    items.iter().any(|part| {
        part.get("type").and_then(Value::as_str) == Some("text") || part.get("text").is_some()
    })
}

#[test]
fn error_descriptions_are_actionable_and_secret_free() {
    assert!(Error::Http(401, None)
        .describe()
        .contains("Authentication failed"));
    assert!(Error::Http(403, None).describe().contains("Access denied"));
    assert!(Error::Http(404, None).describe().contains("not found"));
    let limited = Error::Http(429, Some("30".into())).describe();
    assert!(limited.contains("Rate limited") && limited.contains("30"));
    assert!(Error::Http(502, None).describe().contains("502"));
    assert!(Error::Connect.describe().contains("Could not connect"));
    assert!(Error::Timeout.describe().contains("timed out"));
    // Untrusted Retry-After values with markup are dropped, not echoed.
    assert_eq!(retry_after(&reqwest::header::HeaderMap::new()), None);
    let mut headers = reqwest::header::HeaderMap::new();
    headers.insert(
        reqwest::header::RETRY_AFTER,
        reqwest::header::HeaderValue::from_static("<script>alert(1)</script>"),
    );
    assert_eq!(retry_after(&headers), None);
    assert!(send_retry_delay(&Error::Connect, 0).is_some());
    for ambiguous in [
        Error::Network,
        Error::Timeout,
        Error::Http(502, None),
        Error::Http(504, None),
    ] {
        assert!(send_retry_delay(&ambiguous, 0).is_none());
    }
    assert!(send_retry_delay(&Error::Http(503, None), 0).is_some());
    assert!(send_retry_delay(&Error::Http(503, None), 2).is_none());
    assert_eq!(
        send_retry_delay(&Error::Http(503, Some("3".into())), 0),
        Some(std::time::Duration::from_secs(3))
    );
    assert!(send_retry_delay(&Error::Http(429, Some("90".into())), 0).is_none());
    assert!(send_retry_delay(&Error::Http(401, None), 0).is_none());
    assert!(send_retry_delay(&Error::Quota, 0).is_none());
    assert!(send_retry_delay(&Error::Cancelled, 0).is_none());
    assert_eq!(
        Error::Http(503, None).describe(),
        "The model is temporarily unavailable."
    );
}

#[test]
fn named_openai_compatible_providers_route() {
    for (provider, url) in [
        ("cerebras", "https://api.cerebras.ai/v1/chat/completions"),
        (
            "nvidia",
            "https://integrate.api.nvidia.com/v1/chat/completions",
        ),
        ("perplexity", "https://api.perplexity.ai/chat/completions"),
        (
            "perplexity-orchestrator",
            "https://api.perplexity.ai/orchestrator/v1/chat/completions",
        ),
    ] {
        let ep = Endpoint::named(provider, "model-x").unwrap();
        assert_eq!(ep.url, url, "{provider}");
        assert_eq!(ep.format, Format::Chat);
    }
}

#[test]
fn reported_usage_is_cumulative_and_separate_from_text() {
    let mut usage = Usage::default();
    usage.observe(Format::Claude,&json!({"message":{"usage":{"input_tokens":14,"output_tokens":1,"cache_read_input_tokens":6}}}));
    usage.observe(Format::Claude, &json!({"usage":{"output_tokens":10}}));
    usage.observe(Format::Claude, &json!({"usage":{"output_tokens":15}}));
    assert_eq!(
        (usage.input, usage.output, usage.cache_read),
        (Some(14), Some(15), Some(6))
    );
    let mut gemini = Usage::default();
    gemini.observe(Format::Gemini,&json!({"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5,"totalTokenCount":18}}));
    assert_eq!(
        (gemini.input, gemini.output, gemini.total),
        (Some(10), Some(5), Some(18))
    );
    let mut chat = Usage::default();
    chat.observe(
        Format::Chat,
        &json!({"usage":{"prompt_tokens":"999","completion_tokens":-1}}),
    );
    assert_eq!(chat, Usage::default());
    chat.observe(
        Format::Chat,
        &json!({"usage":{"prompt_tokens_details":{"cached_tokens":9}}}),
    );
    chat.observe(Format::Chat, &json!({"choices":[]}));
    assert_eq!(chat.cache_read, Some(9));
    gemini.observe(
        Format::Gemini,
        &json!({"usageMetadata":{"cachedContentTokenCount":7}}),
    );
    assert_eq!(gemini.cache_read, Some(7));
    chat.observe(
        Format::Chat,
        &json!({"usage":{"prompt_tokens":10,"completion_tokens":4,"total_tokens":14},"choices":[]}),
    );
    assert_eq!(
        (chat.input, chat.output, chat.total),
        (Some(10), Some(4), Some(14))
    );
}

#[test]
fn effort_stays_on_selected_protocol() {
    for provider in [
        "openrouter",
        "gemini",
        "local:8080",
        "anthropic",
        "openai",
        "openai-responses",
    ] {
        let endpoint = Endpoint::named(provider, "model").unwrap();
        assert!(endpoint.effort.is_none());
        let configured = endpoint.with_effort(Some("medium")).unwrap();
        let mut body = json!({"max_tokens": 2048, "stream": true});
        configured.configure(&mut body, true, "model", false);
        match provider {
            "openrouter" => assert_eq!(body["reasoning"]["effort"], "medium"),
            "anthropic" => {
                assert_eq!(body["thinking"]["type"], "enabled");
                assert_eq!(body["thinking"]["budget_tokens"], 8192);
                assert_eq!(body["max_tokens"], 9216);
            }
            "gemini" => assert_eq!(
                body["generationConfig"]["thinkingConfig"]["thinkingBudget"],
                8192
            ),
            "openai-responses" => {
                assert_eq!(body["reasoning"]["effort"], "medium");
                assert_eq!(body["reasoning"]["summary"], "auto");
            }
            _ => assert_eq!(body["reasoning_effort"], "medium"),
        }
    }
    assert!(Endpoint::named("openrouter", "model")
        .unwrap()
        .with_effort(Some("invalid"))
        .is_err());
}

#[test]
fn prompt_cache_marks_multiturn_and_tools_but_skips_one_shot() {
    let claude = Endpoint::named("anthropic", "claude-sonnet-4-6").unwrap();

    // One-shot without history or tools must not add cache_control.
    let mut oneshot = json!({"messages":[{"role":"user","content":"hi"}]});
    claude.configure(&mut oneshot, true, "claude-sonnet-4-6", false);
    assert_eq!(oneshot["messages"][0]["content"], "hi");

    // Multi-turn with tools marks last tool and prior messages.
    let mut multi = json!({
        "tools":[{"name":"read_file","input_schema":{}}],
        "messages":[
            {"role":"user","content":"first"},
            {"role":"assistant","content":"reply"},
            {"role":"user","content":"next"}
        ]
    });
    claude.configure(&mut multi, true, "claude-sonnet-4-6", true);
    assert_eq!(multi["tools"][0]["cache_control"]["type"], "ephemeral");
    assert_eq!(
        multi["messages"][1]["content"][0]["cache_control"]["type"],
        "ephemeral"
    );
    assert_eq!(
        multi["messages"][0]["content"][0]["cache_control"]["type"],
        "ephemeral"
    );
    assert_eq!(multi["messages"][2]["content"], "next");
}

#[test]
fn tool_payloads_without_finish_reasons_do_not_emit_or_complete() {
    let mut usage = Usage::default();
    for (format, value) in [
        (
            Format::Chat,
            json!({"choices":[{"delta":{"content":"hidden","tool_calls":[{}]}}]}),
        ),
        (
            Format::Claude,
            json!({"content_block":{"type":"tool_use","name":"private"}}),
        ),
        (
            Format::Gemini,
            json!({"candidates":[{"content":{"parts":[{"text":"hidden"},{"functionCall":{}}]}}]}),
        ),
    ] {
        let mut emit = |_: &str| panic!("unexpected tool output");
        let result = dispatch(format, &value.to_string(), &mut emit, &mut usage);
        assert_eq!(result, Err(Error::ToolRequested));
    }
}

#[test]
fn terminated_generations_are_not_successes() {
    let mut usage = Usage::default();
    let mut text = String::new();
    for (format, value, expected) in [
        (
            Format::Claude,
            json!({"delta":{"stop_reason":"tool_use"}}),
            Error::ToolRequested,
        ),
        (
            Format::Chat,
            json!({"choices":[{"finish_reason":"length","delta":{"content":"partial"}}]}),
            Error::Truncated,
        ),
        (
            Format::Gemini,
            json!({"candidates":[{"finishReason":"MAX_TOKENS"}]}),
            Error::Truncated,
        ),
    ] {
        let data = value.to_string();
        let mut collect = |s: &str| text.push_str(s);
        let result = dispatch(format, &data, &mut collect, &mut usage);
        assert_eq!(result, Err(expected));
    }
    assert_eq!(text, "partial");
}

#[test]
fn credentials_are_sensitive_and_bound_to_the_protocol() {
    let token = "test-only-credential";
    let client = client().unwrap();
    let headers = ["authorization", "x-api-key", "x-goog-api-key"];
    for (id, expected) in [
        ("anthropic", "x-api-key"),
        ("gemini", "x-goog-api-key"),
        ("openai", "authorization"),
        ("openai-responses", "authorization"),
        ("perplexity-orchestrator", "authorization"),
        ("openrouter", "authorization"),
        ("https://example.org/v1", "authorization"),
    ] {
        let ep = Endpoint::named(id, "model").unwrap();
        let request = ep.authenticate(client.post(&ep.url), token).unwrap();
        let built = request.build().unwrap();
        assert!(!built.url().as_str().contains(token));
        assert!(!format!("{built:?}").contains(token));
        for name in headers {
            assert_eq!(built.headers().contains_key(name), name == expected);
        }
        let value = &built.headers()[expected];
        assert!(value.is_sensitive());
        if expected == "authorization" {
            assert_eq!(value, "Bearer test-only-credential");
        } else {
            assert_eq!(value, token);
        }
        assert!(ep.authenticate(client.get(&ep.url), "").is_err());
        assert!(ep.authenticate(client.get(&ep.url), "a\nb").is_err());
    }
    let local = Endpoint::local(8080).unwrap();
    assert!(local.authenticate(client.get(&local.url), token).is_err());
}

#[test]
fn native_pdf_and_image_reservations_fail_before_upload() {
    let pdf = ImageInput {
        mime: "application/pdf",
        data: b"%PDF-1.7\n%%EOF".to_vec(),
    };
    let photo = ImageInput {
        mime: "image/png",
        data: b"\x89PNG\r\n\x1a\n".to_vec(),
    };
    let media = [pdf, photo];
    let mut limits =
        Limits::parse(r#"{"input":50000,"output":1024,"margin":10,"image":true,"file":true}"#)
            .unwrap();
    assert_eq!(
        payload(Format::Claude, "model", "p", &[], &media, Some(&limits)),
        Err(Error::UnsupportedDocument)
    );
    limits.pdf = Some(true);
    let (body, plan) = payload(Format::Claude, "model", "p", &[], &media, Some(&limits)).unwrap();
    assert_eq!(body["messages"][0]["content"][0]["type"], "document");
    assert_eq!(body["messages"][0]["content"][1]["type"], "image");
    assert_eq!(plan.unwrap().media_tokens, 36864);
    for protocol in [Format::Gemini, Format::Chat, Format::Responses] {
        assert_eq!(
            payload(protocol, "model", "p", &[], &media, Some(&limits)),
            Err(Error::UnsupportedDocument)
        );
    }
    limits.input = Some(35000);
    let ep = Endpoint::named("anthropic", "m")
        .unwrap()
        .with_limits(Some(limits));
    assert_eq!(ep.preflight("p", &media), Err(Error::ContextOverflow));
}

#[test]
fn compacted_excerpts_do_not_evict_recent_turns_or_modify_records() {
    let history = vec![
        ("orchard project".into(), "x".repeat(4000)),
        ("recent".into(), "yes".into()),
    ];
    let original = history.clone();
    let mut limits = Limits::parse(r#"{"input":500,"margin":5,"summarize":true}"#).unwrap();
    let (body, plan) = payload(Format::Chat, "m", "orchard", &history, &[], Some(&limits)).unwrap();
    assert_eq!(plan.unwrap().summary_pairs, 1);
    assert_eq!(
        body["messages"][0]["content"],
        "[Earlier excerpt] orchard project"
    );
    assert_eq!(body["messages"][2]["content"], "recent");
    limits.input = Some(80);
    let (body, plan) = payload(Format::Chat, "m", "orchard", &history, &[], Some(&limits)).unwrap();
    assert_eq!(plan.unwrap().summary_pairs, 0);
    assert_eq!(body["messages"][0]["content"], "recent");
    assert_eq!(history, original);
}

#[test]
fn provider_history_roles() {
    let history = [("first".into(), "answer".into())];
    let (gemini, report) = payload(Format::Gemini, "id", "next", &history, &[], None).unwrap();
    assert_eq!(
        gemini,
        json!({"contents":[{"role":"user","parts":[{"text":"first"}]},{"role":"model","parts":[{"text":"answer"}]},{"role":"user","parts":[{"text":"next"}]}]})
    );
    assert!(report.is_none());
    let (claude, _) = payload(Format::Claude, "id", "next", &history, &[], None).unwrap();
    assert_eq!(
        claude["messages"][1],
        json!({"role":"assistant","content":"answer"})
    );
    assert_eq!(claude["max_tokens"], 2048);
    // The default history budget is still bounded; oversized input is refused.
    let long = vec![("first".repeat(1000), "answer".repeat(1000)); 13];
    let (bounded, _) = payload(Format::Chat, "id", "next", &long, &[], None).unwrap();
    assert!(bounded["messages"].as_array().unwrap().len() <= 25);
    assert_eq!(
        payload(Format::Chat, "id", &"x".repeat(262145), &[], &[], None),
        Err(Error::Oversize)
    );
}

#[test]
fn context_limits_drive_history_and_output_payload() {
    let history: Vec<_> = (0..6)
        .map(|i| (format!("question-{i}"), format!("answer-{i}")))
        .collect();
    // 32 tokens - 16 reserved = 64 input bytes; the 7-byte prompt leaves 57
    // bytes, enough for the newest three 18-byte pairs only.
    let limits = Limits {
        context: Some(32),
        output: Some(16),
        ..Limits::default()
    };
    let (body, plan) = payload(
        Format::Chat,
        "model",
        "current",
        &history,
        &[],
        Some(&limits),
    )
    .unwrap();
    let plan = plan.unwrap();
    assert_eq!(plan.dropped_pairs, 3);
    assert_eq!(plan.limit_tokens, Some(32));
    assert_eq!(plan.output_reserved, 16);
    let messages = body["messages"].as_array().unwrap();
    assert_eq!(messages.last().unwrap()["content"], "current");
    assert_eq!(messages.len() - 1, plan.history_pairs * 2);
    // Only the newest history pairs survive, in original order.
    let first_kept = messages[0]["content"].as_str().unwrap();
    let index: usize = first_kept
        .strip_prefix("question-")
        .unwrap()
        .parse()
        .unwrap();
    assert_eq!(index + plan.history_pairs, 6);
    assert_eq!(body["max_tokens"], 16);
    // Claude uses the advertised output limit as max_tokens.
    let (claude, _) = payload(Format::Claude, "model", "current", &[], &[], Some(&limits)).unwrap();
    assert_eq!(claude["max_tokens"], 16);
    // An absent output limit reserves half the window and is never invented
    // as an explicit limit for protocols that do not require one.
    let no_output = Limits {
        context: Some(64),
        ..Limits::default()
    };
    let (claude, _) = payload(
        Format::Claude,
        "model",
        "current",
        &[],
        &[],
        Some(&no_output),
    )
    .unwrap();
    assert_eq!(claude["max_tokens"], 32);
    let (chat, _) = payload(Format::Chat, "model", "current", &[], &[], Some(&no_output)).unwrap();
    assert!(chat.get("max_tokens").is_none());
    // A prompt that cannot fit is an explicit error, never silently dropped.
    assert_eq!(
        payload(
            Format::Chat,
            "model",
            &"x".repeat(200),
            &[],
            &[],
            Some(&limits)
        ),
        Err(Error::ContextOverflow)
    );
}

#[test]
fn image_payloads_require_advertised_support_per_protocol() {
    let image = ImageInput {
        mime: "image/png",
        data: vec![0x89, b'P', b'N', b'G'],
    };
    let allowed = Limits {
        image: Some(true),
        ..Limits::default()
    };
    for (format, expected) in [
        (
            Format::Chat,
            json!({"type":"image_url","image_url":{"url":format!("data:image/png;base64,{}", encode(&image.data))}}),
        ),
        (
            Format::Claude,
            json!({"type":"image","source":{"type":"base64","media_type":"image/png","data":encode(&image.data)}}),
        ),
        (
            Format::Gemini,
            json!({"inline_data":{"mime_type":"image/png","data":encode(&image.data)}}),
        ),
        (
            Format::Responses,
            json!({"type":"input_image","image_url":format!("data:image/png;base64,{}", encode(&image.data))}),
        ),
    ] {
        let (body, _) = payload(
            format,
            "vision",
            "describe",
            &[],
            std::slice::from_ref(&image),
            Some(&allowed),
        )
        .unwrap();
        let items = match format {
            Format::Gemini => &body["contents"][0]["parts"],
            Format::Responses => &body["input"][0]["content"],
            _ => &body["messages"][0]["content"],
        };
        let items = items.as_array().unwrap();
        assert!(items.contains(&expected), "{format:?}");
        assert!(part_text(items), "{format:?}");
    }
    for limits in [None, Some(&Limits::default())] {
        for format in [
            Format::Chat,
            Format::Claude,
            Format::Gemini,
            Format::Responses,
        ] {
            assert_eq!(
                payload(
                    format,
                    "text",
                    "describe",
                    &[],
                    std::slice::from_ref(&image),
                    limits
                ),
                Err(Error::UnsupportedImage)
            );
        }
    }
    // Empty or oversized image payloads are rejected even with support.
    let empty = ImageInput {
        mime: "image/png",
        data: vec![],
    };
    assert_eq!(
        payload(
            Format::Chat,
            "vision",
            "x",
            &[],
            std::slice::from_ref(&empty),
            Some(&allowed)
        ),
        Err(Error::Oversize)
    );
}
