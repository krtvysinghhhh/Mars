# Security

Mars is in active development. Do not use development builds as the sole store for irreplaceable data.

## Reporting

If you find a security issue, do not open a public issue with exploit details. Contact the repository owner through GitHub with a private report describing the affected branch/commit, impact, and reproduction steps.

## Current security posture (development branch)

- Local-first storage is a design goal; cloud requests require explicit configuration.
- The development branch uses a SQLCipher-encrypted vault and macOS Keychain flows for credentials.

### macOS signing continuity

Use `security find-identity -v -p codesigning` to identify a valid Apple development or Developer ID Application identity. Set `MARS_SIGN_IDENTITY` to its certificate SHA-1 identifier for **every** `bash scripts/install.sh` build. No certificate or private key is included. The installer checks a certificate-signed predecessor's designated requirement before replacement. Recovery copies keep their original signatures.

Without that variable the local build is ad hoc. `codesign -d -r- ~/Applications/Mars.app` shows the hash-bound requirement; changing the binary changes its identity even with the same `dev.mars.workspace` bundle identifier. Neither upgrading nor switching to certificate signing automatically grants access to an existing item's ACL. Authorize the original vault from Privacy & Data, or the selected account from Providers & Accounts. Never delete or recreate an existing key to dismiss a prompt. No ACL is rewritten by the installer.

Automatic reads use noninteractive authentication contexts. An explicit vault authorization is shared across simultaneous requests. Active foreground use caches the decoded vault key for up to 60 seconds, cleared on resignation or sleep. A denied request does not retry with an interactive dialog. A one-time macOS approval is not a permanent grant; prompt behavior on another build must be checked on the signed app.
- Model output and attachment contents are treated as untrusted data.
- No formal security audit or production hardening claim is made.

See [SECURITY_REPORT.md](SECURITY_REPORT.md) and [PRIVATE_STORAGE.md](PRIVATE_STORAGE.md) for implementation-level evidence and open items.
