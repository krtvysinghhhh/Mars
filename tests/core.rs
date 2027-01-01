use mars_core::{mars_pressure, policy::*, provider::*, store::Store};
use std::{
    io::{Read, Write},
    net::TcpListener,
    sync::atomic::{AtomicBool, Ordering},
};
fn db() -> Store {
    let mut d = Store::open(":memory:").unwrap();
    d.create("p", "a", "alpha").unwrap();
    d.create("q", "b", "beta").unwrap();
    d
}
#[test]
fn branch_is_snapshot() {
    let mut d = db();
    let n = d.append("p", "a", "user", "first").unwrap();
    d.append("p", "a", "assistant", "second").unwrap();
    d.branch("p", "a", "copy", n).unwrap();
    assert_eq!(d.page("p", "copy", i64::MAX).unwrap().len(), 1);
    assert!(d.branch("q", "a", "leak", n).is_err());
    assert!(d.append("p", "b", "user", "wrong").is_err());
    assert!(!d.flags("p", "b", true, true).unwrap());
    assert_eq!(d.search("p", "first").unwrap().len(), 2);
    assert!(d.search("q", "first").unwrap().is_empty());
    assert!(d.search("p", "first OR second").unwrap().is_empty());
}
#[test]
fn sessions_list_and_autocreate() {
    let mut d = db();
    // First turn creates project/session rows atomically.
    let turn = d.begin_turn("newproj", "fresh", "hello").unwrap();
    d.checkpoint("newproj", "fresh", turn, "hi").unwrap();
    d.close_turn("newproj", "fresh", Some(turn), true).unwrap();
    let rows = d.sessions("newproj").unwrap();
    assert_eq!(
        rows,
        vec![("fresh".to_string(), "fresh".to_string(), false, false, 2)]
    );
    assert!(d.flags("newproj", "fresh", true, false).unwrap());
    let rows = d.sessions("newproj").unwrap();
    assert!(rows[0].2);
    assert_eq!(d.sessions("q").unwrap().len(), 1);
    assert!(d.sessions("missing").unwrap().is_empty());
}
#[test]
fn rename_scoped_and_normalized() {
    let d = db();
    assert!(d.rename("p", "a", "  My   Chat\nignored").unwrap());
    assert_eq!(d.sessions("p").unwrap()[0].1, "My Chat");
    assert!(d.rename("p", "a", "a\u{202e}b").unwrap());
    assert_eq!(d.sessions("p").unwrap()[0].1, "ab");
    assert!(!d.rename("q", "a", "leak").unwrap());
    assert!(!d.rename("p", "missing", "nope").unwrap());
    assert!(!d.rename("p", "a", "   ").unwrap());
    assert_eq!(d.sessions("p").unwrap()[0].1, "ab");
    assert!(d.rename("p", "a", &"x".repeat(100)).unwrap());
    assert_eq!(d.sessions("p").unwrap()[0].1, "x".repeat(64));
}
#[test]
fn timeline_bounds_and_scope() {
    let d = db();
    for i in 0..60 {
        d.append("p", "a", "user", &format!("message-{i}")).unwrap();
    }
    let page = d.timeline("p", "a", i64::MAX).unwrap();
    assert_eq!(page.len(), 50);
    assert_eq!(page[0].2, "message-10");
    assert_eq!(page[49].2, "message-59");
    assert!(page.iter().all(|m| !m.3));
    let older = d.timeline("p", "a", page[0].0).unwrap();
    assert_eq!(older.len(), 10);
    assert_eq!(older[0].2, "message-0");
    assert!(d.timeline("q", "a", i64::MAX).unwrap().is_empty());
    assert!(d.timeline("p", "b", i64::MAX).unwrap().is_empty());
    // A long body is returned capped and flagged, never silently whole.
    let long = "x".repeat(300_000);
    d.append("p", "a", "assistant", &long).unwrap();
    let last = d.timeline("p", "a", i64::MAX).unwrap();
    let tail = last.last().unwrap();
    assert!(tail.3);
    assert_eq!(tail.2.len(), 262144);
}
#[test]
fn export_refuses_oversize_before_creating_file() {
    let mut d = db();
    d.append("p", "a", "user", &"y".repeat(1_048_577)).unwrap();
    let dest = std::env::temp_dir().join(format!("mars-export-test-{}.jsonl", std::process::id()));
    let _ = std::fs::remove_file(&dest);
    assert!(d.export("p", "a", &dest).is_err());
    assert!(!dest.exists());
}
#[test]
fn memory() {
    let d = db();
    d.remember("p", "Mood", "sad", "user", None).unwrap();
    d.remember("p", " mood ", "happy", "user", Some(10))
        .unwrap();
    assert_eq!(d.recall("p", "mood", 9).unwrap().as_deref(), Some("happy"));
    assert_eq!(d.recall("q", "mood", 9).unwrap(), None);
    assert_eq!(d.recall("p", "mood", 10).unwrap(), None);
    assert!(d.forget("p", "mood").unwrap());
    assert!(!d.forget("p", "mood").unwrap());
}
#[test]
fn tasks() {
    let d = db();
    let id = d.schedule("p", "review", 9).unwrap();
    assert_eq!(d.claim("p", 8).unwrap(), None);
    assert_eq!(d.claim("q", 9).unwrap(), None);
    assert_eq!(d.claim("p", 9).unwrap().unwrap().0, id);
    assert_eq!(d.claim("p", 9).unwrap(), None);
    assert!(!d.finish("q", id, "done", "").unwrap());
    assert!(d.finish("p", id, "done", "ok").unwrap());
    assert!(!d.finish("p", id, "failed", "oops").unwrap());
}
#[test]
fn citation() {
    let d = db();
    let id = d.document("p", "notes", "Find Mars here").unwrap();
    assert_eq!(d.excerpts("p", "mars").unwrap()[0].0, id);
    assert!(d.excerpts("q", "mars").unwrap().is_empty());
}
#[test]
fn limits() {
    assert!(fits(8, 2, &[1], 3, 1, 1));
    assert!(!fits(8, 2, &[1], 4, 1, 1));
    assert!(!fits(8, 2, &[], u64::MAX, 1, 1));
    assert_eq!(mars_pressure(100000001), 4);
    assert_eq!(mars_pressure(92000000), 3);
}
#[test]
fn locality() {
    let m = |name, local, approved, cost| Model {
        name,
        local,
        approved,
        cost,
        latency_ms: 20,
        quality: 80,
        context: 100,
    };
    let models = [
        m("blocked", true, false, Some(0)),
        m("unknown", false, true, None),
        m("cloud", false, true, Some(1)),
        m("local", true, true, Some(2)),
    ];
    assert_eq!(choose(&models, Mode::LocalOnly, 99, 2), Some("local"));
    assert_eq!(choose(&models, Mode::Cheapest, 99, 2), Some("cloud"));
    assert_eq!(choose(&models, Mode::Quality, 101, 2), None);
}
#[test]
fn preview_scope() {
    for path in ["../README.md", ".git/config", "/etc/passwd"] {
        assert!(preview(".".as_ref(), path.as_ref()).is_err())
    }
    assert!(preview(".".as_ref(), "src/lib.rs".as_ref())
        .unwrap()
        .contains("mars_pressure"));
}
#[test]
fn destinations() {
    assert!(Endpoint::custom("http://example.org").is_err());
    assert!(Endpoint::custom("https://me@example.org").is_err());
    assert!(Endpoint::named("gemini", "../unsafe").is_err());
    assert_eq!(
        Endpoint::local(1)
            .unwrap()
            .stream("m", "secret", "x", &AtomicBool::new(false), |_| {}),
        Err(Error::Invalid)
    );
}
#[test]
fn partial_and_cancel() {
    let c = AtomicBool::new(false);
    assert_eq!(
        decode(Format::Chat, &b"data: {}\n"[..], &c, |_| {}),
        Err(Error::Interrupted)
    );
    assert_eq!(
        decode(Format::Chat, &b"data: {\n"[..], &c, |_| {}),
        Err(Error::Protocol)
    );
    assert_eq!(
        decode(Format::Chat, &vec![b'a'; 65537][..], &c, |_| {}),
        Err(Error::Oversize)
    );
    let input = b"data: {\"delta\":{\"text\":\"hello\"}}\n\ndata: {\"type\":\"message_stop\"}\n";
    assert_eq!(
        decode(Format::Claude, &input[..], &c, |_| c
            .store(true, Ordering::Release)),
        Err(Error::Cancelled)
    );
}
#[test]
fn gemini() {
    let data=br#"data: {"candidates":[{"content":{"parts":[{"thought":true,"text":"hidden"},{"text":"answer"}]},"finishReason":"STOP"}]}
"#;
    let mut result = String::new();
    decode(Format::Gemini, &data[..], &AtomicBool::new(false), |s| {
        result.push_str(s)
    })
    .unwrap();
    assert_eq!(result, "answer");
}
#[test]
fn loopback_stream() {
    let server = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = server.local_addr().unwrap().port();
    let worker = std::thread::spawn(move || {
        let (mut socket, _) = server.accept().unwrap();
        socket
            .set_read_timeout(Some(std::time::Duration::from_secs(5)))
            .unwrap();
        let mut bytes = Vec::new();
        while !bytes.ends_with(b"\r\n\r\n") {
            let mut b = [0];
            socket.read_exact(&mut b).unwrap();
            bytes.push(b[0]);
        }
        let headers = String::from_utf8(bytes).unwrap().to_lowercase();
        assert!(headers.starts_with("post /v1/chat/completions "));
        assert!(!headers.contains("authorization:"));
        let len: usize = headers
            .lines()
            .find_map(|l| l.strip_prefix("content-length: "))
            .unwrap()
            .parse()
            .unwrap();
        let mut body = vec![0; len];
        socket.read_exact(&mut body).unwrap();
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(&body).unwrap()["messages"][0]["content"],
            "hello"
        );
        socket.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}]}\n\ndata: [DONE]\n\n").unwrap();
    });
    let mut result = String::new();
    Endpoint::local(port)
        .unwrap()
        .stream("test", "", "hello", &AtomicBool::new(false), |s| {
            result.push_str(s)
        })
        .unwrap();
    worker.join().unwrap();
    assert_eq!(result, "hi");
}

#[test]
fn title_and_reviewed_fork_preserve_original_history() {
    let mut d = db();
    let id = d
        .begin_turn("p", "chat-test", "  Outline   Mars 🌙\nprivate details")
        .unwrap();
    d.checkpoint("p", "chat-test", id, "answer").unwrap();
    d.close_turn("p", "chat-test", Some(id), true).unwrap();
    assert_eq!(d.sessions("p").unwrap()[0].1, "Outline Mars 🌙");
    let next = d.begin_turn("p", "chat-test", "again").unwrap();
    d.close_turn("p", "chat-test", Some(next), false).unwrap();
    assert!(d.fork_before("q", "chat-test", "leak", id).is_err());
    assert!(d.fork_before("p", "chat-test", "bad", id + 1).is_err());
    d.fork_before("p", "chat-test", "copy", next).unwrap();
    assert_eq!(d.page("p", "copy", i64::MAX).unwrap().len(), 2);
    assert_eq!(d.page("p", "chat-test", i64::MAX).unwrap().len(), 3);
    assert!(d.fork_before("p", "chat-test", "copy", id).is_err());
    assert_eq!(d.message("p", next).unwrap(), "again");
    assert_eq!(
        d.sessions("p")
            .unwrap()
            .iter()
            .find(|r| r.0 == "chat-test")
            .unwrap()
            .1,
        "Outline Mars 🌙"
    );
}

#[test]
fn stale_windows_cannot_resolve_a_growing_or_replaced_draft() {
    let mut d = db();
    let first = d.begin_turn("p", "a", "prompt").unwrap();
    assert!(d.resolve_draft("p", "a", (first, 0), true).is_err());
    assert!(d.checkpoint("p", "a", first, "🌙").unwrap());
    let stale = d.draft_state("p", "a").unwrap().unwrap();
    assert_eq!(stale, (first, 4));
    assert_eq!(d.draft_state("q", "a").unwrap(), None);
    assert!(d.resolve_draft("q", "a", stale, false).is_err());
    assert!(d.checkpoint("p", "a", first, "🌙!").unwrap());
    assert!(d.resolve_draft("p", "a", stale, false).is_err());
    d.resolve_draft("p", "a", (first, 5), true).unwrap();
    let next = d.begin_turn("p", "a", "next").unwrap();
    assert!(d.checkpoint("p", "a", next, "four").unwrap());
    assert!(d.resolve_draft("p", "a", stale, true).is_err());
    assert_eq!(d.draft("p", "a").unwrap().as_deref(), Some("four"));
    d.fork_before("p", "a", "retry", next).unwrap();
    assert_eq!(d.page("p", "retry", i64::MAX).unwrap().len(), 2);
    d.resolve_draft("p", "a", (next, 4), false).unwrap();
    assert_eq!(d.draft_state("p", "a").unwrap(), None);
}
