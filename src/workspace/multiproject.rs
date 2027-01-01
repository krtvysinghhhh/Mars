//! Slice C: Multi-repository Projects, `.code-workspace` parsing, dirty-tree
//! protection, safe automatic fast-forwarding, worktree cleanup previews, and
//! multi-repository snapshot/rewind accounting.

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn run_git(repo: &Path, args: &[&str]) -> Result<String, String> {
    let out = Command::new("git")
        .args(args)
        .current_dir(repo)
        .output()
        .map_err(|_| "Cannot execute git.")?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_owned());
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
}

/// Parse a VS Code `.code-workspace` file and resolve its authorized local folders.
pub fn parse_code_workspace(file: &Path) -> Result<Value, String> {
    let raw = fs::read_to_string(file).map_err(|_| "Cannot read .code-workspace file.")?;
    // Strip simple `//` comments common in `.code-workspace` JSONC files.
    let cleaned: String = raw
        .lines()
        .map(|l| l.split("//").next().unwrap_or(l))
        .collect::<Vec<_>>()
        .join("\n");
    let parsed: Value =
        serde_json::from_str(&cleaned).map_err(|_| "Invalid .code-workspace JSON.")?;
    let base = file.parent().unwrap_or_else(|| Path::new("."));
    let mut folders = Vec::new();
    if let Some(arr) = parsed["folders"].as_array() {
        for item in arr.iter().take(32) {
            if let Some(rel) = item["path"].as_str() {
                let candidate = base.join(rel);
                if let Some(s) = candidate.to_str() {
                    if let Ok(canon) = canonical_root(s) {
                        folders.push(json!({
                            "name": item["name"].as_str().unwrap_or_else(|| canon.file_name().and_then(|n| n.to_str()).unwrap_or("repo")),
                            "path": canon.to_string_lossy(),
                        }));
                    }
                }
            }
        }
    }
    Ok(json!({"workspace_file": file.to_string_lossy(), "folders": folders}))
}

/// Inspect multiple repositories and report branch, dirty status, and submodule count.
pub fn inspect_multi_repo(repos: &[PathBuf]) -> Value {
    let mut items = Vec::with_capacity(repos.len());
    for repo in repos {
        let branch = run_git(repo, &["rev-parse", "--abbrev-ref", "HEAD"]).unwrap_or_default();
        let porcelain = run_git(repo, &["status", "--porcelain"]).unwrap_or_default();
        let dirty = !porcelain.is_empty();
        let submodules = run_git(repo, &["submodule", "status"])
            .map(|s| s.lines().filter(|l| !l.trim().is_empty()).count())
            .unwrap_or(0);
        items.push(json!({
            "path": repo.to_string_lossy(),
            "branch": branch,
            "dirty": dirty,
            "changed_files": porcelain.lines().filter(|l| !l.is_empty()).count(),
            "submodules": submodules,
        }));
    }
    json!({"repositories": items})
}

/// Safely fast-forward `repo` to `target_ref` ONLY if the working tree is clean
/// and `HEAD` is a strict ancestor of `target_ref`. Never drops local changes.
pub fn safe_fast_forward(repo: &Path, target_ref: &str) -> Result<Value, String> {
    if target_ref.is_empty() || target_ref.starts_with('-') {
        return Err("Invalid target ref.".into());
    }
    let dirty = !run_git(repo, &["status", "--porcelain"])?.is_empty();
    if dirty {
        return Err("Dirty working tree: commit or stash changes before fast-forwarding.".into());
    }
    run_git(repo, &["merge", "--ff-only", target_ref])?;
    let head = run_git(repo, &["rev-parse", "--short", "HEAD"])?;
    Ok(json!({"fast_forwarded": true, "head": head, "target": target_ref}))
}

/// Preview which linked worktrees are eligible for cleanup, explicitly protecting
/// the primary worktree, active worktrees, and any worktree with uncommitted changes.
pub fn preview_worktree_cleanup(repo: &Path, active_paths: &[PathBuf]) -> Result<Value, String> {
    let raw = run_git(repo, &["worktree", "list", "--porcelain"])?;
    let mut removable = Vec::new();
    let mut protected = Vec::new();
    let mut idx = 0usize;
    for line in raw.lines() {
        if let Some(wt_str) = line.strip_prefix("worktree ") {
            let wt_path = PathBuf::from(wt_str.trim());
            let is_primary = idx == 0;
            idx += 1;
            let is_active = active_paths.iter().any(|p| p == &wt_path);
            let is_dirty = run_git(&wt_path, &["status", "--porcelain"])
                .map(|s| !s.is_empty())
                .unwrap_or(true);
            if is_primary {
                protected.push(json!({"path": wt_str, "reason": "primary_worktree"}));
            } else if is_active {
                protected.push(json!({"path": wt_str, "reason": "active_session"}));
            } else if is_dirty {
                protected.push(json!({"path": wt_str, "reason": "dirty_working_tree"}));
            } else {
                removable.push(json!({"path": wt_str}));
            }
        }
    }
    Ok(json!({"removable": removable, "protected": protected}))
}

/// Capture or rewind shadow checkpoints across multiple repositories with explicit
/// per-repository success/failure accounting so partial failures are never hidden.
pub fn multi_repo_rewind(state_dir: &Path, repos: &[(&Path, &str)]) -> Value {
    let mut results = Vec::with_capacity(repos.len());
    let mut succeeded = 0usize;
    let mut failed = 0usize;
    for (repo, checkpoint_id) in repos {
        match crate::workspace::checkpoint::restore(state_dir, repo, checkpoint_id) {
            Ok(v) => {
                succeeded += 1;
                results.push(json!({"repo": repo.to_string_lossy(), "ok": true, "detail": v}));
            }
            Err(e) => {
                failed += 1;
                results.push(json!({"repo": repo.to_string_lossy(), "ok": false, "error": e}));
            }
        }
    }
    json!({"succeeded": succeeded, "failed": failed, "results": results})
}

#[cfg(test)]
mod tests {
    use super::*;

    fn init_repo(dir: &Path) {
        fs::create_dir_all(dir).unwrap();
        run_git(dir, &["init"]).unwrap();
        run_git(dir, &["config", "user.email", "mars@example.com"]).unwrap();
        run_git(dir, &["config", "user.name", "Mars"]).unwrap();
        fs::write(dir.join("a.txt"), "v1\n").unwrap();
        run_git(dir, &["add", "."]).unwrap();
        run_git(dir, &["commit", "-m", "init"]).unwrap();
    }

    #[test]
    fn multi_repo_dirty_protection_safe_ff_and_worktree_cleanup() {
        let base = crate::workspace::canonical_root(std::env::temp_dir().to_str().unwrap())
            .unwrap()
            .join(format!("mars-mrepo-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let r1 = base.join("repo1");
        init_repo(&r1);

        // Create a feature branch ahead of main, then test dirty refusal + clean FF.
        let main_branch = run_git(&r1, &["rev-parse", "--abbrev-ref", "HEAD"]).unwrap();
        run_git(&r1, &["checkout", "-b", "feat/ahead"]).unwrap();
        fs::write(r1.join("a.txt"), "v2\n").unwrap();
        run_git(&r1, &["commit", "-am", "v2"]).unwrap();
        run_git(&r1, &["checkout", &main_branch]).unwrap();

        // Dirty tree must block fast-forward.
        fs::write(r1.join("dirty.txt"), "uncommitted").unwrap();
        assert!(safe_fast_forward(&r1, "feat/ahead").is_err());
        fs::remove_file(r1.join("dirty.txt")).unwrap();

        // Clean tree fast-forwards safely.
        let ff = safe_fast_forward(&r1, "feat/ahead").unwrap();
        assert_eq!(ff["fast_forwarded"], true);

        // Worktree cleanup protects primary, active, and dirty worktrees.
        let wt_dirty = base.join("wt-dirty");
        let wt_clean = base.join("wt-clean");
        run_git(
            &r1,
            &[
                "worktree",
                "add",
                "-b",
                "b-dirty",
                wt_dirty.to_str().unwrap(),
            ],
        )
        .unwrap();
        run_git(
            &r1,
            &[
                "worktree",
                "add",
                "-b",
                "b-clean",
                wt_clean.to_str().unwrap(),
            ],
        )
        .unwrap();
        fs::write(wt_dirty.join("untracked.txt"), "keep").unwrap();

        let preview = preview_worktree_cleanup(&r1, &[]).unwrap();
        assert_eq!(preview["removable"].as_array().unwrap().len(), 1);
        assert_eq!(preview["protected"].as_array().unwrap().len(), 2);

        // `.code-workspace` parsing resolves valid local folders.
        let ws_file = base.join("mars.code-workspace");
        fs::write(&ws_file, r#"{"folders":[{"path":"repo1","name":"Core"}]}"#).unwrap();
        let parsed = parse_code_workspace(&ws_file).unwrap();
        assert_eq!(parsed["folders"].as_array().unwrap().len(), 1);

        let _ = fs::remove_dir_all(&base);
    }
}
