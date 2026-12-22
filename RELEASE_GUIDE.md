# Release gates

Current disposition is BLOCKED. Run sh scripts/verify.sh and sh scripts/mac.sh from the intended commit. Inspect the bundle contents, entitlements and code signatures. The build script uses ad hoc signing for local development only. No credentials are bundled. Do not distribute the local build.

Before release complete the dependency and license review, choose an open-source license, validate Mac storage and permissions, record live provider tests and complete the physical M2 performance and recovery suite. Verify packaged helpers, sign inside-out using an approved Developer ID identity with hardened runtime and secure timestamps, submit the archive for notarization and validate the stapled result on a clean Mac. Preserve Gatekeeper and SIP. Require verified update signatures, rollback testing, provenance, checksums and explicit release approval. Signing identities, notarization and update delivery have not been exercised.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)
