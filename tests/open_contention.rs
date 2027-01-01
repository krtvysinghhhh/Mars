#![cfg(unix)]
use mars_core::store::{vault, Store};
use std::{fs, os::unix::fs::DirBuilderExt, sync::Barrier};

#[test]
fn parallel_open_and_append() {
    let dir = std::env::temp_dir().canonicalize().unwrap().join(format!(
        "mars-open-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
    let path = dir.join("test.mars");
    let key = [64u8; 32];
    vault::snapshot(None, &path, &key, None).unwrap();
    Store::unlock(&path, &key)
        .unwrap()
        .create("p", "s", "test")
        .unwrap();
    let start = Barrier::new(6);
    let mut ids = std::thread::scope(|scope| {
        let mut writers = Vec::new();
        for _ in 0..6 {
            writers.push(scope.spawn(|| {
                start.wait();
                let mut ids = Vec::new();
                for _ in 0..8 {
                    let db = Store::unlock(&path, &key).unwrap();
                    ids.push(db.append("p", "s", "user", "fixture").unwrap());
                }
                ids
            }));
        }
        writers
            .into_iter()
            .flat_map(|w| w.join().unwrap())
            .collect::<Vec<_>>()
    });
    ids.sort_unstable();
    assert_eq!(ids, (1..=48).collect::<Vec<_>>());
    Store::verify(&path, &key).unwrap();
    assert_eq!(
        Store::unlock(&path, &key).unwrap().sessions("p").unwrap()[0].4,
        48
    );
    fs::remove_file(path).unwrap();
    fs::remove_dir(dir).unwrap();
}
