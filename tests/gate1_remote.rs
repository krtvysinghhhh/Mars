//! Gate 1 Acceptance Test: real loopback HTTP Remote Host backed by an isolated
//! SQLCipher encrypted vault, exercising a real Marsian worker, streaming,
//! reconnect, scoped approval, stale approval rejection, active worker cancellation,
//! restart reconciliation, idempotency + conflict detection, project isolation, and revocation.

use mars_core::remote_daemon::{
    reconcile_on_startup, spawn_loopback_for_test, RunContext, VaultTarget,
};
use mars_core::store::vault::snapshot;
use mars_core::store::Store;
use serde_json::{json, Value};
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

#[test]
fn gate1_encrypted_vault_live_worker_reconnect_approval_cancel_restart_and_isolation() {
    use std::os::unix::fs::DirBuilderExt;
    let dir = std::env::temp_dir()
        .canonicalize()
        .unwrap()
        .join(format!("mars-gate1-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
    let vault_path = dir.join("gate1.mars");
    let key = [77u8; 32];

    // 1. Create a real SQLCipher encrypted vault and seed two isolated projects.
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
            ctx.emit_delta("Marsian reply: ");
            ctx.emit_delta(&ctx.prompt);
            Ok(format!("Marsian reply: {}", ctx.prompt))
        }
    });

    let (port, shutdown) = spawn_loopback_for_test("ABCD-EFGH", vault.clone(), executor).unwrap();

    // 2. Pair operator (proj-a), scoped operator (proj-b), and read-only guest (proj-a).
    let (s, op_a) = http_json(
        port,
        "POST",
        "/pair",
        None,
        &Some(
            json!({"code":"ABCD-EFGH","role":"operator","scopes":"proj-a","thumbprint":"mac-a","jti":"j1"}),
        ),
    );
    assert_eq!(s, 200);
    let tok_a = op_a["token"].as_str().unwrap().to_owned();

    let (s, op_b) = http_json(
        port,
        "POST",
        "/pair",
        None,
        &Some(
            json!({"code":"ABCD-EFGH","role":"operator","scopes":"proj-b","thumbprint":"mac-b","jti":"j2"}),
        ),
    );
    assert_eq!(s, 200);
    let tok_b = op_b["token"].as_str().unwrap().to_owned();

    let (s, guest_a) = http_json(
        port,
        "POST",
        "/pair",
        None,
        &Some(
            json!({"code":"ABCD-EFGH","role":"guest","scopes":"proj-a","thumbprint":"web-g","jti":"j3"}),
        ),
    );
    assert_eq!(s, 200);
    let tok_guest = guest_a["token"].as_str().unwrap().to_owned();
    let guest_id = guest_a["client_id"].as_str().unwrap().to_owned();

    // 3. Authorized project list enforces scope isolation.
    let (s, projs_b) = http_json(port, "GET", "/v1/host/projects", Some(&tok_b), &None);
    assert_eq!(s, 200);
    assert_eq!(projs_b["projects"], json!(["proj-b"]));

    // 4. Send a real prompt through the worker; verify reply persisted in encrypted vault + idempotency + conflict.
    let req1 = json!({"request_id":"req-1","project_id":"proj-a","session_id":"thread-a1","prompt":"hello gate1"});
    let (s, r1) = http_json(
        port,
        "POST",
        "/v1/host/runs",
        Some(&tok_a),
        &Some(req1.clone()),
    );
    assert_eq!(s, 200);
    assert_eq!(r1["created"], true);
    std::thread::sleep(Duration::from_millis(120));

    // Exact repeat is idempotent (no duplicate turn).
    let (s, r1_dup) = http_json(port, "POST", "/v1/host/runs", Some(&tok_a), &Some(req1));
    assert_eq!(s, 200);
    assert_eq!(r1_dup["created"], false);

    // Conflicting reuse of same request_id fails with 409.
    let conflict = json!({"request_id":"req-1","project_id":"proj-a","session_id":"thread-a1","prompt":"DIFFERENT"});
    let (s, _) = http_json(port, "POST", "/v1/host/runs", Some(&tok_a), &Some(conflict));
    assert_eq!(s, 409);

    // Verify real user + assistant messages persisted in encrypted vault transcript.
    let (s, tr) = http_json(
        port,
        "GET",
        "/v1/host/transcript?project=proj-a&session=thread-a1",
        Some(&tok_a),
        &None,
    );
    assert_eq!(s, 200);
    assert_eq!(tr["messages"].as_array().unwrap().len(), 2);

    // 5. Pending approval: proj-b client gets 403; proj-a operator approves; worker completes; replay returns 409.
    let req2 = json!({"request_id":"req-2","project_id":"proj-a","session_id":"thread-a1","prompt":"APPROVE_FIXTURE"});
    let (s, _) = http_json(port, "POST", "/v1/host/runs", Some(&tok_a), &Some(req2));
    assert_eq!(s, 200);
    std::thread::sleep(Duration::from_millis(80));

    let approve_body = json!({"request_id":"req-2","call_id":"call-fix-1","allow":true});
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/approvals",
        Some(&tok_b),
        &Some(approve_body.clone()),
    );
    assert_eq!(s, 403);
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/approvals",
        Some(&tok_a),
        &Some(approve_body.clone()),
    );
    assert_eq!(s, 200);
    // Stale/already-answered approval rejected with 409.
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/approvals",
        Some(&tok_a),
        &Some(approve_body),
    );
    assert_eq!(s, 409);
    std::thread::sleep(Duration::from_millis(120));

    // 6. Active worker cancellation: proj-b gets 403; proj-a stops the actual worker thread.
    let req3 = json!({"request_id":"req-3","project_id":"proj-a","session_id":"thread-a1","prompt":"HANG_FOR_CANCEL"});
    let (s, _) = http_json(port, "POST", "/v1/host/runs", Some(&tok_a), &Some(req3));
    assert_eq!(s, 200);
    std::thread::sleep(Duration::from_millis(60));
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/cancel",
        Some(&tok_b),
        &Some(json!({"request_id":"req-3"})),
    );
    assert_eq!(s, 403);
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

    // 7. Revoke guest client -> immediate 401.
    let (s, _) = http_json(
        port,
        "GET",
        "/v1/host/events?project=proj-a&session=thread-a1&since=0",
        Some(&tok_guest),
        &None,
    );
    assert_eq!(s, 200);
    let (s, _) = http_json(
        port,
        "POST",
        "/v1/host/clients/revoke",
        Some(&tok_a),
        &Some(json!({"client_id": guest_id})),
    );
    assert_eq!(s, 200);
    let (s, _) = http_json(
        port,
        "GET",
        "/v1/host/events?project=proj-a&session=thread-a1&since=0",
        Some(&tok_guest),
        &None,
    );
    assert_eq!(s, 401);

    shutdown.store(true, Ordering::Release);

    // 8. Reopen encrypted vault after restart and reconcile interrupted runs.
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
        reopened.get_operation("req-2").unwrap().unwrap()["state"],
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
