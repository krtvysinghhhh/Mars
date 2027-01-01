//! Database and encrypted vault subcommand dispatch extracted from `src/main.rs`.

use crate::{agent_cancel_flag, input, now, number, storage};
use mars_core::store::vault::Key;
use serde_json::json;

pub(crate) fn run_db(
    path: &str,
    p: &str,
    op: &str,
    rest: &[&str],
    private: Option<&Key>,
    native: bool,
) -> Result<(), String> {
    let mut db = storage(path, private)?;
    let locations = || {
        db.locations(p).map(|rows| {
            json!(rows
                .into_iter()
                .map(|(name, path)| json!({"name":name,"path":path}))
                .collect::<Vec<_>>())
        })
    };
    let result = match (op, rest) {
        ("desktop-filter",[session,folder,program,relative,approval]) if private.is_some() => {
            use sha2::{Digest,Sha256};
            let stop=agent_cancel_flag(native)?;
            if !db.context_scope(p,session).unwrap_or(false)
                || !matches!(*program,"/usr/bin/head"|"/usr/bin/tail"|"/usr/bin/wc"|"/bin/cat")
                || db.policy_get(p,"execute",program).map_err(|_|"Cannot check command policy.")?.as_deref()==Some("deny")
            {return Err("This file command is blocked for the current project.".into());}
            let root=mars_core::workspace::canonical_root(folder).map_err(|_|"Choose the project folder again.")?;
            if root.to_str()!=Some(*folder){return Err("Choose a canonical project folder.".into());}
            let meta=std::fs::symlink_metadata(&root).map_err(|_|"Folder unavailable.")?;
            let (dev, ino) = mars_core::platform::fs::metadata_id(&meta);
            let args=vec![relative.to_string()];
            let (review,digest)=mars_core::exec::preview(&root,program,&args,10)?;
            let scope=json!([p,session,folder,dev,ino,digest]);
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
            .resolve_draft(p, s, (number(turn)?, number(bytes)?), op == "recover")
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
            if op == "library-change" {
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
        ("automation-tick" | "automation-wake", []) => db.automation_tick(p, now()?, op == "automation-wake"),
        ("automation-retry", [task]) => db.automation_retry(p, number(task)?, now()?).map(|id| json!(id)),
        ("automation-review", [task]) => db.automation_review(p, number(task)?, now()?).map(|text| json!(text)),
        ("automation-prompt", [id]) => db.automation_prompt(p, id).map(|text| json!(text)),
        ("automation-create" | "automation-edit", [id, name, kind, interval, due, zone, missed, retries, enabled]) => {
            let schedule = mars_core::store::agent::AutomationInput {
                p, id, name, prompt: &input()?, interval: number(interval)?, next_due: number(due)?,
                enabled: enabled.parse().map_err(|_| "Expected boolean")?,
            };
            let rule = mars_core::store::automation::Rule { kind, zone, missed, retries: number(retries)? };
            db.automation_save(&schedule, &rule, op == "automation-edit").map(|_| json!(true))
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
    Ok(())
}
