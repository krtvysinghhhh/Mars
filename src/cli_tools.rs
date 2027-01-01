//! Stateless CLI tool subcommand dispatch extracted from `src/main.rs`.

use serde_json::json;

/// Dispatch stateless local, hub, plugin, workspace, Git, LSP, memory, and daemon
/// subcommands. Returns `None` when the command belongs to stateful `chat`/`ask`/`db`/`models`.
pub fn try_dispatch(
    args: &[&str],
    input: &mut impl FnMut() -> Result<String, String>,
) -> Option<Result<(), String>> {
    let result = match args {
        #[cfg(unix)]
        ["local-catalog", folder] => mars_core::local::catalog(folder.as_ref())
            .map_err(|_| "Cannot scan this local folder".to_string())
            .map(|listing| println!("{listing}")),
        #[cfg(unix)]
        ["gguf-select", memory, files @ ..] => memory
            .parse()
            .map_err(|_| "Invalid memory".to_string())
            .and_then(|mem| {
                mars_core::local::select_variant(files, mem)
                    .map_err(|_| "Cannot select GGUF variants".to_string())
            })
            .map(|(index, plan, label)| {
                println!(
                    "{}",
                    json!({
                        "index": index,
                        "quantization": label,
                        "architecture": plan.architecture,
                        "context": plan.context,
                        "kv_bytes": plan.kv_bytes,
                        "estimate": plan.estimate
                    })
                );
            }),
        #[cfg(unix)]
        ["gguf-plan", model, memory] => memory
            .parse()
            .map_err(|_| "Invalid memory".to_string())
            .and_then(|mem| {
                mars_core::local::configuration(model.as_ref(), mem)
                    .map_err(|e| format!("Model planning failed: {:?}", e.kind()))
            })
            .map(|p| {
                println!(
                    "{}",
                    json!({
                        "architecture": p.architecture,
                        "context": p.context,
                        "kv_bytes": p.kv_bytes,
                        "estimate": p.estimate,
                        "file_type": p.file_type
                    })
                );
            }),
        #[cfg(unix)]
        ["mlx-stdin", python, folder] => {
            mars_core::local::mlx_stdin(python.as_ref(), folder.as_ref()).map_err(|_| {
                "Choose a local MLX model folder and trusted Python environment on Apple Silicon."
                    .to_string()
            })
        }
        #[cfg(unix)]
        ["gguf-stdin", binary, model, memory, backend @ ("cpu" | "metal"), size @ ..]
            if size.len() <= 1 =>
        {
            let mem = match memory.parse() {
                Ok(v) => v,
                Err(_) => return Some(Err("Invalid memory".into())),
            };
            let prompt_bytes = match size.first().map(|n| n.parse()).transpose() {
                Ok(v) => v,
                Err(_) => return Some(Err("Invalid prompt size".into())),
            };
            mars_core::local::run_stdin(
                binary.as_ref(),
                model.as_ref(),
                mem,
                *backend == "metal",
                prompt_bytes,
            )
            .map_err(|e| format!("Local inference unavailable: {:?}", e.kind()))
        }
        ["gguf", binary, model, prompt] => {
            mars_core::local::complete(binary.as_ref(), model.as_ref(), prompt.as_ref())
                .map_err(|e| e.to_string())
        }
        ["hub-search", query @ ..] => {
            mars_core::hub::search(&query.join(" ")).map(|v| println!("{v}"))
        }
        ["hub-model", repo] => mars_core::hub::detail(repo).map(|v| println!("{v}")),
        ["hub-compat", size, memory, available, ctx] => {
            let parse = |s: &&str| s.parse::<u64>().map_err(|_| "Invalid number".to_string());
            match (parse(size), parse(memory), parse(available), parse(ctx)) {
                (Ok(sz), Ok(mem), Ok(av), Ok(c)) => {
                    println!("{}", mars_core::hub::compat(sz, mem, av, c));
                    Ok(())
                }
                (Err(e), _, _, _) | (_, Err(e), _, _) | (_, _, Err(e), _) | (_, _, _, Err(e)) => {
                    Err(e)
                }
            }
        }
        ["plugin-validate"] => input()
            .and_then(|text| {
                serde_json::from_str::<serde_json::Value>(&text)
                    .map_err(|_| "Manifest is not valid JSON".to_string())
            })
            .and_then(|manifest| mars_core::plugins::validate(&manifest))
            .map(|v| println!("{v}")),
        ["plugin-test"] => input().and_then(|text| {
            let (manifest, fixture) = text
                .split_once('\n')
                .ok_or_else(|| "Missing plugin test fixture".to_string())?;
            let fixture: serde_json::Value = serde_json::from_str(fixture)
                .map_err(|_| "Fixture is not valid JSON".to_string())?;
            println!("{}", mars_core::plugins::test(manifest, &fixture)?);
            Ok(())
        }),
        ["plugin-install", root] => input()
            .and_then(|text| mars_core::plugins::install(root.as_ref(), &text))
            .map(|v| println!("{v}")),
        ["plugin-list", root] => mars_core::plugins::list(root.as_ref()).map(|v| println!("{v}")),
        ["plugin-run", root, id, tool] => input().and_then(|text| {
            let fixture: serde_json::Value =
                serde_json::from_str(&text).map_err(|_| "Input is not valid JSON".to_string())?;
            println!(
                "{}",
                mars_core::plugins::run(root.as_ref(), id, tool, &fixture)?
            );
            Ok(())
        }),
        ["plugin-set", root, id, enabled] => {
            mars_core::plugins::set_enabled(root.as_ref(), id, *enabled == "true")
                .map(|v| println!("{v}"))
        }
        ["plugin-remove", root, id] => {
            mars_core::plugins::remove(root.as_ref(), id).map(|v| println!("{v}"))
        }
        ["plugin-rollback", root, id] => {
            mars_core::plugins::rollback(root.as_ref(), id).map(|v| println!("{v}"))
        }
        ["providers"] => {
            println!("{}", mars_core::provider::provider_manifest());
            Ok(())
        }
        ["model-registry"] => {
            println!("{}", mars_core::provider::registry::bundled_summary());
            Ok(())
        }
        #[cfg(unix)]
        ["local-server-plan", kind, binary, target, memory, port, metal] => {
            let k = match mars_core::local::server::ServerKind::parse(kind) {
                Ok(v) => v,
                Err(_) => return Some(Err("Unsupported local server kind".into())),
            };
            let mem = match memory.parse() {
                Ok(v) => v,
                Err(_) => return Some(Err("Invalid memory".into())),
            };
            let p = match port.parse() {
                Ok(v) => v,
                Err(_) => return Some(Err("Invalid port".into())),
            };
            mars_core::local::server::build_plan(
                k,
                binary.as_ref(),
                target.as_ref(),
                mem,
                p,
                *metal == "1" || *metal == "true",
                300,
            )
            .map_err(|e| format!("Local server plan failed: {:?}", e.kind()))
            .map(|plan| println!("{plan}"))
        }
        ["local-server-probe", port] => port
            .parse::<u16>()
            .map_err(|_| "Invalid port".to_string())
            .map(|p| println!("{}", mars_core::local::server::probe(p))),
        ["exec-assess", mode] => {
            let pm = match mars_core::exec::guard::PermissionMode::parse(mode) {
                Some(v) => v,
                None => return Some(Err("Invalid permission mode".into())),
            };
            input().map(|cmd| println!("{}", mars_core::exec::guard::assess(&cmd, pm).to_json(pm)))
        }
        ["edit-apply", workspace, relative, replace_all] => input().and_then(|raw| {
            let req: serde_json::Value =
                serde_json::from_str(&raw).map_err(|_| "Invalid edit JSON".to_string())?;
            let old = req["old"].as_str().ok_or("Missing old text")?;
            let new = req["new"].as_str().ok_or("Missing new text")?;
            let all = *replace_all == "1" || *replace_all == "true";
            let res = mars_core::workspace::patch::apply_edit(
                workspace.as_ref(),
                relative,
                old,
                new,
                all,
            )?;
            println!("{res}");
            Ok(())
        }),
        ["patch-apply", workspace] => input()
            .and_then(|patch_text| {
                mars_core::workspace::patch::apply_patch(workspace.as_ref(), &patch_text)
            })
            .map(|res| println!("{res}")),
        ["checkpoint-capture", state_dir, workspace, label] => {
            mars_core::workspace::checkpoint::capture(state_dir.as_ref(), workspace.as_ref(), label)
                .map(|v| println!("{v}"))
        }
        ["checkpoint-list", state_dir, workspace] => {
            mars_core::workspace::checkpoint::list(state_dir.as_ref(), workspace.as_ref())
                .map(|v| println!("{v}"))
        }
        ["checkpoint-diff", state_dir, workspace, id] => {
            mars_core::workspace::checkpoint::diff(state_dir.as_ref(), workspace.as_ref(), id)
                .map(|v| println!("{v}"))
        }
        ["checkpoint-restore", state_dir, workspace, id] => {
            mars_core::workspace::checkpoint::restore(state_dir.as_ref(), workspace.as_ref(), id)
                .map(|v| println!("{v}"))
        }
        ["worktree-list", repo] => {
            mars_core::workspace::checkpoint::worktree_list(repo.as_ref()).map(|v| println!("{v}"))
        }
        ["worktree-create", repo, dest_root, branch] => {
            mars_core::workspace::checkpoint::worktree_create(
                repo.as_ref(),
                dest_root.as_ref(),
                branch,
            )
            .map(|v| println!("{v}"))
        }
        ["worktree-remove", repo, wt_path] => {
            mars_core::workspace::checkpoint::worktree_remove(repo.as_ref(), wt_path.as_ref())
                .map(|v| println!("{v}"))
        }
        ["skills-list", root] => {
            mars_core::skills::list_skills(root.as_ref()).map(|v| println!("{v}"))
        }
        ["skills-view", root, rel] => {
            mars_core::skills::view_skill(root.as_ref(), rel).map(|v| println!("{v}"))
        }
        ["skills-create", root, name, desc] => input()
            .and_then(|body| mars_core::skills::create_skill(root.as_ref(), name, desc, &body))
            .map(|v| println!("{v}")),
        ["rag-index", db_path, scope, title] => input()
            .and_then(|text| mars_core::rag::index_document(db_path.as_ref(), scope, title, &text))
            .map(|v| println!("{v}")),
        ["rag-search", db_path, scope, limit] => input()
            .and_then(|query| {
                let lim: usize = limit.parse().unwrap_or(5);
                mars_core::rag::search(db_path.as_ref(), scope, &query, lim, 0.1)
            })
            .map(|v| println!("{v}")),
        ["rag-list", db_path, scope] => {
            mars_core::rag::list(db_path.as_ref(), scope).map(|v| println!("{v}"))
        }
        ["rag-delete", db_path, scope, doc_id] => doc_id
            .parse::<i64>()
            .map_err(|_| "Expected integer".to_string())
            .and_then(|id| mars_core::rag::delete(db_path.as_ref(), scope, id))
            .map(|v| println!("{v}")),
        ["git-status", repo] => {
            mars_core::git_actions::status(repo.as_ref()).map(|v| println!("{v}"))
        }
        ["git-stage", repo, path] => {
            mars_core::git_actions::stage_file(repo.as_ref(), path).map(|v| println!("{v}"))
        }
        ["git-unstage", repo, path] => {
            mars_core::git_actions::unstage_file(repo.as_ref(), path).map(|v| println!("{v}"))
        }
        ["git-branch-create", repo, branch] => {
            mars_core::git_actions::create_branch(repo.as_ref(), branch).map(|v| println!("{v}"))
        }
        ["git-commit", repo, allow_default] => input()
            .and_then(|msg| {
                let allow = *allow_default == "1" || *allow_default == "true";
                mars_core::git_actions::commit(repo.as_ref(), &msg, allow)
            })
            .map(|v| println!("{v}")),
        ["git-push", repo] => mars_core::git_actions::push(repo.as_ref()).map(|v| println!("{v}")),
        ["git-diff", repo] => {
            mars_core::git_actions::diff(repo.as_ref(), None).map(|v| println!("{v}"))
        }
        ["git-diff", repo, file] => {
            mars_core::git_actions::diff(repo.as_ref(), Some(file)).map(|v| println!("{v}"))
        }
        ["repo-inspect", selected] => mars_core::workspace::repo::inspect_repository(selected)
            .map(|m| println!("{}", m.to_json())),
        ["lsp-servers"] => {
            println!("{}", mars_core::lsp::detect_servers());
            Ok(())
        }
        ["lsp-symbols", repo, query] => {
            mars_core::lsp::workspace_symbols(repo.as_ref(), query, 100).map(|v| println!("{v}"))
        }
        ["doctor"] => {
            println!("{}", mars_core::doctor::run(None));
            Ok(())
        }
        ["doctor", data_dir] => {
            println!("{}", mars_core::doctor::run(Some(data_dir.as_ref())));
            Ok(())
        }
        ["harness-detect"] => {
            println!("{}", mars_core::harness::detect());
            Ok(())
        }
        ["harness-plan", kind, workspace, mode] => {
            let hk = match mars_core::harness::HarnessKind::parse(kind) {
                Some(v) => v,
                None => return Some(Err("Unsupported harness".into())),
            };
            mars_core::harness::launch_plan(hk, workspace, mode).map(|v| println!("{v}"))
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
            Ok(())
        }
        ["remote-tunnel", provider, port] => port
            .parse::<u16>()
            .map_err(|_| "Invalid port".to_string())
            .and_then(|p| mars_core::remote::tunnel_plan(provider, p))
            .map(|v| println!("{v}")),
        ["gateway-manifest"] => {
            println!("{}", mars_core::gateway::manifest());
            Ok(())
        }
        ["gateway-envelope", target] => input()
            .and_then(|body| {
                let (plat, chat_id) = mars_core::gateway::parse_delivery_target(target)?;
                mars_core::gateway::outbound_envelope(plat, &chat_id, &body)
            })
            .map(|v| println!("{v}")),
        ["memory-snapshot", root] => {
            println!(
                "{}",
                mars_core::memory_files::load_frozen_snapshot(root.as_ref())
            );
            Ok(())
        }
        ["memory-save", root, kind] => input()
            .and_then(|body| mars_core::memory_files::save_memory_file(root.as_ref(), kind, &body))
            .map(|v| println!("{v}")),
        ["skills-curate", root] => {
            mars_core::memory_files::curate_skills(root.as_ref(), 14, 30).map(|v| println!("{v}"))
        }
        ["review-prompt"] => input().map(|excerpt| {
            println!(
                "{}",
                json!({"prompt": mars_core::memory_files::build_review_prompt(&excerpt)})
            );
        }),
        ["web-fetch", url] => mars_core::web_tools::web_fetch(url).map(|v| println!("{v}")),
        ["web-backends"] => {
            println!("{}", mars_core::web_tools::search_backends());
            Ok(())
        }
        ["oauth-providers"] => {
            println!("{}", mars_core::provider::oauth::oauth_providers());
            Ok(())
        }
        ["mcp-serve", workspace] | ["mcp-serve", workspace, "--allow-write"] => {
            let allow_write = args.get(2) == Some(&"--allow-write");
            mars_core::mcp::server::serve_stdio(workspace.as_ref(), allow_write)
        }
        ["codemode", workspace] => input()
            .and_then(|script| mars_core::codemode::run_python(workspace.as_ref(), &script))
            .map(|v| println!("{v}")),
        ["remote-serve", port, code] => port
            .parse::<u16>()
            .map_err(|_| "Invalid port".to_string())
            .and_then(|p| mars_core::remote_daemon::serve(p, code)),
        ["gateway-send", target] => input().and_then(|raw| {
            let req: serde_json::Value = serde_json::from_str(&raw)
                .map_err(|_| "Expected JSON {token, message}".to_string())?;
            let token = req["token"].as_str().ok_or("Missing token")?;
            let msg = req["message"].as_str().ok_or("Missing message")?;
            println!(
                "{}",
                mars_core::gateway_daemon::send_message(target, token, msg)?
            );
            Ok(())
        }),
        ["host-negotiate", version] => version
            .parse::<u32>()
            .map_err(|_| "Invalid protocol version".to_string())
            .and_then(mars_core::host::negotiate_version)
            .map(|v| println!("{v}")),
        ["remote-pair-link", host_url, code, ttl] => ttl
            .parse::<u64>()
            .map_err(|_| "Invalid TTL".to_string())
            .and_then(|t| {
                let now = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                mars_core::remote::expiring_pair_link(host_url, code, t, now)
            })
            .map(|v| println!("{v}")),
        ["multi-repo-inspect", repos @ ..] => {
            let paths: Vec<std::path::PathBuf> =
                repos.iter().map(std::path::PathBuf::from).collect();
            println!(
                "{}",
                mars_core::workspace::multiproject::inspect_multi_repo(&paths)
            );
            Ok(())
        }
        ["safe-ff", repo, target_ref] => {
            mars_core::workspace::multiproject::safe_fast_forward(repo.as_ref(), target_ref)
                .map(|v| println!("{v}"))
        }
        ["worktree-cleanup-preview", repo] => {
            mars_core::workspace::multiproject::preview_worktree_cleanup(repo.as_ref(), &[])
                .map(|v| println!("{v}"))
        }
        ["code-workspace-parse", file] => {
            mars_core::workspace::multiproject::parse_code_workspace(file.as_ref())
                .map(|v| println!("{v}"))
        }
        ["dev-servers"] => {
            println!("{}", mars_core::devices::discover_dev_servers());
            Ok(())
        }
        ["visual-validate", kind] => input()
            .and_then(|src| mars_core::devices::validate_visual_sandbox(kind, &src))
            .map(|v| println!("{v}")),
        ["theme-import"] => input()
            .and_then(|raw| mars_core::settings_policy::import_theme_json(&raw))
            .map(|v| println!("{v}")),
        _ => return None,
    };
    Some(result)
}
