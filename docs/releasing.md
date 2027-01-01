# Release gates

Run sh scripts/verify.sh and sh scripts/mac.sh from the intended commit. Inspect the bundle contents, entitlements and code signatures. The build script uses ad hoc signing for local development only. No credentials are bundled. Do not distribute the local build.

Before release complete the dependency and license review, validate Mac storage and permissions, record live provider tests and complete the physical M2 performance and recovery suite. Verify packaged helpers, sign inside-out using an approved Developer ID identity with hardened runtime and secure timestamps, submit the archive for notarization and validate the stapled result on a clean Mac. Preserve Gatekeeper and SIP. Require verified update signatures, rollback testing, provenance, checksums and explicit release approval. Signing identities, notarization and update delivery have not been exercised.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](testing.md) · [Open gates](../reports/qualification.md)

## Personal Homebrew tap

Check the version in the tap before installation. It can lag the source tree.

```sh
brew tap krtvysinghhhh/mars
brew install --cask krtvysinghhhh/mars/mars
open -a Mars
```

## Earlier development build (0.2.0 tap)

- Bundle: arm64, macOS 13+, ad-hoc signed, `MarsSourceCommit` stamped from git.
- Contents: Mars, mars-core, mars-extract only — no OpenCode/T3 Code app bundled.
- Installed at ~/Applications/Mars.app via scripts/install.sh (rollback copy in
  Library/Application Support/Mars/Backups.noindex).
- Homebrew: personal tap krtvysinghhhh/homebrew-mars (cask 0.2.0) — see repo.
- Notarization: BLOCKED (no Developer ID identity/named owner credentials).
- Not claimed: official Homebrew acceptance, notarization, full parity.
