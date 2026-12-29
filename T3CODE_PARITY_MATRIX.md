# T3 Code parity matrix (Mars)

Upstream: `pingdotgg/t3code` (MIT), branch `main`, inspected 2026-12-29 via GitHub API tree (47,699 paths). Module-level inventory: `reports/t3code-feature-inventory.csv` (37 features). Unified deduped matrix: `reports/unified-feature-matrix.csv` (580 rows: 543 OpenCode + 37 T3, 13 text-overlaps).

| Area | Mars status |
|---|---|
| Terminal (PTY) | Implemented this pass (`Terminal.swift`, forkpty) — physical acceptance pending |
| Git/worktrees | Partial (existing restricted git adapter; worktree commands via adapter) |
| Providers/ACP | Partial (existing provider registry; ACP only where installed) |
| Orchestration/subagents | Partial (Plan/Build, bounded agent runs) |
| Scheduling/MCP/policy/secrets | Partial→existing subsystems |
| Speech | UNTESTED (no native dictation wire-up verified) |
| SSH/remote/relay/cloud/device | BLOCKED by product scope decision (desktop-only, no fake URLs) — documented, not hidden |
| WSL | Not applicable (macOS-only product) |
| Updates/telemetry | Telemetry: none added. Updates: Homebrew cask (manual workflow) |

Counts: previously complete (verified) — see unified matrix classifications; do not sum duplicates. Untested implementations are **not** counted as verified.
