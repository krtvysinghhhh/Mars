//! Opt-in release profiling on disposable synthetic records only.
use super::{vault, Store};
use rusqlite::params;
use serde_json::json;
use std::{
    fs,
    io::Write,
    os::unix::fs::DirBuilderExt,
    process::{Command, Stdio},
    time::Instant,
};

#[test]
#[ignore = "100k-row SQLCipher profile. Run explicitly with --release"]
fn encrypted_search_profile() {
    let root = std::env::temp_dir().canonicalize().unwrap().join(format!(
        "mars-profile-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    fs::DirBuilder::new().mode(0o700).create(&root).unwrap();
    let path = root.join("fixture");
    let key = [35; 32]; // Public fixture key, never open a supplied database.
    vault::snapshot(None, &path, &key, None).unwrap();
    {
        let mut store = Store::unlock(&path, &key).unwrap();
        store.create("p", "s", "demo").unwrap();
        // Match the snapshot importer. The synthetic FTS index is built once below.
        store
            .0
            .set_db_config(
                rusqlite::config::DbConfig::SQLITE_DBCONFIG_ENABLE_TRIGGER,
                false,
            )
            .unwrap();
        let tx = store.0.transaction().unwrap();
        {
            let mut insert = tx
                .prepare("INSERT INTO message(session_id,role,body) VALUES('s','user',?)")
                .unwrap();
            let text = "sample ".repeat(30);
            for i in 0..100_000 {
                insert
                    .execute([format!("item{i} group{} {text}", i % 1000)])
                    .unwrap();
            }
        }
        tx.execute_batch("INSERT INTO search(search) VALUES('rebuild')")
            .unwrap();
        tx.commit().unwrap();
    }
    let cli = std::env::current_exe()
        .unwrap()
        .ancestors()
        .map(|dir| dir.join("mars-core"))
        .find(|path| path.is_file())
        .expect("release CLI must be available beside the profile test target");
    let mut timings = vec![];
    for i in 0..30 {
        let term = format!("group{i}");
        let start = Instant::now();
        let db = Store::unlock(&path, &key).unwrap();
        let ready = Instant::now();
        let first = db.search("p", &term).unwrap();
        let queried = Instant::now();
        let again = db.search("p", &term).unwrap();
        let repeated = Instant::now();
        drop(db);
        let closed = Instant::now();
        assert_eq!(first, again);
        assert_eq!(first.len(), 50);
        assert_eq!(first[0].0, 99001 + i);
        // The same query through a new helper includes launch, serialization and exit.
        let launch = Instant::now();
        let mut child = Command::new(&cli)
            .env_clear()
            .args(["--vault", "db"])
            .arg(&path)
            .args(["p", "find", &term])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        child.stdin.take().unwrap().write_all(&key).unwrap();
        let reply = child.wait_with_output().unwrap();
        let end = Instant::now();
        assert!(reply.status.success());
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(&reply.stdout).unwrap(),
            json!(first)
        );
        timings.push([
            (ready - start).as_micros(),
            (queried - ready).as_micros(),
            (repeated - queried).as_micros(),
            (closed - repeated).as_micros(),
            (end - launch).as_micros(),
        ]);
    }
    let db = Store::unlock(&path, &key).unwrap();
    let plan =
        db.0.prepare(concat!(
            "EXPLAIN QUERY PLAN ",
            include_str!("../search.sql")
        ))
        .unwrap()
        .query_map(params!["\"group1\"", "p"], |r| r.get::<_, String>(3))
        .unwrap()
        .collect::<rusqlite::Result<Vec<_>>>()
        .unwrap();
    println!(
        "{}",
        json!({"plan":plan,"columns_us":["unlock","first_query","repeat_query","close","fresh_process"],"samples":timings,"rows":100000})
    );
    drop(db);
    fs::remove_file(path).unwrap();
    fs::remove_dir(root).unwrap();
}
