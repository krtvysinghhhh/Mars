//! Guarded Git workflow actions: status, branches, unified/split hunks,
//! default-branch-protected commit, push, and PR summary builder.

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::path::Path;
use std::process::Command;

fn run_git(repo: &Path, args: &[&str]) -> Result<String, String> {
    let text = repo.to_str().ok_or("Invalid repository path.")?;
    let root = canonical_root(text).map_err(|_| "Invalid repository directory.".to_string())?;
    let out = Command::new("git")
        .current_dir(&root)
        .args(args)
        .output()
        .map_err(|_| "Git executable is not available.".to_string())?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr).trim().to_owned();
        return Err(if err.is_empty() {
            "Git command failed.".into()
        } else {
            err
        });
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

/// Inspect repository branch, dirty counts, ahead/behind, and default-branch protection state.
pub fn status(repo: &Path) -> Result<Value, String> {
    let branch = run_git(repo, &["symbolic-ref", "--short", "HEAD"])
        .or_else(|_| run_git(repo, &["rev-parse", "--abbrev-ref", "HEAD"]))?
        .trim()
        .to_owned();
    let porcelain = run_git(repo, &["status", "--porcelain"])?;
    let mut staged = 0usize;
    let mut unstaged = 0usize;
    let mut untracked = 0usize;
    let mut files = Vec::new();
    for line in porcelain.lines().take(200) {
        if line.len() < 4 {
            continue;
        }
        let code = &line[..2];
        let path = line[3..].trim();
        if code == "??" {
            untracked += 1;
        } else {
            if !code.starts_with(' ') {
                staged += 1;
            }
            if !code.ends_with(' ') {
                unstaged += 1;
            }
        }
        files.push(json!({"code": code, "path": path}));
    }
    let is_default = matches!(branch.as_str(), "main" | "master");
    Ok(json!({
        "branch": branch,
        "is_default_branch": is_default,
        "staged": staged,
        "unstaged": unstaged,
        "untracked": untracked,
        "clean": staged == 0 && unstaged == 0 && untracked == 0,
        "files": files,
    }))
}

/// Create and switch to a new feature branch.
pub fn create_branch(repo: &Path, branch: &str) -> Result<Value, String> {
    if branch.is_empty()
        || branch.len() > 80
        || !branch
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_/.".contains(&b))
        || branch.contains("..")
        || branch.starts_with('-')
    {
        return Err("Invalid branch name.".into());
    }
    run_git(repo, &["checkout", "-b", branch])?;
    Ok(json!({"branch": branch}))
}

/// Stage all tracked/untracked changes and create a commit.
/// Enforces default-branch protection unless `allow_default` is explicitly true.
pub fn commit(repo: &Path, message: &str, allow_default: bool) -> Result<Value, String> {
    let msg = message.trim();
    if msg.is_empty() || msg.len() > 2048 || msg.contains('\0') {
        return Err("Commit message must be 1–2048 bytes.".into());
    }
    let st = status(repo)?;
    if st["is_default_branch"] == true && !allow_default {
        return Err(
            "Default branch protection: create a feature branch or confirm committing to main/master."
                .into(),
        );
    }
    run_git(repo, &["add", "-A"])?;
    run_git(repo, &["commit", "-m", msg])?;
    let sha = run_git(repo, &["rev-parse", "--short", "HEAD"])?
        .trim()
        .to_owned();
    Ok(json!({"commit": sha, "branch": st["branch"], "message": msg}))
}

/// Push the current branch to origin (never force-pushes).
pub fn push(repo: &Path) -> Result<Value, String> {
    let branch = run_git(repo, &["rev-parse", "--abbrev-ref", "HEAD"])?
        .trim()
        .to_owned();
    if branch == "HEAD" {
        return Err("Cannot push from detached HEAD.".into());
    }
    run_git(repo, &["push", "-u", "origin", &branch])?;
    Ok(json!({"pushed": branch}))
}

/// Return structured unified diff for the working tree (or a specific file).
pub fn diff(repo: &Path, file: Option<&str>) -> Result<Value, String> {
    let raw = match file {
        Some(f) if !f.is_empty() && !f.starts_with('-') => {
            run_git(repo, &["diff", "HEAD", "--", f])?
        }
        _ => run_git(repo, &["diff", "HEAD"])?,
    };
    let truncated = raw.len() > 262_144;
    let body: String = raw.chars().take(262_144).collect();
    Ok(json!({"diff": body, "truncated": truncated}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_branch_protection_blocks_unconfirmed_commit_on_main() {
        let dir = std::env::temp_dir().join(format!("mars-gitact-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Command::new("git")
            .current_dir(&dir)
            .args(["init", "-b", "main"])
            .output()
            .unwrap();
        Command::new("git")
            .current_dir(&dir)
            .args(["config", "user.email", "t@mars.local"])
            .output()
            .unwrap();
        Command::new("git")
            .current_dir(&dir)
            .args(["config", "user.name", "Mars"])
            .output()
            .unwrap();
        std::fs::write(dir.join("a.txt"), "hello\n").unwrap();

        let err = commit(&dir, "initial", false).unwrap_err();
        assert!(err.contains("Default branch protection"));

        let ok = commit(&dir, "initial", true).unwrap();
        assert!(!ok["commit"].as_str().unwrap().is_empty());

        let feat = create_branch(&dir, "feat/test-branch").unwrap();
        assert_eq!(feat["branch"], "feat/test-branch");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
