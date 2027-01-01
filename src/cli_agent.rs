//! Marsian agent subcommand dispatch extracted from `src/main.rs`.

use crate::{agent_cancel_flag, credential, framed_prompt, input, number, storage, CliCtx};
use mars_core::provider::Endpoint;
use serde_json::json;

#[allow(clippy::too_many_arguments)]
pub(crate) fn run_agent(
    ctx: &CliCtx<'_>,
    path: &str,
    p: &str,
    s: &str,
    provider: &str,
    model: &str,
    sub: &str,
    rest: &[&str],
) -> Result<(), String> {
    let private = ctx.private;
    let native = ctx.native;
    let framed = ctx.framed;
    let piped = ctx.piped;
    let effort = &ctx.effort;
    let limits = &ctx.limits;
    let samplers = &ctx.samplers;
    let (slot, rest) = match rest.split_last() {
        Some((slot, rest)) if slot.starts_with("--slot=") => (&slot[7..], rest),
        _ => ("Primary", rest),
    };
    let build = || -> Result<Endpoint, String> {
        Endpoint::named(provider, model)
            .and_then(|ep| ep.with_effort(effort.as_deref()))
            .map(|ep| {
                ep.with_limits(limits.clone())
                    .with_samplers(samplers.clone())
            })
            .map_err(|_| "Unknown destination or reasoning option".to_string())
    };
    if sub == "runs" && rest.is_empty() {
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
        if let ("resume" | "approve" | "deny", [run, ..]) = (sub, rest) {
            let db = storage(path, private)?;
            let saved = db
                .agent_get(p, s, run)
                .map_err(|_| "Agent state is unavailable.")?
                .ok_or("Agent run not found.")?;
            if saved.provider != provider || saved.model != model {
                return Err(
                    "Select the original agent provider and model before continuing.".into(),
                );
            }
        }
        let outcome: Result<mars_core::agent::Report, String> = match (sub, rest) {
            ("start" | "start-guided", [workspace, options @ ..]) if options.len() <= 1 => build()
                .and_then(|endpoint| {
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
                            guided: sub == "start-guided",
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
                mars_core::agent::advance(
                    &mut db,
                    p,
                    s,
                    run,
                    &endpoint,
                    (slot, &key),
                    agent_cancel_flag(native)?,
                )
            }),
            ("approve", [run, call_id]) | ("deny", [run, call_id]) => {
                let allow = sub == "approve";
                build().and_then(|endpoint| {
                    let key = credential(provider, &endpoint, piped)?;
                    let mut db = storage(path, private)?;
                    let cancel = agent_cancel_flag(native)?;
                    mars_core::agent::approve(
                        &mut db,
                        p,
                        s,
                        run,
                        call_id,
                        (allow, slot, &key),
                        cancel,
                    )?;
                    mars_core::agent::advance(&mut db, p, s, run, &endpoint, (slot, &key), cancel)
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
                let run = db
                    .agent_recent(p, s)
                    .map_err(|_| "Cannot load agent runs.")?
                    .into_iter()
                    .next()
                    .ok_or("No previous agent run in this session.")?
                    .0;
                mars_core::agent::report(&db, p, s, &run)
            }
            ("rollback", [run, step, call]) => {
                let db = storage(path, private)?;
                mars_core::agent::rollback(
                    &db,
                    &mars_core::store::agent::AgentScope { p, s, run },
                    number(step)?,
                    call,
                )
            }
            _ => Err("Unknown agent operation or arguments".to_string()),
        };
        let report = outcome.map_err(|message| format!("Request failed: {message}"))?;
        println!("{}", report.to_json());
    }
    Ok(())
}
