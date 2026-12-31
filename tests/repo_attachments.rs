use serde_json::{json, Value};
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread;

fn temp_dir(tag: &str) -> PathBuf {
    let raw = std::env::temp_dir().join(format!(
        "mars-e2e-repo-{tag}-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::create_dir_all(&raw).unwrap();
    raw.canonicalize().unwrap()
}

fn init_repo(dir: &Path, branch: &str) {
    std::fs::create_dir_all(dir).unwrap();
    assert!(Command::new("git")
        .current_dir(dir)
        .args(["init", "-b", branch])
        .status()
        .unwrap()
        .success());
    Command::new("git")
        .current_dir(dir)
        .args(["config", "user.email", "test@mars.local"])
        .status()
        .unwrap();
    Command::new("git")
        .current_dir(dir)
        .args(["config", "user.name", "Mars Test"])
        .status()
        .unwrap();
}

fn native_frame(
    args: &[&str],
    key: Option<&[u8; 32]>,
    body: &str,
    v2_dest_and_limits: Option<(&str, &str)>,
) -> Vec<u8> {
    let mut full: Vec<String> = Vec::new();
    if let Some((dest, lim)) = v2_dest_and_limits {
        full.push("mars.v2".into());
        full.push(dest.into());
        full.push(format!("--limits={lim}"));
    }
    if key.is_some() {
        full.push("--vault".into());
    }
    full.extend(args.iter().map(|s| (*s).to_owned()));
    let header = serde_json::to_vec(&full).unwrap();
    let mut out = Vec::new();
    out.extend_from_slice(&(header.len() as u32).to_be_bytes());
    out.extend_from_slice(&header);
    if let Some(k) = key {
        out.extend_from_slice(k);
    }
    if v2_dest_and_limits.is_some() {
        out.extend_from_slice(&(body.len() as u32).to_be_bytes());
    }
    out.extend_from_slice(body.as_bytes());
    out
}

fn run_native(bin: &Path, frame: &[u8], repos_json: Option<&str>) -> (i32, String, String) {
    let mut cmd = Command::new(bin);
    cmd.arg("--native")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(repos) = repos_json {
        cmd.env("MARS_REPOS", repos);
    } else {
        cmd.env_remove("MARS_REPOS");
    }
    let mut child = cmd.spawn().unwrap();
    child.stdin.take().unwrap().write_all(frame).unwrap();
    let out = child.wait_with_output().unwrap();
    (
        out.status.code().unwrap_or(-1),
        String::from_utf8_lossy(&out.stdout).into_owned(),
        String::from_utf8_lossy(&out.stderr).into_owned(),
    )
}

#[test]
fn end_to_end_repository_attachments_retrieve_on_demand_isolate_repos_and_clean_transcript() {
    let bin = PathBuf::from(env!("CARGO_BIN_EXE_mars-core"));
    let base = temp_dir("chat");
    let vault = base.join("history.mars");
    let key = [0x42u8; 32];

    // Initialize isolated encrypted vault.
    let (rc, _, err) = run_native(
        &bin,
        &native_frame(&["init", vault.to_str().unwrap()], Some(&key), "", None),
        None,
    );
    assert_eq!(rc, 0, "init failed: {err}");

    // Create two independent local Git repositories.
    let repo_alpha = base.join("orbital-nav");
    let repo_beta = base.join("telemetry-bus");
    init_repo(&repo_alpha, "feat/guidance");
    init_repo(&repo_beta, "main");

    std::fs::create_dir_all(repo_alpha.join("src")).unwrap();
    std::fs::write(repo_alpha.join(".gitignore"), "build_cache.txt\n").unwrap();
    std::fs::write(repo_alpha.join("build_cache.txt"), "IGNORED_CACHE_VALUE").unwrap();
    std::fs::write(repo_alpha.join(".env"), "SECRET_TOKEN=top_secret_env_val").unwrap();
    std::fs::write(
        repo_alpha.join("src/guidance.rs"),
        "pub fn compute_burn_delta_v(mass_kg: f64) -> f64 {\n    mass_kg * 9.81\n}\n",
    )
    .unwrap();
    Command::new("git")
        .current_dir(&repo_alpha)
        .args(["add", "."])
        .status()
        .unwrap();
    Command::new("git")
        .current_dir(&repo_alpha)
        .args(["commit", "-m", "initial"])
        .status()
        .unwrap();
    // Create an uncommitted modification to verify Git status/diff reporting.
    std::fs::write(
        repo_alpha.join("src/guidance.rs"),
        "pub fn compute_burn_delta_v(mass_kg: f64) -> f64 {\n    mass_kg * 3.721\n}\n",
    )
    .unwrap();

    std::fs::create_dir_all(repo_beta.join("src")).unwrap();
    std::fs::write(
        repo_beta.join("src/packet.rs"),
        "pub struct TelemetryFrame {\n    pub sequence_id: u64,\n}\n",
    )
    .unwrap();

    // 1. Verify `repo-inspect` from a subdirectory resolves root, branch, and dirty status.
    let inspect_out = Command::new(&bin)
        .args(["repo-inspect", repo_alpha.join("src").to_str().unwrap()])
        .output()
        .unwrap();
    assert!(inspect_out.status.success());
    let inspected: Value = serde_json::from_slice(&inspect_out.stdout).unwrap();
    assert_eq!(inspected["name"], "orbital-nav");
    assert_eq!(inspected["branch"], "feat/guidance");
    assert_eq!(inspected["root"], repo_alpha.to_str().unwrap());
    assert!(inspected["status"].as_str().unwrap().contains("modified"));

    // 2. Start a local mock OpenAI-compatible server that captures the actual prompt/tool calls.
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let captured_bodies: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));
    let captured_clone = Arc::clone(&captured_bodies);

    let server = thread::spawn(move || {
        for turn_idx in 0..3 {
            let (mut stream, _) = listener.accept().unwrap();
            let mut buf = Vec::new();
            let mut tmp = [0u8; 4096];
            let header_end;
            loop {
                let n = stream.read(&mut tmp).unwrap();
                assert!(n > 0);
                buf.extend_from_slice(&tmp[..n]);
                if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                    header_end = pos + 4;
                    break;
                }
            }
            let headers = String::from_utf8_lossy(&buf[..header_end]).to_ascii_lowercase();
            let content_len = headers
                .lines()
                .find_map(|l| {
                    l.strip_prefix("content-length:")?
                        .trim()
                        .parse::<usize>()
                        .ok()
                })
                .unwrap_or(0);
            while buf.len() < header_end + content_len {
                let n = stream.read(&mut tmp).unwrap();
                if n == 0 {
                    break;
                }
                buf.extend_from_slice(&tmp[..n]);
            }
            let body_json: Value =
                serde_json::from_slice(&buf[header_end..(header_end + content_len)]).unwrap();
            captured_clone.lock().unwrap().push(body_json.clone());

            // Turn 0: model invokes `repo_read_file` tool on demand!
            // Turn 1: model receives tool result and returns final answer!
            // Turn 2: after repository removal, streaming chat with no repo context!
            if turn_idx == 0 {
                let resp = json!({
                    "id": "chatcmpl-1",
                    "choices": [{
                        "index": 0,
                        "finish_reason": "tool_calls",
                        "delta": {
                            "tool_calls": [{
                                "index": 0,
                                "id": "call_read_1",
                                "type": "function",
                                "function": {
                                    "name": "repo_read_file",
                                    "arguments": json!({"repo": "telemetry-bus", "path": "src/packet.rs"}).to_string()
                                }
                            }]
                        }
                    }],
                    "usage": {"prompt_tokens": 80, "completion_tokens": 20, "total_tokens": 100}
                });
                let payload = format!(
                    "data: {}\n\ndata: [DONE]\n\n",
                    serde_json::to_string(&resp).unwrap()
                );
                let http = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    payload.len(),
                    payload
                );
                stream.write_all(http.as_bytes()).unwrap();
            } else {
                let reply_text = if turn_idx == 1 {
                    "compute_burn_delta_v uses 3.721 (Mars gravity) and TelemetryFrame has sequence_id: u64."
                } else {
                    "No repositories are attached to this turn."
                };
                let chunk = json!({
                    "id": "chatcmpl-2",
                    "choices": [{
                        "index": 0,
                        "delta": {"content": reply_text},
                        "finish_reason": "stop"
                    }],
                    "usage": {"prompt_tokens": 50, "completion_tokens": 15, "total_tokens": 65}
                });
                let payload = format!(
                    "data: {}\n\ndata: [DONE]\n\n",
                    serde_json::to_string(&chunk).unwrap()
                );
                let http = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    payload.len(),
                    payload
                );
                stream.write_all(http.as_bytes()).unwrap();
            }
        }
    });

    let route = format!("local:{port}");
    let repos_json = serde_json::to_string(&vec![
        repo_alpha.to_str().unwrap(),
        repo_beta.to_str().unwrap(),
    ])
    .unwrap();
    let user_question = "How does compute_burn_delta_v work and what fields are in TelemetryFrame? Also check git diff.";

    // Send chat with both repositories attached and tool-calling enabled.
    let (rc, stdout, stderr) = run_native(
        &bin,
        &native_frame(
            &[
                "chat",
                vault.to_str().unwrap(),
                "personal",
                "s1",
                &route,
                "mock-coder",
            ],
            Some(&key),
            user_question,
            Some(("", r#"{"context":32768,"output":1024,"tools":true}"#)),
        ),
        Some(&repos_json),
    );
    assert_eq!(rc, 0, "chat with repos failed: {stderr}");
    assert!(stdout.contains("3.721") && stdout.contains("sequence_id"));

    // Send follow-up AFTER removing all repositories (`MARS_REPOS` unset) -> verifies revocation!
    let (rc2, stdout2, stderr2) = run_native(
        &bin,
        &native_frame(
            &[
                "chat",
                vault.to_str().unwrap(),
                "personal",
                "s1",
                &route,
                "mock-coder",
            ],
            Some(&key),
            "Are any repositories still attached?",
            Some(("", r#"{"context":32768,"output":1024,"tools":false}"#)),
        ),
        None,
    );
    assert_eq!(rc2, 0, "follow-up failed: {stderr2}");
    assert!(stdout2.contains("No repositories are attached"));

    server.join().unwrap();

    // Verify captured HTTP payloads:
    let bodies = captured_bodies.lock().unwrap();
    assert_eq!(bodies.len(), 3);
    let first_req = serde_json::to_string(&bodies[0]).unwrap();
    assert!(first_req.contains("orbital-nav"));
    assert!(first_req.contains("feat/guidance"));
    assert!(first_req.contains("compute_burn_delta_v"));
    assert!(first_req.contains("3.721"));
    // Secrets and gitignored files NEVER transmitted!
    assert!(!first_req.contains("IGNORED_CACHE_VALUE"));
    assert!(!first_req.contains("top_secret_env_val"));

    // Second HTTP request contains the on-demand `repo_read_file` tool result for `telemetry-bus`!
    let second_req = serde_json::to_string(&bodies[1]).unwrap();
    assert!(second_req.contains("TelemetryFrame"));
    assert!(second_req.contains("sequence_id"));

    // Third HTTP request (after repository removal) contains NO repository context!
    let third_req = serde_json::to_string(&bodies[2]).unwrap();
    assert!(!third_req.contains("orbital-nav"));
    assert!(!third_req.contains("telemetry-bus"));

    // Verify persisted conversation timeline in encrypted vault stores ONLY clean user prompt!
    let (rc_tl, tl_out, _) = run_native(
        &bin,
        &native_frame(
            &[
                "db",
                vault.to_str().unwrap(),
                "personal",
                "timeline",
                "s1",
                "9223372036854775807",
            ],
            Some(&key),
            "",
            None,
        ),
        None,
    );
    assert_eq!(rc_tl, 0);
    let rows: Value = serde_json::from_str(&tl_out).unwrap();
    let arr = rows.as_array().unwrap();
    assert_eq!(arr.len(), 4);
    assert_eq!(arr[0][2].as_str().unwrap(), user_question);

    let _ = std::fs::remove_dir_all(&base);
}
