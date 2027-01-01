# Mars Agent Instructions

These rules apply to every human contributor and coding agent operating in `krtvysinghhhh/Mars`.

## Branch Architecture

- `main` — canonical, stable default branch. All completed and verified work integrates here.
- `feat/*` — feature development.
- `fix/*` — bug fixes.
- `platform/*` — platform-specific development (for example, `platform/windows-foundation`).
- `release/*` — release preparation and packaging.
- `integration/*` — temporary multi-branch integration work when necessary.

## Mandatory Git Workflow

1. **Inspect state first**: Check `git status`, active branch, stashes, and `git worktree list` before modifying files.
2. **Synchronize safely**: Fetch `origin` and synchronize from `origin/main` without overwriting unrelated local edits.
3. **Preserve unrelated work**: Never discard, revert, or stage unrelated user modifications or concurrent worktree changes.
4. **Use a scoped branch**: Do not develop directly on `main` unless explicitly authorized; branch from `main` using the prefixes above.
5. **Create atomic commits**: Commit coherent engineering units at logical implementation boundaries. Do not commit every individual file edit, and do not bundle an entire large session into one monolithic commit.
6. **Separate concerns**: Keep unrelated features, bug fixes, refactors, and documentation updates in separate commits.
7. **Write accurate commit messages**: Use clear, technically accurate subjects and bodies describing what changed and why.
8. **Verify before committing**: Run targeted build, lint, and test checks relevant to the changed subsystem before committing.
9. **Push completed work**: Push committed branch work to `origin` so no completed work remains local-only.
10. **Target `main` in PRs**: Create or update a pull request targeting `main`.
11. **Use history-preserving merges**: Integrate completed work into `main` via normal merge commits (or fast-forward when linear). Do not squash-merge or rebase-merge away individual commit history.
12. **Preserve commit ancestry**: Never force-push, destructively reset, or rewrite published commit history without explicit owner approval.
13. **Report remaining unmerged work**: Before ending a session, explicitly report any local uncommitted files, unpushed commits, or unmerged branches.
14. **Do not strand completed work**: Completed, verified branches must be reviewed and merged into `main` rather than abandoned.
15. **Never fabricate activity**: Never create empty commits, backdated commits, or artificial splits solely to inflate contribution counts.

## Author Attribution

- Commits authored on behalf of the repository owner must use the owner's configured Git identity (`user.name` and a verified GitHub email or GitHub-provided noreply email).
- Preserve legitimate third-party and AI `Co-Authored-By` trailers when applicable.
- Never rewrite published commit authorship without explicit approval.

## Repository Health & Safety Boundaries

- Run `python3 scripts/git_health.py` to audit branch divergence, unpushed commits, stale branches, author configuration, and PR targets.
- Never commit secrets, API keys, Keychain items, Firebase private credentials, or user application data.
- Never bypass macOS/Windows security boundaries, signing requirements, or CI checks.
