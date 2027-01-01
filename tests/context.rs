use mars_core::store::Store;

#[test]
fn context_only_returns_recent_complete_pairs() {
    let mut db = Store::open(":memory:").unwrap();
    db.create("p", "a", "A").unwrap();
    db.create("q", "b", "B").unwrap();
    for (s, p) in [("a", "p"), ("b", "q")] {
        for i in 0..15 {
            db.append(p, s, "user", &format!("{s}-{i}")).unwrap();
            db.append(p, s, "assistant", "answer").unwrap();
        }
    }
    assert!(db.context("p", "b", 65536).unwrap().is_empty());
    let pairs = db.context("p", "a", 65536).unwrap();
    assert_eq!(pairs.len(), 12);
    assert_eq!(pairs[0].0, "a-3");
    assert_eq!(pairs[11].0, "a-14");
    assert_eq!(db.context("p", "a", 10).unwrap().len(), 1);
    assert!(db.context("p", "a", 9).unwrap().is_empty());
    db.append("p", "a", "user", "interrupted").unwrap();
    db.append("p", "a", "system", "sensitive").unwrap();
    db.append("p", "a", "tool", "untrusted").unwrap();
    db.append("p", "a", "assistant", "orphan").unwrap();
    assert!(db.context("p", "a", 65536).unwrap().is_empty());
}
#[test]
fn budget_is_bytes_and_turns_are_never_split() {
    let mut db = Store::open(":memory:").unwrap();
    db.create("p", "s", "s").unwrap();
    db.append("p", "s", "user", "🙂").unwrap();
    db.append("p", "s", "assistant", "ok").unwrap();
    assert!(db.context("p", "s", 5).unwrap().is_empty());
    assert_eq!(db.context("p", "s", 6).unwrap().len(), 1);
    db.append("p", "s", "user", "question").unwrap();
    db.append("p", "s", "assistant", &"a".repeat(65537))
        .unwrap();
    assert!(db.context("p", "s", usize::MAX).unwrap().is_empty());
}
