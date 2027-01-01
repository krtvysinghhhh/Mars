#!/usr/bin/env python3
"""Focused offline unit tests for scripts/git_health.py."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "git_health.py"


def run_git(cwd: Path, *args: str) -> str:
    res = subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        text=True,
        capture_output=True,
        check=True,
    )
    return res.stdout.strip()


class GitHealthTests(unittest.TestCase):
    def test_detects_unpushed_and_unreachable_commits(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bare = root / "origin.git"
            work = root / "work"
            bare.mkdir()
            work.mkdir()

            run_git(bare, "init", "--bare", "--initial-branch=main")
            run_git(work, "init", "--initial-branch=main")
            run_git(work, "config", "user.name", "Test Author")
            run_git(work, "config", "user.email", "author@example.com")
            run_git(work, "remote", "add", "origin", str(bare))

            (work / "README.md").write_text("hello\n", encoding="utf-8")
            run_git(work, "add", "README.md")
            run_git(work, "commit", "-m", "Initial commit")
            run_git(work, "push", "-u", "origin", "main")
            run_git(work, "remote", "set-head", "origin", "main")

            # Create an unpushed feature branch commit
            run_git(work, "checkout", "-b", "feat/demo")
            (work / "demo.txt").write_text("demo\n", encoding="utf-8")
            run_git(work, "add", "demo.txt")
            run_git(work, "commit", "-m", "Add demo file")

            res = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--repo",
                    str(work),
                    "--offline",
                    "--json",
                    "--ci",
                ],
                text=True,
                capture_output=True,
                check=True,
            )
            payload = json.loads(res.stdout)
            codes = {item["code"] for item in payload["findings"]}
            self.assertEqual(payload["local"]["canonical_commit_count"], 1)
            self.assertEqual(payload["local"]["unreachable_commit_count"], 1)
            self.assertIn("unpushed_commits", codes)
            self.assertIn("commits_outside_canonical", codes)
            self.assertEqual(
                payload["local"]["author_config"]["user_email"], "au***@example.com"
            )

    def test_detects_single_branch_fetch_refspec_drift(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            work = root / "work"
            work.mkdir()
            run_git(work, "init", "--initial-branch=main")
            run_git(work, "config", "user.name", "Test Author")
            run_git(work, "config", "user.email", "author@example.com")
            run_git(
                work,
                "config",
                "remote.origin.fetch",
                "+refs/heads/main:refs/remotes/origin/main",
            )
            (work / "a.txt").write_text("a\n", encoding="utf-8")
            run_git(work, "add", "a.txt")
            run_git(work, "commit", "-m", "Init")

            res = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--repo",
                    str(work),
                    "--offline",
                    "--json",
                ],
                text=True,
                capture_output=True,
                check=True,
            )
            payload = json.loads(res.stdout)
            codes = {item["code"] for item in payload["findings"]}
            self.assertIn("single_branch_fetch_refspec", codes)


if __name__ == "__main__":
    unittest.main()
