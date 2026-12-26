# Security

Mars is in active development. Do not use development builds as the sole store for irreplaceable data.

## Reporting

If you find a security issue, do not open a public issue with exploit details. Contact the repository owner through GitHub with a private report describing the affected branch/commit, impact, and reproduction steps.

## Current security posture (development branch)

- Local-first storage is a design goal; cloud requests require explicit configuration.
- The development branch uses a SQLCipher-encrypted vault and macOS Keychain flows for credentials.
- Model output and attachment contents are treated as untrusted data.
- No formal security audit or production hardening claim is made.

See [SECURITY_REPORT.md](SECURITY_REPORT.md) and [PRIVATE_STORAGE.md](PRIVATE_STORAGE.md) for implementation-level evidence and open items.
