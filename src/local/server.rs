//! Persistent managed loopback inference server planner and health probe.
//!
//! Supports `llama-server` (GGUF with Metal, flash-attention, and KV cache reuse)
//! and `mlx_lm.server` (Apple Silicon MLX) so local models stay warm across turns
//! without cold-reloading weights on every prompt.

use serde_json::{json, Value};
use std::io;
#[cfg(unix)]
use std::path::Path;
use std::time::Duration;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ServerKind {
    LlamaServer,
    MlxServer,
}

impl ServerKind {
    pub fn parse(raw: &str) -> io::Result<Self> {
        match raw {
            "llama-server" | "llama" => Ok(Self::LlamaServer),
            "mlx" | "mlx-server" => Ok(Self::MlxServer),
            _ => Err(io::ErrorKind::InvalidInput.into()),
        }
    }
}

/// Build a validated, zero-shell launch plan for a persistent loopback worker.
#[cfg(unix)]
pub fn build_plan(
    kind: ServerKind,
    binary: &Path,
    target: &Path,
    memory_bytes: u64,
    port: u16,
    metal: bool,
    idle_unload_secs: u64,
) -> io::Result<Value> {
    if !binary.is_absolute() || !target.is_absolute() || port < 1024 {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let resolved_bin = binary.canonicalize()?;
    if !resolved_bin.is_file() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let bin_name = resolved_bin
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or(io::ErrorKind::InvalidInput)?;

    match kind {
        ServerKind::LlamaServer => {
            if bin_name != "llama-server" {
                return Err(io::ErrorKind::InvalidInput.into());
            }
            if metal && !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
                return Err(io::ErrorKind::Unsupported.into());
            }
            let plan = super::configuration(target, memory_bytes)?;
            let model_path = target.canonicalize()?;
            let mut args = vec![
                "-m".to_owned(),
                model_path.to_string_lossy().into_owned(),
                "--host".to_owned(),
                "127.0.0.1".to_owned(),
                "--port".to_owned(),
                port.to_string(),
                "-c".to_owned(),
                plan.context.to_string(),
                "-ngl".to_owned(),
                if metal { "999" } else { "0" }.to_owned(),
                "--cache-reuse".to_owned(),
                "256".to_owned(),
                "--metrics".to_owned(),
            ];
            if metal {
                args.push("--flash-attn".to_owned());
                args.push("on".to_owned());
            }
            Ok(json!({
                "kind": "llama-server",
                "binary": resolved_bin,
                "args": args,
                "host": "127.0.0.1",
                "port": port,
                "route": format!("local:{port}"),
                "architecture": plan.architecture,
                "context": plan.context,
                "estimate_bytes": plan.estimate,
                "kv_bytes": plan.kv_bytes,
                "idle_unload_secs": idle_unload_secs.clamp(30, 3600),
            }))
        }
        ServerKind::MlxServer => {
            if !matches!(bin_name, "python" | "python3") {
                return Err(io::ErrorKind::InvalidInput.into());
            }
            let folder = target.canonicalize()?;
            if !folder.is_dir() || !folder.join("config.json").is_file() {
                return Err(io::ErrorKind::InvalidInput.into());
            }
            let args = vec![
                "-I".to_owned(),
                "-B".to_owned(),
                "-m".to_owned(),
                "mlx_lm.server".to_owned(),
                "--model".to_owned(),
                folder.to_string_lossy().into_owned(),
                "--host".to_owned(),
                "127.0.0.1".to_owned(),
                "--port".to_owned(),
                port.to_string(),
            ];
            Ok(json!({
                "kind": "mlx-server",
                "binary": resolved_bin,
                "args": args,
                "host": "127.0.0.1",
                "port": port,
                "route": format!("local:{port}"),
                "idle_unload_secs": idle_unload_secs.clamp(30, 3600),
            }))
        }
    }
}

/// Probe a loopback inference server's health and loaded models.
pub fn probe(port: u16) -> Value {
    if port == 0 {
        return json!({"reachable": false, "status": "invalid", "port": port, "models": []});
    }
    let Ok(rt) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return json!({"reachable": false, "status": "error", "port": port, "models": []});
    };
    let Ok(http) = reqwest::Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_millis(800))
        .timeout(Duration::from_secs(2))
        .build()
    else {
        return json!({"reachable": false, "status": "error", "port": port, "models": []});
    };
    rt.block_on(async {
        let mut status = "offline";
        let mut reachable = false;
        let health_url = format!("http://127.0.0.1:{port}/health");
        if let Ok(resp) = http.get(&health_url).send().await {
            reachable = true;
            status = match resp.status().as_u16() {
                200 => "ok",
                503 => "loading",
                _ => "degraded",
            };
        }
        let mut models = Vec::new();
        let models_url = format!("http://127.0.0.1:{port}/v1/models");
        if let Ok(resp) = http.get(&models_url).send().await {
            if resp.status().is_success() {
                reachable = true;
                if status == "offline" {
                    status = "ok";
                }
                if let Ok(body) = resp.json::<Value>().await {
                    if let Some(arr) = body["data"].as_array() {
                        for item in arr.iter().take(64) {
                            if let Some(id) = item["id"].as_str() {
                                models.push(id.to_owned());
                            }
                        }
                    }
                }
            }
        }
        json!({
            "reachable": reachable,
            "status": status,
            "port": port,
            "models": models,
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn server_kind_parses_known_values_only() {
        assert_eq!(
            ServerKind::parse("llama-server").unwrap(),
            ServerKind::LlamaServer
        );
        assert_eq!(ServerKind::parse("mlx").unwrap(), ServerKind::MlxServer);
        assert!(ServerKind::parse("shell").is_err());
    }

    #[test]
    fn probe_reports_offline_for_unused_port() {
        let res = probe(1);
        assert_eq!(res["reachable"], false);
        assert_eq!(res["status"], "offline");
    }
}
