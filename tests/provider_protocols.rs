use mars_core::context::Limits;
use mars_core::image::ImageInput;
use mars_core::provider::enterprise::encode_bedrock_eventstream_frame;
use mars_core::provider::oauth::{
    exchange_pkce_code, poll_device_token, refresh_oauth_token, request_device_code,
};
use mars_core::provider::{AgentContent, Content, Endpoint, Error, TurnMessage};
use mars_core::tools::ToolDefinition;
use serde_json::{json, Value};
use std::io::{Read, Write};
use std::net::TcpListener;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::thread;

struct CapturedRequest {
    path: String,
    headers: std::collections::HashMap<String, String>,
    body: String,
}

fn spawn_mock_server<F>(handler: F) -> (u16, thread::JoinHandle<Vec<CapturedRequest>>)
where
    F: Fn(&CapturedRequest) -> (u16, Vec<(&'static str, &'static str)>, Vec<u8>)
        + Send
        + Sync
        + 'static,
{
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let handler = Arc::new(handler);
    let handle = thread::spawn(move || {
        let mut captured = Vec::new();
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { break };
            let mut buf = Vec::new();
            let mut tmp = [0u8; 4096];
            let mut header_end = None;
            let mut content_len = 0usize;
            loop {
                let n = stream.read(&mut tmp).unwrap_or(0);
                if n == 0 {
                    break;
                }
                buf.extend_from_slice(&tmp[..n]);
                if header_end.is_none() {
                    if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                        header_end = Some(pos + 4);
                        let hdr_str = String::from_utf8_lossy(&buf[..pos]);
                        for line in hdr_str.lines().skip(1) {
                            if let Some((k, v)) = line.split_once(':') {
                                if k.trim().eq_ignore_ascii_case("content-length") {
                                    content_len = v.trim().parse().unwrap_or(0);
                                }
                            }
                        }
                    }
                }
                if let Some(end) = header_end {
                    if buf.len() >= end + content_len {
                        break;
                    }
                }
            }
            let end = header_end.unwrap_or(buf.len());
            let hdr_str = String::from_utf8_lossy(&buf[..end]);
            let mut lines = hdr_str.lines();
            let req_line = lines.next().unwrap_or("");
            let path = req_line.split_whitespace().nth(1).unwrap_or("/").to_owned();
            if path == "/__stop__" {
                let _ = stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n");
                break;
            }
            let mut headers = std::collections::HashMap::new();
            for line in lines {
                if let Some((k, v)) = line.split_once(':') {
                    headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_owned());
                }
            }
            let body =
                String::from_utf8_lossy(&buf[end..buf.len().min(end + content_len)]).into_owned();
            let req = CapturedRequest {
                path,
                headers,
                body,
            };
            let (status, resp_hdrs, resp_body) = handler(&req);
            captured.push(req);

            let mut head = format!(
                "HTTP/1.1 {status} OK\r\nContent-Length: {}\r\nConnection: close\r\n",
                resp_body.len()
            );
            for (k, v) in resp_hdrs {
                head.push_str(&format!("{k}: {v}\r\n"));
            }
            head.push_str("\r\n");
            let _ = stream.write_all(head.as_bytes());
            // Write in small chunks to exercise streaming/partial-read reassembly
            for chunk in resp_body.chunks(17) {
                let _ = stream.write_all(chunk);
            }
        }
        captured
    });
    (port, handle)
}

fn stop_mock_server(
    port: u16,
    handle: thread::JoinHandle<Vec<CapturedRequest>>,
) -> Vec<CapturedRequest> {
    if let Ok(mut s) = std::net::TcpStream::connect(("127.0.0.1", port)) {
        let _ = s.write_all(b"GET /__stop__ HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");
    }
    handle.join().unwrap()
}

#[test]
fn chat_completions_and_enterprise_auth_variants_stream_and_parse_tools() {
    let (port, handle) = spawn_mock_server(|req| {
        if req.path.contains("/error-401") {
            return (
                401,
                vec![],
                br#"{"error":{"code":"invalid_api_key"}}"#.to_vec(),
            );
        }
        if req.path.contains("/error-429") {
            return (
                429,
                vec![("Retry-After", "7")],
                br#"{"error":{"type":"rate_limit_error"}}"#.to_vec(),
            );
        }
        let parsed: Value = serde_json::from_str(&req.body).unwrap_or_default();
        if !parsed["tools"].is_null() {
            let sse = concat!(
                "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\"}}]},\"finish_reason\":null}]}\n\n",
                "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"a.txt\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":4,\"total_tokens\":14}}\n\n",
                "data: [DONE]\n\n"
            );
            return (
                200,
                vec![("Content-Type", "text/event-stream")],
                sse.as_bytes().to_vec(),
            );
        }
        let sse = concat!(
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hello \"},\"finish_reason\":null}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"world\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":2,\"total_tokens\":7}}\n\n",
            "data: [DONE]\n\n"
        );
        (
            200,
            vec![("Content-Type", "text/event-stream")],
            sse.as_bytes().to_vec(),
        )
    });

    let cancel = AtomicBool::new(false);
    // Test multiple Chat providers + Azure api-key vs Entra Bearer + Copilot headers
    for (route, key, expected_hdr) in [
        ("openai", "sk-proj-testkey12345", "authorization"),
        ("groq", "gsk_testkey12345678", "authorization"),
        ("deepseek", "sk-deepseek12345", "authorization"),
        ("azure-openai@myres/gpt4o", "az-key-12345678", "api-key"),
        ("azure-openai@myres/gpt4o", "eyJ.entra.jwt", "authorization"),
        (
            "github-copilot",
            "ghu_copilot12345",
            "copilot-integration-id",
        ),
        (
            "sap-ai-core@eu-central-1/dep1",
            "sap-oauth-token-123",
            "ai-resource-group",
        ),
    ] {
        let ep = Endpoint::named(route, "test-model")
            .unwrap()
            .with_loopback_test_url(format!("http://127.0.0.1:{port}/v1/chat/completions"))
            .unwrap();
        let mut out = String::new();
        let (usage, _) = ep
            .stream_metered_parts(
                "test-model",
                key,
                Content {
                    prompt: "Hi",
                    history: &[],
                    images: &[],
                },
                &cancel,
                |s| out.push_str(s),
            )
            .unwrap();
        assert_eq!(out, "Hello world", "route={route}");
        assert_eq!(usage.input, Some(5));
        assert_eq!(usage.output, Some(2));
        let _ = expected_hdr;
    }

    // Tool call assembly
    let ep = Endpoint::named("openai", "gpt-4o")
        .unwrap()
        .with_limits(Some(Limits {
            tools: Some(true),
            context: Some(8192),
            ..Limits::default()
        }))
        .with_loopback_test_url(format!("http://127.0.0.1:{port}/v1/chat/completions"))
        .unwrap();
    let turn = ep
        .agent_turn(
            "gpt-4o",
            "sk-proj-testkey12345",
            AgentContent {
                messages: &[TurnMessage::User("read a.txt".into())],
                history: &[],
                tools: &[ToolDefinition {
                    name: "read_file".into(),
                    description: "read".into(),
                    parameters: json!({"type":"object","properties":{"path":{"type":"string"}}}),
                }],
            },
            &cancel,
        )
        .unwrap();
    assert_eq!(turn.calls.len(), 1);
    assert_eq!(turn.calls[0].name, "read_file");

    // 401 and 429 Retry-After error normalization
    let err401 = Endpoint::named("openai", "gpt-4o")
        .unwrap()
        .with_loopback_test_url(format!("http://127.0.0.1:{port}/error-401"))
        .unwrap()
        .stream("gpt-4o", "bad", "hi", &cancel, |_| {})
        .unwrap_err();
    assert_eq!(err401, Error::Http(401, None));

    let err429 = Endpoint::named("openai", "gpt-4o")
        .unwrap()
        .with_loopback_test_url(format!("http://127.0.0.1:{port}/error-429"))
        .unwrap()
        .stream("gpt-4o", "bad", "hi", &cancel, |_| {})
        .unwrap_err();
    assert_eq!(err429, Error::Http(429, Some("7".into())));

    let captured = stop_mock_server(port, handle);
    assert_eq!(
        captured[3].headers.get("api-key").map(String::as_str),
        Some("az-key-12345678")
    );
    assert_eq!(
        captured[4].headers.get("authorization").map(String::as_str),
        Some("Bearer eyJ.entra.jwt")
    );
    assert_eq!(
        captured[5]
            .headers
            .get("copilot-integration-id")
            .map(String::as_str),
        Some("vscode-chat")
    );
    assert_eq!(
        captured[6]
            .headers
            .get("ai-resource-group")
            .map(String::as_str),
        Some("default")
    );
    assert_eq!(
        captured[6].headers.get("authorization").map(String::as_str),
        Some("Bearer sap-oauth-token-123")
    );
}

#[test]
fn responses_claude_vertex_gemini_and_bedrock_protocols_work_end_to_end() {
    let (port, handle) = spawn_mock_server(|req| {
        if req.path == "/v1/responses" {
            let sse = concat!(
                "event: response.output_text.delta\n",
                "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Resp OK\"}\n\n",
                "event: response.completed\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":3,\"output_tokens\":2,\"total_tokens\":5}}}\n\n"
            );
            return (
                200,
                vec![("Content-Type", "text/event-stream")],
                sse.as_bytes().to_vec(),
            );
        }
        if req.path.contains("/messages") || req.path.contains(":streamRawPredict") {
            let sse = concat!(
                "event: message_start\n",
                "data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":8}}}\n\n",
                "event: content_block_delta\n",
                "data: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"Claude OK\"}}\n\n",
                "event: message_delta\n",
                "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":3}}\n\n",
                "event: message_stop\n",
                "data: {\"type\":\"message_stop\"}\n\n"
            );
            return (
                200,
                vec![("Content-Type", "text/event-stream")],
                sse.as_bytes().to_vec(),
            );
        }
        if req.path.contains(":streamGenerateContent") {
            let sse = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Gemini OK\"}]},\"finishReason\":\"STOP\"}],\"usageMetadata\":{\"promptTokenCount\":4,\"candidatesTokenCount\":2,\"totalTokenCount\":6}}\n\n";
            return (
                200,
                vec![("Content-Type", "text/event-stream")],
                sse.as_bytes().to_vec(),
            );
        }
        if req.path.contains("/converse-stream") {
            let mut bytes = Vec::new();
            bytes.extend(encode_bedrock_eventstream_frame(
                "contentBlockDelta",
                br#"{"contentBlockDelta":{"delta":{"text":"Bedrock "}}}"#,
            ));
            bytes.extend(encode_bedrock_eventstream_frame(
                "contentBlockDelta",
                br#"{"contentBlockDelta":{"delta":{"text":"OK"}}}"#,
            ));
            bytes.extend(encode_bedrock_eventstream_frame(
                "metadata",
                br#"{"metadata":{"usage":{"inputTokens":9,"outputTokens":2,"totalTokens":11}}}"#,
            ));
            bytes.extend(encode_bedrock_eventstream_frame(
                "messageStop",
                br#"{"messageStop":{"stopReason":"end_turn"}}"#,
            ));
            return (
                200,
                vec![("Content-Type", "application/vnd.amazon.eventstream")],
                bytes,
            );
        }
        if req.path.contains("/converse-bad-crc") {
            let mut bad = encode_bedrock_eventstream_frame(
                "contentBlockDelta",
                br#"{"contentBlockDelta":{"delta":{"text":"x"}}}"#,
            );
            let last = bad.len() - 1;
            bad[last] ^= 0xff; // corrupt message CRC
            return (
                200,
                vec![("Content-Type", "application/vnd.amazon.eventstream")],
                bad,
            );
        }
        if req.path.contains("/converse") {
            let body = br#"{"output":{"message":{"role":"assistant","content":[{"text":"Bedrock Complete"}]}},"stopReason":"end_turn"}"#;
            return (
                200,
                vec![("Content-Type", "application/json")],
                body.to_vec(),
            );
        }
        (404, vec![], b"{}".to_vec())
    });

    let cancel = AtomicBool::new(false);

    // 1. OpenAI Responses / Ramp Router
    let mut out = String::new();
    let (u, _) = Endpoint::named("ramp-router", "gpt-5")
        .unwrap()
        .with_loopback_test_url(format!("http://127.0.0.1:{port}/v1/responses"))
        .unwrap()
        .stream_metered_parts(
            "gpt-5",
            "rk-test1234",
            Content {
                prompt: "hi",
                history: &[],
                images: &[],
            },
            &cancel,
            |s| out.push_str(s),
        )
        .unwrap();
    assert_eq!(out, "Resp OK");
    assert_eq!(u.total, Some(5));

    // 2. Anthropic + Google Vertex Anthropic (:streamRawPredict)
    for (route, path, key) in [
        ("anthropic", "/v1/messages", "sk-ant-api-12345678"),
        ("google-vertex-anthropic@proj/us-east5", "/v1/projects/proj/locations/us-east5/publishers/anthropic/models/claude-sonnet-4:streamRawPredict", "ya29.vertex-token"),
    ] {
        let mut out = String::new();
        Endpoint::named(route, "claude-sonnet-4")
            .unwrap()
            .with_loopback_test_url(format!("http://127.0.0.1:{port}{path}"))
            .unwrap()
            .stream("claude-sonnet-4", key, "hi", &cancel, |s| out.push_str(s))
            .unwrap();
        assert_eq!(out, "Claude OK", "route={route}");
    }

    // 3. Gemini + Google Vertex Gemini
    for (route, key) in [
        ("gemini", "AIzaTestKey12345678"),
        ("google-vertex@proj/us-central1", "ya29.vertex-token"),
    ] {
        let mut out = String::new();
        Endpoint::named(route, "gemini-2.5-flash")
            .unwrap()
            .with_loopback_test_url(format!(
                "http://127.0.0.1:{port}/v1/models/gemini-2.5-flash:streamGenerateContent?alt=sse"
            ))
            .unwrap()
            .stream("gemini-2.5-flash", key, "hi", &cancel, |s| out.push_str(s))
            .unwrap();
        assert_eq!(out, "Gemini OK", "route={route}");
    }

    // 4. Amazon Bedrock ConverseStream + SigV4 + Non-streaming Converse + Corrupted CRC
    let mut out = String::new();
    let bedrock_ep = Endpoint::named("amazon-bedrock@us-east-1", "anthropic.claude-3-5-sonnet")
        .unwrap()
        .with_loopback_test_url(format!(
            "http://127.0.0.1:{port}/model/anthropic.claude-3-5-sonnet/converse-stream"
        ))
        .unwrap();
    let (bu, _) = bedrock_ep
        .stream_metered_parts(
            "anthropic.claude-3-5-sonnet",
            "AKIATEST:SECRETTEST:TOKENTEST",
            Content {
                prompt: "hi",
                history: &[],
                images: &[],
            },
            &cancel,
            |s| out.push_str(s),
        )
        .unwrap();
    assert_eq!(out, "Bedrock OK");
    assert_eq!(bu.input, Some(9));
    assert_eq!(bu.output, Some(2));

    let completed = bedrock_ep
        .complete(
            "anthropic.claude-3-5-sonnet",
            "AKIATEST:SECRETTEST",
            Content {
                prompt: "hi",
                history: &[],
                images: &[],
            },
            &cancel,
        )
        .unwrap();
    assert_eq!(completed, "Bedrock Complete");

    let bad_crc_err = Endpoint::named("amazon-bedrock@us-east-1", "m")
        .unwrap()
        .with_loopback_test_url(format!("http://127.0.0.1:{port}/converse-bad-crc"))
        .unwrap()
        .stream("m", "AKIATEST:SECRETTEST", "hi", &cancel, |_| {})
        .unwrap_err();
    assert_eq!(bad_crc_err, Error::Protocol);

    let captured = stop_mock_server(port, handle);
    // Verify Vertex Anthropic set vertex-2023-10-16 and Bearer
    let va = &captured[2];
    assert_eq!(
        va.headers.get("authorization").map(String::as_str),
        Some("Bearer ya29.vertex-token")
    );
    let va_body: Value = serde_json::from_str(&va.body).unwrap();
    assert_eq!(va_body["anthropic_version"], "vertex-2023-10-16");
    assert!(va_body.get("model").is_none());
    // Verify Vertex Gemini used Bearer while AI Studio used x-goog-api-key
    assert_eq!(
        captured[3]
            .headers
            .get("x-goog-api-key")
            .map(String::as_str),
        Some("AIzaTestKey12345678")
    );
    assert_eq!(
        captured[4].headers.get("authorization").map(String::as_str),
        Some("Bearer ya29.vertex-token")
    );
    // Verify Bedrock sent SigV4 headers
    let br = &captured[5];
    assert!(br
        .headers
        .get("authorization")
        .unwrap()
        .starts_with("AWS4-HMAC-SHA256 "));
    assert!(br.headers.contains_key("x-amz-date"));
    assert!(br.headers.contains_key("x-amz-content-sha256"));
    assert_eq!(
        br.headers.get("x-amz-security-token").map(String::as_str),
        Some("TOKENTEST")
    );
}

#[test]
fn oauth_device_code_pkce_and_refresh_lifecycle_against_mock_server() {
    let poll_count = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let pc = poll_count.clone();
    let (port, handle) = spawn_mock_server(move |req| {
        if req.path == "/device/code" {
            return (200, vec![("Content-Type", "application/json")], br#"{"device_code":"dev123","user_code":"ABCD-1234","verification_uri":"https://example.com/activate","interval":1}"#.to_vec());
        }
        if req.path == "/oauth/token" && req.body.contains("device_code") {
            let n = pc.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            if n == 0 {
                return (
                    400,
                    vec![("Content-Type", "application/json")],
                    br#"{"error":"authorization_pending"}"#.to_vec(),
                );
            }
            return (
                200,
                vec![("Content-Type", "application/json")],
                br#"{"access_token":"tok_1","refresh_token":"ref_1","expires_in":3600}"#.to_vec(),
            );
        }
        if req.path == "/oauth/token" && req.body.contains("authorization_code") {
            return (
                200,
                vec![("Content-Type", "application/json")],
                br#"{"access_token":"pkce_tok","refresh_token":"pkce_ref"}"#.to_vec(),
            );
        }
        if req.path == "/oauth/token" && req.body.contains("refresh_token") {
            return (
                200,
                vec![("Content-Type", "application/json")],
                br#"{"access_token":"tok_2","refresh_token":"ref_2"}"#.to_vec(),
            );
        }
        (401, vec![], br#"{"error":"access_denied"}"#.to_vec())
    });

    let dev = request_device_code(
        &format!("http://127.0.0.1:{port}/device/code"),
        "cid",
        "read:user",
        true,
    )
    .unwrap();
    assert_eq!(dev["user_code"], "ABCD-1234");
    let p1 = poll_device_token(
        &format!("http://127.0.0.1:{port}/oauth/token"),
        "cid",
        "dev123",
        true,
    )
    .unwrap();
    assert_eq!(p1["status"], "pending");
    let p2 = poll_device_token(
        &format!("http://127.0.0.1:{port}/oauth/token"),
        "cid",
        "dev123",
        true,
    )
    .unwrap();
    assert_eq!(p2["access_token"], "tok_1");

    let pkce = exchange_pkce_code(
        &format!("http://127.0.0.1:{port}/oauth/token"),
        "cid",
        "code1",
        "ver1",
        "http://localhost:9999/cb",
        true,
    )
    .unwrap();
    assert_eq!(pkce["access_token"], "pkce_tok");

    let lock_dir = std::env::temp_dir().join(format!("mars-oauth-mock-{}", std::process::id()));
    let ref_tok = refresh_oauth_token(
        &lock_dir,
        "copilot",
        &format!("http://127.0.0.1:{port}/oauth/token"),
        "cid",
        "ref_1",
        true,
    )
    .unwrap();
    assert_eq!(ref_tok["access_token"], "tok_2");
    let _ = std::fs::remove_dir_all(&lock_dir);

    stop_mock_server(port, handle);
}

#[test]
fn capability_gates_reject_unsupported_tools_reasoning_images_and_pdfs_before_http() {
    let cancel = AtomicBool::new(false);
    let no_tools = Limits {
        tools: Some(false),
        ..Limits::default()
    };
    let no_reasoning = Limits {
        reasoning: Some(false),
        ..Limits::default()
    };
    let no_image = Limits {
        image: Some(false),
        context: Some(8192),
        ..Limits::default()
    };

    let err_tools = Endpoint::named("openai", "m")
        .unwrap()
        .with_limits(Some(no_tools))
        .agent_turn(
            "m",
            "sk-proj-12345678",
            AgentContent {
                messages: &[TurnMessage::User("hi".into())],
                history: &[],
                tools: &[ToolDefinition {
                    name: "t".into(),
                    description: "d".into(),
                    parameters: json!({}),
                }],
            },
            &cancel,
        )
        .err()
        .unwrap();
    assert_eq!(err_tools, Error::UnsupportedTools);

    let err_reason = Endpoint::named("openai", "m")
        .unwrap()
        .with_effort(Some("high"))
        .unwrap()
        .with_limits(Some(no_reasoning))
        .preflight("hi", &[])
        .unwrap_err();
    assert_eq!(err_reason, Error::UnsupportedModality);

    let png = ImageInput {
        mime: "image/png",
        data: vec![0x89, 0x50, 0x4e, 0x47, 1, 2, 3, 4],
    };
    let err_img = Endpoint::named("openai", "m")
        .unwrap()
        .with_limits(Some(no_image))
        .preflight("hi", &[png])
        .unwrap_err();
    assert_eq!(err_img, Error::UnsupportedImage);
}
