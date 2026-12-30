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

    def test_review_chain(self):
        self.invoke("init",self.path)
        self.db("open-project")
        first = self.db("schedule","0","0","-",data="Inspect")
        second = self.db("schedule","0","0",str(first),data="Confirm")
        self.db("manual-review",str(second),fail=True)
        self.invoke("db",self.path,"other","manual-review",str(first),fail=True)
        self.assertEqual(self.db("manual-review",str(first)),"Inspect")
        self.db("manual-review",str(first),fail=True)
        self.assertTrue(self.db("finish",str(first),"done",data="Reviewed"))
        self.assertEqual(self.db("manual-review",str(second)),"Confirm")
        self.assertTrue(self.db("finish",str(second),"cancelled",data="Cancelled"))
        self.assertFalse(self.db("finish",str(second),"done",data="Late"))
        self.assertEqual(self.db("events",str(second)),["waiting","running","cancelled"])

    def test_desktop_upgrade(self):
        self.legacy(7)
        self.invoke("migrate", self.old, self.path)
        self.assertEqual(self.db("history", "s")[0][2], MARK)
        self.assertEqual(self.db("locations"), [])
        self.assertEqual(self.db("sidebar")[0][5], 0)
        self.db("focus", "s", "settle")
        self.assertEqual(self.db("sidebar")[0][5], -1)
        self.invoke("verify", self.path)

    def test_desktop_state(self):
        self.invoke("init", self.path)
        self.db("create", "coding")
        root = self.folder / "work"
        root.mkdir()
        self.db("location-save", "app", root)
        self.db("location-save", "app", self.folder, fail=True)
        self.assertEqual(self.db("location-open", "app", root)["path"], str(root))
        self.assertEqual(self.invoke("db", self.path, "other", "locations"), [])
        self.invoke("db", self.path, "other", "focus", "coding", "settle", fail=True)
        self.db("focus", "coding", "hour")
        self.assertGreater(self.db("sidebar")[0][5], time.time())
        self.db("focus", "coding", "settle")
        dest = self.folder / "backup.mars"
        self.invoke("backup", self.path, dest)
        self.assertEqual(self.invoke("db", dest, "p", "sidebar")[0][5], -1)
        self.assertEqual(self.invoke("db", dest, "p", "locations"), self.db("locations"))
        single = self.folder / "session.mars"
        self.db("export", "coding", single)
        self.assertEqual(self.invoke("db", single, "p", "locations"), [])
        self.db("focus", "coding", "wake")
        self.assertEqual(self.db("sidebar")[0][5], 0)
        root.rename(self.folder / "original")
        root.mkdir()
        self.db("location-open", "app", root, fail=True)
        self.assertEqual(self.db("location-forget", "app", root), [])
        self.assertTrue(root.is_dir())

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS index reader")
    def test_index_review(self):
        self.invoke("init", self.path)
        root = self.folder / "repo"
        root.mkdir()
        for args in (["init", "-q", "--object-format=sha1"], ["add", "file.txt"]):
            (root / "file.txt").write_text("before\n")
            subprocess.run(["git", *args], cwd=root, check=True, timeout=5,
                           env={"PATH":"/usr/bin:/bin","HOME":str(self.folder),"GIT_CONFIG_NOSYSTEM":"1"})
        (root / "file.txt").write_text("after\n")
        request = ("project-context","chat", root, "git")
        self.assertIn("Modified · file.txt", self.db(*request, "", "")["text"])
        diff = self.db(*request, "file.txt", "")["text"]
        self.assertIn("-before",diff)
        self.assertIn("+after",diff)
        (root / ".gitignore").write_text("file.txt\n")
        self.db(*request, "file.txt", "", fail=True)
        (root / ".git/index").write_bytes(b"DIRC")
        self.db(*request, "", "", fail=True)

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS worktree index reader")
    def test_worktree_index_review(self):
        self.invoke("init", self.path)
        root = self.folder / "repo"
        root.mkdir()
        env = {"PATH": "/usr/bin:/bin", "HOME": str(self.folder), "GIT_CONFIG_NOSYSTEM": "1"}
        (root / "file.txt").write_text("before\n")
        for args in (["init", "-q", "--object-format=sha1"], ["add", "file.txt"],
                     ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "one"]):
            subprocess.run(["git", *args], cwd=root, check=True, timeout=15, env=env)
        linked = self.folder / "linked"
        subprocess.run(["git", "worktree", "add", "-q", str(linked)], cwd=root, check=True, timeout=15, env=env)
        self.assertTrue((linked / ".git").is_file())
        (linked / "file.txt").write_text("after\n")
        request = ("project-context", "chat", linked, "git")
        self.assertIn("Modified \u00b7 file.txt", self.db(*request, "", "")["text"])
        diff = self.db(*request, "file.txt", "")["text"]
        self.assertIn("-before", diff)
        self.assertIn("+after", diff)

        self.assertEqual(self.db(*request, "", "")["head"], "Git branch: linked")
        # Each checkout has its own index, even though the objects are shared.
        subprocess.run(["git", "add", "file.txt"], cwd=linked, check=True, timeout=15, env=env)
        self.assertIn("Staged change · file.txt", self.db(*request, "", "")["text"])
        self.assertIn("+after", self.db(*request, "file.txt", "staged")["text"])
        self.assertNotIn("file.txt", self.db("project-context", "chat", root, "git", "", "")["text"])
        # A forged .git file alone cannot authorize a sibling's object reads.
        forged = self.folder / "forged"
        forged.mkdir()
        (forged / ".git").write_bytes((linked / ".git").read_bytes())
        self.db("project-context", "chat", forged, "git", "", "", fail=True)
        self.assertIsNone(self.db("project-context", "chat", forged, "folder", "", "")["head"])
        # Relative pointers are also emitted by Git when worktree.useRelativePaths is on.
        admin = root / ".git/worktrees/linked"
        (linked / ".git").write_text("gitdir: " + os.path.relpath(admin, linked) + "\n")
        (admin / "gitdir").write_text(os.path.relpath(linked / ".git", admin) + "\n")
        self.assertIn("+after", self.db(*request, "file.txt", "staged")["text"])
        (admin / "commondir").write_text(str(self.folder) + "\n")
        self.db(*request, "", "", fail=True)
        (admin / "commondir").write_text("../..\n")
        (admin / "gitdir").unlink()
        (admin / "gitdir").symlink_to(root / ".git/HEAD")
        self.db(*request, "", "", fail=True)

    def git(self, root, *args, conflict=False):
        env = {"PATH": "/usr/bin:/bin", "HOME": str(self.folder), "GIT_CONFIG_NOSYSTEM": "1"}
        result = subprocess.run(["git", "-c", "user.name=Mars", "-c", "user.email=git@test.local", *args],
                                cwd=root, env=env, timeout=10, capture_output=True)
        self.assertEqual(result.returncode, int(conflict), result.stderr)
        return result.stdout

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS index reader")
    def test_git_layers(self):
        self.invoke("init", self.path)
        root = self.folder / "git layers"
        root.mkdir()
        request = ("project-context", "review", root, "git")
        self.git(root, "init", "-q", "--object-format=sha1", "-b", "main")
        path = "readme · notes.txt"
        (root / path).write_text("one\n")
        self.assertIn("Untracked · " + path, self.db(*request, "", "")["text"])
        self.assertIn("+one", self.db(*request, path, "working")["text"])
        self.git(root, "add", path)
        self.assertIn("Staged addition · " + path, self.db(*request, "", "")["text"])
        (root / "dir").mkdir()
        (root / "dir/data.txt").write_text("to delete\n")
        self.git(root, "add", "dir")
        self.git(root, "commit", "-qm", "first")
        self.git(root, "pack-refs", "--all")
        self.git(root, "repack", "-ad", "--window=0")
        self.assertTrue(list((root / ".git/objects/pack").glob("*.idx")))
        (root / path).write_text("two\n")
        self.git(root, "add", path)
        (root / path).write_text("three\n")
        (root / "dir/data.txt").unlink()
        (root / "dir").rmdir()
        (root / "new.txt").write_text("untracked\n")
        (root / "ignore.txt").write_text("excluded\n")
        (root / ".gitignore").write_text("ignore.txt\n")
        (root / ".env").write_text("secret\n")
        rows = self.db(*request, "", "")["text"].splitlines()
        for label in ("Staged change · " + path, "Modified · " + path, "Deleted · dir/data.txt", "Untracked · new.txt"):
            self.assertIn(label, rows)
        self.assertNotIn("Untracked · ignore.txt", rows)
        self.assertNotIn("Untracked · .env", rows)
        staged = self.db(*request, path, "staged")["text"]
        working = self.db(*request, path, "working")["text"]
        self.assertIn("-one\n+two", staged)
        self.assertNotIn("+three", staged)
        self.assertIn("-two\n+three", working)
        self.assertIn("-to delete", self.db(*request, "dir/data.txt", "working")["text"])
        self.git(root, "add", "-u", "dir/data.txt")
        self.assertIn("Staged deletion · dir/data.txt", self.db(*request, "", "")["text"])
        self.assertIn("-to delete", self.db(*request, "dir/data.txt", "staged")["text"])
        (root / path).write_text("sk-" + "p" * 30)
        self.db(*request, path, "working", fail=True)
        self.git(root, "add", path)
        (root / path).write_text("ok")
        self.db(*request, path, "staged", fail=True)
        self.db(*request, path, "working", fail=True)
        (root / ".git/index").write_bytes(b"")
        self.db(*request, "", "", fail=True)

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS index reader")
    def test_git_packed_delta_and_corruption(self):
        self.invoke("init", self.path)
        root = self.folder / "packed"
        root.mkdir()
        request = ("project-context", "review", root, "git")
        self.git(root, "init", "-q", "--object-format=sha1", "-b", "main")
        for i in range(5):
            (root / f"{i}.txt").write_text("".join(f"line {n:04d}\n" for n in range(1200)) + f"end {i}\n")
        self.git(root, "add", ".")
        self.git(root, "commit", "-qm", "original")
        self.git(root, "repack", "-ad", "--window=10")
        idx = next((root / ".git/objects/pack").glob("*.idx"))
        entries = [line.split() for line in self.git(root, "verify-pack", "-v", idx).decode().splitlines()]
        entry = next(row for row in entries if len(row) == 7 and row[1] == "blob")
        name = next(f"{i}.txt" for i in range(5)
                    if self.git(root, "rev-parse", f"HEAD:{i}.txt").decode().strip() == entry[0])
        with (root / name).open("a") as f:
            f.write("changed\n")
        self.assertIn("+changed", self.db(*request, name, "working")["text"])
        pack = idx.with_suffix(".pack")
        body = bytearray(pack.read_bytes())
        body[int(entry[4])] = 0
        pack.chmod(0o600)
        pack.write_bytes(body)
        self.db(*request, name, "working", fail=True)

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS index reader")
    def test_git_conflict_and_detached(self):
        self.invoke("init", self.path)
        root = self.folder / "conflict"
        root.mkdir()
        request = ("project-context", "review", root, "git")
        self.git(root, "init", "-q", "--object-format=sha1", "-b", "main")
        for branch in ("base", "topic", "main"):
            if branch == "topic":
                self.git(root, "checkout", "-qb", "topic")
            elif branch == "main":
                self.git(root, "checkout", "-q", "main")
            (root / "message.txt").write_text(branch + "\n")
            self.git(root, "add", "message.txt")
            self.git(root, "commit", "-qm", branch)
        self.git(root, "merge", "topic", conflict=True)
        before = (root / ".git/index").read_bytes()
        self.assertIn("Conflict · message.txt", self.db(*request, "", "")["text"])
        diff = self.db(*request, "message.txt", "working")["text"]
        self.assertIn("Ours → working tree", diff)
        self.assertIn("Theirs → working tree", diff)
        self.db(*request, "message.txt", "staged", fail=True)
        self.assertEqual((root / ".git/index").read_bytes(), before)
        self.git(root, "merge", "--abort")
        self.git(root, "checkout", "--detach", "HEAD")
        head = self.git(root, "rev-parse", "HEAD").decode().strip()
        self.assertEqual(self.db(*request, "", "")["head"], "Git HEAD: " + head)

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS sandbox")
    def test_filter_review(self):
        self.invoke("init", self.path)
        root = self.folder / "work"
        root.mkdir()
        file = root / "note.txt"
        file.write_text("one\n")
        request = ("desktop-filter","chat",root,"/usr/bin/wc","note.txt")
        pin = self.db(*request,"preview")["pin"]
        self.db("desktop-filter","other",root,"/usr/bin/wc","note.txt",pin,fail=True)
        self.db("desktop-filter","chat",root,"/bin/sh","note.txt","preview",fail=True)
        file.write_text("two lines\nhere\n")
        self.db(*request,pin,fail=True)
        self.db("policy-set","execute","*","deny")
        self.db(*request,"preview",fail=True)

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS sandbox")
    def test_filter_execution(self):
        self.invoke("init", self.path)
        (self.folder / "note.txt").write_text("two lines\nhere\n")
        request = ("desktop-filter","chat",self.folder,"/usr/bin/wc","note.txt")
        result = self.db(*request,self.db(*request,"preview")["pin"])
        self.assertEqual(result["exit"],0,result["stderr"])
        self.assertEqual(result["stdout"].split()[0],"2")

    def test_skill_snapshot(self):
        self.invoke("init", self.path)
        (self.folder / "SKILL.md").write_text("Check types")
        request = ("project-context","chat",self.folder,"skill")
        self.assertEqual(self.db(*request,"","")["text"],"SKILL.md")
        snapshot = self.db(*request,"SKILL.md","")["text"]
        self.assertIn("SHA-256",snapshot)
        self.assertTrue(snapshot.endswith("Check types"))
        (self.folder / "SKILL.md").write_text("x"*16001)
        self.db(*request,"SKILL.md","",fail=True)
        self.db(*request,"history.mars","",fail=True)

    def test_project_context(self):
        self.invoke("init", self.path)
        self.db("create", "coding")
        root = self.folder / "work"
        root.mkdir()
        (root / "main.rs").write_text("fn main() {}")
        (root / ".gitignore").write_text("secret.txt\n")
        (root / "secret.txt").write_text(MARK)
        preview = self.db("project-context", "coding", root, "file", "main.rs", "")
        self.assertEqual(preview["text"], "fn main() {}")
        self.assertFalse(preview["limited"])
        listing = self.db("project-context", "coding", root, "folder", "", "")
        self.assertEqual(listing["text"], "main.rs")
        self.assertEqual(self.db("project-context","coding",root,"glob","","*.rs")["text"], "main.rs")
        found = self.db("project-context", "coding", root, "search", "", "main")
        self.assertIn("main.rs:1:", found["text"])
        self.db("project-context", "coding", root, "file", "secret.txt", "", fail=True)
        self.invoke("db", self.path, "other", "project-context", "coding", root,
                    "file", "main.rs", "", fail=True)

    def test_project_file_review_and_restore(self):
        self.invoke("init", self.path)
        self.db("create","desk")
        root = self.folder / "code"
        root.mkdir()
        f = root / "main.swift"
        f.write_text("first\n")
        args = ["project-file","desk",root,f.name]
        doc = self.db(*args, "-", "open")
        self.assertEqual(doc["text"], "first\n")
        rev = doc["revision"]
        candidate = "second 🪐\n"
        review = self.db(*args, rev, "review", data=candidate)
        self.assertIn("second", review["diff"])
        self.assertEqual(f.read_text(), "first\n")
        pin = review["pin"]
        self.db(*args, rev, pin, data="changed", fail=True)
        self.db("project-file","elsewhere",root,f.name,rev,pin,data=candidate,fail=True)
        self.invoke("db",self.path,"elsewhere",*args,rev,pin,data=candidate,fail=True)
        f.write_text("external")
        self.db(*args, rev, pin, data=candidate, fail=True)
        self.assertEqual(f.read_text(), "external")
        f.write_text(doc["text"])
        saved = self.db(*args, rev, pin, data=candidate)
        self.assertEqual(f.read_text(),candidate)
        self.db(*args, rev, pin, data=candidate, fail=True)
        undo = self.db(*args,saved["revision"],"review",data=doc["text"])
        self.db(*args,saved["revision"],undo["pin"],data=doc["text"])
        self.assertEqual(f.read_text(),doc["text"])
        self.db(*args,"-","new",fail=True)
        (root/"alias").symlink_to(f)
        for name in ("alias","../outside",".env"):
            self.db("project-file","desk",root,name,"-","open",fail=True)
            self.db("project-file","desk",root,name,"-","new",fail=True)
        args[-1] = "extra.txt"
        new = self.db(*args,"-","new")
        result = self.db(*args,new["revision"],"review",data=candidate)
        self.db(*args,new["revision"],result["pin"],data=candidate)
        self.assertEqual((root/"extra.txt").read_text(),candidate)
        self.db("policy-set","write","*","deny")
        args[-1] = f.name
        self.db(*args,rev,pin,data=candidate,fail=True)

    def test_marsian_instructions_never_enter_timeline(self):
        self.invoke("init", self.path)
        prefix = MARK + "\n\n"
        # A connection failure still leaves the user turn available for recovery.
        self.invoke("chat", self.path, "marsian", "marsian-main", "local:1", "fixture",
                    "--marsian-prefix", str(len(prefix.encode())), data=prefix + "question", fail=True)
        rows = self.invoke("db", self.path, "marsian", "timeline", "marsian-main", str(2**63-1))
        self.assertEqual([r[2] for r in rows], ["question"])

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

    def schedule_review(self, name="first", kind="once", policy="coalesce", due=0, retries=1):
        return self.db("automation-create", name, name, kind, "300", str(due),
                       "Asia/Kolkata", policy, str(retries), "true", data=MARK)

    def test_schedule_review_is_durable_scoped_and_retried_only_once(self):
        self.invoke("init", self.path)
        self.assertTrue(self.schedule_review())
        self.assertEqual(self.db("automation-tick")["queued"], 1)
        self.assertEqual(self.db("automation-tick")["queued"], 0)
        board = self.db("automation-dashboard")
        self.assertNotIn(MARK, str(board))
        self.assertFalse(board["schedules"][0]["enabled"])
        self.assertEqual(board["schedules"][0]["zone"], "Asia/Kolkata")
        task = str(board["runs"][0]["task"])
        for operation, identifier in [("automation-review", task), ("automation-prompt", "first")]:
            self.invoke("db", self.path, "other", operation, identifier, fail=True)
        self.assertEqual(self.db("automation-review", task), MARK)
        self.db("automation-review", task, fail=True)
        self.assertTrue(self.db("finish", task, "failed", data="review failed"))
        self.assertTrue(self.db("automation-dashboard")["runs"][0]["retry"])
        self.db("automation-edit", "first", "changed", "once", "300", "0", "UTC",
                "coalesce", "1", "false", data="changed")
        retry = str(self.db("automation-retry", task))
        self.db("automation-retry", task, fail=True)
        self.assertEqual(self.db("automation-review", retry), MARK)
        self.db("finish", retry, "failed", data="review failed")
        self.db("automation-retry", retry, fail=True)
        backup = self.folder / "snapshot.mars"
        self.invoke("backup", self.path, backup)
        self.invoke("verify", backup)
        self.assertEqual(self.invoke("db", backup, "p", "automation-dashboard"), self.db("automation-dashboard"))
        self.assertTrue(self.db("automation-remove", "first"))
        self.assertEqual(len(self.db("automation-dashboard")["runs"]), 2)
        self.assertEqual(self.db("automation-dashboard")["schedules"], [])
        self.assertNotIn(MARK.encode(), self.path.read_bytes())

    def test_schedule_pause_wake_skip_and_competing_workers(self):
        from concurrent.futures import ThreadPoolExecutor
        self.invoke("init", self.path)
        self.schedule_review("once")
        self.schedule_review("late", policy="skip")
        self.schedule_review("wake", "wake")
        self.schedule_review("repeat", "interval")
        self.db("automation-set", "repeat", "false", "-")
        with ThreadPoolExecutor(max_workers=4) as executor:
            ticks = list(executor.map(lambda _: self.db("automation-tick"), range(4)))
        self.assertEqual(sum(r["queued"] for r in ticks), 1)
        self.assertEqual(sum(r["skipped"] for r in ticks), 1)
        self.assertEqual(self.db("automation-wake")["queued"], 1)
        self.assertEqual(self.db("automation-wake")["queued"], 0)
        self.db("automation-set", "repeat", "true", "-")
        self.assertEqual(self.db("automation-tick")["queued"], 1)
        board = self.db("automation-dashboard")
        repeat = next(r for r in board["schedules"] if r["id"] == "repeat")
        run = next(r for r in board["runs"] if r["name"] == "repeat")
        self.assertEqual(repeat["due"], run["due"] + 300)
        self.assertLessEqual(run["due"], run["at"])
        self.assertLess(run["at"], repeat["due"])
        self.assertEqual(repeat["due"] % 300, 0)
        self.db("automation-set", "repeat", "-", "0")
        self.assertEqual(self.db("automation-tick")["queued"], 0)
        self.assertTrue(self.db("finish", str(run["task"]), "cancelled", data="cancelled"))
        # A real clock can cross an interval boundary between CLI invocations.
        # A later occurrence is valid; the same occurrence must never repeat.
        queued = self.db("automation-tick")["queued"]
        runs = [r for r in self.db("automation-dashboard")["runs"] if r["name"] == "repeat"]
        self.assertIn(queued, (0, 1))
        self.assertEqual(len(runs), 1 + queued)
        self.assertEqual(runs[-1]["id"], run["id"])
        if queued:
            self.assertGreater(runs[0]["due"], run["due"])
            self.assertEqual(runs[0]["due"] % 300, 0)
            self.assertLessEqual(runs[0]["due"], runs[0]["at"])
            self.assertLess(runs[0]["at"], runs[0]["due"] + 300)
        self.db("automation-create", "bad", "bad", "shell", "300", "0", "UTC",
                "coalesce", "1", "true", data=MARK, fail=True)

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
        for level, target in [("invalid", "openai"), ("invalid", "openrouter")]:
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
