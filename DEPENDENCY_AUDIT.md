# Dependency audit

Regenerated at `bbe6ec5` on macOS (Apple M2) from `cargo metadata --locked`.
Fresh machine-readable inventory: `reports/licenses-macos.json` (154 resolved external
packages, matching the 154 registry entries in `Cargo.lock`). The older
`reports/licenses-linux.json` (127 entries) predates the current lockfile and is stale.

## Direct dependencies (7)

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

## Duplicates

`cargo tree --locked --duplicates`: `base64` (0.22.1 via reqwest, 0.23.1 via hyper-util),
plus platform-gated duplicates (`cpufeatures`, `getrandom`, `windows-link`, `windows-sys`)
that do not compile into the macOS binary. The `base64` split is a transitive-version skew
inside reqwest's own tree; forcing unification would require dependency overrides with their
own risk. Recorded, not actioned.

## Licenses

Distribution of the 154 resolved packages is dominated by MIT / Apache-2.0 terms
(84 `MIT OR Apache-2.0`, 24 MIT, 18 Unicode-3.0 — the ICU4X/data crates pulled in by `url`).
Flags for the final license decision:

- `ryu` 1.0.23 — `Apache-2.0 OR BSL-1.0` (choose Apache-2.0).
- `webpki-roots` 1.0.12 — `CDLA-Permissive-2.0` (permissive; attribution terms apply).
- No package reports a missing (`NONE`) license.

Product license remains **undecided** by policy until this audit is reviewed; nothing here
selects it automatically.

## Vulnerability screening

`scripts/advisories.py` screens explicit OSV affected-version lists only; it is **not** a
semver-range audit and no OSV archive was available offline for this regeneration. Prior
screening (154 locked dependencies, no explicit matches) is historical record in
SECURITY_REPORT.md, not re-verified here. A full `cargo audit`-equivalent pass with a current
advisory database remains an open gate.
