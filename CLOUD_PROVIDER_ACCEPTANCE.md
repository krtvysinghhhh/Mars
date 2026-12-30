# Mars Cloud Provider Acceptance Report

- **Date**: 2026-12-30
- **Hardware**: Apple MacBook Air M2 (arm64, 8 GB unified memory)
- **Pinned Upstream Revisions**:
  - `NousResearch/hermes-agent`: `182df40b66c30f31c6201be9eb6432d681e35ce2`
  - `anomalyco/opencode`: `33ecddcd3e16f4cea33eae5ad643f579475a2bb9`
  - `pingdotgg/t3code`: `3605c54aba26f121dfc5863b352675b1770b4d24`
  - `models.dev/api.json`: fetched 2026-12-30 (330 providers)

## Summary

- **Total unique canonical entries inventoried**: 82 (in `reports/cloud-provider-inventory.csv`)
- **Total cloud/OAuth provider routes in `mars-core` manifest**: 76
- **Automated Verification**: `sh scripts/verify.sh` passed (121+ Rust lib tests, integration suites including `tests/provider_ecosystem.rs`, `cargo fmt --check`, strict `clippy`, and all Python/native suites).
- **Physical Footprint**: `long_history` (1,000 messages) peak client footprint measured at `82.142 MiB` (target `< 95.367 MiB` / 100 MB).
- **Live Verification**:
  - `openrouter` public catalog: PASS (`448.9 ms`)
  - `opencode` public catalog: PASS (`1126.0 ms`)
  - Remaining credentialed providers: awaiting owner-authorized API keys / OAuth sessions in the live app.
