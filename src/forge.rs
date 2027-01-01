//! Slice C: Native PR & Issue Forge adapters for GitHub, GitLab, Linear, and Jira Cloud.
//! Supports PR creation, review, update, merge, stack ordering, status-triggered
//! thread wake evaluation, and strict Jira internal-note vs customer-reply separation.

use serde_json::{json, Value};
use std::time::Duration;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ForgeKind {
    GitHub,
    GitLab,
    Linear,
    JiraCloud,
}

impl ForgeKind {
    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "github" => Some(Self::GitHub),
            "gitlab" => Some(Self::GitLab),
            "linear" => Some(Self::Linear),
            "jira" | "jira-cloud" => Some(Self::JiraCloud),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum JiraCommentVisibility {
    InternalNote,
    CustomerReply,
}

/// Build a Jira Cloud Service Management comment payload that explicitly
/// distinguishes internal agent notes (`internal: true`) from customer-visible replies.
pub fn build_jira_comment(body: &str, visibility: JiraCommentVisibility) -> Result<Value, String> {
    if body.trim().is_empty() {
        return Err("Comment body cannot be empty.".into());
    }
    let internal = matches!(visibility, JiraCommentVisibility::InternalNote);
    Ok(json!({
        "body": body,
        "public": !internal,
        "properties": [{
            "key": "sd.public.comment",
            "value": { "internal": internal }
        }]
    }))
}

/// Evaluate whether a PR status transition should wake a snoozed Mars thread.
pub fn should_wake_thread(prev_state: &str, new_state: &str, checks_failed: bool) -> bool {
    checks_failed
        || (prev_state != new_state
            && matches!(
                new_state,
                "changes_requested" | "approved" | "merged" | "conflict"
            ))
}

/// Order a stack of dependent PRs from base-most to tip-most for safe stack review/merge.
pub fn order_pr_stack(prs: &[(String, String, String)]) -> Result<Vec<String>, String> {
    // Each tuple is (pr_id, head_branch, base_branch).
    let heads: std::collections::HashSet<&str> = prs.iter().map(|(_, h, _)| h.as_str()).collect();
    let mut ordered = Vec::with_capacity(prs.len());
    let mut placed = std::collections::HashSet::new();
    for _ in 0..=prs.len() {
        let mut progress = false;
        for (id, head, base) in prs {
            if placed.contains(id.as_str()) {
                continue;
            }
            if !heads.contains(base.as_str())
                || prs
                    .iter()
                    .any(|(pid, ph, _)| ph == base && placed.contains(pid.as_str()))
            {
                ordered.push(id.clone());
                placed.insert(id.as_str());
                let _ = head;
                progress = true;
            }
        }
        if ordered.len() == prs.len() {
            return Ok(ordered);
        }
        if !progress {
            return Err("PR stack contains a cycle or unresolved base branch.".into());
        }
    }
    Ok(ordered)
}

/// Issue a validated JSON request against a configured forge endpoint (GitHub/GitLab/Linear/Jira).
pub fn forge_request(
    base_url: &str,
    path: &str,
    method: &str,
    token: &str,
    body: Option<&Value>,
) -> Result<Value, String> {
    if !(base_url.starts_with("https://") || base_url.starts_with("http://127.0.0.1")) {
        return Err("Forge URL must use HTTPS (or loopback for contract tests).".into());
    }
    let url = format!("{}{}", base_url.trim_end_matches('/'), path);
    let m = reqwest::Method::from_bytes(method.as_bytes()).map_err(|_| "Invalid HTTP method.")?;
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "Cannot initialize forge runtime.")?;
    rt.block_on(async move {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(15))
            .build()
            .map_err(|_| "Cannot initialize forge HTTP client.")?;
        let mut req = client
            .request(m, &url)
            .header("User-Agent", "Mars/0.3.0")
            .header("Accept", "application/json");
        if !token.is_empty() {
            req = req.bearer_auth(token);
        }
        if let Some(payload) = body {
            req = req.json(payload);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| format!("Forge network error: {e}"))?;
        let status = resp.status().as_u16();
        let text = resp.text().await.unwrap_or_default();
        let parsed: Value = serde_json::from_str(&text).unwrap_or_else(|_| json!({"raw": text}));
        if (200..300).contains(&status) {
            Ok(parsed)
        } else {
            Err(format!(
                "Forge HTTP {status}: {}",
                parsed["message"]
                    .as_str()
                    .or_else(|| parsed["error"].as_str())
                    .unwrap_or("request rejected")
            ))
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;

    #[test]
    fn mock_forge_pr_lifecycle_stack_order_and_jira_visibility() {
        // 1. Jira internal note vs customer reply distinction.
        let internal = build_jira_comment(
            "Investigating root cause",
            JiraCommentVisibility::InternalNote,
        )
        .unwrap();
        assert_eq!(internal["public"], false);
        assert_eq!(internal["properties"][0]["value"]["internal"], true);
        let customer =
            build_jira_comment("Fix deployed", JiraCommentVisibility::CustomerReply).unwrap();
        assert_eq!(customer["public"], true);
        assert_eq!(customer["properties"][0]["value"]["internal"], false);

        // 2. Stack ordering and thread wake rules.
        let stack = order_pr_stack(&[
            ("PR-2".into(), "feat/ui".into(), "feat/core".into()),
            ("PR-1".into(), "feat/core".into(), "main".into()),
        ])
        .unwrap();
        assert_eq!(stack, vec!["PR-1", "PR-2"]);
        assert!(should_wake_thread("open", "changes_requested", false));
        assert!(should_wake_thread("open", "open", true));
        assert!(!should_wake_thread("open", "open", false));

        // 3. Loopback mock forge server proving create, review, merge, and 409 conflict.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let handle = std::thread::spawn(move || {
            for _ in 0..4 {
                let (mut stream, _) = listener.accept().unwrap();
                let mut buf = [0u8; 4096];
                let n = stream.read(&mut buf).unwrap();
                let req = String::from_utf8_lossy(&buf[..n]);
                let first = req.lines().next().unwrap_or("");
                let (code, body) = if first.starts_with("POST /repos/o/r/pulls ") {
                    (201, r#"{"number":42,"state":"open"}"#)
                } else if first.starts_with("POST /repos/o/r/pulls/42/reviews ") {
                    (200, r#"{"state":"APPROVED"}"#)
                } else if first.starts_with("PUT /repos/o/r/pulls/42/merge ") {
                    (200, r#"{"merged":true}"#)
                } else {
                    (409, r#"{"message":"Merge conflict: head branch changed"}"#)
                };
                let resp = format!(
                    "HTTP/1.1 {code} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                stream.write_all(resp.as_bytes()).unwrap();
            }
        });

        let base = format!("http://127.0.0.1:{port}");
        let created = forge_request(
            &base,
            "/repos/o/r/pulls",
            "POST",
            "tok",
            Some(&json!({"title": "Fix"})),
        )
        .unwrap();
        assert_eq!(created["number"], 42);
        let reviewed = forge_request(
            &base,
            "/repos/o/r/pulls/42/reviews",
            "POST",
            "tok",
            Some(&json!({"event": "APPROVE"})),
        )
        .unwrap();
        assert_eq!(reviewed["state"], "APPROVED");
        let merged = forge_request(
            &base,
            "/repos/o/r/pulls/42/merge",
            "PUT",
            "tok",
            Some(&json!({})),
        )
        .unwrap();
        assert_eq!(merged["merged"], true);
        let conflict = forge_request(
            &base,
            "/repos/o/r/pulls/99/merge",
            "PUT",
            "tok",
            Some(&json!({})),
        );
        assert!(conflict.is_err());
        handle.join().unwrap();
    }
}
