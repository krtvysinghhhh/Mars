"""Run the compiled CLI in fresh processes with a disposable v1 database."""
import json
import os
import sqlite3
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "target" / os.getenv("PROFILE", "debug") / "mars-core"


class CLI(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.db = self.root / "test.sqlite"
        conn = sqlite3.connect(self.db)
        conn.executescript((ROOT / "src/001.sql").read_text())
        with conn:
            conn.execute("INSERT INTO project VALUES ('p','demo')")
            conn.execute("INSERT INTO session(id,project_id,title) VALUES ('s','p','old')")
            conn.execute("INSERT INTO message(session_id,role,body) VALUES ('s','user','v1')")
        conn.close()

    def call(self, *args, text=""):
        return json.loads(subprocess.check_output(
            [BIN, "db", self.db, "p", *args], input=text, text=True, timeout=10))

    def test_migration(self):
        self.assertEqual(self.call("history", "s"), [[1, "user", "v1"]])
        self.assertEqual(self.call("append", "s", "assistant", text="hello"), 2)
        self.assertEqual(self.call("find", "hello"), [[2, "s", "hello"]])

    def test_forget_after_restart(self):
        self.call("remember", "editor", text="Zed")
        self.assertEqual(self.call("recall", "editor"), "Zed")
        self.assertTrue(self.call("forget", "editor"))
        self.assertIsNone(self.call("recall", "editor"))

    def test_citations(self):
        doc = self.call("import", "Notes", text="M2 system")
        self.assertEqual(self.call("cite", "m2"), [[doc, "Notes", "M2 system"]])

    def test_interrupted_turn(self):
        # Seed the same committed checkpoint left behind when a process exits.
        self.call("history", "s")
        with sqlite3.connect(self.db) as db:
            db.execute("INSERT INTO draft(session_id,body) VALUES('s','partial')")
        self.assertEqual(self.call("draft", "s"), "partial")
        self.assertTrue(self.call("recover", "s"))
        self.assertIsNone(self.call("draft", "s"))
        self.assertEqual(self.call("read", "2"), "partial")
        self.assertTrue(self.call("edit", "1", text="revised"))
        self.assertTrue(self.call("branch", "s", "fork", "1"))
        self.assertEqual(self.call("history", "fork")[0][2], "revised")
        self.assertTrue(self.call("flags", "fork", "true", "false"))
        self.assertEqual(len(self.call("page", "s", "2")), 1)

    def test_concurrent_claim(self):
        import concurrent.futures
        task = self.call("schedule", "0", "5", "-", text="once")
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            claims = list(pool.map(lambda _: self.call("claim"), range(4)))
        self.assertEqual([x for x in claims if x], [[task, "once"]])
        self.assertTrue(self.call("finish", str(task), "done", text="reviewed"))
        self.assertEqual(self.call("events", str(task)), ["waiting", "running", "done"])
        self.assertEqual(self.call("reap"), 0)

    def test_worker_contract(self):
        launcher = self.root / "worker"
        launcher.write_text('#!/bin/sh\ntest -z "$MARS_TEST_KEY" && test "$1" = -m && test "$3" = -f && cat "$4"\n')
        launcher.chmod(0o700)
        model = self.root / "sample.gguf"
        prompt = self.root / "prompt"
        prompt.write_text("local only")
        cmd = [BIN, "gguf", launcher, model, prompt]
        model.write_bytes(b"broken")
        self.assertNotEqual(subprocess.run(cmd, capture_output=True).returncode, 0)
        model.write_bytes(b"GGUF" + bytes([3]) + bytes(19))
        env = dict(os.environ, MARS_TEST_KEY="fixture")
        self.assertEqual(subprocess.check_output(cmd, env=env), b"local only")


if __name__ == "__main__":
    unittest.main()
