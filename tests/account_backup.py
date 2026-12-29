"""Black-box checks for secret-free local account export/import."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "target" / os.getenv("PROFILE", "debug") / "mars-core"
MARK = "account-private-🪐-7419"


class AccountBackup(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.path = self.folder / "history.mars"
        self.other = self.folder / "other.mars"
        self.key = os.urandom(32)
        self.run_cli("init", self.path)
        self.run_cli("init", self.other)

    def run_cli(self, *args, data=b"", key=None, fail=False):
        if isinstance(data, str):
            data = data.encode()
        result = subprocess.run([BIN, "--vault", *args], check=False, capture_output=True, timeout=20,
                                input=(self.key if key is None else key) + data)
        self.assertNotIn(MARK.encode(), result.stderr)
        if fail:
            self.assertNotEqual(result.returncode, 0, result.stdout)
            return result
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def db(self, path, *args, **kwargs):
        return self.run_cli("db", path, "p", *args, **kwargs)

    def seed(self, path, session="s", body=MARK):
        self.db(path, "create", session, data=body)
        self.db(path, "append", session, "user", data=body)
        self.db(path, "append", session, "assistant", data="reply " + body)
        self.db(path, "remember", "note", data=body)

    def test_export_and_merge_import(self):
        self.seed(self.path)
        self.db(self.path, "create", "existing", data="keep")
        exported = json.loads(self.db(self.path, "account-export").stdout)
        self.assertEqual(exported["schema"], 7)
        self.assertEqual([p["id"] for p in exported["projects"]], ["p"])
        by_id = {s["id"]: s for s in exported["sessions"]}
        self.assertEqual(set(by_id), {"s", "existing"})
        self.assertEqual([m["role"] for m in by_id["s"]["messages"]], ["user", "assistant"])
        self.assertEqual([m["id"] for m in by_id["s"]["messages"]], [1, 2])
        self.assertEqual(exported["memories"][0]["name"], "note")
        serialized = json.dumps(exported).lower()
        for forbidden in ("credentials", "apikey", "api_key", "token", "secret"):
            self.assertNotIn(forbidden, serialized)

        self.db(self.other, "create", "existing", data="other")
        self.db(self.other, "append", "existing", "user", data="other-message")
        source = self.folder / "export.json"
        source.write_text(json.dumps(exported))
        merged = json.loads(self.db(self.other, "account-import", str(source)).stdout)
        self.assertEqual(merged, {"projects": 0, "sessions": 1, "messages": 2,
                                  "memories": 1, "skipped_sessions": 1})
        imported_history = json.loads(self.db(self.other, "history", "s").stdout)
        self.assertEqual(imported_history[0][2], "reply " + MARK)
        self.assertEqual(imported_history[1][2], MARK)
        self.assertEqual(json.loads(self.db(self.other, "recall", "note").stdout), MARK)
        self.assertEqual(json.loads(self.db(self.other, "history", "existing").stdout)[0][2], "other-message")

        # Re-importing is idempotent: colliding sessions are skipped, existing
        # memory values and conversations are kept.
        merged = json.loads(self.db(self.other, "account-import", str(source)).stdout)
        self.assertEqual(merged, {"projects": 0, "sessions": 0, "messages": 0,
                                  "memories": 0, "skipped_sessions": 2})
        self.assertEqual(json.loads(self.db(self.other, "recall", "note").stdout), MARK)

        # The source vault is unchanged and still readable.
        source_history = json.loads(self.db(self.path, "history", "s").stdout)
        self.assertEqual([row[2] for row in source_history], ["reply " + MARK, MARK])

    def test_malformed_and_unsafe_documents_rejected_atomically(self):
        self.seed(self.path)
        exported = json.loads(self.db(self.path, "account-export").stdout)
        session = exported["sessions"][0]
        cases = [
            b"not json",
            b"[]",
            json.dumps({}).encode(),
            json.dumps({**exported, "schema": 0}).encode(),
            json.dumps({**exported, "schema": 8}).encode(),
            json.dumps({**exported, "projects": "p"}).encode(),
            json.dumps({**exported, "projects": [{"id": "a/b", "name": "bad"}]}).encode(),
            json.dumps({**exported, "projects": [{"id": "..", "name": "bad"}]}).encode(),
            json.dumps({**exported, "projects": [{"id": "", "name": "bad"}]}).encode(),
            json.dumps({**exported, "projects": [{"id": "new", "name": "dirty\nname"}]}).encode(),
            json.dumps({**exported, "projects": [{"id": "new", "name": "a"},
                                                {"id": "new", "name": "b"}]}).encode(),
            json.dumps({**exported, "sessions": [{**session, "project": "missing"}]}).encode(),
            json.dumps({**exported, "sessions": [{**session, "id": "x"}, {**session, "id": "x"}]}).encode(),
            json.dumps({**exported, "sessions": [{**session, "id": "../escape"}]}).encode(),
            json.dumps({**exported, "sessions": [{**session, "messages": [
                {"role": "root", "body": "x"}]}]}).encode(),
            json.dumps({**exported, "memories": [{"project": "missing", "name": "k",
                                                 "value": "v", "source": "s", "expires": None}]}).encode(),
            json.dumps({**exported, "memories": [{"project": "p", "name": "",
                                                 "value": "v", "source": "s", "expires": None}]}).encode(),
            json.dumps({**exported, "memories": [{"project": "p", "name": "k",
                                                 "value": "v", "source": "s", "expires": "soon"}]}).encode(),
        ]
        # A valid new project mixed with an invalid session must not be applied.
        partial = json.loads(json.dumps(exported))
        partial["projects"].append({"id": "new", "name": "new"})
        partial["sessions"][0]["project"] = "missing"
        cases.append(json.dumps(partial).encode())
        source = self.folder / "bad.json"
        for index, payload in enumerate(cases):
            source.write_bytes(payload)
            before = self.db(self.other, "account-export").stdout
            result = self.run_cli("db", self.other, "p", "account-import", str(source), fail=True)
            self.assertEqual(result.stdout, b"", index)
            self.assertEqual(self.db(self.other, "account-export").stdout, before, index)
        missing = self.folder / "missing.json"
        self.db(self.other, "account-import", str(missing), fail=True)
        # Importing never treats backup identifiers as filesystem paths.
        self.assertFalse((self.folder / "escape").exists())
        self.assertEqual({p.name for p in self.folder.iterdir()},
                         {"history.mars", "other.mars", "bad.json"})

    def test_import_rejects_non_regular_sources(self):
        folder = self.folder / "dir"
        folder.mkdir()
        self.db(self.other, "account-import", str(folder), fail=True)
        link = self.folder / "link.json"
        try:
            link.symlink_to(folder)
        except OSError:
            pass
        else:
            self.db(self.other, "account-import", str(link), fail=True)


if __name__ == "__main__":
    unittest.main()
