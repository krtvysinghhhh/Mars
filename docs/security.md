# Security review

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

## Continuation · 26 December 2026 (supersedes the v5 checkpoint below)

The independent read-only reviewer found no significant regression in the examined changes through `af68b0f` plus the then-uncommitted MCP and UI changes. This was source review, not a penetration test, release approval or review of all subsequent edits. Additional offline MLX tests cover unsupported/custom metadata, unexpected links, oversized input and tokenizer overflow.

`run_command` is no longer a general process launcher. Only fixed macOS system binaries are accepted. `sandbox-exec` uses deny-default with executable and system runtime reads, no workspace path access, writes, network or forks. Text filters receive a bounded stdin copy from the workspace reader. Approval binds executable SHA-256, argv, timeout and snapshot content. A changed input or missing sandbox cannot trigger unsandboxed execution. This assumes a trusted sealed OS and a functioning, deprecated sandbox utility. Tests exercise allowed input, denied reads/writes and cancellation; network, fork and hostile process containment still need independent physical testing.

Writes, commands and external calls always require one-time approval, even for legacy `allow` rules; deny rules are checked again on approval. Provider/model changes are refused when continuing a run. Stdio discovery is sandboxed on macOS only; HTTP uses no redirects, no proxy, and bounded session IDs. MCP results, model outputs and project guidance remain untrusted. There is no MCP OAuth or credential provisioning. Never embed secrets in server URLs, arguments, prompts or project instructions.

Remaining risks: no cross-process lease for concurrent resume; approved file edits use pinned descriptors but are not crash-atomic and cannot exclude concurrent external writers. Checkpoints are not backups. Local model workers run trusted user-selected runtimes with the user's permissions outside the command sandbox. The v6 vault is not readable by a v5 binary; retain a verified pre-upgrade backup for data rollback.

## Obsidian Precision · 25 December 2026

The file editor receives a bounded preview through the existing Rust policy. Review compares exact UTF-8 lines and shows one contiguous replacement hunk. Explicit export opens a new regular destination with exclusive creation, no symlink traversal and 0600 permissions. This is a plaintext copy. Choose a trusted directory. A write failure can leave an incomplete new copy. Original files are never opened for writing. No repository-wide permission, shell command, executable plug-in or automatic approval is granted. Reviewed copies and Keychain data are excluded from the synthetic hosted captures.

## Desktop development pass · 25 December 2026

The provider editor never probes multiple services with an unknown key. Custom gateway credentials require an explicit route and use the provider Keychain service. Rust validates the HTTPS /v1 destination and uses the existing public routing restrictions. Embedded credentials, queries, fragments, and noncanonical paths are rejected. A successful catalog response alone cannot prove paid chat access. Key removal affects only this Mac. Gateway origins, favorite identifiers and recent choices are local preference metadata. Avoid sensitive names.

Text attachments have a 64 KiB per-file limit, eight-file cap and 192 KiB combined preview budget. Paths reach the local helper. File names and contents in the reviewed text can contain private data or instructions. Sending saves that text in ordinary persisted history. Removal from the composer cannot retract an earlier request. No autonomous execution of attachments is enabled.

Vault opening retains authenticated encryption, full synchronization, link rejection and wrong-key errors. Only short lock conflicts during opening qualify for up to three retries. Live cloud, physical Keychain prompts and hostile document execution were outside this run.

## Prior record

Threats include accidental cross-provider transfer, stale writes, malicious repository files, forged downloads and damaged local records. Do not use secrets or valuable data with this build.

- VERIFIED on Linux. Loopback requests reject supplied credentials. Preview opens Unix paths one component at a time with no-follow flags, denies hidden components and certain key names, rejects multiple hard links and limits reads. Link regression tests pass. This remains a trusted-folder feature. Filename filters cannot identify arbitrary secrets.
- VERIFIED on fixtures. A pinned size and SHA-256 gate GGUF installation. HTTP redirects are refused. Only use a private directory because the staging directory is not protected against hostile local modification. Checksums depend on a trusted source.
- PARTIAL. Project checks, parameter binding and turn IDs prevent tested cross-project and late-write cases. IDs are application scoping, not authentication. Legacy databases and their WAL are plaintext. See the vault checks below. Logical deletion cannot guarantee physical removal from backups, snapshots, exports or prior provider records.
- PARTIAL. Hosted Mac Keychain tests passed. Per-send cloud consent needs interactive testing. CLI keys use environment variables. Same-user processes and diagnostic tools are outside this boundary.
- BLOCKED for release. No independent review, full OS sandbox, robust worker containment, device-verified vault or update verifier. Untrusted tools and autonomous writes remain disabled.

## Dependency screening

    cargo metadata --locked --format-version 1 --filter-platform x86_64-unknown-linux-gnu
    python3 scripts/advisories.py /path/to/crates.io-all.zip

The [OSV archive](https://osv-vulnerabilities.storage.googleapis.com/crates.io/all.zip) used here had SHA-256 621775a8136f001db366de333f62b20baedc837ccfaaf45811b7114dcc6ce1f2. No explicit affected-version list matched the 154 external Cargo.lock entries. This screen skips range-only records. It does not prove safety. Run cargo audit and a full source, build-script and native dependency review before release. The Linux inventory contains 127 external packages in reports/licenses-linux.json. Mac-specific obligations and redistribution notices remain open. No project license has been selected.

Historical development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](testing.md) · [Open gates](../reports/qualification.md)

## Checks at 2cfcb4c

Linux tests confirmed opt-in history, project separation, omission of preferences from provider requests, local discovery without a key, suppressed HTTP error bodies and owner-only export creation. Existing files and final symlink destinations were refused. Use a trusted export directory. The plaintext transcript includes all committed message roles. Cancellation or disk errors can leave a partial file. Neither encrypted migration nor physical Keychain behavior is verified.

## Vault review at 07b65fd

Linux tests passed for SQLCipher vaults, encrypted backup and restore, no-overwrite publication, authenticated reopen, invalid keys, truncated and damaged files, unknown tables, project checks, journal contents and interrupted migration. The private helper frame rejects unencrypted database commands. A malformed credential fixture checked that the credential bytes were excluded from the stored user question. The new development dependency configuration builds SQLCipher through libsqlite3-sys and uses zeroize directly. The earlier advisory screen does not cover the new native build. Reassess the pinned SQLCipher 4.6.1 amalgamation, native cryptographic providers and license requirements before release.

Physical Keychain lock and recovery, OS crash logs, extended cache review, app sandboxing, symlink race resistance in hostile parent directories, malicious documents, outbound routing and unrestricted execution remain unverified or unsupported. Tool execution and automatic provider failover remain disabled. The Swift runner fixture injects a key. A separate hosted integration uses actual disposable Keychain entries. See [private storage and recovery](storage.md) for backup limitations and legacy plaintext.

Creation and verification now both reject aliased parent paths in the vault API. This prevents the tested inconsistent alias behavior. It is a path check and cannot ensure race-free operations against an attacker concurrently modifying parent directories. Use trusted private directories.

## Outbound address controls

Remote provider streams, model discovery and downloads use a shared DNS policy. Mixed private and public answers, empty answers, excessive answer counts, local names, loopback, link-local and selected reserved ranges fail closed. The HTTP connector consumes the validated addresses directly. Literal IPs in custom and download URLs are checked after URL normalization. Proxy discovery and redirects remain disabled. The explicit local provider path accepts credential-free numeric IPv4 loopback. Private LAN HTTPS endpoints require a separate permission design and are currently rejected.

Linux fixtures cover nonstandard IPv4 literals, IPv4-mapped IPv6, local names, test ranges and mixed DNS results. No live private services were contacted. This is application-level filtering. Network-level routing, custom NAT and OS controls still need independent review.

## Reviewed text and local execution

The attachment reader allows one bounded regular UTF-8 TXT, CSV or MD file. It rejects links, hidden basenames, invalid UTF-8, binary controls, selected bidirectional controls and PEM private key markers. Folder ancestry must be trusted. The JSON label is a warning to the model. It cannot prevent prompt injection, detect arbitrary credentials or redact paths in the text. No attachment grants execution permissions. Saved copies may enter later history, backups and exports.

Direct GGUF completion requires approval of a trusted local executable. Its environment is cleared and its input contains no automatic history or credentials. It inherits user permissions and can access files or networks. Executable and model paths remain visible in process arguments. Parent-directory replacement, hostile executable behavior, persistent children and device diagnostics remain outside the tested boundary.

## SQLite sidecar checks

The b52d372 lineage could still append with a hard-linked journal or WAL, or with a linked shared-memory sidecar in disposable Linux tests. The vault now checks existing -journal, -wal and -shm entries before connecting, including legacy migration sources. Each must be a regular file with one link. All six symbolic and hard link combinations now reject writes and preserve the unrelated fixture. The check is a point-in-time guard. It cannot protect against concurrent replacement by a writer with access to the directory. Use trusted private directories.

Storage review retained authenticated pages, secure deletion, full synchronization, memory temp storage and device-only key creation. No legacy files were removed. Crash diagnostics, backups outside Mars, physical erasure and device key loss remain separate risks.

## Native credential routing

A malformed frame with --vault and --token on a database append created a record from the credential frame in a disposable regression test. No production credential was used. Rust now permits the token prefix only for chat, temporary ask and model discovery and refuses environment credentials for native remote calls. Swift rejects non-provider operations and mismatched provider IDs before reading Keychain. The ordinary developer CLI still supports provider-specific environment variables. This does not provide process isolation from another program running as the user.

## Workspace boundaries

Each chat window owns a separate Swift runner. Provider and model selections are window-scoped. Changing the project or active vault invalidates old asynchronous output. Server selection accepts only an explicit numeric loopback port. The Rust transport denies credentials on that path. Editing or requesting another answer prepares an independent encrypted branch for review. The user must send explicitly. The original session remains unchanged. Local session titles and excerpts can contain sensitive text. Recent provider names and model IDs remain in application preferences.

## Native display boundary

Inline Markdown strips link actions. Fenced code and table cells are display data. External loopback servers may relay content and must be trusted separately. A successful removal invalidates in-process matches for that vault and project. Secure physical erasure and revocation of independent copies remain outside this operation. Review export and backup handling on a real Mac before using private data.

## Folder scans and provider credentials

The Unix catalog walks opened directories with no-follow flags and inspects file metadata without loading models. It does not establish executable provenance or protect a later path-based launch against changes in user-writable directories. Use a trusted private directory. The planner now takes the selected path via a framed request. Direct execution still exposes model and engine paths to the operating system.

Both provider settings views clear unsaved secrets on provider selection changes and ask for confirmation before removing a saved key. Invalid control characters and overlong values are rejected. Runner and UI test builds disable real provider credential reads and writes. The separate hosted Keychain check uses a disposable namespace. Live provider access, signing stability and Keychain prompts after an upgrade require independent validation.

Creating an empty project adds no conversation and changes no existing project name. Listing project identifiers is a vault-wide user operation. Task previews and event retrieval remain scoped to the selected project. The UI has no unattended executor. The review queue cannot launch commands. Cancellation changes queue state and does not reverse completed work.

## Acceptance checkpoint 2026-12-24

Physical-device checks this run were read-only against disposable test data: vault
verify/open through the Swift runner, dead-provider failure handling, and rejection
of mismatched credentials before helper launch (existing RunnerCheck cases). No real
Keychain items were created locally; test builds inject a synthetic key. The new
`rename` operation is project-scoped, strips control/bidi characters, caps titles at
64 characters and refuses empty results. No network listeners are added by the app;
loopback endpoints are user-selected. Sandbox/signing gates remain open.

## Agent runtime checkpoint 2026-12-26

Agent runs persist on schema v5 before any side effect. Tool calls are claimed
with a single conditional update, one active run per session is enforced by
database index, and approved-but-unexecuted calls become `interrupted` on
recovery rather than replaying. Workspace reads/writes pin parents with
openat chains, reject symlinks, hidden/sensitive names, and hardlinked files,
and re-check write preconditions on the pinned descriptor. Command execution
is direct-argv only (no shell), with a sanitized environment, workspace cwd,
bounded output, and process-group termination; approval previews bind the
program's SHA-256 so a replaced binary fails closed. Write, execute, and
external MCP calls require approval unless an exact project policy allows
them. MCP results are labelled untrusted data for the model; repository and
tool content can still contain instructions, so approval previews remain the
control point. Command execution is approval-gated, not OS-sandboxed: an
approved program runs with the user's permissions. The independent reviewer
subagent was unavailable during this checkpoint (provider usage limit, two
attempts); a systematic local review and the regression tests above were used
instead. Live MCP servers and live tool-capable cloud models were not
exercised; loopback fixtures only.

## Dependency audit

Regenerated at `bbe6ec5` on macOS (Apple M2) from `cargo metadata --locked`.
Fresh machine-readable inventory: `reports/licenses-macos.json` (154 resolved external
packages, matching the 154 registry entries in `Cargo.lock`). The older
`reports/licenses-linux.json` (127 entries) predates the current lockfile and is stale.

### Direct dependencies (7)

| Crate | Role |
|---|---|
| `rusqlite` 0.37 (bundled-sqlcipher) | Encrypted SQLite storage |
| `reqwest` 0.12 (rustls) | Provider HTTP transport |
| `tokio` 1.55 | Async runtime |
| `serde_json` 1.0.157 | Framing/JSON |
| `sha2` 0.10 | Download checksums |
| `zeroize` 1.9.2 | Secret buffer erasure |
| `libc` 0.2 | Unix process limits only |

Release helper binary size on this host: 6.5 MB (`target/release/mars-core`).

### Duplicates

`cargo tree --locked --duplicates`: `base64` (0.22.1 via reqwest, 0.23.1 via hyper-util),
plus platform-gated duplicates (`cpufeatures`, `getrandom`, `windows-link`, `windows-sys`)
that do not compile into the macOS binary. The `base64` split is a transitive-version skew
inside reqwest's own tree; forcing unification would require dependency overrides with their
own risk. Recorded, not actioned.

### Licenses

Distribution of the 154 resolved packages is dominated by MIT / Apache-2.0 terms
(84 `MIT OR Apache-2.0`, 24 MIT, 18 Unicode-3.0 — the ICU4X/data crates pulled in by `url`).
Flags for the final license decision:

- `ryu` 1.0.23 — `Apache-2.0 OR BSL-1.0` (choose Apache-2.0).
- `webpki-roots` 1.0.12 — `CDLA-Permissive-2.0` (permissive; attribution terms apply).
- No package reports a missing (`NONE`) license.

Product license remains **undecided** by policy until this audit is reviewed; nothing here
selects it automatically.

### Vulnerability screening

`scripts/advisories.py` screens explicit OSV affected-version lists only; it is **not** a
semver-range audit and no OSV archive was available offline for this regeneration. Prior
screening (154 locked dependencies, no explicit matches) is historical record in
docs/security.md, not re-verified here. A full `cargo audit`-equivalent pass with a current
advisory database remains an open gate.

## Security verification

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
