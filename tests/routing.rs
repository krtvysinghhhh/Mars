use mars_core::{download::download, provider::Endpoint};

#[test]
fn private_destinations_are_rejected_before_any_file_or_request() {
    let dir = std::env::temp_dir().join(format!("mars-route-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    for host in [
        "localhost",
        "x.localhost.",
        "printer.local",
        "private.internal",
        "intranet",
        "0.0.0.0",
        "127.1",
        "0x7f000001",
        "2130706433",
        "10.0.0.2",
        "172.31.0.7",
        "192.168.1.1",
        "169.254.169.254",
        "100.64.0.1",
        "[::1]",
        "[::ffff:127.0.0.1]",
        "[fe80::1]",
        "[fd00::1]",
        "[64:ff9b::7f00:1]",
    ] {
        let url = format!("https://{host}/v1/chat/completions");
        assert!(Endpoint::custom(&url).is_err(), "{host}");
        assert!(Endpoint::named(&format!("https://{host}/v1"), "example").is_err());
        assert_eq!(
            download(&url, &dir, &"a".repeat(64), 24),
            Err(mars_core::provider::Error::Invalid)
        );
        assert!(std::fs::read_dir(&dir).unwrap().next().is_none());
    }
    assert!(Endpoint::custom("https://models.example.org/v1/chat/completions").is_ok());
    assert!(Endpoint::local(8080).unwrap().is_local());
    std::fs::remove_dir(dir).unwrap();
}

#[test]
fn gateway_routes_require_exact_canonical_bases() {
    for route in [
        "https://key@host.example.com/v1",
        "https://host.example.com/v1?key=secret",
        "https://host.example.com/v1#access",
        "https://host.example.com/path/../v1",
        "https://host.example.com/v1/",
        "http://host.example.org/v1",
        "https://host.example.com:0/v1",
    ] {
        assert!(Endpoint::named(route, "example").is_err());
    }
    let ep = Endpoint::named("https://models.example.com:8443/v1", "example").unwrap();
    assert!(!ep.is_local());
    assert!(ep.models("").is_err());
}
