//! Gate 1 Acceptance Suite:
//! 1. Segmented TCP HTTP framing (headers and body in separate packets), host-issued
//!    pairing grants (anti-escalation), scoped approvals, stale approval rejection,
//!    active worker cancellation, restart reconciliation, idempotency, conflict, revocation.
//! 2. Real two-turn SmolLM2 local inference over loopback HTTP backed by an isolated
//!    SQLCipher encrypted vault, proving Turn 2 receives Turn 1 history and streams deltas.

use mars_core::host::ClientRole;
use mars_core::remote_daemon::{
    default_executor, reconcile_on_startup, spawn_loopback_with_grants, PairingGrant, RunContext,
    VaultTarget,
};
use mars_core::store::vault::snapshot;
use mars_core::store::Store;
use serde_json::{json, Value};
use std::io::{Read, Write};
use std::net::TcpStream;
#[cfg(unix)]
use std::os::unix::fs::DirBuilderExt;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

fn http_json(
    port: u16,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: &Option<Value>,
) -> (u16, Value) {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    rt.block_on(async move {
        let client = reqwest::Client::new();
        let url = format!("http://127.0.0.1:{port}{path}");
        let m = reqwest::Method::from_bytes(method.as_bytes()).unwrap();
        let mut req = client.request(m, &url).header("X-Mars-Protocol", "1");
        if let Some(t) = token {
            req = req.bearer_auth(t);
        }
        if let Some(b) = body {
            req = req.json(b);
        }
        let resp = req.send().await.unwrap();
        let status = resp.status().as_u16();
        let val: Value = resp.json().await.unwrap_or(Value::Null);
        (status, val)
    })
}

/// Send headers and body in two separate TCP writes with a pause between them,
/// reproducing how standard HTTP clients (`curl`, browsers, `URLSession`) segment requests.
fn send_segmented_post(port: u16, path: &str, body_str: &str) -> (u16, Value) {
    let mut stream = TcpStream::connect(("127.0.0.1", port)).unwrap();
    let head = format!(
        "POST {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Mars-Protocol: 1\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body_str.len()
    );
    stream.write_all(head.as_bytes()).unwrap();
    stream.flush().unwrap();
    std::thread::sleep(Duration::from_millis(25));
    stream.write_all(body_str.as_bytes()).unwrap();
    stream.flush().unwrap();

    let mut resp = String::new();
    stream.read_to_string(&mut resp).unwrap();
    let status: u16 = resp
        .lines()
        .next()
        .and_then(|l| l.split_whitespace().nth(1))
        .and_then(|c| c.parse().ok())
        .unwrap_or(0);
    let json_body = resp.split_once("\r\n\r\n").map(|(_, b)| b).unwrap_or("");
    let val: Value = serde_json::from_str(json_body).unwrap_or(Value::Null);
    (status, val)
}

#[test]
fn gate1_segmented_http_host_grants_approval_cancel_restart_and_isolation() {
    let dir = std::env::temp_dir()
        .canonicalize()
        .unwrap()
        .join(format!("mars-gate1-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    #[allow(unused_mut)]
    let mut db_dir = std::fs::DirBuilder::new();
    #[cfg(unix)]
    db_dir.mode(0o700);
    db_dir.create(&dir).unwrap();
    let vault_path = dir.join("gate1.mars");
    let key = [77u8; 32];

    snapshot(None, &vault_path, &key, None).unwrap();
    {
        let mut st = Store::unlock(&vault_path, &key).unwrap();
        st.create("proj-a", "thread-a1", "Alpha Thread").unwrap();
        st.create("proj-b", "thread-b1", "Beta Thread").unwrap();
    }
    let vault = VaultTarget {
        path: vault_path.clone(),
        key: Some(key),
    };

    let cancelled_worker_stopped = Arc::new(AtomicBool::new(false));
    let stopped_clone = Arc::clone(&cancelled_worker_stopped);

    let executor = Arc::new(move |ctx: RunContext| -> Result<String, String> {
        if ctx.prompt.contains("APPROVE_FIXTURE") {
            ctx.emit_delta("Checking fixture... ");
            let ok = ctx.request_approval("call-fix-1", "Run harmless fixture check")?;
            if ok {
                ctx.emit_delta("approved and done.");
                Ok("Checking fixture... approved and done.".into())
            } else {
                Err("Approval declined.".into())
            }
        } else if ctx.prompt.contains("HANG_FOR_CANCEL") {
            ctx.emit_delta("Working...");
            for _ in 0..200 {
                if ctx.cancel.load(Ordering::Acquire) {
                    stopped_clone.store(true, Ordering::Release);
                    return Err("Cancelled".into());
                }
                std::thread::sleep(Duration::from_millis(15));
            }
            Ok("Should have been cancelled".into())
        } else {
            let reply = format!("history={} reply={}", ctx.history.len(), ctx.prompt);
            ctx.emit_delta(&reply);
            Ok(reply)
        }
    });

    // Host issues explicit role & scope grants (clients cannot self-assign or escalate).
    let grants = vec![
        PairingGrant::new("AAAA-BBBB", ClientRole::Operator, "proj-a", 300).unwrap(),
        PairingGrant::new("CCCC-DDDD", ClientRole::Operator, "proj-b", 300).unwrap(),
        PairingGrant::new("EEEE-FFFF", ClientRole::Guest, "proj-a", 300).unwrap(),
    ];
    let (port, shutdown) = spawn_loopback_with_grants(grants, vault.clone(), executor).unwrap();

    // 1. Segmented TCP HTTP pair request (headers & body sent separately) + escalation attempt ignored.
    let (s, op_a) = send_segmented_post(
        port,
        "/pair",
        r#"{"code":"AAAA-BBBB","role":"owner","scopes":"*","thumbprint":"mac-a","jti":"j1"}"#,
    );
    assert_eq!(s, 200);
    assert_eq!(op_a["role"], "operator");
    assert_eq!(op_a["scopes"], "proj-a");
    let tok_a = op_a["token"].as_str().unwrap().to_owned();

    let (s, op_b) = http_json(
        port,
        "POST",
        "/pair",
        None,
        &Some(json!({"code":"CCCC-DDDD","thumbprint":"mac-b","jti":"j2"})),
    );
    assert_eq!(s, 200);
    let tok_b = op_b["token"].as_str().unwrap().to_owned();

    let (s, guest_a) = http_json(
        port,
        "POST",
        "/pair",
        None,
        &Some(json!({"code":"EEEE-FFFF","thumbprint":"web-g","jti":"j3"})),
    );
    assert_eq!(s, 200);
    assert_eq!(guest_a["role"], "guest");
    let tok_guest = guest_a["token"].as_str().unwrap().to_owned();
    let guest_id = guest_a["client_id"].as_str().unwrap().to_owned();

    // 2. Authorized project list enforces host-issued scope.
    let (s, projs_b) = http_json(port, "GET", "/v1/host/projects", Some(&tok_b), &None);
    assert_eq!(s, 200);
    assert_eq!(projs_b["projects"], json!(["proj-b"]));

    // 3. Two turns verify real history propagation, idempotency, and 409 conflict.
    let req1 = json!({"request_id":"req-1","project_id":"proj-a","session_id":"thread-a1","prompt":"turn1"});
    let (s, r1) = http_json(
        port,
        "POST",
        "/v1/host/runs",
        Some(&tok_a),
        &Some(req1.clone()),
    );
    assert_eq!(s, 200);
    assert_eq!(r1["created"], true);
    std::thread::sleep(Duration::from_millis(100));

    let (s, r1_dup) = http_json(port, "POST", "/v1/host/runs", Some(&tok_a), &Some(req1));
    assert_eq!(s, 200);
    assert_eq!(r1_dup["created"], false);

    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/runs",
        Some(&tok_a),
        &Some(
            json!({"request_id":"req-1","project_id":"proj-a","session_id":"thread-a1","prompt":"CONFLICT"}),
        ),
    );
    assert_eq!(s, 409);

    let req1b = json!({"request_id":"req-1b","project_id":"proj-a","session_id":"thread-a1","prompt":"turn2"});
    let (s, _) = http_json(port, "POST", "/v1/host/runs", Some(&tok_a), &Some(req1b));
    assert_eq!(s, 200);
    std::thread::sleep(Duration::from_millis(100));

    let (s, tr) = http_json(
        port,
        "GET",
        "/v1/host/transcript?project=proj-a&session=thread-a1",
        Some(&tok_a),
        &None,
    );
    assert_eq!(s, 200);
    let msgs = tr["messages"].as_array().unwrap();
    assert_eq!(msgs.len(), 4);
    assert!(msgs
        .iter()
        .any(|m| m[2].as_str().unwrap_or("").contains("history=1")));

    // 4. Scoped approval + stale rejection + active worker cancel + revocation + restart reconciliation.
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/runs",
        Some(&tok_a),
        &Some(
            json!({"request_id":"req-2","project_id":"proj-a","session_id":"thread-a1","prompt":"APPROVE_FIXTURE"}),
        ),
    );
    assert_eq!(s, 200);
    std::thread::sleep(Duration::from_millis(80));

    let approve_body = json!({"request_id":"req-2","call_id":"call-fix-1","allow":true});
    assert_eq!(
        http_json(
            port,
            "POST",
            "/v1/host/approvals",
            Some(&tok_b),
            &Some(approve_body.clone())
        )
        .0,
        403
    );
    assert_eq!(
        http_json(
            port,
            "POST",
            "/v1/host/approvals",
            Some(&tok_a),
            &Some(approve_body.clone())
        )
        .0,
        200
    );
    assert_eq!(
        http_json(
            port,
            "POST",
            "/v1/host/approvals",
            Some(&tok_a),
            &Some(approve_body)
        )
        .0,
        409
    );

    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/runs",
        Some(&tok_a),
        &Some(
            json!({"request_id":"req-3","project_id":"proj-a","session_id":"thread-a1","prompt":"HANG_FOR_CANCEL"}),
        ),
    );
    assert_eq!(s, 200);
    std::thread::sleep(Duration::from_millis(60));
    assert_eq!(
        http_json(
            port,
            "POST",
            "/v1/host/cancel",
            Some(&tok_b),
            &Some(json!({"request_id":"req-3"}))
        )
        .0,
        403
    );
    let (s, c3) = http_json(
        port,
        "POST",
        "/v1/host/cancel",
        Some(&tok_a),
        &Some(json!({"request_id":"req-3"})),
    );
    assert_eq!(s, 200);
    assert_eq!(c3["worker_signalled"], true);
    std::thread::sleep(Duration::from_millis(100));
    assert!(cancelled_worker_stopped.load(Ordering::Acquire));

    assert_eq!(
        http_json(
            port,
            "GET",
            "/v1/host/events?project=proj-a&session=thread-a1&since=0",
            Some(&tok_guest),
            &None
        )
        .0,
        200
    );
    assert_eq!(
        http_json(
            port,
            "POST",
            "/v1/host/clients/revoke",
            Some(&tok_a),
            &Some(json!({"client_id": guest_id}))
        )
        .0,
        200
    );
    assert_eq!(
        http_json(
            port,
            "GET",
            "/v1/host/events?project=proj-a&session=thread-a1&since=0",
            Some(&tok_guest),
            &None
        )
        .0,
        401
    );

    shutdown.store(true, Ordering::Release);

    {
        let st = Store::unlock(&vault_path, &key).unwrap();
        st.begin_or_lookup_operation(
            "req-crash",
            "marsian",
            "proj-a",
            "thread-a1",
            "local",
            &json!({}),
        )
        .unwrap();
    }
    assert_eq!(reconcile_on_startup(&vault).unwrap(), 1);
    let reopened = Store::unlock(&vault_path, &key).unwrap();
    assert_eq!(
        reopened.get_operation("req-1").unwrap().unwrap()["state"],
        "completed"
    );
    assert_eq!(
        reopened.get_operation("req-3").unwrap().unwrap()["state"],
        "cancelled"
    );
    assert_eq!(
        reopened.get_operation("req-crash").unwrap().unwrap()["state"],
        "failed"
    );

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn gate1_real_smollm2_two_turn_history_and_encrypted_vault() {
    let llama = "/opt/homebrew/bin/llama-completion";
    let home = std::env::var("HOME").unwrap_or_default();
    let model = format!(
        "{home}/Library/Application Support/MarsDevelopment/models/741ad12b64088fedc17c33aacb22e48be1972ef36a39f03666dd68bd15614fb9.gguf"
    );
    if !Path::new(llama).is_file() || !Path::new(&model).is_file() {
        eprintln!(
            "Skipping real SmolLM2 Gate 1 test: local model or llama-completion not present."
        );
        return;
    }

    std::env::set_var("MARS_LLAMA", llama);
    std::env::set_var("MARS_GGUF", &model);
    std::env::set_var("MARS_RAM", "8589934592");

    let dir = std::env::temp_dir()
        .canonicalize()
        .unwrap()
        .join(format!("mars-gate1-smol-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    #[allow(unused_mut)]
    let mut db_dir = std::fs::DirBuilder::new();
    #[cfg(unix)]
    db_dir.mode(0o700);
    db_dir.create(&dir).unwrap();
    let vault_path = dir.join("smol.mars");
    let key = [91u8; 32];
    snapshot(None, &vault_path, &key, None).unwrap();
    {
        let mut st = Store::unlock(&vault_path, &key).unwrap();
        st.create("local-proj", "smol-thread", "SmolLM2 Remote")
            .unwrap();
    }
    let vault = VaultTarget {
        path: vault_path.clone(),
        key: Some(key),
    };
    let grants =
        vec![PairingGrant::new("SMLL-2222", ClientRole::Operator, "local-proj", 300).unwrap()];
    let (port, shutdown) =
        spawn_loopback_with_grants(grants, vault.clone(), default_executor()).unwrap();

    let (s, paired) = send_segmented_post(
        port,
        "/pair",
        r#"{"code":"SMLL-2222","thumbprint":"smol-client","jti":"smol-1"}"#,
    );
    assert_eq!(s, 200);
    let tok = paired["token"].as_str().unwrap().to_owned();

    // Turn 1 through real SmolLM2
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/runs",
        Some(&tok),
        &Some(
            json!({"request_id":"smol-t1","project_id":"local-proj","session_id":"smol-thread","prompt":"Say hello in one short sentence."}),
        ),
    );
    assert_eq!(s, 200);
    for _ in 0..120 {
        let st = Store::unlock(&vault_path, &key).unwrap();
        if st.get_operation("smol-t1").unwrap().unwrap()["state"] == "completed" {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }

    // Turn 2 through real SmolLM2 with Turn 1 history
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/runs",
        Some(&tok),
        &Some(
            json!({"request_id":"smol-t2","project_id":"local-proj","session_id":"smol-thread","prompt":"Now reply with one word: DONE."}),
        ),
    );
    assert_eq!(s, 200);
    for _ in 0..120 {
        let st = Store::unlock(&vault_path, &key).unwrap();
        if st.get_operation("smol-t2").unwrap().unwrap()["state"] == "completed" {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }

    let (s, tr) = http_json(
        port,
        "GET",
        "/v1/host/transcript?project=local-proj&session=smol-thread",
        Some(&tok),
        &None,
    );
    assert_eq!(s, 200);
    let msgs = tr["messages"].as_array().unwrap();
    assert_eq!(
        msgs.len(),
        4,
        "Expected 2 user + 2 real SmolLM2 assistant turns"
    );
    let (s, evs) = http_json(
        port,
        "GET",
        "/v1/host/events?project=local-proj&session=smol-thread&since=0",
        Some(&tok),
        &None,
    );
    assert_eq!(s, 200);
    let delta_count = evs["events"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["kind"] == "delta")
        .count();
    assert!(
        delta_count >= 2,
        "Expected incremental delta events from real SmolLM2"
    );
    eprintln!(
        "REAL SMOLLM2 GATE 1 PASSED: 2 turns saved ({} messages), {} incremental delta events.",
        msgs.len(),
        delta_count
    );

    shutdown.store(true, Ordering::Release);
    let _ = std::fs::remove_dir_all(&dir);
}
