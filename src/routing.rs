//! Shared outbound policy for HTTPS APIs and model downloads.
//! The explicit credential-free loopback adapter has a numeric address only.
use reqwest::dns::{Addrs, Name, Resolve, Resolving};
use std::{
    io,
    net::{IpAddr, SocketAddr},
};

pub(crate) struct PublicDns;

fn public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => {
            let [a, b, c, _] = v.octets();
            !matches!(
                (a, b, c),
                (0 | 10 | 127 | 224..=255, _, _)
                    | (100, 64..=127, _)
                    | (169, 254, _)
                    | (172, 16..=31, _)
                    | (192, 0, 0 | 2)
                    | (192, 88, 99)
                    | (192, 168, _)
                    | (198, 18..=19, _)
                    | (198, 51, 100)
                    | (203, 0, 113)
            )
        }
        IpAddr::V6(v) => {
            // Global unicast only, excluding special-use, documentation and 6to4.
            let [a, b, ..] = v.segments();
            (0x2000..=0x3fff).contains(&a)
                && !matches!(
                    (a, b),
                    (0x2001, 0..=0x1ff | 0xdb8) | (0x2002, _) | (0x3fff, 0..=0x0fff)
                )
        }
    }
}

fn allowed_host(name: &str) -> bool {
    let name = name.strip_suffix('.').unwrap_or(name);
    let literal = name
        .strip_prefix('[')
        .and_then(|n| n.strip_suffix(']'))
        .unwrap_or(name);
    if let Ok(addr) = literal.parse() {
        return public(addr);
    }
    name.contains('.')
        && name.len() <= 253
        && ![".local", ".localhost", ".internal", ".home.arpa", ".lan"]
            .iter()
            .any(|suffix| name.ends_with(suffix))
        && name.split('.').all(|s| {
            !s.is_empty()
                && s.len() <= 63
                && !s.starts_with('-')
                && !s.ends_with('-')
                && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

pub(crate) fn public_url(url: &reqwest::Url) -> bool {
    url.scheme() == "https"
        && url.host_str().is_some_and(allowed_host)
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
        && url.port() != Some(0)
}

fn vetted(addrs: impl Iterator<Item = SocketAddr>) -> io::Result<Addrs> {
    let mut approved = Vec::new();
    for addr in addrs {
        if !public(addr.ip()) || approved.len() >= 64 {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        approved.push(addr);
    }
    if approved.is_empty() {
        return Err(io::ErrorKind::NotFound.into());
    }
    Ok(Box::new(approved.into_iter()))
}

impl Resolve for PublicDns {
    fn resolve(&self, name: Name) -> Resolving {
        Box::pin(async move {
            let host = name.as_str().to_ascii_lowercase();
            if !allowed_host(&host) {
                return Err(io::Error::from(io::ErrorKind::PermissionDenied).into());
            }
            // The connector consumes the actual checked addresses, with no second lookup.
            let addresses = tokio::net::lookup_host((host.as_str(), 0)).await?;
            Ok(vetted(addresses)?)
        })
    }
}

#[test]
fn mixed_answers_fail_closed_and_public_answers_are_preserved() {
    let global: SocketAddr = "1.1.1.1:0".parse().unwrap();
    let v6: SocketAddr = "[2606:4700:4700::1111]:0".parse().unwrap();
    let private: SocketAddr = "192.168.0.1:0".parse().unwrap();
    assert!(vetted([global, private].into_iter()).is_err());
    assert!(vetted([private, global].into_iter()).is_err());
    assert!(vetted([global; 65].into_iter()).is_err());
    assert!(vetted(std::iter::empty()).is_err());
    assert_eq!(
        vetted([global, v6].into_iter())
            .unwrap()
            .collect::<Vec<_>>(),
        [global, v6]
    );
}
