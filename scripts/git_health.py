#!/usr/bin/env python3
"""Read-only Git and GitHub contribution integrity audit for Mars."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

NOREPLY_RE = re.compile(r"^\d+\+[^@]+@users\.noreply\.github\.com$", re.IGNORECASE)
IGNORED_PREFIXES = ("backup/",)


def run_cmd(args: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args, cwd=str(cwd), text=True, capture_output=True, check=False
    )


def git(cwd: Path, *args: str) -> str:
    res = run_cmd(["git", *args], cwd)
    return res.stdout.strip() if res.returncode == 0 else ""


def git_lines(cwd: Path, *args: str) -> list[str]:
    out = git(cwd, *args)
    return [line for line in out.splitlines() if line]


def mask_email(email: str, *, redact: bool) -> str:
    if not redact or "@" not in email:
        return email
    local, domain = email.split("@", 1)
    if domain.lower() == "users.noreply.github.com":
        return f"<noreply>@{domain}"
    return f"{local[:2] if len(local) >= 2 else '*'}***@{domain}"


def parse_repo_slug(remote_url: str) -> str | None:
    cleaned = remote_url.strip().removesuffix(".git")
    match = re.search(r"github\.com[:/]([^/]+/[^/]+)$", cleaned)
    return match.group(1) if match else None


def resolve_canonical_ref(cwd: Path, canonical: str) -> str | None:
    for ref in (f"refs/remotes/origin/{canonical}", f"refs/heads/{canonical}"):
        res = run_cmd(["git", "rev-parse", "--verify", "--quiet", ref], cwd)
        if res.returncode == 0:
            return ref
    return None


def collect_refs(
    cwd: Path,
) -> tuple[dict[str, tuple[str, dt.datetime]], dict[str, tuple[str, dt.datetime]]]:
    heads: dict[str, tuple[str, dt.datetime]] = {}
    remotes: dict[str, tuple[str, dt.datetime]] = {}
    fmt = "--format=%(refname)\t%(objectname)\t%(committerdate:unix)"
    for line in git_lines(
        cwd, "for-each-ref", fmt, "refs/heads", "refs/remotes/origin"
    ):
        ref, sha, ts_str = line.split("\t")
        ts = dt.datetime.fromtimestamp(int(ts_str), tz=dt.UTC)
        if ref.startswith("refs/heads/"):
            heads[ref.removeprefix("refs/heads/")] = (sha, ts)
        elif ref.startswith("refs/remotes/origin/"):
            name = ref.removeprefix("refs/remotes/origin/")
            if name != "HEAD":
                remotes[name] = (sha, ts)
    return heads, remotes


def note(findings: list[dict[str, str]], sev: str, code: str, msg: str) -> None:
    findings.append({"severity": sev, "code": code, "message": msg})


def check_unpushed(
    cwd: Path,
    heads: dict[str, tuple[str, dt.datetime]],
    remotes: dict[str, tuple[str, dt.datetime]],
    findings: list[dict[str, str]],
) -> list[dict[str, Any]]:
    remote_refs = [f"refs/remotes/origin/{b}" for b in remotes]
    unpushed: list[dict[str, Any]] = []
    for branch, (sha, _ts) in sorted(heads.items()):
        spec = [f"refs/heads/{branch}"]
        if remote_refs:
            spec.extend(["--not", *remote_refs])
        commits = git_lines(cwd, "rev-list", *spec)
        if commits:
            unpushed.append(
                {"branch": branch, "commit_count": len(commits), "head": sha[:8]}
            )
            msg = f"Local branch {branch!r} has {len(commits)} unpushed commit(s)."
            note(findings, "warning", "unpushed_commits", msg)
    return unpushed


def check_divergence(
    cwd: Path,
    canonical: str,
    canonical_ref: str,
    stale_days: int,
    findings: list[dict[str, str]],
) -> dict[str, Any]:
    heads, remotes = collect_refs(cwd)
    unpushed = check_unpushed(cwd, heads, remotes, findings)
    cutoff = dt.datetime.now(dt.UTC) - dt.timedelta(days=stale_days)
    divergence, unmerged, stale = [], [], []

    for branch in sorted(set(heads) | set(remotes)):
        if branch == canonical:
            continue
        ref = (
            f"refs/remotes/origin/{branch}"
            if branch in remotes
            else f"refs/heads/{branch}"
        )
        _sha, ts = remotes.get(branch) or heads[branch]
        counts = git(
            cwd, "rev-list", "--left-right", "--count", f"{canonical_ref}...{ref}"
        )
        behind, ahead = (int(x) for x in counts.split()) if counts else (0, 0)
        entry = {
            "branch": branch,
            "behind_canonical": behind,
            "ahead_canonical": ahead,
            "last_commit_utc": ts.strftime("%Y-%m-%d"),
        }
        divergence.append(entry)
        if ahead > 0 and not branch.startswith(IGNORED_PREFIXES):
            unmerged.append(entry)
        if ts < cutoff and not branch.startswith(IGNORED_PREFIXES):
            stale.append(entry)

    all_refs = [f"refs/heads/{b}" for b in heads] + [
        f"refs/remotes/origin/{b}" for b in remotes
    ]
    unreachable = (
        len(git_lines(cwd, "rev-list", *all_refs, "--not", canonical_ref))
        if all_refs
        else 0
    )
    if unreachable > 0:
        msg = (
            f"{unreachable} unique commit(s) across {len(unmerged)} non-backup "
            f"branch(es) are not reachable from {canonical!r}."
        )
        note(findings, "info", "commits_outside_canonical", msg)
    if stale:
        names = ", ".join(b["branch"] for b in stale[:5])
        msg = f"{len(stale)} stale branch(es) (>{stale_days}d): {names}."
        note(findings, "info", "stale_branches", msg)
    return {
        "unpushed": unpushed,
        "divergence": divergence,
        "unmerged": unmerged,
        "stale": stale,
        "unreachable": unreachable,
    }


def check_author(
    cwd: Path,
    canonical: str,
    canonical_ref: str | None,
    redact: bool,
    findings: list[dict[str, str]],
) -> dict[str, Any]:
    name = git(cwd, "config", "user.name")
    email = git(cwd, "config", "user.email")
    if not name or not email:
        note(findings, "warning", "missing_git_author_config", "Git author not set.")
    seen: set[str] = set()
    if canonical_ref:
        seen.update(git_lines(cwd, "log", "-n", "100", "--format=%ae", canonical_ref))
    mismatched = [
        mask_email(e, redact=redact)
        for e in sorted(seen)
        if email and e.lower() != email.lower() and not NOREPLY_RE.match(e)
    ]
    if mismatched:
        msg = (
            f"Recent commits on {canonical!r} use other emails: {', '.join(mismatched)}"
        )
        note(findings, "warning", "author_email_mismatch", msg)
    return {
        "user_name_set": bool(name),
        "user_email": mask_email(email, redact=redact) if email else None,
        "recent_author_email_count": len(seen),
        "mismatched_recent_emails": mismatched,
    }


def inspect_local(
    cwd: Path, canonical: str, stale_days: int, redact: bool
) -> dict[str, Any]:
    findings: list[dict[str, str]] = []
    origin_head = git(cwd, "symbolic-ref", "--short", "refs/remotes/origin/HEAD")
    if origin_head and origin_head != f"origin/{canonical}":
        msg = f"origin/HEAD is {origin_head!r}, expected origin/{canonical!r}."
        note(findings, "error", "default_branch_mismatch", msg)
    specs = git_lines(cwd, "config", "--get-all", "remote.origin.fetch")
    if specs and not any("refs/heads/*" in s for s in specs):
        note(
            findings,
            "warning",
            "single_branch_fetch_refspec",
            "remote.origin.fetch does not track all branches.",
        )

    canonical_ref = resolve_canonical_ref(cwd, canonical)
    if canonical_ref:
        div = check_divergence(cwd, canonical, canonical_ref, stale_days, findings)
        count = len(git_lines(cwd, "rev-list", canonical_ref))
    else:
        note(findings, "error", "missing_canonical_branch", f"{canonical!r} not found.")
        heads, remotes = collect_refs(cwd)
        div = {
            "unpushed": check_unpushed(cwd, heads, remotes, findings),
            "divergence": [],
            "unmerged": [],
            "stale": [],
            "unreachable": 0,
        }
        count = 0

    return {
        "canonical_branch": canonical,
        "origin_head": origin_head or None,
        "canonical_commit_count": count,
        "unreachable_commit_count": div["unreachable"],
        "unpushed_branches": div["unpushed"],
        "unmerged_branches": div["unmerged"],
        "stale_branches": div["stale"],
        "branch_divergence": div["divergence"],
        "author_config": check_author(cwd, canonical, canonical_ref, redact, findings),
        "findings": findings,
    }


def check_open_prs(
    cwd: Path, slug: str, canonical: str, findings: list[dict[str, str]]
) -> tuple[int, list[dict[str, Any]]]:
    fields = "number,baseRefName,headRefName,isDraft"
    res = run_cmd(
        [
            "gh",
            "pr",
            "list",
            "-R",
            slug,
            "--state",
            "open",
            "--limit",
            "50",
            "--json",
            fields,
        ],
        cwd,
    )
    if res.returncode != 0 or not res.stdout.strip():
        return 0, []
    prs = json.loads(res.stdout)
    wrong = []
    for pr in prs:
        if pr.get("baseRefName") != canonical:
            wrong.append(
                {
                    "number": pr["number"],
                    "head": pr["headRefName"],
                    "base": pr["baseRefName"],
                    "is_draft": pr.get("isDraft", False),
                }
            )
            msg = (
                f"Open PR #{pr['number']} ({pr['headRefName']}) targets "
                f"{pr['baseRefName']!r} instead of {canonical!r}."
            )
            note(findings, "warning", "pr_wrong_target", msg)
    return len(prs), wrong


def inspect_github(
    cwd: Path, slug: str, canonical: str
) -> tuple[dict[str, Any], list[dict[str, str]]]:
    findings: list[dict[str, str]] = []
    if not shutil.which("gh"):
        return {"available": False, "reason": "gh CLI not installed"}, findings
    repo_res = run_cmd(["gh", "api", f"repos/{slug}"], cwd)
    if repo_res.returncode != 0:
        return {"available": False, "reason": "gh API unavailable"}, findings

    data = json.loads(repo_res.stdout)
    gh_def = data.get("default_branch")
    merge_ok = data.get("allow_merge_commit")
    squash_ok = data.get("allow_squash_merge")
    rebase_ok = data.get("allow_rebase_merge")

    if gh_def != canonical:
        msg = f"GitHub default_branch is {gh_def!r}, expected {canonical!r}."
        note(findings, "error", "github_default_branch_drift", msg)
    if not merge_ok:
        note(findings, "warning", "merge_commits_disabled", "Merge commits disabled.")
    if squash_ok:
        note(findings, "warning", "squash_merge_enabled", "Squash merge enabled.")
    if rebase_ok:
        note(findings, "info", "rebase_merge_enabled", "Rebase merge enabled.")

    open_prs, wrong = check_open_prs(cwd, slug, canonical, findings)
    prot = run_cmd(["gh", "api", f"repos/{slug}/branches/{canonical}/protection"], cwd)
    if prot.returncode == 0:
        protection = "protected"
    elif "404" in prot.stderr:
        protection = "unprotected"
        note(
            findings,
            "warning",
            "canonical_branch_unprotected",
            f"{canonical!r} unprotected.",
        )
    else:
        protection = "unverified"

    return {
        "available": True,
        "repo": slug,
        "default_branch": gh_def,
        "allow_merge_commit": merge_ok,
        "allow_squash_merge": squash_ok,
        "allow_rebase_merge": rebase_ok,
        "main_protection": protection,
        "open_pr_count": open_prs,
        "wrong_target_prs": wrong,
    }, findings


def render_human(report: dict[str, Any]) -> str:
    loc = report["local"]
    lines = [
        f"Mars Git Health Audit ({report['repo_path']})",
        f"Canonical branch: {loc['canonical_branch']} ({loc['canonical_commit_count']} commits)",
        f"origin/HEAD: {loc['origin_head'] or 'unset'}",
        f"Commits outside canonical: {loc['unreachable_commit_count']}",
        f"Unpushed local branches: {len(loc['unpushed_branches'])}",
        f"Unmerged non-backup branches: {len(loc['unmerged_branches'])}",
        f"Stale branches: {len(loc['stale_branches'])}",
    ]
    gh = report.get("github", {})
    if gh.get("available"):
        lines.append(
            f"GitHub ({gh['repo']}): default={gh['default_branch']}, "
            f"merge={gh['allow_merge_commit']}, squash={gh['allow_squash_merge']}, "
            f"rebase={gh['allow_rebase_merge']}, protection={gh['main_protection']}, "
            f"open_prs={gh['open_pr_count']}"
        )
    else:
        lines.append(f"GitHub API: skipped ({gh.get('reason', 'offline')})")
    findings = report["findings"]
    if not findings:
        lines.append("Findings: none (repository health checks passed)")
    else:
        lines.append(f"Findings ({len(findings)}):")
        lines.extend(
            f"  [{f['severity'].upper()}] {f['code']}: {f['message']}" for f in findings
        )
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Audit Mars Git workflow health.")
    parser.add_argument("--repo", default=".", help="Path to Git repository")
    parser.add_argument("--canonical-branch", default="main", help="Canonical branch")
    parser.add_argument("--stale-days", type=int, default=14, help="Stale threshold")
    parser.add_argument(
        "--json", action="store_true", dest="as_json", help="JSON output"
    )
    parser.add_argument("--offline", action="store_true", help="Skip GitHub API")
    parser.add_argument("--ci", action="store_true", help="Redact emails in output")
    parser.add_argument("--strict", action="store_true", help="Fail on errors")
    args = parser.parse_args(argv)

    repo_path = Path(args.repo).resolve()
    redact = args.ci or bool(os.environ.get("GITHUB_ACTIONS"))
    local_report = inspect_local(
        repo_path, args.canonical_branch, args.stale_days, redact
    )
    findings = list(local_report.pop("findings"))

    gh_report: dict[str, Any] = {"available": False, "reason": "offline mode"}
    if not args.offline:
        remote = git(repo_path, "remote", "get-url", "origin")
        slug = os.environ.get("GITHUB_REPOSITORY") or parse_repo_slug(remote)
        if slug:
            gh_report, gh_findings = inspect_github(
                repo_path, slug, args.canonical_branch
            )
            findings.extend(gh_findings)
        else:
            gh_report = {"available": False, "reason": "no GitHub origin remote"}

    report = {
        "repo_path": str(repo_path),
        "local": local_report,
        "github": gh_report,
        "findings": findings,
    }
    print(json.dumps(report, indent=2) if args.as_json else render_human(report))
    has_err = any(item["severity"] == "error" for item in findings)
    return 1 if args.strict and has_err else 0


if __name__ == "__main__":
    sys.exit(main())
