//! Shadow-Git per-turn checkpoints and fast Git worktree management.
//!
//! Checkpoints store working-tree snapshots in a separate shadow Git directory
//! (`GIT_DIR` outside the project) so the user's real `.git/index` and branch
//! history are never touched.

use super::canonical_root;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn resolve_root(path: &Path) -> Result<PathBuf, String> {
    let text = path.to_str().ok_or("Invalid workspace path.")?;
    canonical_root(text).map_err(|_| "Invalid workspace directory.".to_string())
}

fn git_cmd(work_tree: &Path, git_dir: &Path) -> Command {
    let mut cmd = Command::new("git");
    cmd.env("GIT_DIR", git_dir)
        .env("GIT_WORK_TREE", work_tree)
        .env("GIT_AUTHOR_NAME", "Mars Checkpoint")
        .env("GIT_AUTHOR_EMAIL", "checkpoint@mars.local")
        .env("GIT_COMMITTER_NAME", "Mars Checkpoint")
        .env("GIT_COMMITTER_EMAIL", "checkpoint@mars.local");
    cmd
}

fn shadow_dir(state_root: &Path, workspace: &Path) -> Result<PathBuf, String> {
    let ws = resolve_root(workspace)?;
    let mut hasher = Sha256::new();
    hasher.update(ws.to_string_lossy().as_bytes());
    let digest = format!("{:x}", hasher.finalize());
    let dir = state_root.join("checkpoints").join(&digest[..16]);
    fs::create_dir_all(&dir)
        .map_err(|_| "Cannot create shadow checkpoint directory.".to_string())?;
    if !dir.join("HEAD").is_file() {
        let out = Command::new("git")
            .args(["init", "--bare"])
            .arg(&dir)
            .output()
            .map_err(|_| "Git is not available.".to_string())?;
        if !out.status.success() {
            return Err("Failed to initialize shadow checkpoint repository.".into());
        }
    }
    Ok(dir)
}

/// Capture a full working-tree snapshot into the shadow Git repository.
pub fn capture(state_root: &Path, workspace: &Path, label: &str) -> Result<Value, String> {
    let ws = resolve_root(workspace)?;
    let git_dir = shadow_dir(state_root, &ws)?;
    let clean_label: String = label
        .chars()
        .filter(|c| !c.is_control())
        .take(120)
        .collect();
    let msg = if clean_label.trim().is_empty() {
        "Mars checkpoint".to_owned()
    } else {
        clean_label
    };

    let add = git_cmd(&ws, &git_dir)
        .args(["add", "-A", "--", "."])
        .output()
        .map_err(|_| "Cannot stage shadow checkpoint.".to_string())?;
    if !add.status.success() {
        return Err("Shadow checkpoint staging failed.".into());
    }
    let tree_out = git_cmd(&ws, &git_dir)
        .args(["write-tree"])
        .output()
        .map_err(|_| "Cannot write shadow checkpoint tree.".to_string())?;
    if !tree_out.status.success() {
        return Err("Shadow checkpoint write-tree failed.".into());
    }
    let tree = String::from_utf8_lossy(&tree_out.stdout).trim().to_owned();

    let parent = git_cmd(&ws, &git_dir)
        .args(["rev-parse", "--verify", "refs/heads/mars-checkpoints"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned());

    let mut commit_cmd = git_cmd(&ws, &git_dir);
    commit_cmd.args(["commit-tree", &tree, "-m", &msg]);
    if let Some(ref p) = parent {
        commit_cmd.args(["-p", p]);
    }
    let commit_out = commit_cmd
        .output()
        .map_err(|_| "Cannot commit shadow checkpoint.".to_string())?;
    if !commit_out.status.success() {
        return Err("Shadow checkpoint commit failed.".into());
    }
    let sha = String::from_utf8_lossy(&commit_out.stdout)
        .trim()
        .to_owned();

    let update = git_cmd(&ws, &git_dir)
        .args(["update-ref", "refs/heads/mars-checkpoints", &sha])
        .output()
        .map_err(|_| "Cannot update shadow checkpoint ref.".to_string())?;
    if !update.status.success() {
        return Err("Shadow checkpoint ref update failed.".into());
    }
    Ok(json!({"id": sha, "tree": tree, "label": msg}))
}

/// List recent shadow checkpoints (newest first, max 50).
pub fn list(state_root: &Path, workspace: &Path) -> Result<Value, String> {
    let ws = resolve_root(workspace)?;
    let git_dir = shadow_dir(state_root, &ws)?;
    let out = git_cmd(&ws, &git_dir)
        .args([
            "log",
            "refs/heads/mars-checkpoints",
            "-n",
            "50",
            "--format=%H\t%ct\t%s",
        ])
        .output()
        .map_err(|_| "Cannot list checkpoints.".to_string())?;
    if !out.status.success() {
        return Ok(json!([]));
    }
    let rows: Vec<Value> = String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|line| {
            let mut parts = line.splitn(3, '\t');
            let id = parts.next()?;
            let ts = parts.next()?.parse::<i64>().ok()?;
            let label = parts.next().unwrap_or("");
            Some(json!({"id": id, "timestamp": ts, "label": label}))
        })
        .collect();
    Ok(Value::Array(rows))
}

/// Compute unified diff between a checkpoint and the current workspace.
pub fn diff(state_root: &Path, workspace: &Path, checkpoint_id: &str) -> Result<Value, String> {
    if !(7..=40).contains(&checkpoint_id.len())
        || !checkpoint_id.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err("Invalid checkpoint ID.".into());
    }
    let ws = resolve_root(workspace)?;
    let git_dir = shadow_dir(state_root, &ws)?;
    let out = git_cmd(&ws, &git_dir)
        .args(["diff", "--stat", "--patch", checkpoint_id])
        .output()
        .map_err(|_| "Cannot compute checkpoint diff.".to_string())?;
    if !out.status.success() {
        return Err("Checkpoint diff failed.".into());
    }
    let text = String::from_utf8_lossy(&out.stdout);
    let truncated = text.len() > 262_144;
    let body: String = text.chars().take(262_144).collect();
    Ok(json!({"id": checkpoint_id, "diff": body, "truncated": truncated}))
}

/// Restore the workspace to a previous shadow checkpoint (capturing a pre-restore safety snapshot first).
pub fn restore(state_root: &Path, workspace: &Path, checkpoint_id: &str) -> Result<Value, String> {
    if !(7..=40).contains(&checkpoint_id.len())
        || !checkpoint_id.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err("Invalid checkpoint ID.".into());
    }
    let ws = resolve_root(workspace)?;
    let safety = capture(
        state_root,
        &ws,
        &format!("Pre-restore before {checkpoint_id}"),
    )?;
    let git_dir = shadow_dir(state_root, &ws)?;
    let out = git_cmd(&ws, &git_dir)
        .args(["checkout", checkpoint_id, "--", "."])
        .output()
        .map_err(|_| "Cannot restore checkpoint.".to_string())?;
    if !out.status.success() {
        return Err("Checkpoint restore failed.".into());
    }
    Ok(json!({"restored": checkpoint_id, "safety_checkpoint": safety["id"]}))
}

/// List Git worktrees for a repository.
pub fn worktree_list(repo: &Path) -> Result<Value, String> {
    let root = resolve_root(repo)?;
    let out = Command::new("git")
        .current_dir(&root)
        .args(["worktree", "list", "--porcelain"])
        .output()
        .map_err(|_| "Git is not available.".to_string())?;
    if !out.status.success() {
        return Err("Not a Git repository.".into());
    }
    let mut items = Vec::new();
    let mut current = serde_json::Map::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        if line.trim().is_empty() {
            if !current.is_empty() {
                items.push(Value::Object(std::mem::take(&mut current)));
            }
            continue;
        }
        if let Some(p) = line.strip_prefix("worktree ") {
            current.insert("path".into(), json!(p));
        } else if let Some(h) = line.strip_prefix("HEAD ") {
            current.insert("head".into(), json!(h));
        } else if let Some(b) = line.strip_prefix("branch ") {
            current.insert(
                "branch".into(),
                json!(b.strip_prefix("refs/heads/").unwrap_or(b)),
            );
        } else if line == "detached" {
            current.insert("detached".into(), json!(true));
        }
    }
    if !current.is_empty() {
        items.push(Value::Object(current));
    }
    Ok(Value::Array(items))
}

/// Create an isolated Git worktree on a new branch inside `dest_root/<branch>`.
pub fn worktree_create(repo: &Path, dest_root: &Path, branch: &str) -> Result<Value, String> {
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
    let root = resolve_root(repo)?;
    fs::create_dir_all(dest_root)
        .map_err(|_| "Cannot create worktree base directory.".to_string())?;
    let safe_dir = branch.replace('/', "-");
    let target = dest_root.join(&safe_dir);
    if target.exists() {
        return Err("Worktree destination already exists.".into());
    }
    let out = Command::new("git")
        .current_dir(&root)
        .args(["worktree", "add", "-b", branch])
        .arg(&target)
        .output()
        .map_err(|_| "Cannot run git worktree add.".to_string())?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_owned());
    }
    Ok(json!({"path": target, "branch": branch}))
}

/// Remove a managed Git worktree cleanly.
pub fn worktree_remove(repo: &Path, worktree_path: &Path) -> Result<Value, String> {
    let root = resolve_root(repo)?;
    let target = resolve_root(worktree_path)?;
    if target == root {
        return Err("Cannot remove the primary repository worktree.".into());
    }
    let out = Command::new("git")
        .current_dir(&root)
        .args(["worktree", "remove"])
        .arg(&target)
        .output()
        .map_err(|_| "Cannot run git worktree remove.".to_string())?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_owned());
    }
    Ok(json!({"removed": target}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shadow_checkpoint_captures_diffs_and_restores_without_touching_git() {
        let base = std::env::temp_dir().join(format!("mars-ckpt-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let ws = base.join("ws");
        let state = base.join("state");
        fs::create_dir_all(&ws).unwrap();
        fs::create_dir_all(&state).unwrap();
        fs::write(ws.join("app.rs"), "fn main() { println!(\"v1\"); }\n").unwrap();

        let c1 = capture(&state, &ws, "initial").unwrap();
        let id1 = c1["id"].as_str().unwrap().to_owned();
        assert!(!ws.join(".git").exists());

        fs::write(ws.join("app.rs"), "fn main() { println!(\"v2\"); }\n").unwrap();
        let d = diff(&state, &ws, &id1).unwrap();
        assert!(d["diff"].as_str().unwrap().contains("v2"));

        restore(&state, &ws, &id1).unwrap();
        assert_eq!(
            fs::read_to_string(ws.join("app.rs"))
                .unwrap()
                .replace("\r\n", "\n"),
            "fn main() { println!(\"v1\"); }\n"
        );
        let listed = list(&state, &ws).unwrap();
        assert!(listed.as_array().unwrap().len() >= 2);
        let _ = fs::remove_dir_all(&base);
    }
}
