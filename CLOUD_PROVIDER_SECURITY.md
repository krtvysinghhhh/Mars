# Mars Cloud Provider Security

## Credential & Keychain Isolation

- All provider secrets are stored in the macOS Keychain under service `dev.mars.provider` (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), indexed by `ProviderAccount.address` (`<provider>` for Primary, `account.v1|<Slot>|<provider>` for Work/Other).
- Secrets are never logged, passed in command-line arguments, or written to plaintext files.
- `Credentials.quiet` sets `LAContext.interactionNotAllowed = true` to avoid unexpected Keychain prompts; in-process caching (`Credentials.cache`) minimizes Keychain reads.
- `Endpoint::authenticate` marks authorization headers as `sensitive` and binds credentials strictly to the selected destination.

## Network, SSRF & Transport Protections

- Remote providers require `https://` (`crate::routing::public_url` rejects loopback, link-local, RFC1918 private networks, `.local`/`.internal` hostnames, embedded credentials, fragments, and query strings).
- Local inference is restricted to `127.0.0.1:<port>`.
- Catalog pagination (`src/provider/catalog.rs`) ignores server-supplied `next` URLs and constructs follow-up requests strictly from the validated base URL plus bounded cursor query parameters (max 16 pages, max 1024 models, max 2 MiB per page).
- Cross-provider silent failover is forbidden; `failover.rs` only allows explicit same-provider fallback models before any response bytes are emitted.
- OAuth refresh operations are serialized with cross-process `flock` (`src/provider/oauth.rs`) to prevent refresh-token races.
- External coding-agent harnesses (`src/harness.rs`) run with explicit workspace paths and permission modes (`default`, `plan`, `auto-edits`, `full-access`) without bypassing Mars project isolation.
