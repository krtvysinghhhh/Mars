# Mars Windows Security Model

1. **Credential & Vault Key Protection**:
   - Vault encryption keys (`dev.mars.private-storage`), AI provider keys, and OAuth tokens are protected via **Windows DPAPI (`ProtectedData` / `DataProtectionScope.CurrentUser`)** and **Windows Credential Manager (`CredWriteW` / `CredReadW`)** — never plaintext JSON/INI files, never logged, never synced in plaintext.
   - Database encryption uses the exact same **SQLCipher AES-256** schema as macOS (`rusqlite` with `bundled-sqlcipher`), enabling cross-platform encrypted backup/restore.

2. **Filesystem & Workspace Containment**:
   - Rejects `..` path traversal, Windows reserved device names (`CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`), alternate data streams (`:`), UNC network escape paths (`\\server\share`), symbolic links, and NTFS junctions/reparse points (`FILE_ATTRIBUTE_REPARSE_POINT`) pointing outside the authorized workspace root.
   - Case-insensitive canonical comparison prevents case-normalization containment bypasses.

3. **Process & Tool Execution**:
   - Structured argument arrays only (never shell-string concatenation).
   - Explicit approval boundaries preserved for every tool/command invocation; normal chat messages never trigger command approvals.
   - Code Mode fails closed if a verified OS sandbox boundary is unavailable.

4. **Local IPC & Network**:
   - Frontend-backend communication uses private process stdio pipes owned by the current user session; no unauthenticated localhost HTTP server is exposed.
   - Updates and cloud APIs enforce HTTPS (`rustls-tls`) and fail closed on invalid signatures or checksums.

5. **Software Updates & Packaging**:
   - Windows update metadata (`https://marsbykrtvysingh.web.app/windows/appcast.json`) is strictly separated from macOS (`appcast.xml`).
   - Production releases require Authenticode signing + SHA-256 verification; WinGet-managed installations are detected and never silently overwritten.
