"""Plugin registry lifecycle and hub validation with disposable data."""
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "target" / os.getenv("PROFILE", "debug") / "mars-core"

COUNTER = {
    "id": "source-stats", "name": "Source Stats",
    "description": "Counts source files", "version": "1.0.0",
    "author": "Mars Test", "runtime": "declarative-1", "entry": "main",
    "min_mars": "0.1.0", "permissions": ["files.read"],
    "tools": [{"name": "count", "description": "Count files",
               "steps": [{"op": "count_files", "extensions": ["rs"],
                          "max_depth": 3}]}],
    "limits": {"max_output_bytes": 65536},
}

SHOUT = {
    "id": "shout-text", "name": "Shout", "description": "Uppercase text",
    "version": "0.1.0", "author": "Mars Test", "runtime": "declarative-1",
    "entry": "main", "min_mars": "0.1.0", "permissions": ["text.transform"],
    "tools": [{"name": "shout", "description": "Uppercase",
               "steps": [{"op": "transform_text", "operation": "uppercase"}]}],
    "limits": {"max_output_bytes": 65536},
}


class Plugins(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.registry = self.root / "plugins"
        self.fixture = self.root / "fixture"
        (self.fixture / "sub").mkdir(parents=True)
        (self.fixture / "a.rs").write_text("fn main() {}\n")
        (self.fixture / "sub" / "b.rs").write_text("fn x() {}\n")
        (self.fixture / "notes.txt").write_text("ignore\n")

    def invoke(self, *args, data="", fail=False):
        result = subprocess.run([BIN, *args], check=False,
                                input=data.encode(), capture_output=True,
                                timeout=20)
        if fail:
            self.assertNotEqual(result.returncode, 0, result.stdout)
            return None
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_validate_test_install_run_disable_tamper_rollback_remove(self):
        report = self.invoke("plugin-validate", data=json.dumps(COUNTER))
        self.assertTrue(report["ok"])
        self.assertEqual(report["tools"], ["count"])
        test = self.invoke("plugin-test", data=json.dumps(COUNTER) + "\n" +
                        json.dumps({"root": str(self.fixture)}))
        self.assertEqual(test["result"]["files"], 2)

        installed = self.invoke("plugin-install", str(self.registry),
                             data=json.dumps(COUNTER))
        self.assertEqual(installed["version"], 1)
        listing = self.invoke("plugin-list", str(self.registry))
        self.assertEqual([p["id"] for p in listing], ["source-stats"])
        self.assertTrue(listing[0]["enabled"])

        out = self.invoke("plugin-run", str(self.registry), "source-stats",
                       "count", data=json.dumps({"root": str(self.fixture)}))
        self.assertEqual(out["result"]["by_extension"]["rs"], 2)

        # An update installs version 2; rollback returns to version 1.
        updated = dict(COUNTER, description="Counts Rust files")
        self.invoke("plugin-install", str(self.registry), data=json.dumps(updated))
        rolled = self.invoke("plugin-rollback", str(self.registry), "source-stats")
        self.assertEqual(rolled["version"], 1)

        # Tampering with the stored manifest fails the integrity check.
        manifest = (self.registry / "source-stats" / "v1" / "manifest.json")
        original = manifest.read_text()
        manifest.write_text(original.replace("Source Stats", "Tampered"))
        self.invoke("plugin-run", str(self.registry), "source-stats", "count",
                 data=json.dumps({"root": str(self.fixture)}), fail=True)
        manifest.write_text(original)

        # Disabled plugins refuse to run; re-enabling restores execution.
        self.invoke("plugin-set", str(self.registry), "source-stats", "false")
        self.invoke("plugin-run", str(self.registry), "source-stats", "count",
                 data=json.dumps({"root": str(self.fixture)}), fail=True)
        self.invoke("plugin-set", str(self.registry), "source-stats", "true")
        self.invoke("plugin-run", str(self.registry), "source-stats", "count",
                 data=json.dumps({"root": str(self.fixture)}))

        removed = self.invoke("plugin-remove", str(self.registry), "source-stats")
        self.assertTrue(removed["removed"])
        self.assertEqual(self.invoke("plugin-list", str(self.registry)), [])

    def test_registry_links_and_missing_state_fail_closed(self):
        name = SHOUT["id"]
        folder = self.registry / name
        self.registry.mkdir()
        folder.symlink_to(self.fixture)
        self.invoke("plugin-install", str(self.registry), data=json.dumps(SHOUT), fail=True)
        self.assertFalse((self.fixture / "current").exists())
        folder.unlink()
        self.invoke("plugin-install", str(self.registry), data=json.dumps(SHOUT))
        enable = folder / "enabled"
        enable.unlink()
        self.invoke("plugin-run", str(self.registry), name, "shout", data="{}", fail=True)
        outside = self.fixture / "outside"
        outside.write_text("1")
        for link in (enable.symlink_to, enable.hardlink_to):
            link(outside)
            self.invoke("plugin-set", str(self.registry), name, "false", fail=True)
            self.invoke("plugin-run", str(self.registry), name, "shout", data='{"text":"hello"}', fail=True)
            self.assertEqual(outside.read_text(), "1")
            enable.unlink()

    def test_text_plugin_and_rejections(self):
        out = self.invoke("plugin-test", data=json.dumps(SHOUT) + "\n" +
                       json.dumps({"text": "hello"}))
        self.assertEqual(out["result"]["text"], "HELLO")

        evil = json.loads(json.dumps(COUNTER))
        evil["tools"][0]["steps"][0] = {"op": "exec", "command": "rm -rf /"}
        self.invoke("plugin-validate", data=json.dumps(evil), fail=True)

        escalated = dict(COUNTER, permissions=["network"])
        self.invoke("plugin-validate", data=json.dumps(escalated), fail=True)

        unrequested = json.loads(json.dumps(SHOUT))
        unrequested["tools"][0]["steps"][0] = {
            "op": "count_files", "extensions": ["rs"]}
        self.invoke("plugin-validate", data=json.dumps(unrequested), fail=True)

        self.invoke("plugin-run", str(self.registry), "nope", "count",
                 data="{}", fail=True)

    def test_documentation_analyzer_plugin(self):
        docs = {
            "id": "doc-analyzer", "name": "Doc Analyzer",
            "description": "Summarizes Markdown structure",
            "version": "0.2.0", "author": "Mars Test",
            "runtime": "declarative-1", "entry": "main", "min_mars": "0.1.0",
            "permissions": ["docs.analyze"],
            "tools": [{"name": "analyze", "description": "Headings and stats",
                       "steps": [{"op": "analyze_text",
                                  "operation": "headings", "limit": 10}]}],
            "limits": {"max_output_bytes": 65536},
        }
        text = "# Title\nIntro words here.\n## Install\nRun it.\n"
        out = self.invoke("plugin-test", data=json.dumps(docs) + "\n" +
                       json.dumps({"text": text}))
        self.assertEqual(out["result"]["headings"], ["# Title", "## Install"])
        self.invoke("plugin-install", str(self.registry), data=json.dumps(docs))
        ran = self.invoke("plugin-run", str(self.registry), "doc-analyzer",
                       "analyze", data=json.dumps({"text": text}))
        self.assertEqual(ran["result"]["headings"], ["# Title", "## Install"])

    def test_hub_compat_and_repo_validation(self):
        small = self.invoke("hub-compat", "1200000000", "8589934592",
                         "100000000000", "4096")
        self.assertEqual(small["category"], "recommended")
        huge = self.invoke("hub-compat", "40000000000", "8589934592",
                        "100000000000", "8192")
        self.assertEqual(huge["category"], "not_recommended")
        self.assertEqual(huge["estimate_bytes"] > 40_000_000_000, True)
        self.invoke("hub-model", "../escape", fail=True)
        self.invoke("hub-model", "https://evil.example/x", fail=True)


if __name__ == "__main__":
    unittest.main()
