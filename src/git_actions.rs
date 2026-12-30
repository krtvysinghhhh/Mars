//! Guarded Git workflow actions: status, dynamic default-branch detection,
//! reviewed file-level staging/unstaging, branches, unified/split diffs,
//! default-branch-protected commit, and safe push.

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

/// Resolve the repository's actual default branch from `origin/HEAD` (or any
/// configured remote HEAD), falling back to `init.defaultBranch`, then `main`/`master`.
pub fn detect_default_branch(repo: &Path) -> Option<String> {
    if let Ok(sym) = run_git(
        repo,
        &["symbolic-ref", "--short", "refs/remotes/origin/HEAD"],
    ) {
        let trimmed = sym.trim();
        if let Some(name) = trimmed.strip_prefix("origin/") {
            if !name.is_empty() {
                return Some(name.to_owned());
            }
        }
    }
    if let Ok(cfg) = run_git(repo, &["config", "--get", "init.defaultBranch"]) {
        let trimmed = cfg.trim();
        if !trimmed.is_empty() {
            return Some(trimmed.to_owned());
        }
    }
    for fallback in ["main", "master"] {
        if run_git(
            repo,
            &["show-ref", "--verify", &format!("refs/heads/{fallback}")],
        )
        .is_ok()
        {
            return Some(fallback.to_owned());
        }
    }
    None
}

fn validate_rel_path(path: &str) -> Result<(), String> {
    if path.is_empty()
        || path.len() > 1024
        || path.starts_with('-')
        || path.starts_with('/')
        || path.contains('\0')
        || path.contains("..")
    {
        return Err("Invalid repository-relative file path.".into());
    }
    Ok(())
}

/// Inspect repository branch, resolved default branch, detached state, and
/// staged/unstaged/untracked file lists.
pub fn status(repo: &Path) -> Result<Value, String> {
    let symbolic = run_git(repo, &["symbolic-ref", "--short", "HEAD"]).ok();
    let detached = symbolic.is_none();
    let branch = match symbolic {
        Some(name) => name.trim().to_owned(),
        None => run_git(repo, &["rev-parse", "--short", "HEAD"])
            .map(|s| format!("HEAD ({})", s.trim()))
            .unwrap_or_else(|_| "HEAD".to_owned()),
    };
    let default_branch = detect_default_branch(repo);
    let is_default = !detached
        && (default_branch.as_deref() == Some(branch.as_str())
            || matches!(branch.as_str(), "main" | "master"));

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
        let is_staged = code != "??" && !code.starts_with(' ');
        let is_unstaged = code != "??" && !code.ends_with(' ');
        if code == "??" {
            untracked += 1;
        } else {
            if is_staged {
                staged += 1;
            }
            if is_unstaged {
                unstaged += 1;
            }
        }
        files.push(json!({
            "code": code,
            "path": path,
            "staged": is_staged,
            "unstaged": is_unstaged,
            "untracked": code == "??",
        }));
    }
    Ok(json!({
        "branch": branch,
        "detached": detached,
        "default_branch": default_branch,
        "is_default_branch": is_default,
        "staged": staged,
        "unstaged": unstaged,
        "untracked": untracked,
        "clean": staged == 0 && unstaged == 0 && untracked == 0,
        "files": files,
    }))
}

/// Stage a single reviewed file path (preserves all other staging state).
pub fn stage_file(repo: &Path, path: &str) -> Result<Value, String> {
    validate_rel_path(path)?;
    run_git(repo, &["add", "--", path])?;
    Ok(json!({"staged": path}))
}

/// Unstage a single file path without discarding working-tree edits.
pub fn unstage_file(repo: &Path, path: &str) -> Result<Value, String> {
    validate_rel_path(path)?;
    run_git(repo, &["reset", "HEAD", "--", path])
        .or_else(|_| run_git(repo, &["rm", "--cached", "--", path]))?;
    Ok(json!({"unstaged": path}))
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

/// Create a commit while preserving existing user staging.
/// If files are already staged, commits ONLY the staged set (never clobbering
/// unrelated unstaged files). If nothing is staged yet, requires `stage_all`
/// (or explicit file staging via `stage_file`) before committing.
pub fn commit(repo: &Path, message: &str, allow_default: bool) -> Result<Value, String> {
    commit_with_options(repo, message, allow_default, false)
}

pub fn commit_with_options(
    repo: &Path,
    message: &str,
    allow_default: bool,
    stage_all_if_empty: bool,
) -> Result<Value, String> {
    let msg = message.trim();
    if msg.is_empty() || msg.len() > 2048 || msg.contains('\0') {
        return Err("Commit message must be 1–2048 bytes.".into());
    }
    let st = status(repo)?;
    if st["detached"] == true {
        return Err("Cannot commit on detached HEAD. Create a branch first.".into());
    }
    if st["is_default_branch"] == true && !allow_default {
        let def = st["default_branch"].as_str().unwrap_or("default");
        return Err(format!(
            "Default branch protection ({def}): create a feature branch or explicitly confirm committing to {def}."
        ));
    }
    let staged_count = st["staged"].as_u64().unwrap_or(0);
    if staged_count == 0 {
        if stage_all_if_empty {
            run_git(repo, &["add", "-A"])?;
        } else {
            return Err("No staged changes to commit. Stage reviewed files first.".into());
        }
    }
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

    fn init_repo(tag: &str, branch: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "mars-gitact-{tag}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        Command::new("git")
            .current_dir(&dir)
            .args(["init", "-b", branch])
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
        dir
    }

    #[test]
    fn default_branch_protection_and_reviewed_staging_preserve_unstaged_files() {
        let dir = init_repo("staged", "main");
        std::fs::write(dir.join("a.txt"), "hello\n").unwrap();
        std::fs::write(dir.join("b.txt"), "keep unstaged\n").unwrap();

        // Committing without staging refuses instead of blindly running `git add -A`.
        let err_unstaged = commit(&dir, "initial", true).unwrap_err();
        assert!(err_unstaged.contains("No staged changes"));

        // Stage only a.txt.
        stage_file(&dir, "a.txt").unwrap();

        // Default branch protection still blocks unconfirmed commit on main.
        let err_default = commit(&dir, "initial", false).unwrap_err();
        assert!(err_default.contains("Default branch protection"));

        // Confirmed commit commits ONLY a.txt, leaving b.txt untouched/untracked!
        let ok = commit(&dir, "initial", true).unwrap();
        assert!(!ok["commit"].as_str().unwrap().is_empty());

        let after = status(&dir).unwrap();
        assert_eq!(after["untracked"], 1);
        assert_eq!(after["staged"], 0);

        let feat = create_branch(&dir, "feat/test-branch").unwrap();
        assert_eq!(feat["branch"], "feat/test-branch");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn detects_custom_default_branch_from_origin_head() {
        let dir = init_repo("custom-default", "trunk");
        Command::new("git")
            .current_dir(&dir)
            .args([
                "symbolic-ref",
                "refs/remotes/origin/HEAD",
                "refs/remotes/origin/trunk",
            ])
            .output()
            .unwrap();
        let st = status(&dir).unwrap();
        assert_eq!(st["default_branch"], "trunk");
        assert_eq!(st["is_default_branch"], true);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
