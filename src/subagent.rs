//! Bounded subagent planner and concurrent task coordinator for Marsian.
//!
//! Enforces strict workspace containment, role-based permission scopes
//! (`research`, `review`, `plan`, `build`), and an 8 GB Apple Silicon-friendly
//! concurrency ceiling (max 4 concurrent workers).

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::path::Path;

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
}

/// Build a validated, workspace-contained subagent execution plan.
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

        let build = build_plan(&dir, "build", "Fix clippy warning", 1).unwrap();
        assert_eq!(build["read_only"], false);
        assert_eq!(build["requires_approval_for_writes"], true);

        let err = build_plan(
            &dir,
            "research",
            "Too many workers",
            MAX_CONCURRENT_SUBAGENTS,
        )
        .unwrap_err();
        assert!(err.contains("Concurrency limit"));

        assert!(build_plan(&dir, "root", "Invalid role", 0).is_err());
        let _ = std::fs::remove_dir_all(dir);
    }
}
