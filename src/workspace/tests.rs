use super::*;

#[test]
fn project_context_limits_and_exclusions() {
    let dir = temp();
    let root = dir.canonicalize().unwrap();
    std::fs::create_dir(dir.join("src")).unwrap();
    std::fs::write(dir.join(".gitignore"), "src/skip.txt\n*.secret\nignored/\n").unwrap();
    std::fs::write(dir.join("src/skip.txt"), "hidden marker").unwrap();
    std::fs::write(dir.join("src/ok.txt"), "abc🌙".repeat(4000)).unwrap();
    std::fs::write(
        dir.join("config.txt"),
        format!("marker ghp_{}", "z".repeat(32)),
    )
    .unwrap();
    assert!(read_file(&root, "config.txt").is_err());
    assert!(preview_write(&root, "config.txt", "replacement").is_err());
    assert_eq!(
        context_preview(&root, "search", "src", "abc").unwrap()["limited"],
        true
    );
    assert!(allowed(&root, "ignored/nested").is_err());
    assert!(context_preview(&root, "file", "../escape", "").is_err());
    assert!(context_preview(&root, "file", "src/skip.txt", "").is_err());
    assert!(preview_write(&root, "src/skip.txt", "changed").is_err());
    assert!(search_text(&root, "", "marker", 10).unwrap().is_empty());
    assert_eq!(list_dir(&root, "src").unwrap(), vec!["ok.txt"]);
    let value = context_preview(&root, "file", "src/ok.txt", "").unwrap();
    assert_eq!(value["limited"], true);
    assert!(value["text"].as_str().unwrap().len() <= 16384);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn review_existing_limit() {
    let dir = temp();
    let root = canonical_root(dir.to_str().unwrap()).unwrap();
    std::fs::write(dir.join("large"), "x".repeat(MAX_WRITE_BYTES + 1)).unwrap();
    assert!(preview_write(&root, "large", "small").is_err());
    std::fs::remove_dir_all(dir).unwrap();
}

#[cfg(unix)]
#[test]
fn review_atomic() {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    let dir = temp();
    let root = canonical_root(dir.to_str().unwrap()).unwrap();
    let path = dir.join("edit");
    std::fs::write(&path, "old").unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o750)).unwrap();
    let before = File::open(&path).unwrap();
    let pin = preview_write(&root, "edit", "new").unwrap().precondition;
    execute_write(&root, "edit", "new", &pin).unwrap();
    assert_ne!(
        before.metadata().unwrap().ino(),
        path.metadata().unwrap().ino()
    );
    assert_eq!(path.metadata().unwrap().mode() & 0o777, 0o750);
    assert!(execute_write(&root, "edit", "other", &pin).is_err());
    assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn review_hunks() {
    let old = (0..20).map(|i| format!("{i}\n")).collect::<String>();
    let diff = line_diff("a", &old, &old.replace("1\n", "edited\n")).unwrap();
    assert_eq!(diff.matches("@@ -").count(), 2);
    assert!(diff.contains(" 2\n"));
}
#[test]
fn review_bidi() {
    let dir = temp();
    let root = canonical_root(dir.to_str().unwrap()).unwrap();
    assert!(preview_write(&root, "a", "x\u{202e}")
        .err()
        .unwrap()
        .contains("U+202E"));
    std::fs::remove_dir_all(dir).unwrap();
}

fn temp() -> PathBuf {
    let dir = std::env::temp_dir().join(format!(
        "mars-workspace-{:?}-{}-{}",
        std::thread::current().id(),
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    std::fs::create_dir(&dir).unwrap();
    dir
}

#[test]
fn reads_lists_and_writes_only_inside_root() {
    let dir = temp();
    let root = canonical_root(dir.to_str().unwrap()).unwrap();
    std::fs::write(dir.join("note.txt"), "one\ntwo\n").unwrap();
    std::fs::create_dir(dir.join("sub")).unwrap();
    std::fs::write(dir.join("sub/other.rs"), "fn two() {}\n").unwrap();
    let quoted = dir.join("quo'te.txt");
    std::fs::write(&quoted, "quoted").unwrap();
    assert_eq!(read_file(&root, "note.txt").unwrap(), "one\ntwo\n");
    assert_eq!(read_file(&root, "quo'te.txt").unwrap(), "quoted");
    assert!(read_file(&root, "../note.txt").is_err());
    assert!(read_file(&root, "/etc/passwd").is_err());
    assert!(list_dir(&root, "").unwrap().contains(&"sub/".to_string()));
    assert_eq!(search_text(&root, "", "two", 10).unwrap().len(), 2);
    let preview = preview_write(&root, "new.txt", "hello\n").unwrap();
    assert!(preview.diff.contains("+hello"));
    assert_eq!(preview.precondition, "absent");
    assert!(execute_write(&root, "new.txt", "hello\n", "changed").is_err());
    assert!(!dir.join("new.txt").exists());
    assert!(execute_write(&root, "new.txt", "hello\n", &preview.precondition).is_ok());
    assert_eq!(read_file(&root, "new.txt").unwrap(), "hello\n");
    let second = preview_write(&root, "new.txt", "changed\n").unwrap();
    assert!(execute_write(&root, "new.txt", "changed\n", "absent").is_err());
    assert!(execute_write(&root, "new.txt", "changed\n", &second.precondition).is_ok());
    assert_eq!(read_file(&root, "new.txt").unwrap(), "changed\n");
    let same = preview_write(&root, "new.txt", "changed\n").unwrap();
    assert!(same.diff.is_empty());
    let _ = std::fs::remove_dir_all(dir);
}

#[cfg(unix)]
#[test]
fn rejects_symlinks_and_sensitive_names() {
    use std::os::unix::fs::symlink;
    let dir = temp();
    let root = canonical_root(dir.to_str().unwrap()).unwrap();
    let outside = temp();
    std::fs::write(outside.join("secret.txt"), "private").unwrap();
    symlink(outside.join("secret.txt"), dir.join("link.txt")).unwrap();
    symlink(&outside, dir.join("escape")).unwrap();
    assert!(read_file(&root, "link.txt").is_err());
    assert!(read_file(&root.join("escape"), "secret.txt").is_err());
    assert!(read_file(&root.join("escape/subdir"), "secret.txt").is_err());
    std::fs::write(
        dir.join("notes.txt"),
        concat!("-----BEGIN ", "PRIVATE KEY-----\nsynthetic"),
    )
    .unwrap();
    assert!(read_file(&root, "notes.txt").is_err());
    assert!(search_text(&root, "", "synthetic", 1).unwrap().is_empty());
    assert!(preview_write(&root, "notes.txt", "replace").is_err());
    assert!(preview_write(&root, "safe.txt", "bad\u{2066}text").is_err());
    assert!(!list_dir(&root, "")
        .unwrap()
        .iter()
        .any(|entry| entry == "link.txt"));
    assert!(read_file(&root, "escape/secret.txt").is_err());
    assert!(list_dir(&root, "escape").is_err());
    std::fs::write(dir.join(".env"), "secret").unwrap();
    std::fs::write(dir.join("id_rsa"), "secret").unwrap();
    assert!(read_file(&root, ".env").is_err());
    assert!(read_file(&root, "id_rsa").is_err());
    assert!(!list_dir(&root, "")
        .unwrap()
        .iter()
        .any(|n| n == ".env" || n == "id_rsa"));
    assert!(preview_write(&root, "escape/new.txt", "x").is_err());
    assert!(preview_write(&root, "../outside.txt", "x").is_err());
    let _ = std::fs::remove_dir_all(dir);
    let _ = std::fs::remove_dir_all(outside);
}
