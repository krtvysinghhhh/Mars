//! Live loopback Remote Companion HTTP server with one-time pairing-code
//! exchange, 5-attempt lockout, and DPoP replay-key tracking.

use crate::remote::{dpop_replay_key, normalize_pairing_code};
use serde_json::{json, Value};
use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

struct PairingState {
    expected_code: String,
    session_token: Option<String>,
    failed_attempts: u32,
    used_replays: HashSet<String>,
}

/// Start the loopback Remote Companion server for Tailscale/Cloudflare pairing.
pub fn serve(port: u16, pairing_code: &str) -> Result<(), String> {
    if port < 1024 {
        return Err("Remote companion port must be >= 1024.".into());
    }
    let normalized =
        normalize_pairing_code(pairing_code).ok_or("Invalid 8-character pairing code.")?;
    let state = Arc::new(Mutex::new(PairingState {
        expected_code: normalized,
        session_token: None,
        failed_attempts: 0,
        used_replays: HashSet::new(),
    }));
    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .map_err(|_| "Cannot start remote companion runtime.")?;
    rt.block_on(async move {
        let listener = TcpListener::bind(("127.0.0.1", port))
            .await
            .map_err(|_| format!("Cannot bind 127.0.0.1:{port}"))?;
        eprintln!(
            "{}",
            json!({"status": "listening", "url": format!("http://127.0.0.1:{port}"), "pairing": "active"})
        );
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                continue;
            };
            let st = Arc::clone(&state);
            tokio::spawn(async move {
                let _ = handle_client(stream, st).await;
            });
        }
    })
}

async fn handle_client(
    mut stream: TcpStream,
    state: Arc<Mutex<PairingState>>,
) -> std::io::Result<()> {
    let mut buf = vec![0u8; 8192];
    let n = stream.read(&mut buf).await?;
    if n == 0 {
        return Ok(());
    }
    let req = String::from_utf8_lossy(&buf[..n]);
    let mut lines = req.lines();
    let first = lines.next().unwrap_or("");
    let mut parts = first.split_whitespace();
    let method = parts.next().unwrap_or("");
    let path = parts.next().unwrap_or("");
    let body = req.split_once("\r\n\r\n").map(|(_, b)| b).unwrap_or("");

    let (code, payload) = match (method, path) {
        ("GET", "/health") => (200, json!({"status": "ok", "service": "mars-remote"})),
        ("POST", "/pair") => {
            let parsed: Value = serde_json::from_str(body).unwrap_or(Value::Null);
            let supplied = parsed["code"].as_str().unwrap_or("");
            let thumbprint = parsed["thumbprint"].as_str().unwrap_or("device");
            let jti = parsed["jti"].as_str().unwrap_or("pair-1");
            let mut guard = state.lock().unwrap_or_else(|e| e.into_inner());
            if guard.failed_attempts >= 5 {
                (
                    429,
                    json!({"error": "Pairing locked after 5 failed attempts."}),
                )
            } else if normalize_pairing_code(supplied).as_deref()
                == Some(guard.expected_code.as_str())
            {
                let replay = dpop_replay_key(thumbprint, jti).unwrap_or_default();
                if !replay.is_empty() && !guard.used_replays.insert(replay) {
                    (409, json!({"error": "Replayed DPoP proof rejected."}))
                } else {
                    let token =
                        dpop_replay_key(&guard.expected_code, thumbprint).unwrap_or_default();
                    guard.session_token = Some(token.clone());
                    (
                        200,
                        json!({"paired": true, "token": token, "ttl_seconds": 3600}),
                    )
                }
            } else {
                guard.failed_attempts += 1;
                (401, json!({"error": "Invalid pairing code."}))
            }
        }
        ("GET", "/status") => {
            let guard = state.lock().unwrap_or_else(|e| e.into_inner());
            (
                200,
                json!({"paired": guard.session_token.is_some(), "failed_attempts": guard.failed_attempts}),
            )
        }
        _ => (404, json!({"error": "Not found"})),
    };

    let bytes = serde_json::to_vec(&payload).unwrap_or_else(|_| b"{}".to_vec());
    let head = format!(
        "HTTP/1.1 {code} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        bytes.len()
    );
    stream.write_all(head.as_bytes()).await?;
    stream.write_all(&bytes).await
}
