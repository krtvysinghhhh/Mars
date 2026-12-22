use mars_core::store::Store;
#[test]
fn queue_order_and_recovery() {
    let mut db = Store::open(":memory:").unwrap();
    db.create("p", "s", "s").unwrap();
    db.create("q", "t", "t").unwrap();
    let a = db.enqueue("p", "first", 1, 1, None).unwrap();
    assert!(db.enqueue("q", "cross", 1, 0, Some(a)).is_err());
    let b = db.enqueue("p", "after", 1, 4, Some(a)).unwrap();
    let c = db.enqueue("p", "priority", 1, 2, None).unwrap();
    assert_eq!(db.claim("p", 1).unwrap().unwrap().0, c);
    assert_eq!(db.claim("p", 2).unwrap().unwrap().0, a);
    assert!(db.claim("p", 3).unwrap().is_none());
    assert!(db.finish("p", a, "done", "").unwrap());
    assert_eq!(db.claim("p", 4).unwrap().unwrap().0, b);
    assert_eq!(db.recover("p", 301).unwrap(), 1);
    assert_eq!(db.events("p", c).unwrap(), ["waiting", "running", "failed"]);
    assert!(db.events("q", c).unwrap().is_empty());
    assert!(!db.finish("p", c, "done", "late").unwrap());
}
#[test]
fn recover_draft_and_isolate_edit() {
    let mut d = Store::open(":memory:").unwrap();
    d.create("p", "s", "s").unwrap();
    d.begin_turn("p", "s", "hello").unwrap();
    assert!(!d.checkpoint("q", "s", "wrong").unwrap());
    assert!(d.checkpoint("p", "s", "progress").unwrap());
    assert!(d.begin_turn("p", "s", "second").is_err());
    assert!(d.close_turn("q", "s", true).is_err());
    assert_eq!(d.draft("p", "s").unwrap().as_deref(), Some("progress"));
    d.close_turn("p", "s", true).unwrap();
    assert!(d.draft("p", "s").unwrap().is_none());
    assert_eq!(d.message("p", 2).unwrap(), "progress");
    assert!(!d.edit("p", 2, "wrong").unwrap());
    assert!(!d.edit("q", 1, "wrong").unwrap());
    assert!(d.edit("p", 1, "updated").unwrap());
    assert_eq!(d.search("p", "updated").unwrap().len(), 1);
}
