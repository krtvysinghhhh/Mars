# Security review

Threats include accidental cross-provider transfer, stale writes, malicious repository files, forged downloads and damaged local records. Do not use secrets or valuable data with this build.

- VERIFIED on Linux. Loopback requests reject supplied credentials. Preview opens Unix paths one component at a time with no-follow flags, denies hidden components and certain key names, rejects multiple hard links and limits reads. Link regression tests pass. This remains a trusted-folder feature. Filename filters cannot identify arbitrary secrets.
- VERIFIED on fixtures. A pinned size and SHA-256 gate GGUF installation. HTTP redirects are refused. Only use a private directory because the staging directory is not protected against hostile local modification. Checksums depend on a trusted source.
- PARTIAL. Project checks, parameter binding and turn IDs prevent tested cross-project and late-write cases. IDs are application scoping, not authentication. Legacy databases and their WAL are plaintext. See the vault checks below. Logical deletion cannot guarantee physical removal from backups, snapshots, exports or prior provider records.
- IMPLEMENTED BUT UNVERIFIED. Swift Keychain access and per-send cloud consent. CLI keys use environment variables. Same-user processes and diagnostic tools are outside this boundary.
- BLOCKED for release. No independent review, full OS sandbox, robust worker containment, device-verified vault or update verifier. Untrusted tools and autonomous writes remain disabled.

## Dependency screening

    cargo metadata --locked --format-version 1 --filter-platform x86_64-unknown-linux-gnu
    python3 scripts/advisories.py /path/to/crates.io-all.zip

The [OSV archive](https://osv-vulnerabilities.storage.googleapis.com/crates.io/all.zip) used here had SHA-256 621775a8136f001db366de333f62b20baedc837ccfaaf45811b7114dcc6ce1f2. No explicit affected-version list matched the 154 external Cargo.lock entries. This screen skips range-only records. It does not prove safety. Run cargo audit and a full source, build-script and native dependency review before release. The Linux inventory contains 127 external packages in reports/licenses-linux.json. Mac-specific obligations and redistribution notices remain open. No project license has been selected.

Historical development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)

## Checks at 2cfcb4c

Linux tests confirmed opt-in history, project separation, omission of preferences from provider requests, local discovery without a key, suppressed HTTP error bodies and owner-only export creation. Existing files and final symlink destinations were refused. Use a trusted export directory. The plaintext transcript includes all committed message roles. Cancellation or disk errors can leave a partial file. Neither encrypted migration nor physical Keychain behavior is verified.

## Vault review at 07b65fd

Linux tests passed for SQLCipher vaults, encrypted backup and restore, no-overwrite publication, authenticated reopen, invalid keys, truncated and damaged files, unknown tables, project checks, journal contents and interrupted migration. The private helper frame rejects unencrypted database commands. A malformed credential fixture checked that the credential bytes were excluded from the stored user question. The new development dependency configuration builds SQLCipher through libsqlite3-sys and uses zeroize directly. The earlier advisory screen does not cover the new native build. Reassess the pinned SQLCipher 4.6.1 amalgamation, native cryptographic providers and license requirements before release.

Keychain creation and recovery, OS crash logs, extended cache review, app sandboxing, symlink race resistance in hostile parent directories, malicious documents, outbound routing and unrestricted execution remain unverified or unsupported. Tool execution and automatic provider failover remain disabled. The Mac runner fixture substitutes a disposable key. It cannot verify Keychain. See [private storage and recovery](PRIVATE_STORAGE.md) for backup limitations and legacy plaintext.

Creation and verification now both reject aliased parent paths in the vault API. This prevents the tested inconsistent alias behavior. It is a path check and cannot ensure race-free operations against an attacker concurrently modifying parent directories. Use trusted private directories.

## Outbound address controls

Remote provider streams, model discovery and downloads use a shared DNS policy. Mixed private and public answers, empty answers, excessive answer counts, local names, loopback, link-local and selected reserved ranges fail closed. The HTTP connector consumes the validated addresses directly. Literal IPs in custom and download URLs are checked after URL normalization. Proxy discovery and redirects remain disabled. The explicit local provider path accepts credential-free numeric IPv4 loopback. Private LAN HTTPS endpoints require a separate permission design and are currently rejected.

Linux fixtures cover nonstandard IPv4 literals, IPv4-mapped IPv6, local names, test ranges and mixed DNS results. No live private services were contacted. This is application-level filtering. Network-level routing, custom NAT and OS controls still need independent review.
