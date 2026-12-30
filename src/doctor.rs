//! Structured system diagnostics (`mars-core doctor`) checking storage hygiene,
//! local runtimes, Git, provider registry, and environment health.

use serde_json::{json, Value};
use std::path::Path;
use std::process::Command;

fn check_bin(name: &str) -> bool {
    Command::new("which")
        .arg(name)
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}

/// Run ordered, secret-free diagnostic checks and return a JSON report.
pub fn run(data_dir: Option<&Path>) -> Value {
    let mut checks = Vec::new();
    let mut push = |id: &str, status: &str, detail: String| {
        checks.push(json!({"id": id, "status": status, "detail": detail}));
    };

    // 1. Git toolchain
    if check_bin("git") {
        push(
            "git",
            "ok",
            "git is installed and reachable on PATH.".into(),
        );
    } else {
        push(
            "git",
            "warn",
            "git not found on PATH; worktrees and checkpoints require git.".into(),
        );
    }

    // 2. Local inference runtimes
    let has_llama_server = check_bin("llama-server");
    let has_llama_completion = check_bin("llama-completion");
    let has_llama_cli = check_bin("llama-cli");
    let has_python = check_bin("python3");
    push(
        "local_runtimes",
        if has_llama_server || has_llama_completion || has_llama_cli {
            "ok"
        } else {
            "info"
        },
        format!(
            "llama-server={has_llama_server}, llama-completion={has_llama_completion}, llama-cli={has_llama_cli}, python3={has_python}"
        ),
    );

    // 3. External coding harnesses (Tier 3A)
    let has_claude = check_bin("claude");
    let has_codex = check_bin("codex");
    let has_opencode = check_bin("opencode");
    push(
        "external_harnesses",
        "info",
        format!("claude={has_claude}, codex={has_codex}, opencode={has_opencode}"),
    );

    // 4. Remote tunnel tools (Tier 3B)
    let has_tailscale = check_bin("tailscale");
    let has_cloudflared = check_bin("cloudflared");
    push(
        "remote_tunnels",
        "info",
        format!("tailscale={has_tailscale}, cloudflared={has_cloudflared}"),
    );

    // 5. Provider manifest & bundled model registry
    let provider_count = crate::provider::provider_manifest()
        .as_array()
        .map(Vec::len)
        .unwrap_or(0);
    let registry_count = crate::provider::registry::bundled_summary()
        .as_array()
        .map(Vec::len)
        .unwrap_or(0);
    push(
        "provider_registry",
        "ok",
        format!(
            "{provider_count} built-in providers, {registry_count} bundled flagship model specs."
        ),
    );

    // 6. Data directory hygiene
    if let Some(dir) = data_dir {
        if dir.is_dir() {
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                if let Ok(meta) = std::fs::metadata(dir) {
                    let mode = meta.mode() & 0o777;
                    if mode == 0o700 {
                        push(
                            "data_dir_permissions",
                            "ok",
                            format!("{} has private 0700 permissions.", dir.display()),
                        );
                    } else {
                        push(
                            "data_dir_permissions",
                            "warn",
                            format!("{} has mode {:o} (expected 0700).", dir.display(), mode),
                        );
                    }
                }
            }
            #[cfg(not(unix))]
            push(
                "data_dir_permissions",
                "ok",
                format!("{} exists.", dir.display()),
            );
        } else {
            push(
                "data_dir_permissions",
                "warn",
                format!("{} does not exist yet.", dir.display()),
            );
        }
    }

    let ok_count = checks.iter().filter(|c| c["status"] == "ok").count();
    let warn_count = checks.iter().filter(|c| c["status"] == "warn").count();
    json!({
        "summary": {
            "total": checks.len(),
            "ok": ok_count,
            "warn": warn_count,
        },
        "checks": checks,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn doctor_returns_structured_checks() {
        let report = run(None);
        assert!(report["summary"]["total"].as_u64().unwrap() >= 5);
        assert!(report["checks"]
            .as_array()
            .unwrap()
            .iter()
            .any(|c| c["id"] == "provider_registry"));
    }
}
