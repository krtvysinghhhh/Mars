use super::*;
use std::process::Command;

fn temp_dir(tag: &str) -> PathBuf {
    let raw = std::env::temp_dir().join(format!(
        "mars-repo-test-{tag}-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::create_dir_all(&raw).unwrap();
    crate::workspace::canonical_root(raw.to_str().unwrap()).unwrap()
}

fn init_git_repo(dir: &Path, branch: &str) {
    Command::new("git")
        .current_dir(dir)
        .args(["init", "-b", branch])
        .output()
        .unwrap();
    Command::new("git")
        .current_dir(dir)
        .args(["config", "user.email", "test@mars.local"])
        .output()
        .unwrap();
    Command::new("git")
        .current_dir(dir)
        .args(["config", "user.name", "Mars Test"])
        .output()
        .unwrap();
}

#[test]
fn detects_root_from_subdirectory_nested_repo_and_worktree() {
    let base = temp_dir("detect");
    let repo_a = base.join("alpha");
    let sub = repo_a.join("src/nested/module");
    std::fs::create_dir_all(&sub).unwrap();
    init_git_repo(&repo_a, "main");
    std::fs::write(repo_a.join("README.md"), "# Alpha\n").unwrap();
    Command::new("git")
        .current_dir(&repo_a)
        .args(["add", "."])
        .output()
        .unwrap();
    Command::new("git")
        .current_dir(&repo_a)
        .args(["commit", "-m", "init"])
        .output()
        .unwrap();

    // Subdirectory resolves up to alpha root.
    let meta = inspect_repository(sub.to_str().unwrap()).unwrap();
    assert_eq!(meta.root, repo_a.to_str().unwrap());
    assert_eq!(meta.name, "alpha");
    assert_eq!(meta.branch, "main");
    assert_eq!(meta.status, "clean");
    assert!(!meta.is_worktree);

    // Nested inner Git repository resolves to inner root rather than outer root.
    let nested_repo = repo_a.join("packages").join("inner-repo");
    std::fs::create_dir_all(nested_repo.join("lib")).unwrap();
    init_git_repo(&nested_repo, "feature/inner");
    let inner_meta = inspect_repository(nested_repo.join("lib").to_str().unwrap()).unwrap();
    assert_eq!(inner_meta.root, nested_repo.to_str().unwrap());
    assert_eq!(inner_meta.name, "inner-repo");
    assert_eq!(inner_meta.branch, "feature/inner");

    // Linked Git worktree detection.
    let wt_path = base.join("alpha-wt");
    Command::new("git")
        .current_dir(&repo_a)
        .args([
            "worktree",
            "add",
            "-b",
            "wt-branch",
            wt_path.to_str().unwrap(),
        ])
        .output()
        .unwrap();
    let wt_meta = inspect_repository(wt_path.to_str().unwrap()).unwrap();
    assert_eq!(
        wt_meta.root,
        crate::workspace::canonical_root(wt_path.to_str().unwrap())
            .unwrap()
            .to_str()
            .unwrap()
    );
    assert_eq!(wt_meta.branch, "wt-branch");
    assert!(wt_meta.is_worktree);

    // Non-Git directory outside any repo fails cleanly.
    let non_git = temp_dir("nongit");
    assert!(inspect_repository(non_git.to_str().unwrap()).is_err());

    let _ = std::fs::remove_dir_all(&base);
    let _ = std::fs::remove_dir_all(&non_git);
}

#[test]
fn enforces_gitignore_secret_exclusion_and_multi_repo_isolation() {
    let base = temp_dir("isolation");
    let r1 = base.join("service-one");
    let r2 = base.join("service-two");
    std::fs::create_dir_all(r1.join("src")).unwrap();
    std::fs::create_dir_all(r2.join("src")).unwrap();
    init_git_repo(&r1, "main");
    init_git_repo(&r2, "develop");

    std::fs::write(r1.join(".gitignore"), "ignored.txt\n").unwrap();
    std::fs::write(r1.join("ignored.txt"), "SHOULD_NOT_BE_READ").unwrap();
    std::fs::write(r1.join(".env"), "API_SECRET=topsecret").unwrap();
    std::fs::write(
        r1.join("src/secret_key.rs"),
        "const KEY: &str = \"sk-abcdefghijklmnopqrstuvwxyz123456\";\n",
    )
    .unwrap();
    std::fs::write(
        r1.join("src/billing.rs"),
        "pub fn compute_invoice_total(cents: u64) -> u64 { cents * 2 }\n",
    )
    .unwrap();
    std::fs::write(
        r2.join("src/router.rs"),
        "pub struct PacketRouter { pub hops: usize }\n",
    )
    .unwrap();

    let set = RepoSet::from_roots(&[
        r1.to_str().unwrap().to_owned(),
        r2.to_str().unwrap().to_owned(),
    ])
    .unwrap();
    assert_eq!(set.repos.len(), 2);

    // Ignored, dotfile, and secret-containing files are rejected by read tool.
    for blocked in ["ignored.txt", ".env", "src/secret_key.rs"] {
        let res = set.execute_call(&ToolCall {
            id: "c1".into(),
            name: "repo_read_file".into(),
            arguments: json!({"repo": "service-one", "path": blocked}).to_string(),
        });
        assert!(res.is_error, "expected {blocked} to be blocked");
    }

    // Cross-repo isolation: service-one cannot read service-two's file and vice versa.
    let cross = set.execute_call(&ToolCall {
        id: "c2".into(),
        name: "repo_read_file".into(),
        arguments: json!({"repo": "service-one", "path": "src/router.rs"}).to_string(),
    });
    assert!(cross.is_error);

    let valid = set.execute_call(&ToolCall {
        id: "c3".into(),
        name: "repo_read_file".into(),
        arguments: json!({"repo": "service-two", "path": "src/router.rs"}).to_string(),
    });
    assert!(!valid.is_error);
    assert!(valid.content.contains("PacketRouter"));

    // On-demand retrieval finds symbols/files across both attached repos without leaking secrets.
    let context = set.retrieve_on_demand("Explain compute_invoice_total and PacketRouter", 8_192);
    assert!(context.contains("compute_invoice_total"));
    assert!(context.contains("PacketRouter"));
    assert!(!context.contains("SHOULD_NOT_BE_READ"));
    assert!(!context.contains("topsecret"));
    assert!(!context.contains("sk-abcdefghijklmnopqrstuvwxyz"));

    let _ = std::fs::remove_dir_all(&base);
}
