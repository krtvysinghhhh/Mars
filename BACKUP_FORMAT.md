# Mars Local Account Backup Format

Mars local accounts work without any cloud sign-in. A local profile owns the
conversations stored in the active encrypted vault (`history.mars` by default)
and the app preferences listed below. Backups are portable files written and
read by **Settings → Local Account** (also reachable from the collapsed sidebar
profile button).

## File types

| Picker / extension | Purpose | Integrity |
| --- | --- | --- |
| `.marsbackup` | Dedicated versioned account backup | Required SHA-256 `checksum` |
| `.json` | Plain JSON export of the same document for portability/scripts | Optional `checksum`; verified when present |

Only these two extensions are accepted by the restore picker and decoder. Any
other extension, invalid JSON, unknown `format`, missing required field,
checksum mismatch, or unsupported version is rejected before any data is
changed. Files must be regular files (not folders or devices) of at most
64 MiB; the restore picker defaults to these types.

Both formats use the same JSON document; `.marsbackup` is the canonical
self-verifying form.

## Version 1 document

```json
{
  "format": "mars.local-account.backup",
  "version": 1,
  "exportedAt": "2026-12-28T12:00:00Z",
  "profile": { "version": 1, "id": "…", "name": "Local Account", "createdAt": 1798459200 },
  "preferences": { "mars.textSize": "Large", "mars.theme.v1": { … } },
  "conversations": {
    "schema": 8,
    "projects": [ { "id": "personal", "name": "personal" } ],
    "sessions": [
      {
        "id": "…", "project": "personal", "title": "…",
        "pinned": false, "archived": false,
        "messages": [ { "id": 1, "role": "user", "body": "…" } ]
      }
    ],
    "memories": [
      { "project": "personal", "name": "…", "value": "…", "source": "…", "expires": null }
    ]
  },
  "checksum": "<hex sha-256; omitted in plain JSON exports>"
}
```

- `conversations.schema` is the vault schema version that produced the
  snapshot (currently 8). Import accepts schemas 1–8 and inserts through the
  current tables, which keeps older snapshots restorable through the normal
  vault migrations.
- `message.id` is metadata recorded at export time; imported messages keep
  their role and order and receive fresh row ids in the destination vault.
- `checksum` is SHA-256 over the sorted-key UTF-8 JSON encoding of
  `{ exportedAt, profile, preferences, conversations }` (everything except
  `format`, `version`, and `checksum`). `.marsbackup` files must contain it.
- Future versions bump `version`; builds that do not understand a version
  reject it with a clear message rather than guessing.

## Included data

Conversations (projects, sessions with pinned/archived flags, messages,
message metadata) and project memories from the active vault. Desktop
workspace metadata added in vault schema 8 (saved folders, terminal and
review state) is not part of the portable account backup; it remains in the
encrypted vault on this Mac. the local
profile (id, name, created time), and the whitelisted preferences:

- `mars.textSize`, `mars.theme.v1`
- `mars.follow`, `mars.rememberModels`, `mars.favoriteModels`, `recentModels`
- `mars.context.margin`, `mars.context.output`, `mars.context.excerpts`
- `marsian.model.everyday`, `marsian.model.reasoning`, `marsian.model.coding`,
  `marsian.model.vision`, `marsian.model.background`, `marsian.queueOptIn.v1`
- `sidebarWidth`

Any other preference key in a backup is rejected as unsupported.

## Excluded data

Backups never read, export, delete or recreate:

- Provider API keys, OAuth/account tokens, credential metadata
- Keychain items or vault encryption keys
- Local folder paths, MCP server configuration, agent read grants
- Session/UI state or other machine-specific settings

The vault itself remains encrypted on disk. The exported backup contains
plaintext conversation text in the destination file (created with owner-only
`0600` permissions), so store it like any other private document.

## Restore behaviour

1. Choose a file with the native open panel. The file is size/extension
   checked, decoded, validated (required fields, field lengths, duplicate ids,
   safe identifiers with no path separators or control characters, project
   references, limits) and its checksum verified.
2. Review a summary: format/version, export time, profile, project,
   conversation, message, memory and preference counts and checksum status.
3. Confirm **Merge and Restore**. Conversations and memories are **merged**:
   existing sessions are kept and imported ones with colliding ids are
   skipped; memories with colliding `(project, name)` are kept as-is. The
   backup's local profile and listed preferences **replace** the current
   values.
4. The Rust helper validates the conversation document again and inserts in a
   single immediate transaction. Any validation or insert error rolls the
   whole conversation import back. Preferences and profile (validated in
   full first, then written) are applied only after the conversation import
   succeeds; a crash exactly between those two steps could leave merged
   conversations with the previous preferences, which re-restoring the same
   backup corrects (conversation import is idempotent).
5. Export writes a temporary file in the chosen directory with `0600`
   permissions and atomically renames it over the destination.

No part of backup or restore touches Keychain APIs or provider credentials.
