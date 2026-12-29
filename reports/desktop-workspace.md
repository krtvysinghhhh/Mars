# Desktop workspace

This development build targets macOS 13 or later. Before opening an older vault, make an encrypted backup in the previous build. Opening it upgrades the vault to schema 8. Older versions reject that schema. Keep the original key and use a new path when restoring.

## Working on a project

Choose the project, then use the chat tools menu to choose a directory. Saved project folders lets you name up to sixteen locations per project. Each saved entry contains the canonical path and local device and inode identifiers. Reopening requires an explicit selection and an identity check. A replacement directory requires a new selection. Forget removes the bookmark and leaves both the directory and current window selection alone. Full backups include these entries. Individual session exports exclude the bookmark registry. Existing transcripts and agent reports can still contain paths.

Project context and Git previews one source per turn. A folder preview lists names. A glob without a slash matches basenames and a glob with a slash matches relative paths. Search and glob stop at 500 entries or 40 results. Local skill discovery looks for SKILL.md in accessible directories. A selected skill is displayed as text with a checksum. Inspect the content before attaching. The checksum identifies the snapshot and does not establish trust. Filtered preview rows retain their row numbers and attaching sends the whole displayed snapshot, including any row comment. File editing saves a separate copy. Agent edits use the existing approval and checkpoint workflow.

Git diff compares up to 200 indexed regular files against working file bytes, with a 256 KiB file cap. The macOS reader accepts complete SHA-1 indexes v2 and v3 up to 4 MiB, and local loose blobs for individual comparisons. It uses the system zlib and CommonCrypto APIs. It skips inaccessible or ignored files, does not evaluate Git filters, and never invokes Git. This is a partial comparison. It cannot certify a clean worktree.

File commands lets you inspect an approved file using wc, head, tail or cat. Input is pinned to the command review and provided through stdin. The process working directory is / and the sandbox denies writes, subprocesses and networking. Project command denies take precedence. A sandbox startup failure stops the operation.

## Reviews and handoff

In the conversation menu choose Settle or Snooze. Return a conversation manually or wait for its snooze deadline. These are sidebar organization states. No execution is scheduled. Hand off selected messages attaches a reviewed selection of complete, loaded messages to a prompt-only chat with the chosen model. The existing chat remains open. Agent calls have their own history behavior.

Project automation queues prompts for manual review while the project is open on this Mac and its clock is enabled. The clock checks every 30 seconds and on wake. Multiple windows share the same project queue. Tasks and activity also supports manual dependencies. Queue each stage with the previous task number, begin its review, then record the result before the five-minute lease expires. Refresh Recent tasks after actions. Expire stale reviews marks expired leases failed. Pending dependents require successful completion and are never executed automatically.

Chat usage and pricing counts successful saved chat responses since opening the project in this window. Price inputs persist on the device. Totals depend on reported counts. Review all text for credentials and local details before sending. Pattern checks cannot identify every secret.
