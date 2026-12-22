use mars_core::provider::*;
use std::{
    io::{BufReader, Read},
    net::TcpListener,
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};
#[test]
fn fragmented_multiline() {
    for size in 1..20 {
        let data="\u{feff}:comment\r\nid: 123\revent: token\ndata: {\"choices\":\r\ndata: [{\"delta\":{\"content\":\"🌍\"}}]}\r\n\r\ndata: [DONE]\n\n";
        let mut out = String::new();
        decode(
            Format::Chat,
            BufReader::with_capacity(size, data.as_bytes()),
            &AtomicBool::new(false),
            |s| out.push_str(s),
        )
        .unwrap();
        assert_eq!(out, "🌍")
    }
}
#[test]
fn stalled_read_cancel() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let flag = AtomicBool::new(false);
    std::thread::scope(|scope| {
        let worker = scope.spawn(|| {
            Endpoint::local(port)
                .unwrap()
                .stream("model", "", "prompt", &flag, |_| {})
        });
        let (mut conn, _) = listener.accept().unwrap();
        conn.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let mut buf = [0; 4096];
        assert!(conn.read(&mut buf).unwrap() > 0);
        let start = Instant::now();
        flag.store(true, Ordering::Release);
        assert_eq!(worker.join().unwrap(), Err(Error::Cancelled));
        eprintln!("cancel latency {:?}", start.elapsed());
        assert!(start.elapsed() < Duration::from_secs(1));
    });
}
#[cfg(unix)]
#[test]
fn deny_links_and_secrets() {
    let root = std::env::temp_dir().join(format!("mars-links-{}", std::process::id()));
    std::fs::create_dir(&root).unwrap();
    std::fs::write(root.join("secret.pem"), "private").unwrap();
    std::os::unix::fs::symlink("secret.pem", root.join("alias")).unwrap();
    std::fs::hard_link(root.join("secret.pem"), root.join("hard")).unwrap();
    for name in ["alias", "hard", "secret.pem"] {
        assert!(mars_core::policy::preview(&root, name.as_ref()).is_err());
    }
    std::fs::remove_dir_all(root).unwrap();
}
