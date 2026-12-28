# MARS development qualification · 28 December 2026

**Development incomplete** on `dev/headless-core`. Start `cd8f828da2b7906043f21abd7595a9c7844c8cd2`. Application code through `162d813`. Measurements use the earlier instrumented build identified in [M2 results](m2.md). The [handoff](../HANDOFF.md) contains operating instructions and the change log. A PASS applies only to the named gate.

| Gate | Status | Evidence and remaining action |
|---|---|---|
| Existing regression preservation | FAIL | [Results](regression.txt) show 98 Rust passes, four failures and one ignored. The same four failed before changes. Re-run both verification scripts on a host with loopback and sandbox support. |
| Provider authentication | BLOCKED | No authorized account test. Provide an approved route, Keychain slot, model, request count and provider-enforced cap in a network-enabled environment. Follow the [probe instructions](../PROVIDER_MATRIX.md). |
| Provider streaming | BLOCKED | 31 provider tests pass locally. Run the authorized streaming and follow-up probe on each account and record request outcomes. |
| Cancellation and recovery | FAIL | Physical local cancellation succeeded. Stalled network read test failed at bind. Rerun transport, native and interrupted generation checks with loopback, then authorized live cancellation. |
| Context budgeting | PASS | Boundary, overflow, newest whole-pair selection, media and excerpt tests pass. Local estimates still need comparison with provider usage. |
| Multimodal routing | PASS | Four image payload formats and Claude-only PDF checks pass. Native offline tests verify image staging, PDF refusal on unsupported routes and malformed document rejection. Actual visual inference remains unverified. |
| Agent permissions | PASS | Positive and negative tests in src/agent/guard.rs cover reviewed reads, account changes, replaced folders, duplicate approval, project separation and invalid budgets. Run full agent transport tests before release. |
| Terminal isolation | FAIL | The macOS sandbox launcher returned 71 for the allowed echo command. Unrestricted fallback is forbidden. Rerun the entire executor suite on a Mac permitting nested profiles, including negative tests. |
| MCP interoperability | BLOCKED | In-process discovery, legacy negotiation, pagination, previews and header tests passed. Native HTTP tests could not bind. Run tests/mcp.py and runner fixtures, then verify trusted independent HTTP and sandboxed stdio servers. |
| Automation persistence | PASS | Twenty vault tests pass in each build, including concurrent claims, restart, encrypted backup and restore. A separate test covers expiry and single retry. Validate wake events interactively on a Mac. |
| Credential security | BLOCKED | Offline slot, rejection and redaction tests passed. Run the hosted disposable Keychain lifecycle and account switching checks. No live vault or Keychain modifications here. |
| ARM64 development build | PASS | Clean export, three arm64 binaries, strict deep ad hoc signature verification, disposable installer rotation and rollback, ZIP extraction and re-verification. No production identity. |
| CI | FAIL | Last observed [push](https://github.com/krtvysinghhhh/Mars/actions/runs/52062830283) and [PR](https://github.com/krtvysinghhhh/Mars/actions/runs/52062835551) failed on both systems. [Prototype](https://github.com/krtvysinghhhh/Mars/actions/runs/52062835557) passed. No new hosted job. Restore GitHub DNS and authenticated Git access, compare remote ancestry, push the reviewed branch and inspect Rust 1.88 logs. |
| Physical M2 validation | FAIL | [Actual hardware](m2.md) exercised SwiftUI and the CPU model. Vision OCR failed. Rerun with Vision support, loopback, window interaction and an authorized account. |
| 100 MB memory objective | FAIL | Simultaneous app and inference worker footprint exceeded 100,000,000 bytes. Optimize worker allocation and repeat measurements. Explicit owner acceptance of any remaining overage is required before qualification. |
| 60-minute soak | FAIL | [Physical record](m2.md) includes the failed fixture launch and the separate offline trial. Missing agent and MCP coverage and OCR failures prevent acceptance. |
| Release security review | BLOCKED | Findings below. Complete a fresh range-aware dependency audit and independent sandbox, credential, transport and retention review. |
| Production signing | BLOCKED | Needs owner authorization and a configured Developer ID identity. Review entitlements and hardened runtime on the qualified build. |
| Notarization | BLOCKED | Requires authorized signed output, Apple credentials and connectivity. Submit, staple and verify only with permission. |
| Publication authorization | BLOCKED | Explicit approval absent. Keep PR 1 in draft. No release, merge or external distribution. |

## Security review and limits

- Verified local changes include workspace parent pinning, single-link state files, bounded plugin transformations and directory enumeration, model sizing overflow protection, immutable review prompts, credential scope checks and durable model-turn reservations. Checksums detect inconsistency. They cannot authenticate the author of a plugin. Registry directory changes are still path-based. Keep registry ownership private.
- Server content, file contents and model requests are untrusted. Restrict approved workspaces and review every outbound result. A provider or remote MCP server can retain submitted input. A local inference executable runs with the operator's privileges. Select a trusted build and verify its origin separately. Encrypted history, review tasks and backups can retain sensitive prompts. Deleting a schedule preserves its run history.
- A server configuration pin cannot detect replacement of the program at an unchanged path. Recheck executable provenance. Verify DNS and egress restrictions under actual deployment conditions. The local tests establish neither complete network confinement nor resistance to every concurrent directory change.
- Git secret scanning is a heuristic. No dependency versions changed. Current advisory intelligence was unavailable in the offline environment. The repository's explicit OSV list check alone cannot resolve all affected ranges. Inspect Cargo.lock against an up-to-date advisory database before release.
- Run `sh scripts/verify.sh` and `sh scripts/mac.sh` without suppressing failures. On the restricted host, the independent suite runner continued after failures to collect coverage. SwiftUI snapshots use synthetic content and an isolated profile. No assertion was removed to create a green run.

## Development artifact

Clean export of `162d8135cc882a4d7423a19f3e2dbc14bdd1f3dd`. SHA-256 of Mars-development.zip is `51fd686fcc4dffa3c4a9c54ab71f3a951d6c9841b4bd865b1e709f92e19957c6`. It contains only the development app, with no local model. Verify after extraction in a nonsynced directory. The native script reached and passed its offline tests, then stopped at the HTTP fixture bind. The installer and archive checks ran independently. Light and dark offscreen captures completed at 920 × 620 and 1280 × 840. This verifies rendering in the harness only.
