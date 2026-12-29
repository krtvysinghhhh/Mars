# Release qualification

- Bundle: arm64, macOS 13+, ad-hoc signed, `MarsSourceCommit` stamped from git.
- Contents: Mars, mars-core, mars-extract only — no OpenCode/T3 Code app bundled.
- Installed at ~/Applications/Mars.app via scripts/install.sh (rollback copy in
  Library/Application Support/Mars/Backups.noindex).
- Homebrew: personal tap krtvysinghhhh/homebrew-mars (cask 0.2.0) — see repo.
- Notarization: BLOCKED (no Developer ID identity/named owner credentials).
- Not claimed: official Homebrew acceptance, notarization, full parity.
