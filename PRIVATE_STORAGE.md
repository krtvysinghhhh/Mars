# Private storage and recovery

## Operator workflow

Use a disposable profile for validation. The development app keeps its data under ~/Library/Application Support/MarsDevelopment. Close older Mars builds before taking a snapshot. They can continue writing to an independent plaintext database.

1. Open Settings. Create an encrypted vault for a fresh profile or choose Migrate a copy for history.sqlite. The destination is history.mars. The original database and any existing WAL remain in place.
2. Verify the new vault, open known sessions, check a search result, and inspect saved memory and tasks. Verify again after relaunch.
3. Choose Back up and supply a new file in a trusted private directory. Backups include all projects, messages, drafts, memory, documents and task records. Session exports include only the selected project metadata, session and committed messages, including tool and system roles.
4. Restore a copy into a new restored-UUID.mars file. Select it in Settings. Switching back leaves both vaults intact. A restored conversation export is a separate vault, without unrelated data.
5. To remove a session, resolve drafts first. Confirm the project and session and select a new encrypted recovery path. The same writer transaction validates scope and reserves the records until the verified copy is published. If copying fails the session remains. A crash after publication may leave both copies.

The encryption key is device-bound. Losing the original Keychain entry makes the encrypted copies inaccessible. There is no password, cross-device restore or automatic key reset. If Keychain is locked, unlock and retry. If the entry is missing, preserve all files and investigate the original Keychain before creating anything. Do not replace the source, remove its sidecars or discard a backup during recovery.

## Implementation

- The native app requests 32 random bytes from Security.framework, adds a dedicated generic-password item with WhenUnlockedThisDeviceOnly and synchronization disabled, and reads it back before use. Existing keys are never updated by the vault setup flow. Actual accessibility and access control on an ad hoc signed Mac build need device testing.
- The helper receives only --native in argv and an empty environment. Standard input starts with a four-byte unsigned big-endian length, then a JSON string array up to 65,536 bytes. The --vault flag adds exactly 32 key bytes. The optional --token flag adds a two-byte big-endian length followed by up to 8,192 credential bytes. Remaining bytes carry the input. Swift reads text from stdout and separate bounded status or token metadata from stderr.
- Native database operations reject unencrypted commands. The direct development CLI still supports unencrypted fixtures and plaintext JSONL. Avoid using that path with private content. The app does not open those files for normal chat.
- The locked libsqlite3-sys build includes SQLCipher 4.6.1. The helper supplies a random raw key to sqlite3_key and checks cipher_use_hmac. Encrypted connections use full synchronization, DELETE journals, secure_delete and memory-only SQLite temporary storage. The ordinary WAL path is confined to legacy use. The helper requests core dump suppression. Selected Rust key buffers are zeroized. Swift copies, system diagnostic data, allocator buffers and swap have no demonstrated erasure guarantee.
- Snapshot creation uses a read transaction, fixed projections of known tables and a fresh v4 schema. The source is opened read-only for ordinary snapshots. No input SQL or triggers are installed on the destination. The new index is built once. SQLite integrity, foreign keys and FTS consistency are checked. The helper closes and reopens the staged database and compares a typed row digest against the source projection. It syncs the file, publishes by exclusive rename and syncs the parent directory. Verification is local consistency checking. It does not prevent rollback to a previously valid file.
- Choose a trusted directory without symlink aliases for input and output. New files have owner-only permissions on Unix. Staging directories have mode 0700. A killed worker can leave encrypted .mars-stage-* files. A failed sync after rename may leave a complete destination. Verify it separately. A retry never overwrites a destination. If needed, restore a known-good backup to a new vault.
- The app has no secure physical erasure guarantee. Old plaintext, backups, filesystem snapshots, SSD wear leveling, external providers and other copies can retain content. Removing a session leaves memories and the recovery file. Device-level protection, logs, caches and independent review remain release gates.

## Reproduction

Run sh scripts/verify.sh, then python3 scripts/bench_vault.py for the encrypted fixture. On macOS run sh scripts/mac.sh. The automated Swift runner uses an injected disposable key so it does not modify anyone’s Keychain. Test actual Keychain permissions, reboot, lock and relaunch separately on an authorized Mac.

Hosted job 158643547502 also ran a separate Keychain executable with UUID-scoped service names. It created an encrypted vault and backup, reopened and restored across processes and cleaned up the test entries.

At e1624eb verification and snapshots require ordinary record tables and the exact column names in migration order for versions 1–4. A substituted view or additional column stops migration. Preserve the original file and use a compatible importer for an unknown schema. The check does not validate every constraint or trigger definition.
