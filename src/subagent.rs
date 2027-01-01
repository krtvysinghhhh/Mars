//! Bounded DAG subagent execution engine and task coordinator for Marsian.
//!
//! Enforces strict workspace containment, role-based tool permission scopes
//! (`research`, `review`, `plan`, `build`), parent-child task relationships,
//! dependency ordering, cooperative cancellation, worker panic containment,
//! and an 8 GB Apple Silicon-friendly concurrency ceiling (max 4 concurrent workers).

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;

pub const MAX_CONCURRENT_SUBAGENTS: usize = 4;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SubagentRole {
    Research,
    Review,
    Plan,
    Build,
}

impl SubagentRole {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "research" => Ok(Self::Research),
            "review" => Ok(Self::Review),
            "plan" => Ok(Self::Plan),
            "build" => Ok(Self::Build),
            _ => Err("Unknown subagent role. Choose research, review, plan, or build.".into()),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Research => "research",
            Self::Review => "review",
            Self::Plan => "plan",
            Self::Build => "build",
        }
    }

    pub fn allows_writes(self) -> bool {
        matches!(self, Self::Build)
    }

    pub fn allowed_tools(self) -> &'static [&'static str] {
        match self {
            Self::Research | Self::Review => &[
                "read_file",
                "search_text",
                "list_dir",
                "git_status",
                "git_diff",
                "lsp_symbols",
            ],
            Self::Plan => &["read_file", "search_text", "list_dir", "lsp_symbols"],
            Self::Build => &[
                "read_file",
                "search_text",
                "list_dir",
                "edit_file",
                "run_command",
                "git_status",
                "git_diff",
                "lsp_symbols",
            ],
        }
    }

    /// Strict runtime permission gate: subagents can never silently expand tool scope.
    pub fn can_invoke_tool(self, tool: &str) -> bool {
        self.allowed_tools().contains(&tool)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TaskState {
    Pending,
    Running,
    Completed,
    Failed,
    Cancelled,
}

impl TaskState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Running => "running",
            Self::Completed => "completed",
            Self::Failed => "failed",
            Self::Cancelled => "cancelled",
        }
    }
}

#[derive(Clone, Debug)]
pub struct SubagentTask {
    pub id: String,
    pub parent_id: Option<String>,
    pub role: SubagentRole,
    pub workspace: PathBuf,
    pub goal: String,
    pub depends_on: Vec<String>,
}

#[derive(Clone, Debug)]
pub struct TaskResult {
    pub id: String,
    pub parent_id: Option<String>,
    pub role: SubagentRole,
    pub state: TaskState,
    pub output: String,
    pub error: Option<String>,
    pub elapsed_ms: u128,
}

/// Bounded concurrent DAG executor for independent and dependent subagent tasks.
pub struct SubagentEngine {
    max_concurrent: usize,
    cancel: Arc<AtomicBool>,
}

impl SubagentEngine {
    pub fn new(max_concurrent: usize, cancel: Arc<AtomicBool>) -> Self {
        Self {
            max_concurrent: max_concurrent.clamp(1, MAX_CONCURRENT_SUBAGENTS),
            cancel,
        }
    }

    /// Validate uniqueness, workspace containment, and DAG acyclicity before running.
    pub fn validate_graph(tasks: &[SubagentTask]) -> Result<(), String> {
        if tasks.is_empty() || tasks.len() > 32 {
            return Err("Subagent batch must contain 1–32 tasks.".into());
        }
        let mut by_id: HashMap<&str, &SubagentTask> = HashMap::new();
        for t in tasks {
            if t.id.is_empty() || t.goal.trim().is_empty() {
                return Err("Every subagent task requires a non-empty id and goal.".into());
            }
            if by_id.insert(t.id.as_str(), t).is_some() {
                return Err(format!("Duplicate subagent task id: {}", t.id));
            }
            let ws_str = t.workspace.to_str().ok_or("Invalid workspace path.")?;
            canonical_root(ws_str).map_err(|_| "Invalid workspace directory.".to_string())?;
        }
        for t in tasks {
            for dep in &t.depends_on {
                if !by_id.contains_key(dep.as_str()) {
                    return Err(format!("Task {} depends on unknown task {dep}.", t.id));
                }
            }
        }
        // Kahn's topological cycle check.
        let mut indegree: HashMap<&str, usize> = tasks
            .iter()
            .map(|t| (t.id.as_str(), t.depends_on.len()))
            .collect();
        let mut dependents: HashMap<&str, Vec<&str>> = HashMap::new();
        for t in tasks {
            for dep in &t.depends_on {
                dependents
                    .entry(dep.as_str())
                    .or_default()
                    .push(t.id.as_str());
            }
        }
        let mut ready: Vec<&str> = indegree
            .iter()
            .filter_map(|(&id, &deg)| (deg == 0).then_some(id))
            .collect();
        let mut visited = 0usize;
        while let Some(id) = ready.pop() {
            visited += 1;
            if let Some(children) = dependents.get(id) {
                for &child in children {
                    if let Some(deg) = indegree.get_mut(child) {
                        *deg -= 1;
                        if *deg == 0 {
                            ready.push(child);
                        }
                    }
                }
            }
        }
        if visited != tasks.len() {
            return Err("Subagent dependency graph contains a cycle.".into());
        }
        Ok(())
    }

    /// Execute the task DAG with bounded parallelism, complete result accounting
    /// (`completed + failed + cancelled == total`), panic containment, and
    /// cooperative cancellation.
    pub fn execute<F>(&self, tasks: &[SubagentTask], runner: F) -> Result<Value, String>
    where
        F: Fn(&SubagentTask, &BTreeMap<String, String>, &AtomicBool) -> Result<String, String>
            + Sync,
    {
        Self::validate_graph(tasks)?;
        let started_all = Instant::now();
        let mut results: HashMap<String, TaskResult> = HashMap::with_capacity(tasks.len());
        let mut remaining: Vec<SubagentTask> = tasks.to_vec();

        while !remaining.is_empty() {
            if self.cancel.load(Ordering::Acquire) {
                for task in remaining.drain(..) {
                    results.entry(task.id.clone()).or_insert(TaskResult {
                        id: task.id,
                        parent_id: task.parent_id,
                        role: task.role,
                        state: TaskState::Cancelled,
                        output: String::new(),
                        error: Some("Cancelled by caller.".into()),
                        elapsed_ms: 0,
                    });
                }
                break;
            }

            let mut ready_batch = Vec::new();
            let mut deferred = Vec::new();
            let mut propagated = 0usize;

            for task in remaining.drain(..) {
                let mut dep_failed = false;
                let mut all_ready = true;
                for dep in &task.depends_on {
                    match results.get(dep) {
                        Some(r) if r.state == TaskState::Completed => {}
                        Some(_) => {
                            dep_failed = true;
                            break;
                        }
                        None => {
                            all_ready = false;
                        }
                    }
                }
                if dep_failed {
                    propagated += 1;
                    results.insert(
                        task.id.clone(),
                        TaskResult {
                            id: task.id,
                            parent_id: task.parent_id,
                            role: task.role,
                            state: TaskState::Cancelled,
                            output: String::new(),
                            error: Some("Skipped because an upstream dependency failed.".into()),
                            elapsed_ms: 0,
                        },
                    );
                } else if all_ready && ready_batch.len() < self.max_concurrent {
                    ready_batch.push(task);
                } else {
                    deferred.push(task);
                }
            }

            if ready_batch.is_empty() {
                if propagated > 0 {
                    remaining = deferred;
                    continue;
                }
                // Defensive no-progress guard: every remaining task gets a terminal failure.
                for task in deferred {
                    results.entry(task.id.clone()).or_insert(TaskResult {
                        id: task.id,
                        parent_id: task.parent_id,
                        role: task.role,
                        state: TaskState::Failed,
                        output: String::new(),
                        error: Some("Scheduler made no progress on remaining dependencies.".into()),
                        elapsed_ms: 0,
                    });
                }
                break;
            }

            let completed_outputs: BTreeMap<String, String> = results
                .iter()
                .filter(|(_, r)| r.state == TaskState::Completed)
                .map(|(k, r)| (k.clone(), r.output.clone()))
                .collect();

            let mut wave_results: Vec<TaskResult> = Vec::with_capacity(ready_batch.len());
            std::thread::scope(|s| {
                let mut handles = Vec::with_capacity(ready_batch.len());
                for task in &ready_batch {
                    let cancel = Arc::clone(&self.cancel);
                    let dep_ctx: BTreeMap<String, String> = task
                        .depends_on
                        .iter()
                        .filter_map(|d| completed_outputs.get(d).map(|v| (d.clone(), v.clone())))
                        .collect();
                    let runner_ref = &runner;
                    handles.push((
                        task.clone(),
                        s.spawn(move || {
                            let t0 = Instant::now();
                            let outcome = catch_unwind(AssertUnwindSafe(|| {
                                runner_ref(task, &dep_ctx, &cancel)
                            }));
                            match outcome {
                                Ok(Ok(out)) => TaskResult {
                                    id: task.id.clone(),
                                    parent_id: task.parent_id.clone(),
                                    role: task.role,
                                    state: if cancel.load(Ordering::Acquire) {
                                        TaskState::Cancelled
                                    } else {
                                        TaskState::Completed
                                    },
                                    output: out,
                                    error: None,
                                    elapsed_ms: t0.elapsed().as_millis(),
                                },
                                Ok(Err(err)) => TaskResult {
                                    id: task.id.clone(),
                                    parent_id: task.parent_id.clone(),
                                    role: task.role,
                                    state: TaskState::Failed,
                                    output: String::new(),
                                    error: Some(err),
                                    elapsed_ms: t0.elapsed().as_millis(),
                                },
                                Err(_) => TaskResult {
                                    id: task.id.clone(),
                                    parent_id: task.parent_id.clone(),
                                    role: task.role,
                                    state: TaskState::Failed,
                                    output: String::new(),
                                    error: Some("Subagent worker panicked.".into()),
                                    elapsed_ms: t0.elapsed().as_millis(),
                                },
                            }
                        }),
                    ));
                }
                for (task, handle) in handles {
                    match handle.join() {
                        Ok(res) => wave_results.push(res),
                        Err(_) => wave_results.push(TaskResult {
                            id: task.id,
                            parent_id: task.parent_id,
                            role: task.role,
                            state: TaskState::Failed,
                            output: String::new(),
                            error: Some("Subagent worker thread terminated unexpectedly.".into()),
                            elapsed_ms: 0,
                        }),
                    }
                }
            });

            for res in wave_results {
                results.insert(res.id.clone(), res);
            }
            remaining = deferred;
        }

        let mut completed = 0usize;
        let mut failed = 0usize;
        let mut cancelled = 0usize;
        let mut ordered = Vec::with_capacity(tasks.len());
        for t in tasks {
            if let Some(r) = results.get(&t.id) {
                match r.state {
                    TaskState::Completed => completed += 1,
                    TaskState::Failed => failed += 1,
                    TaskState::Cancelled => cancelled += 1,
                    _ => {}
                }
                ordered.push(json!({
                    "id": r.id,
                    "parent_id": r.parent_id,
                    "role": r.role.as_str(),
                    "state": r.state.as_str(),
                    "output": r.output,
                    "error": r.error,
                    "elapsed_ms": r.elapsed_ms,
                }));
            }
        }
        Ok(json!({
            "summary": {
                "total": tasks.len(),
                "completed": completed,
                "failed": failed,
                "cancelled": cancelled,
                "elapsed_ms": started_all.elapsed().as_millis(),
                "max_concurrent": self.max_concurrent,
            },
            "tasks": ordered,
        }))
    }
}

/// Build a validated, workspace-contained single subagent execution plan.
pub fn build_plan(
    workspace: &Path,
    role_raw: &str,
    goal: &str,
    active_workers: usize,
) -> Result<Value, String> {
    if active_workers >= MAX_CONCURRENT_SUBAGENTS {
        return Err(format!(
            "Concurrency limit reached ({MAX_CONCURRENT_SUBAGENTS} active subagents)."
        ));
    }
    let role = SubagentRole::parse(role_raw)?;
    let trimmed_goal = goal.trim();
    if trimmed_goal.is_empty() || trimmed_goal.len() > 4000 || trimmed_goal.contains('\0') {
        return Err("Subagent goal must be 1–4000 bytes.".into());
    }
    let ws_str = workspace.to_str().ok_or("Invalid workspace path.")?;
    let root = canonical_root(ws_str).map_err(|_| "Invalid workspace directory.".to_string())?;
    let id = format!(
        "sub-{}-{}",
        role.as_str(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis())
            .unwrap_or(0)
    );
    Ok(json!({
        "id": id,
        "role": role.as_str(),
        "workspace": root,
        "goal": trimmed_goal,
        "read_only": !role.allows_writes(),
        "requires_approval_for_writes": role.allows_writes(),
        "allowed_tools": role.allowed_tools(),
        "max_concurrent": MAX_CONCURRENT_SUBAGENTS,
        "timeout_secs": 300,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;

    fn make_task(dir: &Path, id: &str, deps: &[&str]) -> SubagentTask {
        SubagentTask {
            id: id.into(),
            parent_id: deps.first().map(|s| (*s).to_owned()),
            role: SubagentRole::Research,
            workspace: dir.to_path_buf(),
            goal: format!("Task {id}"),
            depends_on: deps.iter().map(|s| (*s).to_owned()).collect(),
        }
    }

    fn assert_complete_accounting(out: &Value, expected_total: usize) {
        let s = &out["summary"];
        let total = s["total"].as_u64().unwrap() as usize;
        let completed = s["completed"].as_u64().unwrap() as usize;
        let failed = s["failed"].as_u64().unwrap() as usize;
        let cancelled = s["cancelled"].as_u64().unwrap() as usize;
        assert_eq!(total, expected_total);
        assert_eq!(completed + failed + cancelled, total);
        assert_eq!(out["tasks"].as_array().unwrap().len(), expected_total);
    }

    #[test]
    fn subagent_plan_enforces_roles_and_concurrency_ceiling() {
        let dir = std::env::temp_dir().join(format!("mars-subagent-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();

        let research = build_plan(&dir, "research", "Find all Keychain call sites", 0).unwrap();
        assert_eq!(research["role"], "research");
        assert_eq!(research["read_only"], true);
        assert!(!SubagentRole::Research.can_invoke_tool("edit_file"));
        assert!(!SubagentRole::Plan.can_invoke_tool("run_command"));
        assert!(SubagentRole::Build.can_invoke_tool("edit_file"));

        let err = build_plan(
            &dir,
            "research",
            "Too many workers",
            MAX_CONCURRENT_SUBAGENTS,
        )
        .unwrap_err();
        assert!(err.contains("Concurrency limit"));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn dag_preserves_siblings_propagates_multi_level_failures_and_catches_panics() {
        let dir = std::env::temp_dir().join(format!("mars-subdag-full-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();

        // Failed root (a) -> child (b) -> grandchild (c), while independent siblings (x, y) MUST still run!
        let tasks = vec![
            make_task(&dir, "a", &[]),
            make_task(&dir, "b", &["a"]),
            make_task(&dir, "c", &["b"]),
            make_task(&dir, "x", &[]),
            make_task(&dir, "y", &["x"]),
        ];
        let engine = SubagentEngine::new(2, Arc::new(AtomicBool::new(false)));
        let out = engine
            .execute(&tasks, |task, deps, _| match task.id.as_str() {
                "a" => Err("root failed".into()),
                "x" => Ok("x-ok".into()),
                "y" => Ok(format!("y-saw-{}", deps["x"])),
                _ => Ok("unexpected".into()),
            })
            .unwrap();
        assert_complete_accounting(&out, 5);
        assert_eq!(out["summary"]["completed"], 2);
        assert_eq!(out["summary"]["failed"], 1);
        assert_eq!(out["summary"]["cancelled"], 2);
        assert_eq!(out["tasks"][1]["state"], "cancelled");
        assert_eq!(out["tasks"][2]["state"], "cancelled");
        assert_eq!(out["tasks"][4]["output"], "y-saw-x-ok");

        // Worker panic becomes structured Failed and propagates to downstream dependent.
        let panic_tasks = vec![
            make_task(&dir, "boom", &[]),
            make_task(&dir, "after_boom", &["boom"]),
            make_task(&dir, "healthy", &[]),
        ];
        let panic_out = engine
            .execute(&panic_tasks, |task, _, _| {
                if task.id == "boom" {
                    panic!("simulated worker crash");
                }
                Ok("fine".into())
            })
            .unwrap();
        assert_complete_accounting(&panic_out, 3);
        assert_eq!(panic_out["summary"]["failed"], 1);
        assert_eq!(panic_out["summary"]["cancelled"], 1);
        assert_eq!(panic_out["summary"]["completed"], 1);
        assert_eq!(panic_out["tasks"][0]["error"], "Subagent worker panicked.");

        // Pre-cancelled engine cancels every task cleanly without executing runner.
        let ran = AtomicUsize::new(0);
        let cancelled_engine = SubagentEngine::new(4, Arc::new(AtomicBool::new(true)));
        let cancel_out = cancelled_engine
            .execute(&tasks, |_, _, _| {
                ran.fetch_add(1, Ordering::Relaxed);
                Ok("never".into())
            })
            .unwrap();
        assert_complete_accounting(&cancel_out, 5);
        assert_eq!(cancel_out["summary"]["cancelled"], 5);
        assert_eq!(ran.load(Ordering::Relaxed), 0);

        // Graph validation catches empty, duplicate, unknown dep, and cyclic graphs.
        assert!(SubagentEngine::validate_graph(&[]).is_err());
        assert!(SubagentEngine::validate_graph(&[
            make_task(&dir, "dup", &[]),
            make_task(&dir, "dup", &[]),
        ])
        .is_err());
        assert!(SubagentEngine::validate_graph(&[make_task(&dir, "u", &["missing"])]).is_err());
        assert!(SubagentEngine::validate_graph(&[
            make_task(&dir, "c1", &["c2"]),
            make_task(&dir, "c2", &["c1"]),
        ])
        .unwrap_err()
        .contains("cycle"));

        let _ = std::fs::remove_dir_all(dir);
    }
}
