//! SQLCipher stores. The destination is always new and published only after verification.
use super::Store;
use rusqlite::{ffi, params_from_iter, types::ValueRef, Connection, OpenFlags};
use sha2::{Digest, Sha256};
use std::{
    fs, io,
    path::{Path, PathBuf},
};
use zeroize::Zeroizing;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
pub type Key = [u8; 32];

fn checked_parent(path: &Path) -> Result<PathBuf> {
    let dir = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let absolute = std::path::absolute(dir)?;
    if absolute != dir.canonicalize()? {
        return Err("select a directory without aliases".into());
    }
    Ok(absolute)
}

fn check_path(path: &Path) -> Result<()> {
    checked_parent(path)?;
    check_regular(fs::symlink_metadata(path)?)?;
    // SQLite may open sidecars even on read-only connections. Reject existing
    // aliases before handing the path to SQLite. Parents must remain trusted.
    for suffix in ["-journal", "-wal", "-shm"] {
        let mut side = path.as_os_str().to_owned();
        side.push(suffix);
        // A writer can unlink its rollback journal during stat. A zero-link
        // result is stale, so recheck the name and still reject every alias.
        let metadata = fs::symlink_metadata(&side);
        #[cfg(unix)]
        let metadata = {
            use std::os::unix::fs::MetadataExt;
            match metadata {
                Ok(meta) if meta.nlink() == 0 => fs::symlink_metadata(&side),
                other => other,
            }
        };
        match metadata {
            Ok(meta) => check_regular(meta)?,
            Err(e) if e.kind() == io::ErrorKind::NotFound => (),
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}

fn check_regular(meta: fs::Metadata) -> Result<()> {
    if !meta.is_file() {
        return Err("regular file required".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if meta.nlink() != 1 {
            return Err("linked file".into());
        }
    }
    Ok(())
}

fn connect(path: &Path, key: Option<&Key>, write: bool) -> Result<Connection> {
    check_path(path)?;
    let flags = if write {
        OpenFlags::SQLITE_OPEN_READ_WRITE
    } else {
        OpenFlags::SQLITE_OPEN_READ_ONLY
    };
    let db = Connection::open_with_flags(path, flags | OpenFlags::SQLITE_OPEN_NOFOLLOW)?;
    db.busy_timeout(std::time::Duration::from_secs(3))?;
    if let Some(key) = key {
        // SQLCipher raw key syntax. No SQL statement, argv or environment contains the key.
        let mut raw = Zeroizing::new([0u8; 67]);
        raw[..2].copy_from_slice(b"x'");
        const HEX: &[u8] = b"0123456789abcdef";
        for (i, b) in key.iter().enumerate() {
            raw[2 + i * 2] = HEX[(b >> 4) as usize];
            raw[3 + i * 2] = HEX[(b & 15) as usize];
        }
        raw[66] = b'\'';
        // SAFETY: live exclusive connection and 67 bytes valid throughout sqlite3_key.
        let status = unsafe { ffi::sqlite3_key(db.handle(), raw.as_ptr().cast(), 67) };
        if status != ffi::SQLITE_OK {
            return Err("key rejected".into());
        }
        db.execute_batch("PRAGMA cipher_memory_security=ON;")?;
        let hmac: String = db.query_row("PRAGMA cipher_use_hmac", [], |r| r.get(0))?;
        if hmac != "1" {
            return Err("missing authentication".into());
        }
    }
    db.execute_batch("PRAGMA temp_store=MEMORY; PRAGMA cache_size=-2048; PRAGMA foreign_keys=ON;")?;
    if write {
        db.execute_batch(
            "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;",
        )?;
    } else {
        db.execute_batch("PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;")?;
    }
    Ok(db)
}

// Validation and copy use the same versioned record layout. During the
// post-copy digest comparison a newer destination uses the older projection.
fn layout(version: i64) -> [(i64, &'static str, &'static str, &'static str); 19] {
    [
        (1, "project", "id,name", "id=?1"),
        (8, "project_root", "project_id,name,path,identity", ""),
        (
            1,
            "session",
            "id,project_id,title,pinned,archived",
            "project_id=?1 AND id=?2",
        ),
        (8, "session_focus", "session_id,wake", "session_id=?2 AND EXISTS(SELECT 1 FROM session WHERE id=?2 AND project_id=?1)"),
        (
            1,
            "message",
            "id,session_id,role,body",
            "session_id=?2 AND EXISTS(SELECT 1 FROM session WHERE id=?2 AND project_id=?1)",
        ),
        (2, "memory", "project_id,name,value,source,expires", ""),
        (2, "source", "id,project_id,title,body", ""),
        (
            2,
            "task",
            if version >= 3 {
                "id,project_id,description,due,state,outcome,priority,dependency,lease_until"
            } else {
                "id,project_id,description,due,state,outcome"
            },
            "",
        ),
        (3, "task_event", "seq,task_id,state,at", ""),
        (
            3,
            "draft",
            if version >= 4 {
                "session_id,body,updated,turn_id"
            } else {
                "session_id,body,updated"
            },
            "",
        ),
        (1, "sqlite_sequence", "name,seq", ""),
        (
            5,
            "agent_run",
            if version >= 7 {
                "id,project_id,session_id,workspace,provider,model,prompt,limits,error,state,step,turn_id,created,updated,instructions,estimated,compacted,guard"
            } else if version >= 6 {
                "id,project_id,session_id,workspace,provider,model,prompt,limits,error,state,step,turn_id,created,updated,instructions,estimated,compacted"
            } else {
                "id,project_id,session_id,workspace,provider,model,prompt,limits,error,state,step,turn_id,created,updated"
            },
            "project_id=?1 AND session_id=?2",
        ),
        (
            5,
            "agent_step",
            "run_id,step,role,body,calls",
            "EXISTS(SELECT 1 FROM agent_run r WHERE r.id=run_id AND r.project_id=?1 AND r.session_id=?2)",
        ),
        (
            5,
            "agent_call",
            if version >= 6 {
                "run_id,step,call_id,name,arguments,digest,state,diff,precondition,result,is_error,checkpoint,restored"
            } else {
                "run_id,step,call_id,name,arguments,digest,state,diff,precondition,result,is_error"
            },
            "EXISTS(SELECT 1 FROM agent_run r WHERE r.id=run_id AND r.project_id=?1 AND r.session_id=?2)",
        ),
        (
            5,
            "policy",
            "project_id,action,target,decision",
            "project_id=?1 AND ?2 IS NOT NULL",
        ),
        (
            5,
            "automation",
            "id,project_id,name,prompt,interval_seconds,next_due,enabled,created",
            "", // Never place project-wide scheduled prompts in a session export.
        ),
        (
            7,
            "automation_rule",
            "schedule_id,kind,zone,missed,retries",
            "",
        ),
        (
            7,
            "automation_run",
            "entry,project_id,schedule_id,name,due,queued_at,attempt,task_id",
            "",
        ),
        (
            5,
            "mcp_server",
            "id,project_id,name,transport,target,args,enabled",
            "project_id=?1 AND ?2 IS NOT NULL",
        ),
    ]
}

fn validate(db: &Connection) -> Result<i64> {
    let version: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
    if !(1..=9).contains(&version) {
        return Err("unsupported schema".into());
    }
    // Reject future or foreign tables rather than silently omit user data.
    let mut tables = db.prepare("SELECT name FROM sqlite_schema WHERE type='table'")?;
    for name in tables.query_map([], |r| r.get::<_, String>(0))? {
        match name?.as_str() {
            "project" | "session" | "message" | "search" | "search_data" | "search_idx"
            | "search_docsize" | "search_config" | "sqlite_sequence" | "sqlite_stat1"
            | "sqlite_stat4" => (),
            "memory" | "source" | "task" if version >= 2 => (),
            "draft" | "task_event" if version >= 3 => (),
            "agent_run" | "agent_step" | "agent_call" | "policy" | "automation" | "mcp_server"
                if version >= 5 => {}
            "project_root" | "session_focus" if version >= 8 => (),
            "automation_rule" | "automation_run" if version >= 7 => (),
            "host_environment" | "host_client" | "host_operation" | "host_event"
            | "session_group" | "session_meta" | "workflow_run" | "webhook_delivery"
            | "effective_setting" | "device_lease"
                if version >= 9 => {}
            _ => return Err("unknown table".into()),
        }
    }
    let mut record = db.prepare(
        "SELECT 1 FROM pragma_table_list WHERE schema='main' AND name=?1 AND type='table'",
    )?;
    let mut fields = db.prepare("SELECT name FROM pragma_table_xinfo(?1, 'main') ORDER BY cid")?;
    for (since, table, columns, _) in layout(version) {
        if version < since {
            continue;
        }
        if !record.exists([table])? {
            return Err("missing record table".into());
        }
        let names = fields
            .query_map([table], |row| row.get::<_, String>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        if !names.iter().map(String::as_str).eq(columns.split(',')) {
            return Err("unexpected record columns".into());
        }
    }
    let status: String = db.query_row("PRAGMA integrity_check(1)", [], |r| r.get(0))?;
    if status != "ok" || db.prepare("PRAGMA foreign_key_check")?.exists([])? {
        return Err("integrity failure".into());
    }
    Ok(version)
}

// Copy only known Mars records, never import SQL or triggers from the source.
// Version-specific projections also allow comparing old rows after the schema upgrade.
fn transfer(
    src: &Connection,
    dest: Option<&Connection>,
    version: i64,
    scope: Option<(&str, &str)>,
) -> Result<([u8; 32], u64)> {
    let mut digest = Sha256::new();
    let mut count = 0;
    for (since, table, columns, filter) in layout(version) {
        if version < since || (scope.is_some() && filter.is_empty()) {
            continue;
        }
        let mut sql = format!("SELECT {columns} FROM {table}");
        if scope.is_some() {
            sql.push_str(" WHERE ");
            sql.push_str(filter)
        }
        sql.push_str(match table {
            "memory" | "policy" | "project_root" => " ORDER BY 1,2",
            "agent_step" | "agent_call" => " ORDER BY 1,2,3",
            _ => " ORDER BY 1",
        });
        let mut query = src.prepare(&sql)?;
        let n = query.column_count();
        let mut rows = match scope {
            Some((p, _)) if table == "project" => query.query([p])?,
            Some((p, s)) => query.query([p, s])?,
            None => query.query([])?,
        };
        let mut insert = None;
        if let Some(db) = dest {
            if matches!(table, "task_event" | "sqlite_sequence") {
                db.execute(&format!("DELETE FROM {table}"), [])?;
            }
            let marks = vec!["?"; n].join(",");
            insert = Some(db.prepare(&format!("INSERT INTO {table}({columns}) VALUES({marks})"))?);
        }
        let mut seen = 0;
        while let Some(row) = rows.next()? {
            seen += 1;
            digest.update(table.as_bytes());
            let mut values = Vec::with_capacity(n);
            for i in 0..n {
                let value = row.get_ref(i)?;
                match value {
                    ValueRef::Null => digest.update([0]),
                    ValueRef::Integer(x) => {
                        digest.update([1]);
                        digest.update(x.to_be_bytes());
                    }
                    ValueRef::Text(bytes) => {
                        digest.update([2]);
                        digest.update((bytes.len() as u64).to_be_bytes());
                        digest.update(bytes);
                    }
                    _ => return Err("invalid column".into()),
                }
                values.push(rusqlite::types::ToSqlOutput::Borrowed(value));
            }
            if let Some(stmt) = insert.as_mut() {
                stmt.execute(params_from_iter(values))?;
            }
        }
        if table == "session" && scope.is_some() && seen != 1 {
            return Err("session not found".into());
        }
        if table == "message" {
            count = seen
        }
    }
    Ok((digest.finalize().into(), count))
}

fn publish(stage: &Path, to: &Path) -> io::Result<()> {
    #[cfg(any(target_os = "macos", target_os = "linux"))]
    {
        use std::{ffi::CString, os::unix::ffi::OsStrExt};
        let from = CString::new(stage.as_os_str().as_bytes())?;
        let dest = CString::new(to.as_os_str().as_bytes())?;
        // SAFETY: both C strings live through the atomic, no-replace rename.
        #[cfg(target_os = "linux")]
        let rc = unsafe {
            libc::renameat2(
                libc::AT_FDCWD,
                from.as_ptr(),
                libc::AT_FDCWD,
                dest.as_ptr(),
                libc::RENAME_NOREPLACE,
            )
        };
        #[cfg(target_os = "macos")]
        let rc = unsafe { libc::renamex_np(from.as_ptr(), dest.as_ptr(), libc::RENAME_EXCL) };
        if rc != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    {
        if to.exists() {
            return Err(io::Error::new(
                io::ErrorKind::AlreadyExists,
                "destination already exists",
            ));
        }
        fs::rename(stage, to)
    }
}

struct Stage(PathBuf);
impl Drop for Stage {
    fn drop(&mut self) {
        // Only clean up our own private staging files, never a supplied path.
        let _ = fs::remove_file(self.0.join("data"));
        let _ = fs::remove_file(self.0.join("data-journal"));
        let _ = fs::remove_dir(&self.0);
    }
}

pub fn snapshot(
    source: Option<(&Path, bool)>,
    to: &Path,
    key: &Key,
    scope: Option<(&str, &str)>,
) -> Result<u64> {
    if let Some((path, encrypted)) = source {
        let mut src = connect(path, encrypted.then_some(key), false)?;
        let read = src.transaction()?;
        write_snapshot(Some(&read), to, key, scope)
    } else {
        write_snapshot(None, to, key, None)
    }
}

/// Removal is an explicit move to a recoverable encrypted transcript.
/// Keep the same snapshot and reserved writer lock until the copy is durable.
pub fn remove_session(
    path: &Path,
    key: &Key,
    project: &str,
    session: &str,
    to: &Path,
) -> Result<u64> {
    let mut store = Store::unlock(path, key)?;
    let tx = store
        .0
        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let allowed:bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM session WHERE project_id=?1 AND id=?2 AND NOT EXISTS(SELECT 1 FROM draft WHERE session_id=?2))",[project,session],|r|r.get(0))?;
    if !allowed {
        return Err("session unavailable".into());
    }
    let count = write_snapshot(Some(&tx), to, key, Some((project, session)))?;
    if tx.execute(
        "DELETE FROM session WHERE project_id=?1 AND id=?2",
        [project, session],
    )? != 1
    {
        return Err("session unavailable".into());
    }
    tx.commit()?;
    Ok(count)
}

fn write_snapshot(
    source: Option<&Connection>,
    to: &Path,
    key: &Key,
    scope: Option<(&str, &str)>,
) -> Result<u64> {
    let parent = checked_parent(to)?;
    let to = parent.join(to.file_name().ok_or("no filename")?);
    for suffix in ["", "-journal", "-wal", "-shm"] {
        let mut path = to.as_os_str().to_owned();
        path.push(suffix);
        if !matches!(fs::symlink_metadata(path),Err(e) if e.kind()==io::ErrorKind::NotFound) {
            return Err("destination exists".into());
        }
    }
    #[allow(unused_mut)]
    let mut builder = fs::DirBuilder::new();
    #[allow(unused_mut)]
    let mut file = fs::OpenOptions::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
        builder.mode(0o700);
        file.mode(0o600);
    }
    let dir = parent.join(format!(
        ".mars-stage-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_nanos()
    ));
    builder.create(&dir)?;
    let stage = Stage(dir);
    let tmp = stage.0.join("data");
    file.create_new(true).write(true).open(&tmp)?;
    let mut db = connect(&tmp, Some(key), true)?;
    Store::migrate(&db)?;
    let mut count = 0;
    let mut expected = None;
    if let Some(read) = source {
        let version = validate(read)?;
        // Only the new, unpublished destination has triggers suspended. Import
        // recorded task events verbatim and construct the FTS index in one pass.
        use rusqlite::config::DbConfig::SQLITE_DBCONFIG_ENABLE_TRIGGER;
        db.set_db_config(SQLITE_DBCONFIG_ENABLE_TRIGGER, false)?;
        let tx = db.transaction()?;
        let (digest, n) = transfer(read, Some(&tx), version, scope)?;
        tx.execute_batch("INSERT INTO search(search) VALUES('rebuild');")?;
        tx.commit()?;
        db.set_db_config(SQLITE_DBCONFIG_ENABLE_TRIGGER, true)?;
        count = n;
        expected = Some((version, digest));
    }
    db.execute_batch("INSERT INTO search(search,rank) VALUES('integrity-check',1);")?;
    db.close().map_err(|(_, e)| e)?;
    let check = connect(&tmp, Some(key), false)?;
    if validate(&check)? != 9 {
        return Err("invalid schema".into());
    }
    if let Some((version, digest)) = expected {
        if transfer(&check, None, version, scope)? != (digest, count) {
            return Err("copy mismatch".into());
        }
    }
    drop(check);
    fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(&tmp)?
        .sync_all()?;
    publish(&tmp, &to)?;
    #[cfg(unix)]
    fs::File::open(parent)?.sync_all()?;
    Ok(count)
}

impl Store {
    pub fn unlock(path: &Path, key: &Key) -> Result<Self> {
        // SQLCipher can encounter contention while reading the schema. Retry
        // only lock conflicts on fresh connections, never a user operation.
        let start = std::time::Instant::now();
        for delay in [10, 40, 160, 320, 640, 1000] {
            match Self::open_once(path, key) {
                Err(e)
                    if matches!(
                        e.downcast_ref::<rusqlite::Error>()
                            .and_then(|e| e.sqlite_error_code()),
                        Some(ffi::ErrorCode::DatabaseBusy | ffi::ErrorCode::DatabaseLocked)
                    ) && start.elapsed() < std::time::Duration::from_secs(3) =>
                {
                    std::thread::sleep(std::time::Duration::from_millis(delay));
                }
                result => return result,
            }
        }
        Self::open_once(path, key)
    }

    fn open_once(path: &Path, key: &Key) -> Result<Self> {
        let db = connect(path, Some(key), true)?;
        let version: i64 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if (1..9).contains(&version) {
            validate(&db)?;
            Self::migrate(&db)?;
        } else if version != 9 {
            return Err("invalid vault version".into());
        }
        Ok(Self(db))
    }
    pub fn verify(path: &Path, key: &Key) -> Result<()> {
        let db = connect(path, Some(key), false)?;
        let version = validate(&db)?;
        transfer(&db, None, version, None)?;
        Ok(())
    }
}

#[test]
fn live_journal_is_private_and_uncommitted_writes_roll_back() {
    #[cfg(unix)]
    use std::os::unix::fs::DirBuilderExt;
    let dir = std::env::temp_dir().canonicalize().unwrap().join(format!(
        "mars-check-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    ));
    #[cfg(unix)]
    fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
    #[cfg(not(unix))]
    fs::DirBuilder::new().create(&dir).unwrap();
    let path = dir.join("check");
    let key = [42; 32];
    snapshot(None, &path, &key, None).unwrap();
    let mut store = Store::unlock(&path, &key).unwrap();
    let marker = "sensitive-journal-record";
    store.create("p", "s", "test").unwrap();
    store.append("p", "s", "user", marker).unwrap();
    let drop_v9 = "DROP TABLE host_environment; DROP TABLE host_client; DROP TABLE host_operation;
         DROP TABLE host_event; DROP TABLE session_group; DROP TABLE session_meta;
         DROP TABLE workflow_run; DROP TABLE webhook_delivery; DROP TABLE effective_setting;
         DROP TABLE device_lease;";
    // Reproduce a v6 vault and verify that an existing interval survives.
    store
        .0
        .execute_batch(&format!(
            "{drop_v9}
         DROP TABLE project_root; DROP TABLE session_focus; DROP TABLE automation_run;
         DROP TABLE automation_rule;
         DROP INDEX task_owner;
         DROP INDEX automation_ready;
         ALTER TABLE agent_run DROP COLUMN guard;
         INSERT INTO automation(id,project_id,name,prompt,interval_seconds,next_due,enabled)
           VALUES('old','p','old','review',60,100,1);
         PRAGMA user_version=6;"
        ))
        .unwrap();
    drop(store);
    let store = Store::unlock(&path, &key).unwrap();
    assert_eq!(validate(&store.0).unwrap(), 9);
    assert_eq!(store.automation_due("p", 100).unwrap().len(), 1);
    // Reproduce a v5 vault before first unlock by the new client.
    store
        .0
        .execute_batch(&format!(
            "{drop_v9}
        DROP TABLE project_root; DROP TABLE session_focus; DROP TABLE automation_run;
        DROP TABLE automation_rule;
        DROP INDEX task_owner;
        DROP INDEX automation_ready;
        ALTER TABLE agent_run DROP COLUMN guard;
        ALTER TABLE agent_call DROP COLUMN restored;
        ALTER TABLE agent_call DROP COLUMN checkpoint;
        ALTER TABLE agent_run DROP COLUMN compacted;
        ALTER TABLE agent_run DROP COLUMN estimated;
        ALTER TABLE agent_run DROP COLUMN instructions;
        PRAGMA user_version=5;"
        ))
        .unwrap();
    drop(store);
    let store = Store::unlock(&path, &key).unwrap();
    assert_eq!(validate(&store.0).unwrap(), 9);
    assert_eq!(store.message("p", 1).unwrap(), marker);
    // Older encrypted development vaults (before agent tables) were
    // validated by backup/restore but rejected by ordinary unlock.
    store
        .0
        .execute_batch(&format!(
            "{drop_v9}
         DROP TABLE project_root; DROP TABLE session_focus; DROP TABLE automation_run;
         DROP TABLE automation_rule;
         DROP INDEX task_owner;
         DROP TABLE agent_call;
         DROP TABLE agent_step;
         DROP TABLE agent_run;
         DROP TABLE policy;
         DROP TABLE automation;
         DROP TABLE mcp_server;
         PRAGMA user_version=4;"
        ))
        .unwrap();
    drop(store);
    let mut store = Store::unlock(&path, &key).unwrap();
    assert_eq!(validate(&store.0).unwrap(), 9);
    assert_eq!(store.message("p", 1).unwrap(), marker);
    {
        let tx = store.0.transaction().unwrap();
        tx.execute("UPDATE message SET body='uncommitted'", [])
            .unwrap();
        assert!(dir.join("check-journal").exists());
        assert!(!dir.join("check-wal").exists());
        for entry in fs::read_dir(&dir).unwrap() {
            let data = fs::read(entry.unwrap().path()).unwrap();
            assert!(!data.windows(marker.len()).any(|w| w == marker.as_bytes()));
        }
    }
    // Hold an exclusive lock through the beginning of a competing open.
    store.0.execute_batch("BEGIN EXCLUSIVE").unwrap();
    std::thread::scope(|scope| {
        let reader = scope.spawn(|| Store::unlock(&path, &key).unwrap().message("p", 1).unwrap());
        std::thread::sleep(std::time::Duration::from_millis(100));
        store.0.execute_batch("ROLLBACK").unwrap();
        assert_eq!(reader.join().unwrap(), marker);
    });
    drop(store);
    assert_eq!(
        Store::unlock(&path, &key).unwrap().message("p", 1).unwrap(),
        marker
    );
    fs::remove_file(&path).unwrap();
    fs::remove_dir(dir).unwrap();
}
