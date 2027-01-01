//! Immutable user choices and a durable reservation for each model turn.
//! The credential itself never leaves the provider request path.
use super::*;
use sha2::{Digest, Sha256};

pub(super) struct Guard {
    pub steps: i64,
    pub calls: i64,
    pub read_only: bool,
    pub review_reads: bool,
    value: Value,
}

fn identity(root: &Path) -> Result<Value, String> {
    let meta = std::fs::symlink_metadata(root).map_err(|_| "Workspace unavailable.")?;
    if !meta.is_dir() || meta.is_symlink() {
        return Err("Workspace changed.".into());
    }
    let (dev, ino) = crate::platform::fs::metadata_id(&meta);
    Ok(json!([dev, ino]))
}

fn binding(run: &str, slot: &str, key: &str) -> String {
    let mut digest = Sha256::new();
    for field in ["mars-agent-v1", run, slot, key] {
        digest.update((field.len() as u64).to_be_bytes());
        digest.update(field);
    }
    crate::policy::hex(&digest.finalize())
}

impl Guard {
    fn from_value(value: Value) -> Result<Self, String> {
        let steps = value["steps"]
            .as_i64()
            .filter(|n| (1..=MAX_STEPS).contains(n))
            .ok_or("Invalid agent step budget.")?;
        let calls = value["calls"]
            .as_i64()
            .filter(|n| (1..=MAX_RUN_CALLS).contains(n))
            .ok_or("Invalid agent call budget.")?;
        Ok(Self {
            steps,
            calls,
            read_only: value["readOnly"]
                .as_bool()
                .ok_or("Invalid read-only selection.")?,
            review_reads: value["reviewReads"]
                .as_bool()
                .ok_or("Invalid read policy.")?,
            value,
        })
    }

    pub fn create(
        id: &str,
        root: &Path,
        options: Option<&str>,
        slot: &str,
        key: &str,
        local: bool,
    ) -> Result<String, String> {
        if !matches!(slot, "Primary" | "Other" | "Work") || local != key.is_empty() {
            return Err("Invalid agent account.".into());
        }
        let mut value = match options {
            Some(raw) if raw.len() <= 512 => {
                serde_json::from_str(raw).map_err(|_| "Invalid agent settings.")?
            }
            Some(_) => return Err("Agent settings exceed the limit.".into()),
            // Prior local clients explicitly choose a workspace at start.
            None => {
                json!({"steps":MAX_STEPS,"calls":MAX_RUN_CALLS,"readOnly":false,"reviewReads":!local})
            }
        };
        keys(&value, &["steps", "calls", "readOnly", "reviewReads"])?;
        let _ = Self::from_value(value.clone())?;
        if !local {
            value["reviewReads"] = true.into();
        }
        value["workspace"] = identity(root)?;
        value["binding"] = binding(id, slot, key).into();
        value["reserved"] = 0.into();
        Ok(value.to_string())
    }

    pub fn load(run: &AgentRun, root: &Path) -> Result<Self, String> {
        let value: Value = serde_json::from_str(&run.guard)
            .map_err(|_| "Legacy run lacks an account binding. Cancel and start again.")?;
        if value["workspace"] != identity(root)? {
            return Err(
                "The authorized workspace was replaced. Cancel and choose the folder again.".into(),
            );
        }
        Self::from_value(value)
    }

    pub fn verify(&self, run: &AgentRun, slot: &str, key: &str) -> Result<(), String> {
        if self.value["binding"] != binding(&run.id, slot, key) {
            return Err("Select the original account and credential or cancel this run.".into());
        }
        Ok(())
    }

    pub fn permits(&self, name: &str) -> bool {
        match tools::permission(name) {
            Some(Permission::Read) => true,
            Some(Permission::Delegate) => !self.review_reads,
            Some(Permission::Write | Permission::Execute | Permission::External) => !self.read_only,
            None => false,
        }
    }

    pub fn reserve(
        mut self,
        store: &Store,
        scope: &AgentScope<'_>,
        run: &AgentRun,
    ) -> Result<(), String> {
        if self.value["reserved"].as_i64() == Some(run.step) && run.step < self.steps {
            self.value["reserved"] = (run.step + 1).into();
            if store
                .agent_reserve(scope, run, &self.value.to_string())
                .map_err(db)?
            {
                return Ok(());
            }
        }
        Err("Agent step is active or was interrupted. Check its state before cancelling. No automatic retry.".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn create_run(store: &Store, root: &Path, options: Option<&str>) -> AgentRun {
        let guard = Guard::create("r", root, options, "Work", "sample", false).unwrap();
        let limits = Limits {
            tools: Some(true),
            ..Limits::default()
        };
        store.agent_ensure_session("p", "s").unwrap();
        store
            .agent_start_guarded(
                &NewAgentRun {
                    p: "p",
                    s: "s",
                    id: "r",
                    workspace: root.to_str().unwrap(),
                    provider: "route",
                    model: "m",
                    prompt: "hello",
                    limits: &limits.to_json(),
                    turn: 0,
                },
                "",
                &guard,
            )
            .unwrap();
        store.agent_get("p", "s", "r").unwrap().unwrap()
    }
    #[test]
    fn read_needs_user_approval_bound_to_the_same_account_and_folder() {
        let root = std::env::temp_dir().join(new_run_id());
        fs::create_dir(&root).unwrap();
        let root = crate::workspace::canonical_root(root.to_str().unwrap()).unwrap();
        let mut store = Store::open(":memory:").unwrap();
        let contract = r#"{"steps":2,"calls":1,"readOnly":true,"reviewReads":false}"#;
        let run = create_run(&store, &root, Some(contract));
        let access = Guard::load(&run, &root).unwrap();
        assert!(access.review_reads && access.permits("read_file"));
        for name in [
            "write_file",
            "run_command",
            "delegate",
            "mcp__server__write",
            "nonsense",
        ] {
            assert!(!access.permits(name));
        }
        let scope = scope("p", "s", "r");
        access.reserve(&store, &scope, &run).unwrap();
        assert!(Guard::load(&run, &root)
            .unwrap()
            .reserve(&store, &scope, &run)
            .is_err());
        let newer = load(&store, "p", "s", "r").unwrap();
        assert!(Guard::load(&newer, &root)
            .unwrap()
            .reserve(&store, &scope, &newer)
            .is_err());
        let calls = [ToolCall {
            id: "a".into(),
            name: "read_file".into(),
            arguments: json!({"path":"note.txt"}).to_string(),
        }];
        fs::write(root.join("note.txt"), "sample data").unwrap();
        assert!(store
            .agent_record_assistant(&scope, 1, "", &calls_json(&calls), &calls)
            .unwrap());
        let cancel = AtomicBool::new(false);
        let run = load(&store, "p", "s", "r").unwrap();
        let model = children::Model {
            endpoint: &Endpoint::named("local", "m").unwrap(),
            key: "sample",
            cancel: &cancel,
        };
        assert!(settle(&mut store, "p", "s", &run, &root, &model).unwrap() == Settled::Pending);
        let pending = store.agent_pending(&scope).unwrap();
        assert!(pending[0].result.is_empty());
        assert!(!pending[0].diff.contains("sample data"));
        for (slot, key) in [("Work", "changed"), ("Primary", "sample")] {
            assert!(approve(&mut store, "p", "s", "r", "a", (true, slot, key), &cancel).is_err());
        }
        let renamed = root.with_extension("old");
        fs::rename(&root, &renamed).unwrap();
        fs::create_dir(&root).unwrap();
        assert!(approve(
            &mut store,
            "p",
            "s",
            "r",
            "a",
            (true, "Work", "sample"),
            &cancel
        )
        .is_err());
        fs::remove_dir(&root).unwrap();
        fs::rename(renamed, &root).unwrap();
        let report = approve(
            &mut store,
            "p",
            "s",
            "r",
            "a",
            (true, "Work", "sample"),
            &cancel,
        )
        .unwrap();
        assert!(report.pending.is_empty());
        assert_eq!(
            store.agent_calls(&scope, 1).unwrap()[0].result,
            "sample data"
        );
        assert!(approve(
            &mut store,
            "p",
            "s",
            "r",
            "a",
            (true, "Work", "sample"),
            &cancel
        )
        .is_err());
        fs::remove_dir_all(root).unwrap();
    }
    #[test]
    fn settings_are_bounded_and_sessions_cannot_cross_projects() {
        let root = std::env::temp_dir().canonicalize().unwrap();
        for options in [
            r#"{"steps":0,"calls":1,"readOnly":true,"reviewReads":false}"#,
            r#"{"steps":12,"calls":33,"readOnly":true,"reviewReads":false}"#,
            r#"{"steps":2,"calls":1,"readOnly":true,"reviewReads":true,"more":true}"#,
        ] {
            assert!(Guard::create("r", &root, Some(options), "Primary", "", true).is_err());
        }
        let store = Store::open(":memory:").unwrap();
        let _ = create_run(&store, &root, None);
        store.agent_ensure_session("other", "other").unwrap();
        assert!(store
            .agent_start(&NewAgentRun {
                p: "other",
                s: "s",
                id: "cross",
                workspace: root.to_str().unwrap(),
                provider: "route",
                model: "m",
                prompt: "hello",
                limits: "{}",
                turn: 0
            })
            .is_err());
    }
}
