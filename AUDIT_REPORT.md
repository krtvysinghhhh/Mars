# Audit report — Mars at `d437fea` (2026-12-25)

Scope: repository state, build health, tests, security-relevant paths, performance
evidence and documentation accuracy. Method: source inspection plus executed
commands on the physical M2; no GUI automation this session until the consolidated
final pass. Prior physical evidence (2026-12-24) is cited where it exists.

## Repository state

- Branch `dev/headless-core`, clean tree at takeover after fast-forward
  `88aac6b → d437fea` (2 Codex commits). No stashes. No Codex process was modifying
  the tree (only the ChatGPT/Codex desktop app itself was running).
- PR #1 remains a draft. CI for `d437fea`: Ubuntu passed on both runs; macOS jobs
  were still queued at audit time (GitHub arm64 capacity delays are common; two
  earlier cancellations at `558a368` never acquired a runner and passed on rerun).

## Build and tests (executed 2026-12-25)

| Check | Result |
|---|---|
| `cargo fmt --check` | pass |
| `cargo clippy --locked --all-targets -- -D warnings` | pass |
| `cargo test --locked` | pass — 38 tests, 1 ignored (opt-in profile) |
| `sh scripts/mac.sh` | pass — bundle, ad-hoc signing, Swift runner integration |
| `sh scripts/verify.sh` | pass at `558a368`; rerun recorded in TEST_REPORT.md updates |

RunnerCheck covers: streaming, stop→draft→discard, rename (new), dead-provider
`errorText` (new), credential mismatch rejection before launch, catalog scan with
directory-alias rejection, GGUF plan/select, second-worker refusal, vault verify.

## Defects found in this audit

1. **Documentation duplication**: `FEATURE_PARITY.md` (2026-12-24, v2.6.7 ref
   `e78283a`) and `OPENCODE_PARITY_MATRIX.md` (Codex, upstream `990ce89a`) overlap.
   Disposition: keep both, cross-referenced; the latter is canonical for capability
   detail, the former for the release-tag snapshot. No code impact.
2. **Missing handoff/design docs**: HANDOFF.md, DESIGN_PARITY_MATRIX.md,
   AUDIT_REPORT.md and RELEASE_NOTES.md did not exist. Created this session.
3. **Spec deviations** (documented, not silently "fixed"): window default/min sizes
   and inspector width differ from the Stitch spec; no airgap toggle (per-message
   network consent instead); no divider double-click reset. See DESIGN_PARITY_MATRIX.md.
4. **Known inherited defect, reproduced 2026-12-24 and queued-fixed**: timeline load
   dropped while a helper was active. Fix (`pendingTimeline`) is in `e921b4d`;
   physical recheck at HEAD is part of the final pass.
5. **Open by design/disabled**: automatic task execution, agent registry, terminal,
   MCP/plugins — controls that exist are wired to real (non-executing) operations;
   nothing is simulated.

## Security observations

- Vault key handling unchanged: Keychain-backed, injected synthetic keys in test
  builds only; no credentials in logs/commits (RunnerCheck asserts mismatch rejection
  before process launch; malformed-token regression exists in the Python suites).
- Network: app has no listener; outbound calls only to user-selected providers/
  loopback endpoints; cloud sends require per-message consent state.
- Attachment policy: rooted, no-follow reads; canonical-path enforcement for scans
  and vault parents (alias regressions covered).
- Signing: ad-hoc only. Developer ID/notarization remains an external blocker.

## Performance observations

- Idle footprint 43 MB / RSS 86.6 MB measured 2026-12-23 (single instance, no helper).
- Bonsai 9B Metal decode ≈20 tok/s via existing patched llama-server (2026-12-24);
  stock llama.cpp 1.1.1 cannot load tensor type 143. Inference memory reported
  separately (445–594 MB footprint for the server process).
- 60-minute soak still incomplete (25.2 min sampled; see PHYSICAL_ACCEPTANCE_REPORT.md).

## Documentation accuracy

Reports were appended, not rewritten, preserving provenance. Scores in
REMEDIATION_STATUS.md are unchanged by source-only improvements, per that file's
own evidence rules. `PHYSICAL_ACCEPTANCE_REPORT.md` remains the 2026-12-24 record;
the consolidated final physical pass (one launch at HEAD) is still to be executed
and appended.
