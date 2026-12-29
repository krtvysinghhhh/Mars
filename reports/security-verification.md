# Security verification

- Keychain: no items deleted/recreated; provider secrets cached only in
  process memory, invalidated on replace/delete; secret reads counted
  (Diagnostics) but never logged. Ad-hoc signing caveat: per-build identity
  changes may re-prompt once after rebuilds (owner Developer ID required to
  eliminate).
- Terminal PTY: whitelist environment (HOME/PATH/SHELL/LANG/USER/TERM only),
  child process-group cleanup (SIGTERM→SIGKILL), scrollback capped at 256 KiB.
  User-initiated only; agent tools have no terminal access.
- Backups: .marsbackup SHA-256 integrity (not encryption), plaintext JSON
  explicitly labelled; secrets excluded; validated before import; single
  transaction merge in Rust.
- No sandbox/Gatekeeper weakening; no credentials in logs/args/env.
