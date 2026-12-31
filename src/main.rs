use mars_core::context::{Limits, Plan};
use mars_core::image::{self, ImageInput};
use mars_core::store::vault::{self, Key};
use serde_json::json;
use zeroize::Zeroizing;
const VAULT_FAILURE:&str="Private storage unavailable. Check the key, file integrity and destination. Existing files are never replaced.";
fn storage(path: &str, key: Option<&Key>) -> Result<Store, String> {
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

fn number(s: &str) -> Result<i64, String> {
    s.parse().map_err(|_| "Expected integer".into())
}
fn now() -> Result<i64, String> {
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

fn credential(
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

fn credential_ring(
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
fn output(out: &mut impl Write, s: &str) -> bool {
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
fn input() -> Result<String, String> {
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
fn usage_report_ex(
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
fn framed_prompt(image_count: usize) -> Result<(String, Vec<ImageInput>), String> {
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
fn agent_cancel_flag(native: bool) -> Result<&'static AtomicBool, String> {
    static STOP: AtomicBool = AtomicBool::new(false);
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
    Ok(&STOP)
}

fn run(report: &mut Option<serde_json::Value>) -> Result<(), String> {
    let mut versioned = false;
    let mut args: Vec<String> = env::args().skip(1).collect();
    let native = args == ["--native"];
    let mut effort: Option<String> = None;
    let mut limits: Option<Limits> = None;
    let mut samplers: Option<mars_core::provider::registry::SamplerParams> = None;
    let mut fallback_raw: Option<String> = None;
    let mut key_count = 1usize;
    let mut keys_seen = false;
    let mut image_count = 0usize;
    let mut images_seen = false;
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
                // Contiguous options precede flags and the operation.
                while let Some(flag) = args.get(2).cloned() {
                    if let Some(value) = flag.strip_prefix("--effort=") {
                        if effort.replace(value.to_owned()).is_some() {
                            return Err("Duplicate option".into());
                        }
                        args.remove(2);
                    } else if let Some(value) = flag.strip_prefix("--limits=") {
                        if limits.is_some() {
                            return Err("Duplicate option".into());
                        }
                        limits = Some(
                            Limits::parse(value).map_err(|_| "Invalid model limits".to_string())?,
                        );
                        args.remove(2);
                    } else if let Some(value) = flag.strip_prefix("--samplers=") {
                        if samplers.is_some() {
                            return Err("Duplicate option".into());
                        }
                        samplers = Some(
                            mars_core::provider::registry::SamplerParams::parse(value)
                                .map_err(|_| "Invalid sampling parameters".to_string())?,
                        );
                        args.remove(2);
                    } else if let Some(value) = flag.strip_prefix("--fallback=") {
                        if fallback_raw.replace(value.to_owned()).is_some() {
                            return Err("Duplicate option".into());
                        }
                        args.remove(2);
                    } else if let Some(value) = flag.strip_prefix("--keys=") {
                        if keys_seen {
                            return Err("Duplicate option".into());
                        }
                        keys_seen = true;
                        key_count = value.parse().map_err(|_| "Invalid key count".to_string())?;
                        if !(1..=mars_core::provider::failover::MAX_KEY_RING).contains(&key_count) {
                            return Err("Invalid key count".into());
                        }
                        args.remove(2);
                    } else if let Some(value) = flag.strip_prefix("--images=") {
                        if images_seen {
                            return Err("Duplicate option".into());
                        }
                        images_seen = true;
                        image_count = value
                            .parse()
                            .map_err(|_| "Invalid image count".to_string())?;
                        if image_count > 4 {
                            return Err("Too many images".into());
                        }
                        args.remove(2);
                    } else {
                        break;
                    }
                }
                framed = true;
            } else if version == "mars.v1" {
                if let Some(value) = args.get(2).and_then(|s| s.strip_prefix("--effort=")) {
                    effort = Some(value.to_owned());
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
                if effort.is_some() && rest.get(1).is_some_and(|s| s == "models") {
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
            } else if !destination.is_empty() || key_count > 1 {
                return Err("Missing route credential".into());
            } else if effort.is_some()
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
        let private = args.first().is_some_and(|s| s == "--vault");
        let operation = args
            .iter()
            .find(|s| !s.starts_with("--"))
            .map(String::as_str);
        if image_count > 0 && !matches!(operation, Some("chat" | "ask")) {
            return Err("Images are only supported for chat and ask".into());
        }
        if (limits.is_some() || samplers.is_some())
            && !matches!(operation, Some("chat" | "ask" | "agent"))
        {
            return Err("Limits are only supported for chat, ask and agent".into());
        }
        if fallback_raw.is_some() && !matches!(operation, Some("chat" | "ask")) {
            return Err("Fallback models are only supported for chat and ask".into());
        }
        match operation {
            Some(
                "db" | "chat" | "agent" | "init" | "backup" | "restore" | "verify" | "migrate",
            ) if private => {}
            Some(
                "models" | "ask" | "download" | "preview" | "attachments" | "attachment" | "image"
                | "document" | "gguf-select" | "local-catalog" | "gguf-plan" | "providers"
                | "catalog-sync" | "model-registry" | "local-server-plan" | "local-server-probe"
                | "exec-assess" | "edit-apply" | "patch-apply" | "checkpoint-capture"
                | "checkpoint-list" | "checkpoint-diff" | "checkpoint-restore" | "worktree-list"
                | "worktree-create" | "worktree-remove" | "skills-list" | "skills-view"
                | "skills-create" | "rag-index" | "rag-search" | "rag-list" | "rag-delete"
                | "api-serve" | "git-status" | "git-stage" | "git-unstage" | "git-branch-create"
                | "git-commit" | "git-push" | "git-diff" | "repo-inspect" | "doctor"
                | "harness-detect" | "harness-plan" | "remote-pair" | "remote-tunnel"
                | "gateway-manifest" | "gateway-envelope" | "memory-snapshot" | "memory-save"
                | "skills-curate" | "review-prompt" | "web-fetch" | "web-backends"
                | "oauth-providers" | "mcp-serve" | "codemode" | "remote-serve" | "gateway-send"
                | "lsp-servers" | "lsp-symbols" | "subagent-plan" | "hub-search" | "hub-model"
                | "hub-compat" | "plugin-validate" | "plugin-test" | "plugin-install"
                | "plugin-list" | "plugin-run" | "plugin-set" | "plugin-remove" | "plugin-rollback",
            ) if !private => {}
            _ => return Err("Unsupported native operation".into()),
        }
    }
    let mut failure = |error: mars_core::provider::Error, operation: &str, draft: bool| {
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
                Error::UnsupportedImage
                | Error::UnsupportedDocument
                | Error::UnsupportedModality => "unsupported",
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
    };
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let mut args = args.as_slice();
    let key = if let Some(rest) = args.strip_prefix(&["--vault"]) {
        args = rest;
        Some(secret::<32>()?)
    } else {
        None
    };
    let private = key.as_deref();
    let piped = args.first() == Some(&"--token");
    if piped {
        // Reject a misplaced token before its length and bytes can be read as user content.
        if !matches!(args.get(1), Some(&("models" | "chat" | "ask" | "agent"))) {
            return Err("Unexpected credential".into());
        }
        args = &args[1..];
    }
    if let Some(k) = private {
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
            ["db" | "chat" | "agent", ..] => None,
            _ => return Err("Unknown private operation".into()),
        };
        if let Some(result) = result {
            let count = result.map_err(|_| VAULT_FAILURE)?;
            println!("{count}");
            return Ok(());
        }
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
        #[cfg(unix)]
        ["chat", _, _, _, "gguf", _, ..] | ["ask", "gguf", _] if !piped => {
            if image_count > 0 {
                return Err("Text only".into());
            }
            let request = if framed { framed_prompt(0)?.0 } else { input()? };
            let repo_set = mars_core::workspace::repo::RepoSet::from_env()?;
            let model_prompt = if repo_set.is_empty() {
                request.clone()
            } else {
                repo_set.retrieve_on_demand(&request, 2_560)
            };
            let model = env::var("MARS_GGUF").map_err(|_| "Select a downloaded model")?;
            let binary = env::var("MARS_LLAMA").map_err(|_| "Install llama.cpp")?;
            let memory = env::var("MARS_RAM")
                .ok()
                .and_then(|v| v.parse().ok())
                .ok_or("Missing memory size")?;
            let cancel = agent_cancel_flag(native)?;
            let infer = |history: &[(String, String)]| {
                mars_core::local::chat(
                    binary.as_ref(),
                    model.as_ref(),
                    memory,
                    &model_prompt,
                    history,
                    cancel,
                )
                .map_err(|_| {
                    "Request failed: Local inference stopped. Check GGUF compatibility or try a shorter message."
                })
            };
            if args[0] == "ask" {
                print!("{}", infer(&[])?);
            } else {
                let (p, s) = (args[2], args[3]);
                let mut db = storage(args[1], private)?;
                let offset = if matches!(
                    args.get(6),
                    Some(&"--marsian-prefix" | &"--marsian-history")
                ) {
                    args.get(7)
                        .and_then(|v| v.parse().ok())
                        .ok_or("Invalid message offset")?
                } else {
                    0
                };
                let text = request.get(offset..).ok_or("Invalid message")?;
                let (turn, history) = db
                    .start_chat(
                        p,
                        s,
                        text,
                        matches!(args.get(6), Some(&"--history" | &"--marsian-history")),
                    )
                    .map_err(|_| "Recover draft first")?;
                let answer = match infer(&history) {
                    Ok(answer) => answer,
                    Err(err) => {
                        let _ = db.close_turn(p, s, Some(turn), false);
                        return Err(err.into());
                    }
                };
                if !db
                    .checkpoint(p, s, turn, &answer)
                    .map_err(|_| "Checkpoint failed")?
                {
                    return Err("Turn interrupted".into());
                }
                db.close_turn(p, s, Some(turn), true)
                    .map_err(|_| "Save failed")?;
                let learn_enabled = env::var("MARS_LEARN").as_deref() == Ok("1");
                mars_core::memory_engine::learn_from_turn(&db, p, s, text, learn_enabled);
                print!("{answer}");
            }
        }
        ["chat", path, p, s, provider, model]
        | ["chat", path, p, s, provider, model, "--history"]
        | ["chat", path, p @ "marsian", s, provider, model, "--marsian-prefix" | "--marsian-history", _] => {
            let endpoint = Endpoint::named(provider, model)
                .and_then(|ep| ep.with_effort(effort.as_deref()))
                .map_err(|_| "Unknown destination or reasoning option")?
                .with_limits(limits.clone())
                .with_samplers(samplers.clone());
            let fallbacks = match fallback_raw.as_deref() {
                Some(raw) => mars_core::provider::failover::parse_same_provider_fallbacks(provider, raw)
                    .map_err(|_| "Invalid fallback model list")?,
                None => Vec::new(),
            };
            let ring = credential_ring(provider, &endpoint, piped, key_count)?;
            let (request, images) = if framed {
                framed_prompt(image_count)?
            } else {
                (input()?, Vec::new())
            };
            let repo_set = mars_core::workspace::repo::RepoSet::from_env()?;
            let repo_budget = mars_core::workspace::repo::RepoSet::budget_for_context_tokens(
                limits.as_ref().and_then(|l| l.context),
            );
            let effective_prompt = if repo_set.is_empty() {
                request.clone()
            } else {
                repo_set.retrieve_on_demand(&request, repo_budget)
            };
            endpoint.preflight(&effective_prompt,&images).map_err(|e|failure(e,"chat",false))?;
            let mut db = storage(path, private)?;
            // The full prompt stays on stdin. Only the user-authored suffix
            // may become a message, draft parent or session title.
            let transcript = if let [_,_,_,_,_,_,"--marsian-prefix" | "--marsian-history", size] = args {
                let offset = size.parse::<usize>().map_err(|_| "Invalid instruction length")?;
                request.get(offset..).filter(|text| !text.trim().is_empty()).ok_or("Invalid message boundary")?
            } else { &request };
            let (turn, history) = db
                .start_chat(p, s, transcript, args.last() == Some(&"--history") || args.get(6) == Some(&"--marsian-history"))
                .map_err(|_| "Cannot start turn. Check session or recover existing draft.")?;
            let cancel = AtomicBool::new(false);
            let mut answer = String::new();
            let mut last = std::time::Instant::now();
            let mut out = io::stdout().lock();
            let mut failed = false;
            let mut models_to_try: Vec<String> = Vec::with_capacity(1 + fallbacks.len());
            models_to_try.push((*model).to_owned());
            for target in fallbacks {
                if target.model != *model {
                    models_to_try.push(target.model);
                }
            }
            let mut active_model = (*model).to_owned();
            let mut used_key_index = 0usize;
            let mut result: Result<(mars_core::provider::Usage, Option<Plan>), mars_core::provider::Error> =
                Err(mars_core::provider::Error::Invalid);
            let emitted_any = std::cell::Cell::new(false);
            for (model_idx, candidate_model) in models_to_try.iter().enumerate() {
                let candidate_ep = if model_idx == 0 {
                    endpoint.with_limits_ref(limits.clone())
                } else {
                    Endpoint::named(provider, candidate_model)
                        .and_then(|ep| ep.with_effort(effort.as_deref()))
                        .map_err(|_| "Unknown destination or reasoning option")?
                        .with_limits(limits.clone())
                        .with_samplers(samplers.clone())
                };
                let use_repo_tools = !repo_set.is_empty()
                    && images.is_empty()
                    && limits.as_ref().and_then(|l| l.tools) == Some(true);
                let attempt = mars_core::provider::failover::run_with_key_ring(
                    &ring,
                    || emitted_any.get(),
                    |k| {
                        if use_repo_tools {
                            match repo_set.run_tool_loop(
                                &candidate_ep,
                                candidate_model,
                                k,
                                &effective_prompt,
                                &history,
                                &cancel,
                            ) {
                                Ok((text, usage, plan)) => {
                                    if !text.is_empty() {
                                        if text.len() > 1048576 {
                                            failed = true;
                                            return Err(mars_core::provider::Error::Invalid);
                                        }
                                        emitted_any.set(true);
                                        answer.push_str(&text);
                                        if !matches!(db.checkpoint(p, s, turn, &answer), Ok(true))
                                            || !output(&mut out, &text)
                                        {
                                            failed = true;
                                            cancel.store(true, std::sync::atomic::Ordering::Release);
                                        }
                                    }
                                    return Ok((usage, plan));
                                }
                                Err(mars_core::provider::Error::UnsupportedModality) => {}
                                Err(e) => return Err(e),
                            }
                        }
                        candidate_ep.stream_metered_parts(
                            candidate_model,
                            k,
                            mars_core::provider::Content {
                                prompt: &effective_prompt,
                                history: &history,
                                images: &images,
                            },
                            &cancel,
                            |delta| {
                                if answer.len() + delta.len() > 1048576 {
                                    failed = true;
                                    cancel.store(true, std::sync::atomic::Ordering::Release);
                                    return;
                                }
                                let first = answer.is_empty();
                                emitted_any.set(true);
                                answer.push_str(delta);
                                if first || last.elapsed() >= std::time::Duration::from_millis(500) {
                                    if !matches!(db.checkpoint(p, s, turn, &answer), Ok(true)) {
                                        failed = true;
                                        cancel.store(true, std::sync::atomic::Ordering::Release);
                                        return;
                                    }
                                    last = std::time::Instant::now();
                                }
                                if !output(&mut out, delta) {
                                    failed = true;
                                    cancel.store(true, std::sync::atomic::Ordering::Release)
                                }
                            },
                        )
                    },
                );
                match attempt {
                    Ok((metered, k_idx)) => {
                        active_model = candidate_model.clone();
                        used_key_index = k_idx;
                        result = Ok(metered);
                        break;
                    }
                    Err(err) => {
                        let can_failover = model_idx + 1 < models_to_try.len()
                            && answer.is_empty()
                            && !failed
                            && mars_core::provider::failover::should_failover_model(&err);
                        result = Err(err);
                        if !can_failover {
                            break;
                        }
                    }
                }
            }
            if !db
                .checkpoint(p, s, turn, &answer)
                .map_err(|e| e.to_string())?
                || failed
            {
                return Err("Turn interrupted. Inspect draft.".into());
            }
            let (usage, plan) = match result {
                Ok(ok) => ok,
                Err(e) => {
                    if answer.is_empty() {
                        let _ = db.close_turn(p, s, Some(turn), false);
                    }
                    return Err(failure(e, "chat", !answer.is_empty()));
                }
            };
            if answer.is_empty() {
                let _ = db.close_turn(p, s, Some(turn), false);
                return Err("Empty response.".into());
            }
            db.close_turn(p, s, Some(turn), true)
                .map_err(|e| e.to_string())?;
            let learn_enabled = env::var("MARS_LEARN").as_deref() == Ok("1");
            mars_core::memory_engine::learn_from_turn(&db, p, s, transcript, learn_enabled);
            let model_used = (active_model != *model).then_some(active_model.as_str());
            usage_report_ex(usage, plan.as_ref(), model_used, Some(used_key_index));
        }

        #[cfg(unix)]
        ["local-catalog", folder]=>{
            let listing=mars_core::local::catalog(folder.as_ref()).map_err(|_|"Cannot scan this local folder")?;
            println!("{listing}");
        }
        #[cfg(unix)]
        ["gguf-select", memory, files @ ..]=>{
            let (index, plan, label) = mars_core::local::select_variant(files, memory.parse().map_err(|_|"Invalid memory")?)
                .map_err(|_| "Cannot select GGUF variants")?;
            println!("{}",json!({"index":index, "quantization":label, "architecture":plan.architecture,
                "context":plan.context,"kv_bytes":plan.kv_bytes,"estimate":plan.estimate}));
        }
        #[cfg(unix)]
        ["gguf-plan", model, memory]=>{
            let p=mars_core::local::configuration(model.as_ref(), memory.parse().map_err(|_|"Invalid memory")?)
                .map_err(|e|format!("Model planning failed: {:?}",e.kind()))?;
            println!("{}",json!({"architecture":p.architecture,"context":p.context,"kv_bytes":p.kv_bytes,"estimate":p.estimate,"file_type":p.file_type}));
        }
        #[cfg(unix)]
        ["mlx-stdin",python,folder]=>{
            mars_core::local::mlx_stdin(python.as_ref(),folder.as_ref())
                .map_err(|_| "Choose a local MLX model folder and trusted Python environment on Apple Silicon.")?;
        }
        #[cfg(unix)]
        ["gguf-stdin",binary,model,memory,backend @ ("cpu"|"metal"),size @ ..] if size.len()<=1 =>{
            mars_core::local::run_stdin(binary.as_ref(),model.as_ref(),memory.parse().map_err(|_|"Invalid memory")?,*backend=="metal",size.first().map(|n|n.parse()).transpose().map_err(|_|"Invalid prompt size")?)
              .map_err(|e|format!("Local inference unavailable: {:?}",e.kind()))?;
        }
        ["gguf", binary, model, prompt] => {
            mars_core::local::complete(binary.as_ref(), model.as_ref(), prompt.as_ref())
                .map_err(|e| e.to_string())?
        }
        ["hub-search", query @ ..] => {
            println!("{}", mars_core::hub::search(&query.join(" "))?);
        }
        ["hub-model", repo] => {
            println!("{}", mars_core::hub::detail(repo)?);
        }
        ["hub-compat", size, memory, available, ctx] => {
            let parse = |s: &&str| s.parse::<u64>().map_err(|_| "Invalid number".to_string());
            println!(
                "{}",
                mars_core::hub::compat(parse(size)?, parse(memory)?, parse(available)?, parse(ctx)?)
            );
        }
        ["plugin-validate"] => {
            let text = input()?;
            let manifest: serde_json::Value =
                serde_json::from_str(&text).map_err(|_| "Manifest is not valid JSON".to_string())?;
            println!(
                "{}",
                mars_core::plugins::validate(&manifest)?
            );
        }
        ["plugin-test"] => {
            let text = input()?;
            let (manifest, fixture) = text
                .split_once('\n')
                .ok_or("Missing plugin test fixture".to_string())?;
            let fixture: serde_json::Value = serde_json::from_str(fixture)
                .map_err(|_| "Fixture is not valid JSON".to_string())?;
            println!(
                "{}",
                mars_core::plugins::test(manifest, &fixture)?
            );
        }
        ["plugin-install", root] => {
            let text = input()?;
            println!(
                "{}",
                mars_core::plugins::install(root.as_ref(), &text)?
            );
        }
        ["plugin-list", root] => {
            println!(
                "{}",
                mars_core::plugins::list(root.as_ref())?
            );
        }
        ["plugin-run", root, id, tool] => {
            let text = input()?;
            let fixture: serde_json::Value = serde_json::from_str(&text)
                .map_err(|_| "Input is not valid JSON".to_string())?;
            println!(
                "{}",
                mars_core::plugins::run(root.as_ref(), id, tool, &fixture)?
            );
        }
        ["plugin-set", root, id, enabled] => {
            println!(
                "{}",
                mars_core::plugins::set_enabled(root.as_ref(), id, *enabled == "true")
                    ?
            );
        }
        ["plugin-remove", root, id] => {
            println!(
                "{}",
                mars_core::plugins::remove(root.as_ref(), id)?
            );
        }
        ["plugin-rollback", root, id] => {
            println!(
                "{}",
                mars_core::plugins::rollback(root.as_ref(), id)?
            );
        }
        ["providers"] => println!("{}", mars_core::provider::provider_manifest()),
        ["model-registry"] => println!("{}", mars_core::provider::registry::bundled_summary()),
        ["catalog-sync", dir] => {
            let status = mars_core::provider::registry::sync_models_dev(dir.as_ref())
                .map_err(|e| failure(e, "models", false))?;
            println!("{status}");
        }
        #[cfg(unix)]
        ["local-server-plan", kind, binary, target, memory, port, metal] => {
            let k = mars_core::local::server::ServerKind::parse(kind)
                .map_err(|_| "Unsupported local server kind")?;
            let plan = mars_core::local::server::build_plan(
                k,
                binary.as_ref(),
                target.as_ref(),
                memory.parse().map_err(|_| "Invalid memory")?,
                port.parse().map_err(|_| "Invalid port")?,
                *metal == "1" || *metal == "true",
                300,
            )
            .map_err(|e| format!("Local server plan failed: {:?}", e.kind()))?;
            println!("{plan}");
        }
        ["local-server-probe", port] => {
            let p: u16 = port.parse().map_err(|_| "Invalid port")?;
            println!("{}", mars_core::local::server::probe(p));
        }
        ["exec-assess", mode] => {
            let pm = mars_core::exec::guard::PermissionMode::parse(mode)
                .ok_or("Invalid permission mode")?;
            let cmd = input()?;
            let res = mars_core::exec::guard::assess(&cmd, pm);
            println!("{}", res.to_json(pm));
        }
        ["edit-apply", workspace, relative, replace_all] => {
            let raw = input()?;
            let req: serde_json::Value =
                serde_json::from_str(&raw).map_err(|_| "Invalid edit JSON")?;
            let old = req["old"].as_str().ok_or("Missing old text")?;
            let new = req["new"].as_str().ok_or("Missing new text")?;
            let all = *replace_all == "1" || *replace_all == "true";
            let res =
                mars_core::workspace::patch::apply_edit(workspace.as_ref(), relative, old, new, all)?;
            println!("{res}");
        }
        ["patch-apply", workspace] => {
            let patch_text = input()?;
            let res = mars_core::workspace::patch::apply_patch(workspace.as_ref(), &patch_text)?;
            println!("{res}");
        }
        ["checkpoint-capture", state_dir, workspace, label] => {
            println!(
                "{}",
                mars_core::workspace::checkpoint::capture(state_dir.as_ref(), workspace.as_ref(), label)?
            );
        }
        ["checkpoint-list", state_dir, workspace] => {
            println!(
                "{}",
                mars_core::workspace::checkpoint::list(state_dir.as_ref(), workspace.as_ref())?
            );
        }
        ["checkpoint-diff", state_dir, workspace, id] => {
            println!(
                "{}",
                mars_core::workspace::checkpoint::diff(state_dir.as_ref(), workspace.as_ref(), id)?
            );
        }
        ["checkpoint-restore", state_dir, workspace, id] => {
            println!(
                "{}",
                mars_core::workspace::checkpoint::restore(state_dir.as_ref(), workspace.as_ref(), id)?
            );
        }
        ["worktree-list", repo] => {
            println!("{}", mars_core::workspace::checkpoint::worktree_list(repo.as_ref())?);
        }
        ["worktree-create", repo, dest_root, branch] => {
            println!(
                "{}",
                mars_core::workspace::checkpoint::worktree_create(repo.as_ref(), dest_root.as_ref(), branch)?
            );
        }
        ["worktree-remove", repo, wt_path] => {
            println!(
                "{}",
                mars_core::workspace::checkpoint::worktree_remove(repo.as_ref(), wt_path.as_ref())?
            );
        }
        ["skills-list", root] => {
            println!("{}", mars_core::skills::list_skills(root.as_ref())?);
        }
        ["skills-view", root, rel] => {
            println!("{}", mars_core::skills::view_skill(root.as_ref(), rel)?);
        }
        ["skills-create", root, name, desc] => {
            let body = input()?;
            println!("{}", mars_core::skills::create_skill(root.as_ref(), name, desc, &body)?);
        }
        ["rag-index", db_path, scope, title] => {
            let text = input()?;
            println!("{}", mars_core::rag::index_document(db_path.as_ref(), scope, title, &text)?);
        }
        ["rag-search", db_path, scope, limit] => {
            let query = input()?;
            let lim: usize = limit.parse().unwrap_or(5);
            println!("{}", mars_core::rag::search(db_path.as_ref(), scope, &query, lim, 0.1)?);
        }
        ["rag-list", db_path, scope] => {
            println!("{}", mars_core::rag::list(db_path.as_ref(), scope)?);
        }
        ["rag-delete", db_path, scope, doc_id] => {
            let id: i64 = number(doc_id)?;
            println!("{}", mars_core::rag::delete(db_path.as_ref(), scope, id)?);
        }
        ["api-serve", port, provider, model] | ["api-serve", port, provider, model, _] => {
            let p: u16 = port.parse().map_err(|_| "Invalid port")?;
            let cors = args.get(4).is_none_or(|v| *v != "0" && *v != "false");
            let endpoint = Endpoint::named(provider, model).map_err(|_| "Invalid upstream")?;
            let upstream_key = credential(provider, &endpoint, piped)?.to_string();
            let api_key = env::var("MARS_API_SERVER_KEY").ok().filter(|s| !s.is_empty());
            mars_core::apiserver::serve(mars_core::apiserver::ApiServerConfig {
                port: p,
                upstream_provider: (*provider).to_owned(),
                upstream_model: (*model).to_owned(),
                upstream_key,
                api_key,
                cors,
            })?;
        }
        ["git-status", repo] => {
            println!("{}", mars_core::git_actions::status(repo.as_ref())?);
        }
        ["git-stage", repo, path] => {
            println!("{}", mars_core::git_actions::stage_file(repo.as_ref(), path)?);
        }
        ["git-unstage", repo, path] => {
            println!("{}", mars_core::git_actions::unstage_file(repo.as_ref(), path)?);
        }
        ["git-branch-create", repo, branch] => {
            println!("{}", mars_core::git_actions::create_branch(repo.as_ref(), branch)?);
        }
        ["git-commit", repo, allow_default] => {
            let msg = input()?;
            let allow = *allow_default == "1" || *allow_default == "true";
            println!("{}", mars_core::git_actions::commit(repo.as_ref(), &msg, allow)?);
        }
        ["git-push", repo] => {
            println!("{}", mars_core::git_actions::push(repo.as_ref())?);
        }
        ["git-diff", repo] => {
            println!("{}", mars_core::git_actions::diff(repo.as_ref(), None)?);
        }
        ["git-diff", repo, file] => {
            println!("{}", mars_core::git_actions::diff(repo.as_ref(), Some(file))?);
        }
        ["repo-inspect", selected] => {
            println!("{}", mars_core::workspace::repo::inspect_repository(selected)?.to_json());
        }
        ["lsp-servers"] => {
            println!("{}", mars_core::lsp::detect_servers());
        }
        ["lsp-symbols", repo, query] => {
            println!("{}", mars_core::lsp::workspace_symbols(repo.as_ref(), query, 100)?);
        }
        ["subagent-plan", repo, role] => {
            let goal = if framed { framed_prompt(0)?.0 } else { input()? };
            println!("{}", mars_core::subagent::build_plan(repo.as_ref(), role, &goal, 0)?);
        }
        ["doctor"] => {
            println!("{}", mars_core::doctor::run(None));
        }
        ["doctor", data_dir] => {
            println!("{}", mars_core::doctor::run(Some(data_dir.as_ref())));
        }
        ["harness-detect"] => {
            println!("{}", mars_core::harness::detect());
        }
        ["harness-plan", kind, workspace, mode] => {
            let hk = mars_core::harness::HarnessKind::parse(kind).ok_or("Unsupported harness")?;
            println!("{}", mars_core::harness::launch_plan(hk, workspace, mode)?);
        }
        ["remote-pair"] => {
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            let mut entropy = [0u8; 8];
            let pid = std::process::id().to_le_bytes();
            let nb = nanos.to_le_bytes();
            for i in 0..8 {
                entropy[i] = nb[i] ^ nb[i + 8] ^ pid[i % 4];
            }
            let code = mars_core::remote::generate_pairing_code(&entropy);
            println!("{}", json!({"code": code, "ttl_seconds": 3600}));
        }
        ["remote-tunnel", provider, port] => {
            let p: u16 = port.parse().map_err(|_| "Invalid port")?;
            println!("{}", mars_core::remote::tunnel_plan(provider, p)?);
        }
        ["gateway-manifest"] => {
            println!("{}", mars_core::gateway::manifest());
        }
        ["gateway-envelope", target] => {
            let body = input()?;
            let (plat, chat_id) = mars_core::gateway::parse_delivery_target(target)?;
            println!("{}", mars_core::gateway::outbound_envelope(plat, &chat_id, &body)?);
        }
        ["memory-snapshot", root] => {
            println!("{}", mars_core::memory_files::load_frozen_snapshot(root.as_ref()));
        }
        ["memory-save", root, kind] => {
            let body = input()?;
            println!("{}", mars_core::memory_files::save_memory_file(root.as_ref(), kind, &body)?);
        }
        ["skills-curate", root] => {
            println!("{}", mars_core::memory_files::curate_skills(root.as_ref(), 14, 30)?);
        }
        ["review-prompt"] => {
            let excerpt = input()?;
            println!("{}", json!({"prompt": mars_core::memory_files::build_review_prompt(&excerpt)}));
        }
        ["web-fetch", url] => {
            println!("{}", mars_core::web_tools::web_fetch(url)?);
        }
        ["web-backends"] => {
            println!("{}", mars_core::web_tools::search_backends());
        }
        ["oauth-providers"] => {
            println!("{}", mars_core::provider::oauth::oauth_providers());
        }
        ["mcp-serve", workspace] | ["mcp-serve", workspace, "--allow-write"] => {
            let allow_write = args.get(2) == Some(&"--allow-write");
            mars_core::mcp::server::serve_stdio(workspace.as_ref(), allow_write)?;
        }
        ["codemode", workspace] => {
            let script = input()?;
            println!("{}", mars_core::codemode::run_python(workspace.as_ref(), &script)?);
        }
        ["remote-serve", port, code] => {
            let p: u16 = port.parse().map_err(|_| "Invalid port")?;
            mars_core::remote_daemon::serve(p, code)?;
        }
        ["gateway-send", target] => {
            let raw = input()?;
            let req: serde_json::Value =
                serde_json::from_str(&raw).map_err(|_| "Expected JSON {token, message}")?;
            let token = req["token"].as_str().ok_or("Missing token")?;
            let msg = req["message"].as_str().ok_or("Missing message")?;
            println!("{}", mars_core::gateway_daemon::send_message(target, token, msg)?);
        }
        ["models","opencode","public"] if !piped=>{
            let ids=Endpoint::public_opencode_ids().map_err(|e|failure(e,"models",false))?;
            println!("{}",json!(ids));
        }
        ["models","openrouter","public"] if !piped=>{
            let ids=Endpoint::public_openrouter_ids().map_err(|e|failure(e,"models",false))?;
            println!("{}",json!(ids));
        }
        ["models",provider,"details"]=>{
            let endpoint=Endpoint::named(provider,"catalog").map_err(|_|"Unknown provider")?;
            let key=credential(provider,&endpoint,piped)?;
            let info=endpoint.model_info(&key).map_err(|e|failure(e, "models", false))?;
            println!("{}",json!(info));
        }
        ["models",provider]=>{
            let endpoint=Endpoint::named(provider,"catalog").map_err(|_|"Unknown provider")?;
            let key=credential(provider,&endpoint,piped)?;
            let ids=endpoint.models(&key).map_err(|e|failure(e, "models", false))?;
            println!("{}",json!(ids));
        }
        ["ask", provider, model] => {
            let endpoint = Endpoint::named(provider, model)
                .and_then(|ep| ep.with_effort(effort.as_deref()))
                .map_err(|_| "Invalid provider or model")?
                .with_limits(limits.clone())
                .with_samplers(samplers.clone());
            let fallbacks = match fallback_raw.as_deref() {
                Some(raw) => mars_core::provider::failover::parse_same_provider_fallbacks(provider, raw)
                    .map_err(|_| "Invalid fallback model list")?,
                None => Vec::new(),
            };
            let ring = credential_ring(provider, &endpoint, piped, key_count)?;
            let (request, images) = if framed {
                framed_prompt(image_count)?
            } else {
                (input()?, Vec::new())
            };
            let repo_set = mars_core::workspace::repo::RepoSet::from_env()?;
            let repo_budget = mars_core::workspace::repo::RepoSet::budget_for_context_tokens(
                limits.as_ref().and_then(|l| l.context),
            );
            let effective_prompt = if repo_set.is_empty() {
                request.clone()
            } else {
                repo_set.retrieve_on_demand(&request, repo_budget)
            };
            endpoint.preflight(&effective_prompt,&images).map_err(|e|failure(e,"ask",false))?;
            let cancel = AtomicBool::new(false);
            let mut out = io::stdout().lock();
            let emitted = std::cell::Cell::new(false);
            let mut models_to_try: Vec<String> = Vec::with_capacity(1 + fallbacks.len());
            models_to_try.push((*model).to_owned());
            for target in fallbacks {
                if target.model != *model {
                    models_to_try.push(target.model);
                }
            }
            let mut active_model = (*model).to_owned();
            let mut used_key_index = 0usize;
            let mut result: Result<(mars_core::provider::Usage, Option<Plan>), mars_core::provider::Error> =
                Err(mars_core::provider::Error::Invalid);
            for (model_idx, candidate_model) in models_to_try.iter().enumerate() {
                let candidate_ep = if model_idx == 0 {
                    endpoint.with_limits_ref(limits.clone())
                } else {
                    Endpoint::named(provider, candidate_model)
                        .and_then(|ep| ep.with_effort(effort.as_deref()))
                        .map_err(|_| "Invalid provider or model")?
                        .with_limits(limits.clone())
                        .with_samplers(samplers.clone())
                };
                let attempt = mars_core::provider::failover::run_with_key_ring(
                    &ring,
                    || emitted.get(),
                    |k| {
                        candidate_ep.stream_metered_parts(
                            candidate_model,
                            k,
                            mars_core::provider::Content {
                                prompt: &effective_prompt,
                                history: &[],
                                images: &images,
                            },
                            &cancel,
                            |s| {
                                emitted.set(true);
                                if !output(&mut out, s) {
                                    cancel.store(true, std::sync::atomic::Ordering::Release)
                                }
                            },
                        )
                    },
                );
                match attempt {
                    Ok((metered, k_idx)) => {
                        active_model = candidate_model.clone();
                        used_key_index = k_idx;
                        result = Ok(metered);
                        break;
                    }
                    Err(err) => {
                        let can_failover = model_idx + 1 < models_to_try.len()
                            && !emitted.get()
                            && mars_core::provider::failover::should_failover_model(&err);
                        result = Err(err);
                        if !can_failover {
                            break;
                        }
                    }
                }
            }
            let (usage, plan) = result.map_err(|e| failure(e, "ask", false))?;
            let model_used = (active_model != *model).then_some(active_model.as_str());
            usage_report_ex(usage, plan.as_ref(), model_used, Some(used_key_index));
            // Only the terminal CLI adds its own line ending. Swift consumes raw deltas.
            if !native {
                writeln!(out).map_err(|e| e.to_string())?;
            }
        }
        ["agent", path, p, s, provider, model, sub, rest @ ..] => {
            let (slot,rest) = match rest.split_last() {
                Some((slot,rest)) if slot.starts_with("--slot=") => (&slot[7..], rest),
                _ => ("Primary", rest),
            };
            let build = || -> Result<Endpoint, String> {
                Endpoint::named(provider, model)
                    .and_then(|ep| ep.with_effort(effort.as_deref()))
                    .map(|ep| ep.with_limits(limits.clone()).with_samplers(samplers.clone()))
                    .map_err(|_| "Unknown destination or reasoning option".to_string())
            };
            if *sub == "runs" && rest.is_empty() {
                let db = storage(path, private)?;
                let rows = db
                    .agent_recent(p, s)
                    .map_err(|_| "Agent state is unavailable.".to_string())?;
                println!(
                    "{}",
                    json!(rows
                        .iter()
                        .map(|(run, state, step)| json!({"run": run, "state": state, "step": step}))
                        .collect::<Vec<_>>())
                );
            } else {
                if let ("resume" | "approve" | "deny", [run, ..]) = (*sub, rest) {
                    let db = storage(path, private)?;
                    let saved = db.agent_get(p, s, run)
                        .map_err(|_| "Agent state is unavailable.")?
                        .ok_or("Agent run not found.")?;
                    if saved.provider != *provider || saved.model != *model {
                        return Err("Select the original agent provider and model before continuing.".into());
                    }
                }
                let outcome: Result<mars_core::agent::Report, String> = match (*sub, rest) {
                    ("start" | "start-guided", [workspace, options @ ..]) if options.len() <= 1 => build().and_then(|endpoint| {
                        let key = credential(provider, &endpoint, piped)?;
                        let prompt = if framed {
                            framed_prompt(0)?.0
                        } else {
                            input()?
                        };
                        let mut db = storage(path, private)?;
                        mars_core::agent::begin(
                            &mut db,
                            &mars_core::agent::Start {
                                guided: *sub == "start-guided",
                                slot,
                                options: options.first().copied(),
                                p,
                                s,
                                workspace,
                                provider,
                                model,
                                prompt: &prompt,
                                limits: limits.as_ref(),
                                endpoint: &endpoint,
                                key: &key,
                                cancel: agent_cancel_flag(native)?,
                            },
                        )
                    }),
                    ("resume", [run]) => build().and_then(|endpoint| {
                        let key = credential(provider, &endpoint, piped)?;
                        let mut db = storage(path, private)?;
                        mars_core::agent::advance(&mut db, p, s, run, &endpoint, (slot, &key), agent_cancel_flag(native)?)
                    }),
                    ("approve", [run, call_id]) | ("deny", [run, call_id]) => {
                        let allow = *sub == "approve";
                        build().and_then(|endpoint| {
                            let key = credential(provider, &endpoint, piped)?;
                            let mut db = storage(path, private)?;
                            let cancel = agent_cancel_flag(native)?;
                            mars_core::agent::approve(
                                &mut db, p, s, run, call_id, (allow, slot, &key), cancel,
                            )?;
                            mars_core::agent::advance(
                                &mut db, p, s, run, &endpoint, (slot, &key), cancel,
                            )
                        })
                    }
                    ("cancel", [run]) => {
                        let db = storage(path, private)?;
                        mars_core::agent::cancel(&db, p, s, run)
                    }
                    ("report", [run]) => {
                        let db = storage(path, private)?;
                        mars_core::agent::report(&db, p, s, run)
                    }
                    ("latest", []) => {
                        let db = storage(path, private)?;
                        let run = db.agent_recent(p,s).map_err(|_| "Cannot load agent runs.")?
                            .into_iter().next().ok_or("No previous agent run in this session.")?.0;
                        mars_core::agent::report(&db,p,s,&run)
                    }
                    ("rollback", [run,step,call]) => {
                        let db = storage(path,private)?;
                        mars_core::agent::rollback(&db,&mars_core::store::agent::AgentScope { p,s,run },number(step)?,call)
                    }
                    _ => Err("Unknown agent operation or arguments".to_string()),
                };
                let report =
                    outcome.map_err(|message| format!("Request failed: {message}"))?;
                println!("{}", report.to_json());
            }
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
            let mut db = storage(path, private)?;
            let locations = || db.locations(p).map(|rows|json!(rows.into_iter().map(|(name,path)|json!({"name":name,"path":path})).collect::<Vec<_>>()));
            let result = match (*op, rest) {
                ("desktop-filter",[session,folder,program,relative,approval]) if private.is_some() => {
                    use sha2::{Digest,Sha256};
                    use std::os::unix::fs::MetadataExt;
                    let stop=agent_cancel_flag(native)?;
                    if !db.context_scope(p,session).unwrap_or(false)
                        || !matches!(*program,"/usr/bin/head"|"/usr/bin/tail"|"/usr/bin/wc"|"/bin/cat")
                        || db.policy_get(p,"execute",program).map_err(|_|"Cannot check command policy.")?.as_deref()==Some("deny")
                    {return Err("This file command is blocked for the current project.".into());}
                    let root=mars_core::workspace::canonical_root(folder).map_err(|_|"Choose the project folder again.")?;
                    if root.to_str()!=Some(*folder){return Err("Choose a canonical project folder.".into());}
                    let meta=std::fs::symlink_metadata(&root).map_err(|_|"Folder unavailable.")?;
                    let args=vec![relative.to_string()];
                    let (review,digest)=mars_core::exec::preview(&root,program,&args,10)?;
                    let scope=json!([p,session,folder,meta.dev(),meta.ino(),digest]);
                    let pin=mars_core::policy::hex(&Sha256::digest(scope.to_string().as_bytes()));
                    if *approval=="preview" {
                        Ok(json!({"review":review,"pin":pin}))
                    } else {
                        if *approval!=pin {return Err("Command or file changed. Review again.".into());}
                        let result=mars_core::exec::run(&root,program,&args,10,&digest,stop)?;
                        Ok(json!({"program":program,"args":args,"exit":result.exit_code,"duration":result.duration_ms,"limited":result.truncated,"cancelled":result.cancelled,"timedOut":result.timed_out,"stdout":result.stdout,"stderr":result.stderr}))
                    }
                }
                ("locations", []) if private.is_some() => locations(),
                ("location-save",[name,folder]) if private.is_some() => {
                    db.save_location(p,name,folder).map_err(|_|"Choose an accessible, unique folder and a new name (64 bytes maximum). Each project can save 16 folders.")?;
                    locations()
                }
                ("location-forget",[name,folder]) if private.is_some() => {
                    if !db.forget_location(p,name,folder).unwrap_or(false) {return Err("Folder list changed. Refresh folders.".into());}
                    locations()
                }
                ("location-open",[name,folder]) if private.is_some() => {
                    if !db.use_location(p,name,folder).unwrap_or(false) {return Err("Folder moved, inaccessible or replaced. Select it again in Finder.".into());}
                    Ok(json!({"name":name,"path":folder}))
                }
                ("sidebar",[])=>db.sidebar(p).map(|rows|json!(rows.into_iter().map(|((id,title,pin,archive,count),wake)|json!([id,title,pin,archive,count,wake])).collect::<Vec<_>>())),
                ("focus",[session,action])=>{
                    if !db.focus(p,session,action).map_err(|_|"Cannot change conversation state.")? {return Err("Refresh conversations and finish any pending agent run first.".into());}
                    Ok(json!(true))
                }
                ("project-file", [session,folder,relative,revision,approval]) if private.is_some() => {
                    if !db.context_scope(p,session).unwrap_or(false) {
                        return Err("Check the workspace session.".into());
                    }
                    let root=mars_core::workspace::canonical_root(folder).map_err(|_|"Choose a trusted folder again.")?;
                    if root.to_str()!=Some(*folder) {return Err("Choose the original folder.".into());}
                    let text=if matches!(*approval,"open"|"new"){None}else{
                        if db.policy_get(p,"write",relative).map_err(|_|"Cannot check write permission.")?.as_deref()==Some("deny"){
                            return Err("Project policy blocks this edit.".into());
                        }
                        Some(input()?)
                    };
                    Ok(mars_core::workspace::editor::edit(&root,p,session,relative,revision,approval,text.as_deref())?)
                }
                ("project-context", [session, folder, kind, relative, query]) => {
                    if !db.context_scope(p,session).map_err(|_|"Cannot verify this session.")? {
                        return Err("The selected session belongs to another project.".into());
                    }
                    let root=mars_core::workspace::canonical_root(folder).map_err(|_|"Choose an accessible project folder.")?;
                    if root.to_str()!=Some(*folder) {return Err("Choose the original project folder again.".into());}
                    let result=mars_core::workspace::context_preview(&root,kind,relative,query)?;
                    println!("{result}");
                    return Ok(());
                }
                ("export",[s,destination])=>{
                    let count=db.export(p,s,destination.as_ref()).map_err(|e|format!("Export failed. Use a new file and check for an incomplete transcript. {e}"))?;
                    println!("{count}");
                    return Ok(());
                }
                ("read", [id]) => db.message(p, number(id)?).map(|x| json!(x)),
                ("edit", [id]) => db.edit(p, number(id)?, &input()?).map(|x| json!(x)),
                ("duplicate",[s,target]) => db.duplicate(p,s,target).map(|_|json!(true)),
                ("move",[s,dest]) => db.move_session(p,s,dest).map(|ok|json!(ok)),
                ("fork-before", [s,new,id]) => db.fork_before(p,s,new,number(id)?).map(|_|json!(true)),
                ("branch", [s, new, id]) => db.branch(p, s, new, number(id)?).map(|_| json!(true)),
                ("flags", [s, pin, archive]) => db
                    .flags(
                        p,
                        s,
                        pin.parse().map_err(|_| "Expected boolean")?,
                        archive.parse().map_err(|_| "Expected boolean")?,
                    )
                    .map(|x| json!(x)),
                ("rename", [s, title]) => db.rename(p, s, title).map(|x| json!(x)),
                ("page", [s, before]) => db.page(p, s, number(before)?).map(|x| json!(x)),
                ("timeline", [s, before]) => db.timeline(p, s, number(before)?).map(|x| json!(x)),
                ("draft-state", [s]) => db.draft_state(p, s).map(|x| json!(x)),
                ("recover" | "discard", [s, turn, bytes]) => db
                    .resolve_draft(p, s, (number(turn)?, number(bytes)?), *op == "recover")
                    .map(|_| json!(true)),
                ("draft", [s]) => db.draft(p, s).map(|x| json!(x)),
                ("recover", [s]) => db.close_turn(p, s, None, true).map(|_| json!(true)),
                ("discard", [s]) => db.close_turn(p, s, None, false).map(|_| json!(true)),
                ("open-project", []) => db.ensure_project(p).map(|_|json!(true)),
                ("projects", []) => db.projects().map(|x|json!(x)),
                ("manual-review",[id]) => {
                    let text=db.begin_manual_review(p,number(id)?).map_err(|_|"Check the due date, prerequisite and task state. Open scheduled prompts in Automation.")?;
                    Ok(json!(text))
                }
                ("tasks", []) => db.recent_tasks(p).map(|x|json!(x)),
                ("library" | "library-change", []) if private.is_some() => {
                    if *op == "library-change" {
                        let change = serde_json::from_str(&input()?).map_err(|_|"Check the library item.")?;
                        db.ensure_project(p).map_err(|_|"Check the project.")?;
                        db.edit_library(p,change)?;
                    }
                    db.library(p).map(|rows|json!(rows))
                }
                ("memories", []) => db.memories(p, now()?).map(|x| json!(x)),
                ("schedule", [due, priority, dep]) => db
                    .enqueue(
                        p,
                        &input()?,
                        number(due)?,
                        priority.parse().map_err(|_| "Invalid priority")?,
                        if *dep == "-" {
                            None
                        } else {
                            Some(number(dep)?)
                        },
                    )
                    .map(|id| json!(id)),
                ("claim", []) => db.claim(p, now()?).map(|x| json!(x)),
                ("events", [id]) => db.events(p, number(id)?).map(|x| json!(x)),
                ("reap", []) => db.recover(p, now()?).map(|x| json!(x)),
                ("finish", [id, state]) => db
                    .finish_at(p, number(id)?, state, &input()?, now()?)
                    .map(|x| json!(x)),

                ("sessions", []) => db.sessions(p).map(|x| json!(x)),
                ("create", [s]) => db.create(p, s, s).map(|_| serde_json::json!(true)),
                ("append", [s, role]) => db
                    .append(p, s, role, &input()?)
                    .map(|id| serde_json::json!(id)),
                ("history", [s]) => db.page(p, s, i64::MAX).map(|v| serde_json::json!(v)),
                ("find", [term]) => db.search(p, term).map(|v| serde_json::json!(v)),
                ("remember", [key]) => db
                    .remember(p, key, input()?.trim(), "manual", None)
                    .map(|_| serde_json::json!(true)),
                ("recall", [key]) => db
                    .recall(
                        p,
                        key,
                        std::time::SystemTime::now()
                            .duration_since(std::time::UNIX_EPOCH)
                            .map_err(|_| "Clock error")?
                            .as_secs() as i64,
                    )
                    .map(|v| serde_json::json!(v)),
                ("forget", [key]) => Ok(serde_json::json!(
                    mars_core::memory_engine::forget_memory(&db, p, key)
                )),
                ("memory-context", [query]) => Ok(serde_json::json!(
                    mars_core::memory_engine::retrieve_for_prompt(&db, p, query, 2048)
                )),
                ("usage-stats", []) => mars_core::usage_stats::project_usage(&db, p)
                    .map_err(|_| rusqlite::Error::InvalidQuery),
                ("import", [title]) => db
                    .document(p, title, &input()?)
                    .map(|v| serde_json::json!(v)),
                ("cite", [term]) => db.excerpts(p, term).map(|v| serde_json::json!(v)),
                ("policy-list", []) => db.policy_list(p).map(|rows| json!(rows)),
                ("policy-set", [action, target, decision]) => {
                    if !["write", "execute", "external"].contains(action)
                        || !["allow", "deny"].contains(decision)
                        || target.is_empty()
                        || target.len() > 4096
                        || target.chars().any(char::is_control)
                    {
                        return Err("Invalid policy action, target or decision".into());
                    }
                    db.policy_set(p, action, target, decision)
                        .map(|_| json!(true))
                }
                ("policy-remove", [action, target]) => {
                    if !["write", "execute", "external"].contains(action) {
                        return Err("Invalid policy action".into());
                    }
                    db.policy_remove(p, action, target).map(|x| json!(x))
                }
                ("automation-dashboard", []) => db.automation_dashboard(p),
                ("automation-tick" | "automation-wake", []) => db.automation_tick(p, now()?, *op == "automation-wake"),
                ("automation-retry", [task]) => db.automation_retry(p, number(task)?, now()?).map(|id| json!(id)),
                ("automation-review", [task]) => db.automation_review(p, number(task)?, now()?).map(|text| json!(text)),
                ("automation-prompt", [id]) => db.automation_prompt(p, id).map(|text| json!(text)),
                ("automation-create" | "automation-edit", [id, name, kind, interval, due, zone, missed, retries, enabled]) => {
                    let schedule = mars_core::store::agent::AutomationInput {
                        p, id, name, prompt: &input()?, interval: number(interval)?, next_due: number(due)?,
                        enabled: enabled.parse().map_err(|_| "Expected boolean")?,
                    };
                    let rule = mars_core::store::automation::Rule { kind, zone, missed, retries: number(retries)? };
                    db.automation_save(&schedule, &rule, *op == "automation-edit").map(|_| json!(true))
                }
                ("automation-list", []) => db.automation_list(p).map(|x| json!(x)),
                ("automation-add", [id, name, interval, due, enabled]) => {
                    let interval = number(interval)?;
                    let due = if *due == "-" { now()? } else { number(due)? };
                    let enabled: bool =
                        enabled.parse().map_err(|_| "Expected boolean".to_string())?;
                    db.automation_add(&mars_core::store::agent::AutomationInput {
                        p,
                        id,
                        name,
                        prompt: &input()?,
                        interval,
                        next_due: due,
                        enabled,
                    })
                    .map(|_| json!(true))
                }
                ("automation-set", [id, enabled, due]) => {
                    let enabled = if *enabled == "-" {
                        None
                    } else {
                        Some(enabled.parse::<bool>().map_err(|_| "Expected boolean".to_string())?)
                    };
                    let due = if *due == "-" { None } else { Some(number(due)?) };
                    db.automation_set(p, id, enabled, due).map(|x| json!(x))
                }
                ("automation-remove", [id]) => db.automation_remove(p, id).map(|x| json!(x)),
                ("automation-due", []) => db.automation_due(p, now()?).map(|x| json!(x)),
                ("automation-advance", [id]) => db
                    .automation_advance(p, id, now()?)
                    .map(|x| json!(x)),
                ("mcp-list", []) => db.mcp_list(p).map(|x| json!(x)),
                ("agent-settings", []) => {
                    let servers = db.mcp_list(p).map_err(|_|"Cannot list MCP servers.")?
                        .into_iter().map(|(id,name,transport,target,_,enabled)|json!({
                            "id":id,"name":name,"transport":transport,"target":target,"enabled":enabled
                        })).collect::<Vec<_>>();
                    db.policy_list(p).map(|rows|json!({"servers":servers,"rules":rows}))
                }
                ("mcp-browse",[id,kind])=>Ok(mars_core::mcp::browse(&db,p,id,kind,None,agent_cancel_flag(native)?)?),
                ("mcp-preview",[id,kind,pin,key])=>Ok(mars_core::mcp::browse(&db,p,id,kind,Some((pin,key,&input()?)),agent_cancel_flag(native)?)?),
                ("mcp-check", [id]) => Ok(json!(mars_core::mcp::check_tools(&db,p,id,agent_cancel_flag(native)?)?)),
                ("mcp-add", [id, name, transport, target, args]) => {
                    let args = mars_core::mcp::validate_config(name, transport, target, args)
                        .map_err(|_| "Invalid MCP configuration".to_string())?;
                    db.mcp_add(&mars_core::store::agent::McpInput {
                        p,
                        id,
                        name,
                        transport,
                        target,
                        args: &args,
                        enabled: true,
                    })
                    .map(|_| json!(true))
                }
                ("mcp-set", [id, enabled]) => {
                    let enabled: bool =
                        enabled.parse().map_err(|_| "Expected boolean".to_string())?;
                    db.mcp_set(p, id, enabled).map(|x| json!(x))
                }
                ("mcp-remove", [id]) => db.mcp_remove(p, id).map(|x| json!(x)),
                _ => return Err("Unknown db operation or arguments".into()),
            }
            .map_err(|e| e.to_string())?;
            println!("{result}");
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
