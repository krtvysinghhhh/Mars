//! Bounded DAG subagent execution engine and task coordinator for Marsian.
//!
//! Enforces strict workspace containment, role-based tool permission scopes
//! (`research`, `review`, `plan`, `build`), parent-child task relationships,
//! dependency ordering, cooperative cancellation, and an 8 GB Apple Silicon-friendly
//! concurrency ceiling (max 4 concurrent workers).

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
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

    /// Execute the task DAG with bounded parallelism, dependency propagation,
    /// cooperative cancellation, and aggregated structured results.
    pub fn execute<F>(&self, tasks: &[SubagentTask], runner: F) -> Result<Value, String>
    where
        F: Fn(&SubagentTask, &BTreeMap<String, String>, &AtomicBool) -> Result<String, String>
            + Sync,
    {
        Self::validate_graph(tasks)?;
        let started_all = Instant::now();
        let results: Mutex<HashMap<String, TaskResult>> = Mutex::new(HashMap::new());
        let mut remaining: Vec<SubagentTask> = tasks.to_vec();

        while !remaining.is_empty() {
            let mut ready_batch = Vec::new();
            let mut deferred = Vec::new();
            {
                let done = results.lock().unwrap();
                for task in remaining {
                    if self.cancel.load(Ordering::Acquire) {
                        deferred.push(task);
                        continue;
                    }
                    let mut dep_failed = false;
                    let mut all_ready = true;
                    for dep in &task.depends_on {
                        match done.get(dep) {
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
                        drop(done);
                        results.lock().unwrap().insert(
                            task.id.clone(),
                            TaskResult {
                                id: task.id,
                                parent_id: task.parent_id,
                                role: task.role,
                                state: TaskState::Cancelled,
                                output: String::new(),
                                error: Some(
                                    "Skipped because an upstream dependency failed.".into(),
                                ),
                                elapsed_ms: 0,
                            },
                        );
                        // Re-acquire lock on next loop iteration.
                        deferred.append(&mut ready_batch);
                        break;
                    } else if all_ready && ready_batch.len() < self.max_concurrent {
                        ready_batch.push(task);
                    } else {
                        deferred.push(task);
                    }
                }
            }

            if self.cancel.load(Ordering::Acquire) {
                let mut done = results.lock().unwrap();
                for task in ready_batch.into_iter().chain(deferred) {
                    done.entry(task.id.clone()).or_insert(TaskResult {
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

            if ready_batch.is_empty() {
                // Only happens if we broke early after marking a dep_failed task; continue loop.
                let done_ids: HashSet<String> = results.lock().unwrap().keys().cloned().collect();
                remaining = deferred
                    .into_iter()
                    .filter(|t| !done_ids.contains(&t.id))
                    .collect();
                continue;
            }

            // Snapshot completed dependency outputs for this wave (context isolation).
            let completed_outputs: BTreeMap<String, String> = {
                let done = results.lock().unwrap();
                done.iter()
                    .filter(|(_, r)| r.state == TaskState::Completed)
                    .map(|(k, r)| (k.clone(), r.output.clone()))
                    .collect()
            };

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
                    handles.push(s.spawn(move || {
                        let t0 = Instant::now();
                        match runner_ref(task, &dep_ctx, &cancel) {
                            Ok(out) => TaskResult {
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
                            Err(err) => TaskResult {
                                id: task.id.clone(),
                                parent_id: task.parent_id.clone(),
                                role: task.role,
                                state: TaskState::Failed,
                                output: String::new(),
                                error: Some(err),
                                elapsed_ms: t0.elapsed().as_millis(),
                            },
                        }
                    }));
                }
                for h in handles {
                    if let Ok(res) = h.join() {
                        results.lock().unwrap().insert(res.id.clone(), res);
                    }
                }
            });

            let done_ids: HashSet<String> = results.lock().unwrap().keys().cloned().collect();
            remaining = deferred
                .into_iter()
                .filter(|t| !done_ids.contains(&t.id))
                .collect();
        }

        let done = results.lock().unwrap();
        let mut completed = 0usize;
        let mut failed = 0usize;
        let mut cancelled = 0usize;
        let mut ordered = Vec::with_capacity(tasks.len());
        for t in tasks {
            if let Some(r) = done.get(&t.id) {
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
    fn dag_engine_executes_parallel_dependencies_and_propagates_failures() {
        let dir = std::env::temp_dir().join(format!("mars-subdag-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();

        let tasks = vec![
            SubagentTask {
                id: "r1".into(),
                parent_id: None,
                role: SubagentRole::Research,
                workspace: dir.clone(),
                goal: "Scan providers".into(),
                depends_on: vec![],
            },
            SubagentTask {
                id: "r2".into(),
                parent_id: None,
                role: SubagentRole::Review,
                workspace: dir.clone(),
                goal: "Audit keychain".into(),
                depends_on: vec![],
            },
            SubagentTask {
                id: "b1".into(),
                parent_id: Some("r1".into()),
                role: SubagentRole::Build,
                workspace: dir.clone(),
                goal: "Synthesize fix".into(),
                depends_on: vec!["r1".into(), "r2".into()],
            },
        ];

        let engine = SubagentEngine::new(4, Arc::new(AtomicBool::new(false)));
        let out = engine
            .execute(&tasks, |task, deps, _| {
                if task.id == "b1" {
                    assert_eq!(deps.len(), 2);
                    Ok(format!("merged: {} + {}", deps["r1"], deps["r2"]))
                } else {
                    Ok(format!("done:{}", task.id))
                }
            })
            .unwrap();
        assert_eq!(out["summary"]["completed"], 3);
        assert_eq!(out["summary"]["failed"], 0);
        assert_eq!(out["tasks"][2]["output"], "merged: done:r1 + done:r2");

        // Upstream failure skips downstream dependent cleanly.
        let out_fail = engine
            .execute(&tasks, |task, _, _| {
                if task.id == "r1" {
                    Err("upstream boom".into())
                } else {
                    Ok("ok".into())
                }
            })
            .unwrap();
        assert_eq!(out_fail["summary"]["failed"], 1);
        assert_eq!(out_fail["summary"]["cancelled"], 1);
        assert_eq!(out_fail["tasks"][2]["state"], "cancelled");

        // Cycle detection rejects circular dependencies.
        let cyclic = vec![
            SubagentTask {
                id: "a".into(),
                parent_id: None,
                role: SubagentRole::Plan,
                workspace: dir.clone(),
                goal: "A".into(),
                depends_on: vec!["b".into()],
            },
            SubagentTask {
                id: "b".into(),
                parent_id: None,
                role: SubagentRole::Plan,
                workspace: dir.clone(),
                goal: "B".into(),
                depends_on: vec!["a".into()],
            },
        ];
        assert!(SubagentEngine::validate_graph(&cyclic)
            .unwrap_err()
            .contains("cycle"));

        let _ = std::fs::remove_dir_all(dir);
    }
}
