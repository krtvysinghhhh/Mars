//! Deterministic provider transport fixtures. No keys or external network.
use mars_core::context::Limits;
use mars_core::provider::{decode, AgentContent, Endpoint, Error, Format, TurnMessage};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    sync::atomic::{AtomicBool, Ordering},
    thread,
    time::{Duration, Instant},
};

#[test]
#[ignore = "manual optimized parser profile, no inference or network"]
fn profile_sse() {
    let flag = AtomicBool::new(false);
    for bytes in [12, 4096] {
        let event = format!(
            "data: {{\"choices\":[{{\"delta\":{{\"content\":\"{}\"}}}}]}}\r\n\r\n",
            "x".repeat(bytes)
        );
        let events = (2 * 1024 * 1024) / event.len();
        let stream = event.repeat(events) + "data: [DONE]\r\n\r\n";
        let mut runs = vec![];
        for _ in 0..21 {
            let mut total = 0;
            let now = Instant::now();
            decode(Format::Chat, stream.as_bytes(), &flag, |s| total += s.len()).unwrap();
            runs.push(now.elapsed());
            assert_eq!(total, bytes * events);
        }
        runs.sort();
        eprintln!(
            "{events} events of {bytes} bytes, median {:?}, p95 {:?}",
            runs[10], runs[19]
        );
    }
}

fn fixture() -> (TcpListener, Endpoint) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = Endpoint::local(listener.local_addr().unwrap().port()).unwrap();
    listener.set_nonblocking(true).unwrap();
    (listener, endpoint)
}

fn accept(listener: &TcpListener) -> TcpStream {
    let started = Instant::now();
    loop {
        match listener.accept() {
            Ok((conn, _)) => {
                conn.set_nonblocking(false).unwrap();
                return conn;
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                assert!(
                    started.elapsed() < Duration::from_secs(4),
                    "missing provider request"
                );
                thread::sleep(Duration::from_millis(5));
            }
            Err(e) => panic!("loopback accept failed: {e}"),
        }
    }
}

// Refuse any preflight, extra credential or unexpected destination.
fn request(conn: &mut TcpStream) -> Vec<u8> {
    conn.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
    let mut input = BufReader::new(conn);
    let mut line = String::new();
    input.read_line(&mut line).unwrap();
    assert_eq!(line, "POST /v1/chat/completions HTTP/1.1\r\n");
    let mut size = None;
    loop {
        line.clear();
        assert!(input.read_line(&mut line).unwrap() > 0);
        if line == "\r\n" {
            break;
        }
        let (key, value) = line.split_once(':').unwrap();
        assert!(!key.eq_ignore_ascii_case("authorization"));
        if key.eq_ignore_ascii_case("content-length") {
            size = Some(value.trim().parse::<usize>().unwrap());
        }
    }
    let mut data = vec![0; size.unwrap()];
    input.read_exact(&mut data).unwrap();
    data
}

fn respond(conn: &mut TcpStream, status: u16, header: &str, body: &str) {
    write!(
        conn,
        "HTTP/1.1 {status} Test\r\n{header}Content-Length: {}\r\n\r\n{body}",
        body.len()
    )
    .unwrap();
}

const TEXT: &str = "data: {\"choices\":[{\"delta\":{\"content\":\"Mars\"}}]}\n\n";
const DONE: &str = "data: [DONE]\n\n";

#[test]
fn same_process_turns_reuse_the_connection() {
    let (listener, endpoint) = fixture();
    thread::scope(|scope| {
        let worker = scope.spawn(|| {
            let mut out = String::new();
            for prompt in ["first", "second"] {
                endpoint
                    .stream("model", "", prompt, &AtomicBool::new(false), |s| {
                        out.push_str(s)
                    })
                    .unwrap();
            }
            out
        });
        let mut conn = accept(&listener);
        // If the connection isn't reused a second connect fails promptly.
        drop(listener);
        for expected in ["first", "second"] {
            let body: serde_json::Value = serde_json::from_slice(&request(&mut conn)).unwrap();
            assert_eq!(body["messages"][0]["content"], expected);
            respond(&mut conn, 200, "", &format!("{TEXT}{DONE}"));
        }
        assert_eq!(worker.join().unwrap(), "MarsMars");
    });
}

#[test]
fn refusal_then_tool_fragments_yields_one_call() {
    let (listener, endpoint) = fixture();
    let endpoint = endpoint.with_limits(Some(Limits {
        tools: Some(true),
        ..Default::default()
    }));
    thread::scope(|scope| {
        let worker = scope.spawn(|| {
            endpoint.agent_turn(
                "model",
                "",
                AgentContent {
                    messages: &[TurnMessage::User("inspect".into())],
                    history: &[],
                    tools: &mars_core::tools::definitions(),
                },
                &AtomicBool::new(false),
            )
        });
        let mut conn = accept(&listener);
        let original = request(&mut conn);
        respond(
            &mut conn,
            503,
            "Connection: close\r\nRetry-After: 0\r\n",
            "",
        );
        drop(conn);
        let mut next = accept(&listener);
        assert_eq!(request(&mut next), original);
        let body = r#"data: {"choices":[{"delta":{"tool_calls":[{"id":"call_1","index":0,"function":{"name":"list_dir","arguments":"{"}}]}}]}

data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"}"}}]},"finish_reason":"tool_calls"}]}

data: [DONE]

"#;
        respond(&mut next, 200, "", body);
        let turn = worker.join().unwrap().unwrap();
        assert_eq!(turn.calls.len(), 1);
        assert_eq!(turn.calls[0].name, "list_dir");
        assert_eq!(turn.calls[0].arguments, "{}");
    });
}

#[test]
fn no_replay_after_rejection_or_partial_text() {
    for (status, header, body, expected) in [
        (
            400,
            "",
            r#"{"error":{"code":"context_length_exceeded","message":"secret"}}"#,
            Error::ContextOverflow,
        ),
        (401, "", "invalid key", Error::Http(401, None)),
        (
            429,
            "Retry-After: 1\r\n",
            "unparseable",
            Error::Http(429, None),
        ),
        (
            429,
            "Retry-After: 1\r\n",
            r#"{"error":{"code":"insufficient_quota"}}"#,
            Error::Quota,
        ),
        (503, "Retry-After: invalid\r\n", "", Error::Http(503, None)),
        (504, "", "", Error::Http(504, None)),
        (200, "", TEXT, Error::Interrupted),
    ] {
        let (listener, endpoint) = fixture();
        thread::scope(|scope| {
            let worker = scope.spawn(|| {
                let mut out = String::new();
                let result = endpoint.stream("model", "", "probe", &AtomicBool::new(false), |s| {
                    out.push_str(s)
                });
                (result, out)
            });
            let mut conn = accept(&listener);
            request(&mut conn);
            drop(listener);
            respond(&mut conn, status, header, body);
            drop(conn);
            let (result, out) = worker.join().unwrap();
            assert_eq!(result, Err(expected));
            assert_eq!(out, if status == 200 { "Mars" } else { "" });
        });
    }
}

#[test]
fn cancel_during_rate_limit_wait() {
    let (listener, endpoint) = fixture();
    let cancel = AtomicBool::new(false);
    thread::scope(|scope| {
        let worker = scope.spawn(|| endpoint.stream("model", "", "probe", &cancel, |_| panic!()));
        let mut conn = accept(&listener);
        request(&mut conn);
        respond(&mut conn, 429, "Retry-After: 5\r\n", "{}");
        thread::sleep(Duration::from_millis(100));
        let started = Instant::now();
        cancel.store(true, Ordering::Release);
        assert_eq!(worker.join().unwrap(), Err(Error::Cancelled));
        assert!(started.elapsed() < Duration::from_secs(1));
    });
}

#[test]
fn empty_heartbeat_and_cancel_on_final_event() {
    let flag = AtomicBool::new(false);
    let mut out = String::new();
    let input = format!("data:\r\n\r\n{TEXT}{DONE}");
    decode(Format::Chat, input.as_bytes(), &flag, |s| out.push_str(s)).unwrap();
    assert_eq!(out, "Mars");
    for end in ["", "\n\n"] {
        let last = format!("data: {{\"candidates\":[{{\"content\":{{\"parts\":[{{\"text\":\"end\"}},{{\"text\":\"extra\"}}]}},\"finishReason\":\"STOP\"}}]}}{end}");
        flag.store(false, Ordering::Release);
        assert_eq!(
            decode(Format::Gemini, last.as_bytes(), &flag, |part| {
                assert_eq!(part, "end");
                flag.store(true, Ordering::Release)
            }),
            Err(Error::Cancelled)
        );
    }
}

#[test]
fn streaming_error_codes_are_actionable_and_private() {
    let cancel = AtomicBool::new(false);
    for (format, json, expected) in [
        (
            Format::Chat,
            r#"{"error":{"code":"invalid_api_key","message":"secret"}}"#,
            Error::Http(401, None),
        ),
        (
            Format::Claude,
            r#"{"type":"error","error":{"type":"rate_limit_error","message":"secret"}}"#,
            Error::Http(429, None),
        ),
        (
            Format::Responses,
            r#"{"type":"response.failed","response":{"error":{"code":"context_length_exceeded","message":"secret"}}}"#,
            Error::ContextOverflow,
        ),
        (
            Format::Gemini,
            r#"{"error":{"code":"secret","message":"secret"}}"#,
            Error::Provider,
        ),
        (
            Format::Chat,
            r#"{"choices":[{"delta":{"refusal":"secret"}}]}"#,
            Error::Provider,
        ),
    ] {
        let fixture = format!("data: {json}\n\n{DONE}");
        let error = decode(format, fixture.as_bytes(), &cancel, |_| {
            panic!("error text leaked")
        })
        .unwrap_err();
        assert_eq!(error, expected);
        assert!(!error.describe().contains("secret"));
    }
}

#[test]
fn split_utf8_and_line_endings_at_every_byte() {
    let sse = "\u{feff}: keepalive\r\ndata: {\"choices\":\rdata: [{\"delta\":{\"content\":\"🌙\"}}]}\r\n\r\ndata: [DONE]\r\n\r\n";
    for i in 0..=sse.len() {
        let (first, last) = sse.as_bytes().split_at(i);
        let mut output = String::new();
        decode(
            Format::Chat,
            first.chain(last),
            &AtomicBool::new(false),
            |delta| output.push_str(delta),
        )
        .unwrap();
        assert_eq!(output, "🌙");
    }
}
