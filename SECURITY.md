# Security

Mars is in active development. Do not use the development builds as a sole store for irreplaceable data.

## Reporting

If you find a security issue, do not open a public issue with exploit details. Contact the repository owner through GitHub with a private report describing the affected branch/commit, impact, and reproduction steps.

## Current security posture (development branch)

- Local-first storage is a design goal; cloud requests require explicit configuration.
- The development branch uses a SQLCipher-encrypted vault and macOS Keychain flows for credentials.
- Model output and attachment contents are treated as untrusted data.
- No formal security audit or production hardening claim is made.

See the development-branch [SECURITY_REPORT.md](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/SECURITY_REPORT.md) for implementation-level evidence and open items.
