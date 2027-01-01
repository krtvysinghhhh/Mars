//! Chat, ask, local GGUF inference, and model discovery dispatch extracted from `src/main.rs`.

#[cfg(unix)]
use crate::agent_cancel_flag;
use crate::{
    credential, credential_ring, format_failure, framed_prompt, input, output, storage,
    usage_report_ex, CliCtx,
};
use mars_core::context::Plan;
use mars_core::provider::Endpoint;
use serde_json::json;
use std::env;
use std::io::{self, Write};
use std::sync::atomic::AtomicBool;

pub(crate) fn try_run_chat(
    ctx: &mut CliCtx<'_>,
    args: &[&str],
    all_args: &[String],
) -> Option<Result<(), String>> {
    let private = ctx.private;
    let native = ctx.native;
    let framed = ctx.framed;
    let piped = ctx.piped;
    let versioned = ctx.versioned;
    let effort = &ctx.effort;
    let limits = &ctx.limits;
    let samplers = &ctx.samplers;
    let fallback_raw = &ctx.fallback_raw;
    let key_count = ctx.key_count;
    let image_count = ctx.image_count;
    let report: &mut Option<serde_json::Value> = ctx.report;
    let mut failure = |error: mars_core::provider::Error, operation: &str, draft: bool| {
        format_failure(error, operation, draft, versioned, all_args, report)
    };
    let res: Result<(), String> = (|| -> Result<(), String> {
        match args {
            #[cfg(unix)]
            ["chat", _, _, _, "gguf", _, ..] | ["ask", "gguf", _] if !piped => {
                if image_count > 0 {
                    return Err("Text only".into());
                }
                let request = if framed {
                    framed_prompt(0)?.0
                } else {
                    input()?
                };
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
            | ["chat", path, p @ "marsian", s, provider, model, "--marsian-prefix" | "--marsian-history", _] =>
            {
                let endpoint = Endpoint::named(provider, model)
                    .and_then(|ep| ep.with_effort(effort.as_deref()))
                    .map_err(|_| "Unknown destination or reasoning option")?
                    .with_limits(limits.clone())
                    .with_samplers(samplers.clone());
                let fallbacks = match fallback_raw.as_deref() {
                    Some(raw) => {
                        mars_core::provider::failover::parse_same_provider_fallbacks(provider, raw)
                            .map_err(|_| "Invalid fallback model list")?
                    }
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
                endpoint
                    .preflight(&effective_prompt, &images)
                    .map_err(|e| failure(e, "chat", false))?;
                let mut db = storage(path, private)?;
                // The full prompt stays on stdin. Only the user-authored suffix
                // may become a message, draft parent or session title.
                let transcript = if let [_, _, _, _, _, _, "--marsian-prefix" | "--marsian-history", size] =
                    args
                {
                    let offset = size
                        .parse::<usize>()
                        .map_err(|_| "Invalid instruction length")?;
                    request
                        .get(offset..)
                        .filter(|text| !text.trim().is_empty())
                        .ok_or("Invalid message boundary")?
                } else {
                    &request
                };
                let (turn, history) = db
                    .start_chat(
                        p,
                        s,
                        transcript,
                        args.last() == Some(&"--history")
                            || args.get(6) == Some(&"--marsian-history"),
                    )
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
                let mut result: Result<
                    (mars_core::provider::Usage, Option<Plan>),
                    mars_core::provider::Error,
                > = Err(mars_core::provider::Error::Invalid);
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
                                            if !matches!(
                                                db.checkpoint(p, s, turn, &answer),
                                                Ok(true)
                                            ) || !output(&mut out, &text)
                                            {
                                                failed = true;
                                                cancel.store(
                                                    true,
                                                    std::sync::atomic::Ordering::Release,
                                                );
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
                                    if first
                                        || last.elapsed() >= std::time::Duration::from_millis(500)
                                    {
                                        if !matches!(db.checkpoint(p, s, turn, &answer), Ok(true)) {
                                            failed = true;
                                            cancel
                                                .store(true, std::sync::atomic::Ordering::Release);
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

            ["catalog-sync", dir] => {
                let status = mars_core::provider::registry::sync_models_dev(dir.as_ref())
                    .map_err(|e| failure(e, "models", false))?;
                println!("{status}");
            }
            ["api-serve", port, provider, model] | ["api-serve", port, provider, model, _] => {
                let p: u16 = port.parse().map_err(|_| "Invalid port")?;
                let cors = args.get(4).is_none_or(|v| *v != "0" && *v != "false");
                let endpoint = Endpoint::named(provider, model).map_err(|_| "Invalid upstream")?;
                let upstream_key = credential(provider, &endpoint, piped)?.to_string();
                let api_key = env::var("MARS_API_SERVER_KEY")
                    .ok()
                    .filter(|s| !s.is_empty());
                mars_core::apiserver::serve(mars_core::apiserver::ApiServerConfig {
                    port: p,
                    upstream_provider: (*provider).to_owned(),
                    upstream_model: (*model).to_owned(),
                    upstream_key,
                    api_key,
                    cors,
                })?;
            }
            ["subagent-plan", repo, role] => {
                let goal = if framed {
                    framed_prompt(0)?.0
                } else {
                    input()?
                };
                println!(
                    "{}",
                    mars_core::subagent::build_plan(repo.as_ref(), role, &goal, 0)?
                );
            }
            ["models", "opencode", "public"] if !piped => {
                let ids =
                    Endpoint::public_opencode_ids().map_err(|e| failure(e, "models", false))?;
                println!("{}", json!(ids));
            }
            ["models", "openrouter", "public"] if !piped => {
                let ids =
                    Endpoint::public_openrouter_ids().map_err(|e| failure(e, "models", false))?;
                println!("{}", json!(ids));
            }
            ["models", provider, "details"] => {
                let endpoint =
                    Endpoint::named(provider, "catalog").map_err(|_| "Unknown provider")?;
                let key = credential(provider, &endpoint, piped)?;
                let info = endpoint
                    .model_info(&key)
                    .map_err(|e| failure(e, "models", false))?;
                println!("{}", json!(info));
            }
            ["models", provider] => {
                let endpoint =
                    Endpoint::named(provider, "catalog").map_err(|_| "Unknown provider")?;
                let key = credential(provider, &endpoint, piped)?;
                let ids = endpoint
                    .models(&key)
                    .map_err(|e| failure(e, "models", false))?;
                println!("{}", json!(ids));
            }
            ["ask", provider, model] => {
                let endpoint = Endpoint::named(provider, model)
                    .and_then(|ep| ep.with_effort(effort.as_deref()))
                    .map_err(|_| "Invalid provider or model")?
                    .with_limits(limits.clone())
                    .with_samplers(samplers.clone());
                let fallbacks = match fallback_raw.as_deref() {
                    Some(raw) => {
                        mars_core::provider::failover::parse_same_provider_fallbacks(provider, raw)
                            .map_err(|_| "Invalid fallback model list")?
                    }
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
                endpoint
                    .preflight(&effective_prompt, &images)
                    .map_err(|e| failure(e, "ask", false))?;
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
                let mut result: Result<
                    (mars_core::provider::Usage, Option<Plan>),
                    mars_core::provider::Error,
                > = Err(mars_core::provider::Error::Invalid);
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
            _ => return Err("__UNMATCHED__".into()),
        }
        Ok(())
    })();
    match res {
        Err(ref e) if e == "__UNMATCHED__" => None,
        other => Some(other),
    }
}
