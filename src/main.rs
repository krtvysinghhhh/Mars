mod cli_agent;
mod cli_chat;
mod cli_db;
mod cli_tools;

use mars_core::context::{Limits, Plan};
use mars_core::image::{self, ImageInput};
use mars_core::store::vault::{self, Key};
use serde_json::json;
use zeroize::Zeroizing;
const VAULT_FAILURE:&str="Private storage unavailable. Check the key, file integrity and destination. Existing files are never replaced.";
pub(crate) fn storage(path: &str, key: Option<&Key>) -> Result<Store, String> {
    if let Some(k) = key {
        Store::unlock(path.as_ref(), k).map_err(|_| VAULT_FAILURE.into())
    } else {
        Store::open(path).map_err(|e| e.to_string())
    }
}
fn secret<const N: usize>() -> Result<Zeroizing<[u8; N]>, String> {
    let mut value = Zeroizing::new([0u8; N]);
    io::stdin()
        .read_exact(&mut *value)
        .map_err(|_| "Missing private input")?;
    Ok(value)
}

pub(crate) fn number(s: &str) -> Result<i64, String> {
    s.parse().map_err(|_| "Expected integer".into())
}
pub(crate) fn now() -> Result<i64, String> {
    Ok(std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|_| "Clock error")?
        .as_secs() as i64)
}
fn read_piped_token() -> Result<Zeroizing<String>, String> {
    let n = u16::from_be_bytes(*secret::<2>()?) as usize;
    if !(1..=8192).contains(&n) {
        return Err("Invalid credential length".into());
    }
    let mut token = Zeroizing::new(vec![0u8; n]);
    io::stdin()
        .read_exact(&mut token)
        .map_err(|_| "Missing credential")?;
    if !token.iter().all(u8::is_ascii_graphic) {
        return Err("Invalid credential".into());
    }
    Ok(Zeroizing::new(
        std::str::from_utf8(&token)
            .map_err(|_| "Invalid credential")?
            .to_owned(),
    ))
}

pub(crate) fn credential(
    provider: &str,
    endpoint: &Endpoint,
    piped: bool,
) -> Result<Zeroizing<String>, String> {
    if piped {
        if endpoint.is_local() {
            return Err("Credentials forbidden for loopback".into());
        }
        return read_piped_token();
    }
    if provider.starts_with("https://") {
        return Err("Gateway requires an explicitly supplied credential".into());
    }
    if env::args().nth(1).as_deref() == Some("--native") && !endpoint.is_local() {
        return Err("Native provider requires an explicit credential".into());
    }
    Ok(Zeroizing::new(credential_env(provider, endpoint)?))
}

pub(crate) fn credential_ring(
    provider: &str,
    endpoint: &Endpoint,
    piped: bool,
    key_count: usize,
) -> Result<mars_core::provider::failover::KeyRing, String> {
    let primary = credential(provider, endpoint, piped)?;
    if !piped || key_count <= 1 {
        return Ok(mars_core::provider::failover::KeyRing::single(primary));
    }
    let mut keys = Vec::with_capacity(key_count);
    keys.push(primary);
    for _ in 1..key_count {
        keys.push(read_piped_token()?);
    }
    mars_core::provider::failover::KeyRing::from_keys(keys)
        .map_err(|_| "Invalid credential ring".into())
}

fn credential_env(provider: &str, endpoint: &Endpoint) -> Result<String, String> {
    Ok(if endpoint.is_local() {
        String::new()
    } else {
        let route = provider.to_ascii_uppercase().replace('-', "_");
        env::var(format!("MARS_{route}_KEY")).map_err(|_| "Missing provider-specific key")?
    })
}
pub(crate) fn output(out: &mut impl Write, s: &str) -> bool {
    let safe: String = s
        .chars()
        .filter(|c| !c.is_control() || matches!(c, '\n' | '\t'))
        .collect();
    out.write_all(safe.as_bytes())
        .and_then(|_| out.flush())
        .is_ok()
}
use mars_core::{provider::Endpoint, store::Store};
use std::{
    env,
    io::{self, Read, Write},
    sync::atomic::AtomicBool,
};
pub(crate) fn input() -> Result<String, String> {
    let mut s = String::new();
    io::stdin()
        .take(262145)
        .read_to_string(&mut s)
        .map_err(|_| "UTF-8 input required")?;
    if s.len() > 262144 || s.trim().is_empty() {
        return Err("Expected 1–262144 bytes".into());
    }
    Ok(s)
}
pub(crate) fn usage_report_ex(
    usage: mars_core::provider::Usage,
    plan: Option<&Plan>,
    model_used: Option<&str>,
    key_index: Option<usize>,
) {
    if env::args().nth(1).as_deref() == Some("--native")
        && (usage != Default::default()
            || plan.is_some()
            || model_used.is_some()
            || key_index.is_some_and(|i| i > 0))
    {
        let mut report = serde_json::Map::new();
        if usage != Default::default() {
            report.insert("input".into(), json!(usage.input));
            report.insert("output".into(), json!(usage.output));
            report.insert("total".into(), json!(usage.total));
            report.insert("cache_read".into(), json!(usage.cache_read));
            report.insert("cache_write".into(), json!(usage.cache_write));
        }
        if let Some(model) = model_used {
            report.insert("model_used".into(), json!(model));
        }
        if let Some(idx) = key_index.filter(|i| *i > 0) {
            report.insert("key_index".into(), json!(idx));
        }
        if let Some(plan) = plan {
            // Preserve the v2 text-only estimate, reporting additional costs separately.
            report.insert(
                "estimate".into(),
                json!({
                    "basis": "utf8_bytes_div_4_text_only",
                    "input_bytes": plan.input_bytes,
                    "input_tokens": plan.input_tokens_estimate,
                    "limit_tokens": plan.limit_tokens,
                    "output_reserved": plan.output_reserved,
                    "history_bytes": plan.history_bytes,
                    "history_pairs": plan.history_pairs,
                    "dropped_pairs": plan.dropped_pairs
                }),
            );
            if plan.media_tokens > 0 || plan.safety_tokens > 0 || plan.summary_pairs > 0 {
                report.insert("budget".into(),json!({"media_reserve":plan.media_tokens,
                    "accounted":plan.accounting_tokens,"margin":plan.safety_tokens,"excerpts":plan.summary_pairs}));
            }
        }
        eprintln!("{}", serde_json::Value::Object(report));
    }
}

/// Read the versioned prompt frame and optional bounded image parts.
pub(crate) fn framed_prompt(image_count: usize) -> Result<(String, Vec<ImageInput>), String> {
    let mut head = [0u8; 4];
    io::stdin()
        .read_exact(&mut head)
        .map_err(|_| "Incomplete request")?;
    let len = u32::from_be_bytes(head) as usize;
    if !(1..=262144).contains(&len) {
        return Err("Expected 1–262144 bytes".into());
    }
    let mut bytes = vec![0u8; len];
    io::stdin()
        .read_exact(&mut bytes)
        .map_err(|_| "Incomplete request")?;
    let prompt = String::from_utf8(bytes).map_err(|_| "UTF-8 input required".to_string())?;
    if prompt.trim().is_empty() {
        return Err("Expected 1–262144 bytes".into());
    }
    let mut images = Vec::with_capacity(image_count);
    let mut total = 0usize;
    for _ in 0..image_count {
        let mut frame = [0u8; 5];
        io::stdin()
            .read_exact(&mut frame)
            .map_err(|_| "Incomplete image")?;
        let mime = image::mime_from_code(frame[0]).ok_or("Unsupported image type")?;
        let size = u32::from_be_bytes([frame[1], frame[2], frame[3], frame[4]]) as usize;
        if size == 0 || size > image::MAX_IMAGE_BYTES || total + size > image::MAX_IMAGE_TOTAL {
            return Err("Invalid image size".into());
        }
        let mut data = vec![0u8; size];
        io::stdin()
            .read_exact(&mut data)
            .map_err(|_| "Incomplete image")?;
        if image::sniff(&data) != Some(mime) {
            return Err("Image content does not match its declared type".into());
        }
        total += size;
        images.push(ImageInput { mime, data });
    }
    Ok((prompt, images))
}
// A helper serves exactly one request. Install only after input is complete,
// so a blocked pipe can still be terminated normally. Unwind the agent to
// release child process groups and record the interrupted provider turn.
pub(crate) fn agent_cancel_flag(native: bool) -> Result<&'static AtomicBool, String> {
    static STOP: AtomicBool = AtomicBool::new(false);
    #[cfg(unix)]
    {
        extern "C" fn stop(_: libc::c_int) {
            STOP.store(true, std::sync::atomic::Ordering::Release);
        }
        // SAFETY: the handler has C signal ABI and only performs a lock-free store.
        if native
            && unsafe { libc::signal(libc::SIGTERM, stop as *const () as libc::sighandler_t) }
                == libc::SIG_ERR
        {
            return Err("Cannot configure agent cancellation.".into());
        }
    }
    #[cfg(not(unix))]
    let _ = native;
    Ok(&STOP)
}

pub(crate) struct CliCtx<'a> {
    pub(crate) native: bool,
    pub(crate) framed: bool,
    pub(crate) piped: bool,
    pub(crate) versioned: bool,
    pub(crate) private: Option<&'a Key>,
    pub(crate) effort: Option<String>,
    pub(crate) limits: Option<Limits>,
    pub(crate) samplers: Option<mars_core::provider::registry::SamplerParams>,
    pub(crate) fallback_raw: Option<String>,
    pub(crate) key_count: usize,
    pub(crate) image_count: usize,
    pub(crate) report: &'a mut Option<serde_json::Value>,
}

struct ParsedEnvelope {
    args: Vec<String>,
    native: bool,
    versioned: bool,
    framed: bool,
    effort: Option<String>,
    limits: Option<Limits>,
    samplers: Option<mars_core::provider::registry::SamplerParams>,
    fallback_raw: Option<String>,
    key_count: usize,
    image_count: usize,
}

fn validate_native_operation(
    args: &[String],
    image_count: usize,
    has_limits: bool,
    has_fallback: bool,
) -> Result<(), String> {
    let private = args.first().is_some_and(|s| s == "--vault");
    let operation = args
        .iter()
        .find(|s| !s.starts_with("--"))
        .map(String::as_str);
    if image_count > 0 && !matches!(operation, Some("chat" | "ask")) {
        return Err("Images are only supported for chat and ask".into());
    }
    if has_limits && !matches!(operation, Some("chat" | "ask" | "agent")) {
        return Err("Limits are only supported for chat, ask and agent".into());
    }
    if has_fallback && !matches!(operation, Some("chat" | "ask")) {
        return Err("Fallback models are only supported for chat and ask".into());
    }
    match operation {
        Some("db" | "chat" | "agent" | "init" | "backup" | "restore" | "verify" | "migrate")
            if private =>
        {
            Ok(())
        }
        Some(
            "models" | "ask" | "download" | "preview" | "attachments" | "attachment" | "image"
            | "document" | "gguf-select" | "local-catalog" | "gguf-plan" | "providers"
            | "catalog-sync" | "model-registry" | "local-server-plan" | "local-server-probe"
            | "exec-assess" | "edit-apply" | "patch-apply" | "checkpoint-capture"
            | "checkpoint-list" | "checkpoint-diff" | "checkpoint-restore" | "worktree-list"
            | "worktree-create" | "worktree-remove" | "skills-list" | "skills-view"
            | "skills-create" | "rag-index" | "rag-search" | "rag-list" | "rag-delete"
            | "api-serve" | "git-status" | "git-stage" | "git-unstage" | "git-branch-create"
            | "git-commit" | "git-push" | "git-diff" | "repo-inspect" | "doctor" | "harness-detect"
            | "harness-plan" | "remote-pair" | "remote-tunnel" | "gateway-manifest"
            | "gateway-envelope" | "memory-snapshot" | "memory-save" | "skills-curate"
            | "review-prompt" | "web-fetch" | "web-backends" | "oauth-providers" | "mcp-serve"
            | "codemode" | "remote-serve" | "gateway-send" | "lsp-servers" | "lsp-symbols"
            | "subagent-plan" | "hub-search" | "hub-model" | "hub-compat" | "plugin-validate"
            | "plugin-test" | "plugin-install" | "plugin-list" | "plugin-run" | "plugin-set"
            | "plugin-remove" | "plugin-rollback",
        ) if !private => Ok(()),
        _ => Err("Unsupported native operation".into()),
    }
}

struct V2Options {
    effort: Option<String>,
    limits: Option<Limits>,
    samplers: Option<mars_core::provider::registry::SamplerParams>,
    fallback_raw: Option<String>,
    key_count: usize,
    image_count: usize,
}

fn parse_v2_options(args: &mut Vec<String>) -> Result<V2Options, String> {
    let mut opts = V2Options {
        effort: None,
        limits: None,
        samplers: None,
        fallback_raw: None,
        key_count: 1,
        image_count: 0,
    };
    let mut keys_seen = false;
    let mut images_seen = false;
    while let Some(flag) = args.get(2).cloned() {
        if let Some(value) = flag.strip_prefix("--effort=") {
            if opts.effort.replace(value.to_owned()).is_some() {
                return Err("Duplicate option".into());
            }
            args.remove(2);
        } else if let Some(value) = flag.strip_prefix("--limits=") {
            if opts.limits.is_some() {
                return Err("Duplicate option".into());
            }
            opts.limits =
                Some(Limits::parse(value).map_err(|_| "Invalid model limits".to_string())?);
            args.remove(2);
        } else if let Some(value) = flag.strip_prefix("--samplers=") {
            if opts.samplers.is_some() {
                return Err("Duplicate option".into());
            }
            opts.samplers = Some(
                mars_core::provider::registry::SamplerParams::parse(value)
                    .map_err(|_| "Invalid sampling parameters".to_string())?,
            );
            args.remove(2);
        } else if let Some(value) = flag.strip_prefix("--fallback=") {
            if opts.fallback_raw.replace(value.to_owned()).is_some() {
                return Err("Duplicate option".into());
            }
            args.remove(2);
        } else if let Some(value) = flag.strip_prefix("--keys=") {
            if keys_seen {
                return Err("Duplicate option".into());
            }
            keys_seen = true;
            opts.key_count = value.parse().map_err(|_| "Invalid key count".to_string())?;
            if !(1..=mars_core::provider::failover::MAX_KEY_RING).contains(&opts.key_count) {
                return Err("Invalid key count".into());
            }
            args.remove(2);
        } else if let Some(value) = flag.strip_prefix("--images=") {
            if images_seen {
                return Err("Duplicate option".into());
            }
            images_seen = true;
            opts.image_count = value
                .parse()
                .map_err(|_| "Invalid image count".to_string())?;
            if opts.image_count > 4 {
                return Err("Too many images".into());
            }
            args.remove(2);
        } else {
            break;
        }
    }
    Ok(opts)
}

fn parse_native_envelope() -> Result<ParsedEnvelope, String> {
    let mut versioned = false;
    let mut args: Vec<String> = env::args().skip(1).collect();
    let native = args == ["--native"];
    let mut opts = V2Options {
        effort: None,
        limits: None,
        samplers: None,
        fallback_raw: None,
        key_count: 1,
        image_count: 0,
    };
    let mut framed = false;
    if native {
        let n = u32::from_be_bytes(*secret::<4>()?) as usize;
        if !(1..=65536).contains(&n) {
            return Err("Invalid request size".into());
        }
        let mut header = Zeroizing::new(vec![0u8; n]);
        io::stdin()
            .read_exact(&mut header)
            .map_err(|_| "Incomplete request")?;
        args = serde_json::from_slice(&header).map_err(|_| "Invalid request")?;
        // Legacy local callers use an unversioned array. New clients bind the
        // credential destination to the operation before we read any secret.
        if args.first().is_some_and(|s| s.starts_with("mars.")) {
            let version = args[0].clone();
            if version == "mars.v2" {
                opts = parse_v2_options(&mut args)?;
                framed = true;
            } else if version == "mars.v1" {
                if let Some(value) = args.get(2).and_then(|s| s.strip_prefix("--effort=")) {
                    opts.effort = Some(value.to_owned());
                    args.remove(2);
                }
            } else {
                return Err("Unsupported native protocol".into());
            }
            let [_, destination, rest @ ..] = args.as_slice() else {
                return Err("Incomplete native envelope".into());
            };
            let rest = if rest.first().is_some_and(|s| s == "--vault") {
                &rest[1..]
            } else {
                rest
            };
            if rest.first().is_some_and(|s| s == "--token") {
                if opts.effort.is_some() && rest.get(1).is_some_and(|s| s == "models") {
                    return Err("Unsupported reasoning option".into());
                }
                let route = match rest.get(1).map(String::as_str) {
                    Some("chat") => rest.get(5),
                    Some("ask" | "models") => rest.get(2),
                    Some("agent") => rest.get(5),
                    _ => None,
                };
                if destination.is_empty() || route != Some(destination) {
                    return Err("Credential destination mismatch".into());
                }
            } else if !destination.is_empty() || opts.key_count > 1 {
                return Err("Missing route credential".into());
            } else if opts.effort.is_some()
                && !matches!(
                    rest.first().map(String::as_str),
                    Some("chat" | "ask" | "agent")
                )
            {
                return Err("Unsupported reasoning option".into());
            }
            versioned = true;
            args.drain(..2);
        }
        validate_native_operation(
            &args,
            opts.image_count,
            opts.limits.is_some() || opts.samplers.is_some(),
            opts.fallback_raw.is_some(),
        )?;
    }
    Ok(ParsedEnvelope {
        args,
        native,
        versioned,
        framed,
        effort: opts.effort,
        limits: opts.limits,
        samplers: opts.samplers,
        fallback_raw: opts.fallback_raw,
        key_count: opts.key_count,
        image_count: opts.image_count,
    })
}

pub(crate) fn format_failure(
    error: mars_core::provider::Error,
    operation: &str,
    draft: bool,
    versioned: bool,
    args: &[String],
    report: &mut Option<serde_json::Value>,
) -> String {
    use mars_core::provider::Error;
    let local = operation == "models"
        && args
            .windows(2)
            .find(|pair| pair[0] == "models")
            .and_then(|pair| Endpoint::named(&pair[1], "catalog").ok())
            .is_some_and(|ep| ep.is_local());
    let message = match (&error,local) {
        (Error::Http(400,_),false) => "The provider rejected this request (HTTP 400). Choose a text chat model, remove unsupported attachments, or shorten the prompt.".into(),
        (Error::Connect,true) => "Could not connect to the local server. Start it and check its listening port.".into(),
        (Error::Http(404,_),true) => "Server reached but /v1/models was not found. Check the port and enable the OpenAI-compatible API.".into(),
        (Error::Protocol,true) => "Malformed model catalog. Check that the port serves the OpenAI-compatible API.".into(),
        _=>error.describe()
    };
    if versioned {
        let kind = match error {
            Error::ToolRequested => "tool_blocked",
            Error::Truncated => "truncated",
            Error::Http(401, _) => "authentication",
            Error::Http(403, _) => "access",
            Error::Http(429, _) => "rate_limit",
            Error::Quota | Error::Http(402, _) => "quota",
            Error::Http(_, _) => "http",
            Error::Network | Error::Connect | Error::Timeout => "connection",
            Error::Interrupted | Error::Cancelled => "interrupted",
            Error::Oversize => "size",
            Error::Empty => "empty",
            Error::UnsupportedImage | Error::UnsupportedDocument | Error::UnsupportedModality => {
                "unsupported"
            }
            Error::ContextOverflow => "context",
            _ => "provider",
        };
        *report = Some(json!({
            "version": "mars.v1", "kind": kind, "message": message, "draft": draft
        }));
    }
    if operation == "models" {
        format!("Model discovery failed: {message}")
    } else if draft {
        format!("Request failed: {message} Inspect draft.")
    } else {
        format!("Request failed: {message}")
    }
}

fn try_run_vault(args: &[&str], k: &Key) -> Option<Result<(), String>> {
    let result = match args {
        ["init", dest] => Some(vault::snapshot(None, dest.as_ref(), k, None)),
        [op @ ("migrate" | "backup" | "restore"), src, dest] => Some(vault::snapshot(
            Some((src.as_ref(), *op != "migrate")),
            dest.as_ref(),
            k,
            None,
        )),
        ["verify", src] => Some(Store::verify(src.as_ref(), k).map(|_| 0)),
        ["db", src, p, "remove-session", s, dest] => {
            Some(vault::remove_session(src.as_ref(), k, p, s, dest.as_ref()))
        }
        ["db", src, p, "export", s, dest] => Some(vault::snapshot(
            Some((src.as_ref(), true)),
            dest.as_ref(),
            k,
            Some((p, s)),
        )),
        ["remote-serve-vault", vault_path, port, code] => {
            let p: u16 = match port.parse() {
                Ok(v) => v,
                Err(_) => return Some(Err("Invalid port".into())),
            };
            let vault = mars_core::remote_daemon::VaultTarget {
                path: std::path::PathBuf::from(*vault_path),
                key: Some(*k),
            };
            return Some(mars_core::remote_daemon::serve_vault(
                p,
                code,
                vault,
                mars_core::remote_daemon::default_executor(),
            ));
        }
        ["db" | "chat" | "agent", ..] => None,
        _ => return Some(Err("Unknown private operation".into())),
    };
    result.map(|res| {
        let count = res.map_err(|_| VAULT_FAILURE.to_string())?;
        println!("{count}");
        Ok(())
    })
}

fn run(report: &mut Option<serde_json::Value>) -> Result<(), String> {
    let env_cfg = parse_native_envelope()?;
    let all_args = env_cfg.args;
    let args_vec: Vec<&str> = all_args.iter().map(String::as_str).collect();
    let mut args = args_vec.as_slice();
    let key = if let Some(rest) = args.strip_prefix(&["--vault"]) {
        args = rest;
        Some(secret::<32>()?)
    } else {
        None
    };
    let private = key.as_deref();
    let piped = args.first() == Some(&"--token");
    if piped {
        if !matches!(args.get(1), Some(&("models" | "chat" | "ask" | "agent"))) {
            return Err("Unexpected credential".into());
        }
        args = &args[1..];
    }
    if let Some(k) = private {
        if let Some(done) = try_run_vault(args, k) {
            return done;
        }
    }
    if let Some(result) = cli_tools::try_dispatch(args, &mut || input()) {
        return result;
    }
    let mut ctx = CliCtx {
        native: env_cfg.native,
        framed: env_cfg.framed,
        piped,
        versioned: env_cfg.versioned,
        private,
        effort: env_cfg.effort,
        limits: env_cfg.limits,
        samplers: env_cfg.samplers,
        fallback_raw: env_cfg.fallback_raw,
        key_count: env_cfg.key_count,
        image_count: env_cfg.image_count,
        report,
    };
    if let Some(result) = cli_chat::try_run_chat(&mut ctx, args, &all_args) {
        return result;
    }
    match args {
        ["download", dir, sha, size] => {
            let url = input()?;
            let path = mars_core::download::download(
                url.trim(),
                dir.as_ref(),
                sha,
                size.parse().map_err(|_| "Invalid size")?,
            )
            .map_err(|e| format!("Download failed: {e:?}"))?;
            println!("{}", json!(path));
        }
        ["agent", path, p, s, provider, model, sub, rest @ ..] => {
            cli_agent::run_agent(&ctx, path, p, s, provider, model, sub, rest)?;
        }
        [kind @ ("image" | "document"), root, file] => {
            let (bytes, mime) = image::read(std::path::Path::new(root), file).map_err(|_| {
                "File refused. Choose a supported local image or PDF up to 8 MiB.".to_string()
            })?;
            if (*kind == "document") != (mime=="application/pdf") {return Err("Use the matching image or PDF picker.".into());}
            println!(
                "{}",
                json!({"name":file,"mime":mime,"bytes":bytes.len(),"base64":image::encode(&bytes)})
            );
        }
        ["attachments", files @ ..] => {
            if files.is_empty() || files.len()>8 {return Err("Select one to eight files.".into());}
            let mut copies=Vec::new();
            let mut total=0;
            for file in files {
                let path=std::path::Path::new(file);
                if !path.is_absolute() {return Err("Invalid selection".into());}
                let parent=path.parent().ok_or("Invalid selection")?;
                let name=path.file_name().and_then(|n|n.to_str()).ok_or("Invalid name")?;
                let copy=mars_core::policy::attachment(parent,name).map_err(|_|"Attachment refused. Use a regular UTF-8 text or source file up to 64 KiB.")?;
                total+=copy.len();
                if total>196608 {return Err("Combined attachment data exceeds 192 KiB.".into());}
                copies.push(copy);
            }
            println!("{}",json!(copies));
        }
        ["attachment", root, file] => println!("{}", serde_json::json!(mars_core::policy::attachment(root.as_ref(),file).map_err(|_| "Attachment refused")?)),
        ["preview", root, file] => println!(
            "{}",
            serde_json::json!(mars_core::policy::preview(root.as_ref(), file.as_ref())
                .map_err(|e| e.to_string())?)
        ),
        ["db", path, _p, "account-export", ..] => {
            let db = storage(path, private)?;
            println!("{}", db.account_export()?);
        }
        ["db", path, _p, "account-import", source] => {
            let mut db = storage(path, private)?;
            println!("{}", db.account_import(source.as_ref())?);
        }
        ["db", path, p, op, rest @ ..] => {
            cli_db::run_db(path, p, op, rest, ctx.private, ctx.native)?;
        }
        _ => {
            return Err(
                "Usage: mars-core models PROVIDER | chat PATH PROJECT SESSION PROVIDER MODEL [--history] | ask PROVIDER MODEL | preview ROOT FILE | db PATH PROJECT OP ARGS"
                    .into(),
            )
        }
    }
    Ok(())
}
fn main() {
    let native = env::args().nth(1).as_deref() == Some("--native");
    #[cfg(unix)]
    if native
        || matches!(
            env::args().nth(1).as_deref(),
            Some("--vault" | "gguf-stdin" | "mlx-stdin")
        )
    {
        let limit = libc::rlimit {
            rlim_cur: 0,
            rlim_max: 0,
        };
        // SAFETY: this affects only this helper and any child it starts.
        unsafe {
            libc::setrlimit(libc::RLIMIT_CORE, &limit);
        }
    }
    let mut report = None;
    if let Err(e) = run(&mut report) {
        if let Some(failure) = report {
            eprintln!("{failure}");
        } else if native
            && !e.starts_with("Request failed: ")
            && !e.starts_with("Model discovery failed: ")
            && e != "Invalid credential"
            && e != "Unsupported reasoning option"
            && e != "Unknown destination or reasoning option"
            && e != VAULT_FAILURE
        {
            eprintln!("Operation failed. Check storage, permissions and input.");
        } else {
            eprintln!("{e}");
        }
        std::process::exit(1)
    }
}
