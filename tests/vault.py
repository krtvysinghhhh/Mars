"""Black-box vault checks with disposable keys and directories."""
import json
import os
import sqlite3
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "target" / os.getenv("PROFILE", "debug") / "mars-core"
MARK = "private-text-🪐-910285"


class Vault(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.path = self.folder / "history.mars"
        self.old = self.folder / "history.sqlite"
        self.key = os.urandom(32)

    def invoke(self, *args, data="", key=None, fail=False):
        result = subprocess.run([BIN, "--vault", *args], check=False, capture_output=True, timeout=20,
                                input=(self.key if key is None else key) + data.encode())
        self.assertNotIn(MARK.encode(), result.stderr)
        if fail:
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(result.stdout)
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def db(self, *args, **kwargs):
        return self.invoke("db", self.path, "p", *args, **kwargs)

    def legacy(self, version=4):
        conn = sqlite3.connect(self.old)
        for n in range(1, version + 1):
            conn.executescript((ROOT / f"src/{n:03}.sql").read_text())
        with conn:
            conn.execute("INSERT INTO project VALUES('p','demo')")
            conn.execute("INSERT INTO session(id,project_id,title) VALUES('s','p','test')")
            conn.execute("INSERT INTO message(session_id,role,body) VALUES('s','user',?)", (MARK,))
            if version >= 2:
                conn.execute("INSERT INTO memory VALUES('p','preference',?,'user',NULL)", (MARK,))
                conn.execute("INSERT INTO task(project_id,description,due) VALUES('p',?,0)", (MARK,))
                conn.execute("INSERT INTO source(project_id,title,body) VALUES('p','source',?)", (MARK,))
            if version >= 3:
                conn.execute("INSERT INTO draft(session_id,body) VALUES('s',?)", (MARK,))
        conn.close()

    def test_duplicate_and_move_are_scoped(self):
        self.invoke("init", self.path)
        self.db("create", "initial")
        self.db("append", "initial", "user", data="findme")
        self.db("flags", "initial", "true", "false")
        self.invoke("db", self.path, "q", "open-project")
        self.invoke("db", self.path, "q", "duplicate", "initial", "bad", fail=True)
        self.assertTrue(self.db("duplicate", "initial", "copy"))
        self.db("duplicate", "initial", "copy", fail=True)
        self.assertEqual(self.db("history", "copy")[0][2], "findme")
        self.assertFalse(self.db("move", "copy", "missing"))
        self.assertFalse(self.invoke("db", self.path, "q", "move", "copy", "p"))
        self.assertTrue(self.db("move", "copy", "q"))
        self.assertFalse(self.db("history", "copy"))
        self.assertEqual([x[1] for x in self.db("find", "findme")], ["initial"])
        self.assertEqual(self.invoke("db", self.path, "q", "find", "findme")[0][1], "copy")
        self.assertTrue(self.db("sessions")[0][2])

    def test_empty_projects_and_recent_tasks(self):
        self.invoke("init", self.path)
        self.assertTrue(self.db("open-project"))
        self.assertTrue(self.db("open-project"))
        self.assertFalse(self.db("sessions"))
        self.invoke("db", self.path, "q", "open-project")
        self.assertEqual(self.db("projects"), ["p", "q"])
        for bad in ["", " ", "p\nq", "x"*201]:
            self.invoke("db", self.path, bad, "open-project", fail=True)
        self.db("remember", "theme", data=MARK)
        self.db("import", "Local", data=MARK)
        self.assertEqual(self.db("cite", MARK)[0][2], MARK)
        task = self.db("schedule", "0", "0", "-", data=MARK*20)
        self.assertEqual(self.db("tasks"), [[task, "waiting", (MARK*20)[:240]]])
        for args in [("tasks",), ("events", str(task)), ("cite", MARK), ("memories",)]:
            self.assertFalse(self.invoke("db", self.path, "q", *args))
        self.assertFalse(self.invoke("db", self.path, "q", "finish", str(task), "cancelled", data="cancel"))
        self.assertTrue(self.db("finish", str(task), "cancelled", data="cancel"))
        self.assertEqual(self.db("events", str(task)), ["waiting", "cancelled"])
        self.assertEqual(self.db("tasks")[0][1], "cancelled")
        self.assertNotIn(MARK.encode(), self.path.read_bytes())

    def test_encrypt_reopen_and_credentials(self):
        self.invoke("init", self.path)
        self.db("create", "s", data=MARK)
        self.db("append", "s", "user", data=MARK)
        self.db("remember", "k", data=MARK)
        self.assertEqual(self.db("history", "s")[0][2], MARK)
        self.assertEqual(self.db("recall", "k"), MARK)
        for path in self.folder.iterdir():
            self.assertNotIn(MARK.encode(), path.read_bytes())
            self.assertEqual(path.stat().st_mode & 0o077, 0)
        for key in [b"", b"short", os.urandom(32)]:
            self.db("history", "s", key=key, fail=True)
        self.assertEqual(self.db("history", "s")[0][2], MARK)
        self.assertFalse(self.invoke("db", self.path, "q", "history", "s"))
        self.invoke("init", self.path, fail=True)
        self.db("forget", "k")
        self.assertIsNone(self.db("recall", "k"))

    def test_migrate_backup_restore_and_scoped_export(self):
        self.legacy()
        original = self.old.read_bytes()
        self.invoke("migrate", self.old, self.path)
        self.assertEqual(self.old.read_bytes(), original)
        self.assertEqual(self.db("find", "private")[0][2], MARK)
        self.assertEqual(self.db("draft", "s"), MARK)
        self.db("append", "s", "assistant", data="postmigration")
        self.assertEqual(self.db("find", "postmigration")[0][2], "postmigration")
        self.assertEqual(len(self.db("events", "1")), 1)
        self.assertTrue(self.db("cite", "private"))
        self.db("create", "other", data="other")
        backup = self.folder / "backup.mars"
        self.invoke("backup", self.path, backup)
        before = backup.read_bytes()
        self.assertNotIn(MARK.encode(), before)
        self.invoke("restore", backup, self.path, fail=True)
        restored = self.folder / "restored.mars"
        self.invoke("restore", backup, restored)
        self.assertEqual(self.invoke("db", restored, "p", "recall", "preference"), MARK)
        self.assertEqual(self.invoke("db", restored, "p", "draft", "s"), MARK)
        self.assertEqual(backup.read_bytes(), before)
        transcript = self.folder / "session.mars"
        self.assertEqual(self.db("export", "s", transcript), 2)
        self.assertNotIn(MARK.encode(), transcript.read_bytes())
        self.assertEqual(self.invoke("db", transcript, "p", "history", "s")[1][2], MARK)
        self.assertFalse(self.invoke("db", transcript, "p", "memories"))
        self.assertIsNone(self.invoke("db", transcript, "p", "draft", "s"))
        self.invoke("db", transcript, "p", "create", "other", data="new")
        self.db("export", "s", transcript, fail=True)

    def test_removal_requires_verified_recovery_and_correct_scope(self):
        self.legacy()
        self.invoke("migrate", self.old, self.path)
        backup = self.folder / "removed.mars"
        self.db("remove-session", "s", backup, fail=True)
        self.assertFalse(backup.exists())
        self.db("discard", "s")
        self.invoke("db", self.path, "other", "remove-session", "s", backup, fail=True)
        self.assertFalse(backup.exists())
        self.db("remove-session", "s", self.old, fail=True)
        self.assertEqual(self.db("history", "s")[0][2], MARK)
        self.assertEqual(self.db("remove-session", "s", backup), 1)
        self.assertFalse(self.db("history", "s"))
        self.assertFalse(self.db("find", "private"))
        self.assertEqual(self.db("recall", "preference"), MARK)
        recovered = self.folder / "restored.mars"
        self.invoke("restore", backup, recovered)
        self.assertEqual(self.invoke("db", recovered, "p", "history", "s")[0][2], MARK)
        self.assertFalse(self.invoke("db", recovered, "p", "memories"))

    def test_v1_upgrade_and_recovery(self):
        self.legacy(1)
        self.invoke("migrate", self.old, self.path)
        self.assertEqual(self.db("history", "s")[0][2], MARK)
        self.db("remember", "pref", data=MARK)
        self.invoke("verify", self.path)
        self.assertNotIn(MARK.encode(), self.path.read_bytes())

    def test_intermediate_schemas(self):
        for version in (2, 3):
            with self.subTest(version=version):
                self.old = self.folder / f"v{version}.sqlite"
                self.path = self.folder / f"v{version}.mars"
                self.legacy(version)
                self.invoke("migrate", self.old, self.path)
                self.assertEqual(self.db("recall", "preference"), MARK)
                self.assertEqual(self.db("draft", "s"), MARK if version == 3 else None)
                self.assertEqual(self.db("claim")[1], MARK)
                if version == 3:
                    size = len(MARK.encode())
                    self.assertEqual(self.db("draft-state", "s"), [0, size])
                    self.db("discard", "s", "1", str(size), fail=True)
                    self.assertEqual(self.db("draft", "s"), MARK)
                    self.assertTrue(self.db("recover", "s", "0", str(size)))
                    self.assertIsNone(self.db("draft-state", "s"))
                    self.assertEqual(self.db("history", "s")[0][2], MARK)

    def test_live_legacy_wal_snapshot(self):
        self.legacy()
        db = sqlite3.connect(self.old)
        try:
            db.execute("PRAGMA journal_mode=WAL")
            with db:
                db.execute("INSERT INTO message(session_id,role,body) VALUES('s','assistant','committed')")
            db.execute("INSERT INTO message(session_id,role,body) VALUES('s','assistant','pending')")
            self.invoke("migrate", self.old, self.path)
            self.assertEqual([row[2] for row in self.db("history", "s")], ["committed", MARK])
            self.assertFalse(Path(str(self.path) + "-wal").exists())
        finally:
            db.rollback()
            db.close()

    def test_corruption_and_existing_targets(self):
        self.legacy()
        self.invoke("migrate", self.old, self.path)
        dest = self.folder / "target"
        dest.symlink_to(self.old)
        self.invoke("backup", self.path, dest, fail=True)
        self.invoke("migrate", dest, self.folder / "bad", fail=True)
        raw = self.path.read_bytes()
        for damaged in (raw[:100], raw[:-2000], raw[:-1] + bytes([raw[-1] ^ 1])):
            broken = self.folder / "broken"
            broken.write_bytes(damaged)
            self.invoke("restore", broken, self.folder / "bad", fail=True)
            self.assertFalse((self.folder / "bad").exists())
        self.old.write_bytes(b"truncated")
        self.invoke("migrate", self.old, self.folder / "bad", fail=True)
        self.assertFalse((self.folder / "bad").exists())

    def test_linked_sidecars_are_refused(self):
        self.invoke("init", self.path)
        self.db("create", "s")
        other = self.folder / "separate"
        other.write_bytes(MARK.encode())
        for suffix in ("-journal", "-wal", "-shm"):
            for link in ("symlink_to", "hardlink_to"):
                side = Path(str(self.path) + suffix)
                with self.subTest(suffix=suffix, link=link):
                    getattr(side, link)(other)
                    try:
                        self.db("append", "s", "user", data="must fail", fail=True)
                        self.assertEqual(other.read_bytes(), MARK.encode())
                        self.assertTrue(side.samefile(other))
                    finally:
                        side.unlink(missing_ok=True)
        self.assertEqual(self.db("history", "s"), [])
        self.invoke("verify", self.path)

    def test_concurrent_append_and_competing_backup(self):
        from concurrent.futures import ThreadPoolExecutor
        self.invoke("init", self.path)
        self.db("create", "s")
        backup = self.folder / "copy.mars"
        def append(i):
            return self.db("append", "s", "user", data=f"body {i}")
        def copy(_):
            return subprocess.run([BIN, "--vault", "backup", self.path, backup],
                                  check=False, input=self.key, capture_output=True, timeout=30).returncode
        with ThreadPoolExecutor(max_workers=4) as pool:
            ids = list(pool.map(append, range(32)))
            winners = list(pool.map(copy, range(4)))
        self.assertEqual(sorted(ids), list(range(1, 33)))
        self.assertEqual(winners.count(0), 1)
        self.invoke("verify", backup)
        expected = sorted(f"body {i}" for i in range(32))
        for path in (self.path, backup):
            self.assertEqual(sorted(r[2] for r in self.invoke("db", path, "p", "history", "s")), expected)
        self.assertFalse(list(self.folder.glob(".mars-stage-*")))

    def test_alias_parent_refused_before_publication(self):
        real = self.folder / "real"
        real.mkdir()
        alias = self.folder / "alias"
        alias.symlink_to(real, target_is_directory=True)
        self.invoke("init", alias / "history.mars", fail=True)
        self.assertEqual(list(real.iterdir()), [])
        self.invoke("init", real / "history.mars")
        self.invoke("verify", alias / "history.mars", fail=True)
        self.invoke("verify", real / "history.mars")

    def test_token_never_becomes_storage_input(self):
        self.invoke("init", self.path)
        self.db("create", "s")
        header = json.dumps(["--vault", "--token", "db", str(self.path), "p",
                             "append", "s", "user"]).encode()
        token = MARK.encode()
        frame = len(header).to_bytes(4, "big") + header + self.key + len(token).to_bytes(2, "big") + token
        result = subprocess.run([BIN, "--native"], check=False, input=frame, capture_output=True, timeout=5)
        self.assertNotIn(token, result.stdout + result.stderr)
        self.assertEqual(self.db("history", "s"), [])
        self.assertNotEqual(result.returncode, 0)

    def test_native_frame_fails_closed(self):
        def send(header, body=b""):
            raw = json.dumps(header).encode()
            return subprocess.run([BIN, "--native"], check=False, capture_output=True, timeout=10,
                                  input=len(raw).to_bytes(4, "big") + raw + body)
        db = ["db", str(self.path), "p", "create", "s"]
        self.assertNotEqual(send(db).returncode, 0)
        for header in [
            ["mars.v2", "", "--vault", "init", str(self.path)],
            ["mars.v1", "openai", "--token", "models", "anthropic"],
            ["mars.v1", "openai", "--vault", "--token", "chat", str(self.path), "p", "s", "groq", "x"],
            ["mars.v1", "openai", "models", "openai"],
            ["mars.v1", "", "--token", "ask", "openai", "x"],
        ]:
            result = send(header, MARK.encode())
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn(MARK.encode(), result.stderr + result.stdout)
        self.assertEqual(send(["mars.v1", "", "--vault", "init", str(self.path)+".v1"], self.key).returncode, 0)
        self.assertFalse(self.path.exists())
        self.assertEqual(send(["--vault", "init", str(self.path)], self.key).returncode, 0)
        self.assertEqual(send(["--vault", *db], self.key + MARK.encode()).returncode, 0)
        failure = send(["--vault", *db], self.key + MARK.encode())
        self.assertNotEqual(failure.returncode, 0)
        self.assertNotIn(MARK.encode(), failure.stderr)
        self.assertNotEqual(send(["--token", "models", "local"], b"\x00\x04test").returncode, 0)
        # A malformed token must be rejected before a new prompt or draft is stored.
        self.db("append", "s", "user", data=MARK)
        before = self.db("history", "s")
        command = ["--vault", "--token", "chat", str(self.path), "p", "s", "openai", "fixture"]
        response = send(command, self.key + b"\x00\x03x\ny" + MARK.encode())
        self.assertNotEqual(response.returncode, 0)
        self.assertEqual(self.db("history", "s")[0][2], MARK)
        self.assertEqual(self.db("history", "s"), before)
        self.assertIsNone(self.db("draft", "s"))
        self.assertIn(b"Invalid credential", response.stderr)
        self.assertNotIn(MARK.encode(), response.stderr)
        for level, target in [("high", "openai"), ("invalid", "openrouter")]:
            header = ["mars.v1", target, "--effort="+level, *command[:-2], target, "fixture"]
            response = send(header, self.key + b"\x00\x03key" + MARK.encode())
            self.assertNotEqual(response.returncode, 0)
            self.assertIn(b"reasoning", response.stderr)
            self.assertEqual(self.db("history", "s"), before)
            self.assertIsNone(self.db("draft", "s"))

    def test_foreign_table_is_not_silently_dropped(self):
        self.legacy()
        db = sqlite3.connect(self.old)
        db.execute("CREATE TABLE future_records(value TEXT)")
        db.close()
        self.invoke("migrate", self.old, self.path, fail=True)
        self.assertFalse(self.path.exists())

    def test_extra_column_blocks_incomplete_migration(self):
        self.legacy()
        db = sqlite3.connect(self.old)
        with db:
            db.execute("ALTER TABLE message ADD COLUMN annotation TEXT")
            db.execute("UPDATE message SET annotation=?", (MARK,))
        db.close()
        original = self.old.read_bytes()
        self.invoke("migrate", self.old, self.path, fail=True)
        self.assertFalse(self.path.exists())
        self.assertEqual(self.old.read_bytes(), original)

    def test_view_cannot_replace_record_table(self):
        self.legacy()
        db = sqlite3.connect(self.old)
        with db:
            db.execute("DROP TABLE memory")
            db.execute("CREATE VIEW memory(project_id,name,value,source,expires) AS SELECT 'p','fake','fake','x',NULL")
        db.close()
        self.invoke("migrate", self.old, self.path, fail=True)
        self.assertFalse(self.path.exists())

    def test_kill_migration_and_retry(self):
        self.legacy()
        db = sqlite3.connect(self.old)
        with db:
            db.executemany("INSERT INTO message(session_id,role,body) VALUES('s','user',?)",
                           ((MARK * 32,) for _ in range(6000)))
        db.close()
        original = self.old.read_bytes()
        with subprocess.Popen([BIN, "--vault", "migrate", self.old, self.path],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
            proc.stdin.write(self.key)
            proc.stdin.close()
            deadline = time.monotonic() + 10
            while proc.poll() is None and time.monotonic() < deadline:
                if any(self.folder.glob(".mars-stage-*")):
                    proc.kill()
                    break
                time.sleep(.001)
            self.assertLess(proc.wait(timeout=5), 0)
        self.assertFalse(self.path.exists())
        self.assertEqual(original, self.old.read_bytes())
        self.invoke("migrate", self.old, self.path)
        self.assertEqual(self.db("read", "6001"), MARK * 32)


if __name__ == "__main__":
    unittest.main()
