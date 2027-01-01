# OpenCode and Mars capability matrix

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

Audited against [OpenCode dev at 990ce89a](https://github.com/anomalyco/opencode/commit/990ce89a6a615c017e76714a9612e4e5ae9bcf53) and [Mars at 558a368](https://github.com/krtvysinghhhh/Mars/commit/558a36820c3c05bf86b5a3c6dc17b3ac888b28f2). Mars changes through this working revision are included. The upstream [MIT license](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/LICENSE) was checked. No upstream implementation or assets were imported.

This is a source audit of selected workflows, the desktop shortcut registry, provider registry and top-level configuration. It is incomplete for nested preferences, runtime contributions, plug-in commands, submenus, installer behaviour and error states. No installed copy of OpenCode was accessed. Every changed Mars control awaits physical verification. See [prior device observations](macos.md) for the older build. Tests listed below are the relevant checks, with run results in [docs/testing.md](../docs/testing.md).

Mars UI symbols refer to [mars.swift](../macos/mars.swift). Database operations live in [store.rs](../src/store.rs) and [store](../src/store), native dispatch in [main.rs](../src/main.rs), adapters in [provider.rs](../src/provider.rs) and [catalog.rs](../src/provider/catalog.rs). Scope and priority are given in the last column. P0 covers reported regressions, P1 covers workflow gaps and P2 covers additional integrations. An implementation with only a headless test cannot earn physical acceptance.

## Navigation and desktop

| Capability | OpenCode evidence | Mars UI | Mars backend | Integration | Relevant coverage | Priority and remaining work |
|---|---|---|---|---|---|---|
| Sidebar drag and collapse | [Live resize state and dock width](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/apps/desktop/src/shell/view/sidebar.rs#L105) | Workspace.workspaceSplit / commitWidth | SceneStorage plus AppStorage | Implemented but unverified | Runner width limits | P0 Drag with trackpad and relaunch two windows |
| Conversation groups and menus | [Offered actions and session marks](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/session-menu/src/host.rs#L23) | ConversationRow / conversationList / sessionRow | Store.sessions, flags and rename | Partially implemented | RunnerCheck and core | P0 Test action dismissal in search, more than 100 chats and keyboard traversal |
| Delete and recover | [Deletion state transitions](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/session-menu/src/delete.rs#L158) | exportSession / sessionRemoved | Vault remove-session with verified copy | Implemented but unverified | vault.py and RunnerCheck | P0 Confirm current window and other windows clear deleted rows |
| Session export | [Export format choices](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/session-menu/src/export.rs#L21) | exportSession and save panel | Encrypted session export | Partially implemented | vault.py | P1 Portable import, key transfer and cancellation |
| Branch and regenerate | [Fork modal and pending target](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/history/src/fork/mod.rs#L65) | prepareBranch / messageView | Store.branch and fork_before | Partially implemented | core and RunnerCheck | P1 Verify complete new-turn flow after review |
| Undo history | [History rewind workflow](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/history/src/rewind/mod.rs) | Independent branch only | No project file rollback | Missing | None | P2 Transaction log, file snapshots and conflict rules |
| Find and jump | [Find feature](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/find/src/lib.rs) | runSearch and selectSession | Store.search via FTS | Partially implemented | RunnerCheck | P1 Focus individual match on older pages |
| Command launcher | [Desktop command picker](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/palette.rs) | Workspace.palette | Native action dispatch | Partially implemented | Previous M2 screenshot | P1 Exercise filtering and command scopes |
| Key assignments | [Shortcut preferences](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/settings/src/pages/shortcuts.rs) | shortcutButtons and SettingsView | System shortcuts | Partially implemented | Earlier manual subset | P2 Rebinding, conflicts and recovery |
| Window persistence | [Placement, registry, reopen](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/windows/src/lib.rs#L35) | Workspace and MarsApp | Per-window runner and shared vault notifications | Partially implemented | Runner scope reset | P0 Test simultaneous chat, edit, move and recovery |
| Notifications | [Desktop notification surface](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/notifications/src/lib.rs) | None | None | Missing | None | P2 Consent and redacted notification payloads |
| Updater | [Update lifecycle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/updater/src/lib.rs) | None | No signed feed | External blocker | None | P2 Signing identity, update verification and approval |

## Composer and files

| Capability | OpenCode evidence | Mars UI | Mars backend | Integration | Relevant coverage | Priority and remaining work |
|---|---|---|---|---|---|---|
| File picker and queue | [Queue add and add_path](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/composer-input/src/attachments/mod.rs#L158) | attachText, Runner.stage, fileReview | Native attachments and policy.attachment | Partially implemented | attachment.py, RunnerCheck | P0 Verify picker, review and consent after removal |
| Drag and drop | [Drop event handling](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/composer-input/src/dropzone.rs#L97) | composerBlock dropDestination | Same atomic text batch | Implemented but unverified | Batch tests only | P0 Finder drag, alias rejection and cancellation |
| Image and document payloads | [Transfer and upload states](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/composer-input/src/attachments/uploads.rs#L37) | Image picker with staged review; OCR/PDF remains text-only Attach | mars.v2 bounded image frames and Chat/Claude/Gemini/Responses image parts; PDF/document payload absent | Partially implemented | Rust image/provider tests, RunnerCheck image staging, loopback protocol | P1 Live vision verification, PDF/document payloads, clipboard review and encrypted image restoration |
| Slash operations | [Slash command recognition](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/composer-input/src/slash.rs) | None | None | Missing | None | P2 Scope allowlist and command dispatch |
| Mentions | [Mention suggestions](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/mentions/src/lib.rs) | None | No context resolver | Missing | None | P2 File scope, consent and completion menu |
| Prompt recall | [Prompt history](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/composer-input/src/prompt_history.rs) | Draft banner handles interrupted replies only | Store.draft, close_turn | Partially implemented | RunnerCheck | P1 Unsent drafts and explicit prompt reuse |
| Context compaction | [Core compaction and precomputation](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/session/compaction.ts#L305) | One-request include-history option and labelled local estimate | Explicit model limits, byte-based history planning and overflow errors | Partially implemented | context.rs tests, native_driver, protocol replay | P1 Image-aware token accounting, source retention, summarization and review |
| Prompt preparation | [Core prepares and materializes submitted input](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/session/prompt.ts#L34) | sendFromComposer / sendMessage | Rust chat and ask operations | Partially implemented | Protocol replay, synthetic SSE | P0 Test native model conversation, cancellation, retry and switching |

## Provider and settings

| Capability | OpenCode evidence | Mars UI | Mars backend | Integration | Relevant coverage | Priority and remaining work |
|---|---|---|---|---|---|---|
| Authentication | [Sign-in state, paste and retry](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/connect/src/machine.rs#L96) | ProviderEditor and ModelRoute.hint | Credentials.put and get | Partially implemented | Runner validation and hosted Keychain | P0 Test replacement and failure with approved account |
| Credential use | [Desktop dispatches a connection request to its server](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/connect/src/run.rs#L220) | Runner.run and ProviderEditor | Endpoint authentication, single requested route | Partially implemented | Local spoof and redaction tests | P1 OAuth, revocation at provider, multiple accounts and live gateway authentication |
| Model discovery | [Server and directory scoped catalog](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/connect/src/catalog.rs#L244) | Workspace.modelControls | Endpoint.model_info and catalog.parse | Partially implemented | Catalog fixtures and framed replay | P1 Live pagination, availability and normalization |
| Favorites and model settings | [Model controls scoped to provider](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/settings/src/pages/models.rs#L108) | favoriteControls, recents and model picker | Model identifier used for subsequent chat | Partially implemented | Offline ID validation | P1 Verify favorites across relaunch, model-specific budgets and pricing |
| Settings organization | [General, appearance, extensions and more](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/settings/src/pages/mod.rs#L5) | SettingsView, GeneralPreferences, VaultControlsView | UserDefaults, Keychain and vault operations | Partially implemented | Hosted storage checks | P0 Validate first launch, persistence, keyboard and restoration |
| Configuration | [Core loads and reconciles configuration](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/config.ts#L344) | Native settings only | No third-party configuration import | Partially implemented | None for import | P2 Define versioned schema, redact secrets and validate before applying |

## Coding and execution

| Capability | OpenCode evidence | Mars UI | Mars backend | Integration | Relevant coverage | Priority and remaining work |
|---|---|---|---|---|---|---|
| Projects and switching | [Registration and remote picker](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/projects/src/lib.rs#L49) | projectControls and sessionRow | Store.ensure_project, move_session and duplicate | Partially implemented | vault.py scoped move and search | P1 Project deletion, instruction scopes and concurrent changes |
| File browsing and previews | [Desktop file host](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/files/src/host.rs) | Code controls | policy.preview reads scoped text | Partially implemented | core preview_scope | P1 Repository tree and content search with ignore rules |
| Change review | [Diff display and refresh state](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/review/src/lib.rs#L91) | Approval and history diffs, per-edit restore | Git HEAD label and content-checked nonempty text checkpoints | Partial | Protocol replay tests intervening edits and repeat restore | P1 Git status, crash-atomic edits |
| Worktree navigation | [Worktree entry point](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/workspace-tools/src/lib.rs#L16) | Directory selector only | No Git worktree API | Missing | None | P2 Safe read-only status, repository boundary and scoped changes |
| Terminal | [Terminal surface](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/terminal-surface/src/lib.rs) | Review once | macOS sandbox, system filters, input and executable digest binding, no shell | Partial | Rust sandbox tests | P1 No interactive terminal; no unrestricted fallback |
| Agent identity | [Agent get, select and list](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/agent.ts#L96) | `/agent`, latest run, context estimate, root AGENTS.md opt-in | v6 run snapshots, model binding, recent keyword retrieval, whole-exchange eviction | Partial | Store and protocol tests | P1 Named roles, nested instructions and semantic compaction |
| Subagents | [Running state and activity](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/subagents/src/lib.rs#L49) | Child activity at step boundaries | Isolated research calls, two parallel, three turns/four reads, shared cancellation | Partial | Concurrent fixture, blocked child write, interrupted claim | P2 Live visualization and independent child resume |
| Tool authorization | [Permission ask and assert](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/permission.ts#L401) | File and send confirmations | Local policy functions only | Partially implemented | Traversal and credential tests | P1 Durable scoped approvals and denial tests |
| Durable tools | [Start, wait and cancel](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/tool.ts#L444) | Recent tasks, events and cancel | enqueue, claim, recover and finish | Partially implemented | Task lease and event tests | P1 No executor until OS isolation and recovery semantics exist |
| MCP connections | [Core registration and OAuth](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/mcp/index.ts#L592) | MCP & permissions sheet | Sandboxed standalone stdio on macOS, HTTP session headers and bounded discovery | Partial | Loopback HTTP fixture only | P2 OAuth, Keychain and live server verification |
| MCP control | [Desktop toggle and sign-out state](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/mcp/src/lib.rs#L67) | Enable, disable, remove, check HTTP tools | Per-project settings and deny rules | Partial | Protocol replay | P2 Stdio health and cancellation |
| Plugin registration | [Desktop plugin startup](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/plugin-boot/src/lib.rs) | None | No plugin loader | Missing | None | P2 Signed manifests, explicit enablement and containment |
| Hooks and extensions | [Session and permission domains](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/plugin/hooks.ts#L15) | None | No extension interpreter | Missing | None | P2 Compatibility, isolation, revocation and crash tests |

## Desktop command inventory

The [keymap](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs) and [base bindings](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/base.rs) define these 90 registrations. The Mac defaults include scoped, hidden and unlisted entries. Host overrides, other command sources and runtime availability require a desktop check. The last column identifies the nearest native operation. A blank mapping means no verified equivalent in this audit.

| Registered command | Scope in registry | Mac default | Mars surface or binding |
|---|---|---|---|
| [command.palette](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L262) | row | `mod+k, mod+shift+p` | ⌘K |
| [commands.search](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L263) | row | `none` | Command filter |
| [sessions.search](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L264) | row | `mod+shift+f` | ⇧⌘F |
| [quick.open](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L266) | row | `mod+o` | — |
| [settings.open](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L267) | row | `mod+comma` | Settings |
| [settings.openWindow](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L268) | row | `mod+shift+comma` | Settings scene |
| [home.toggle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L270) | row | `mod+b` | — |
| [sidebar.toggle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L271) | row | `mod+shift+b` | ⌥⌘S |
| [review.toggle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L273) | row | `mod+alt+b, mod+shift+r` | — |
| [project.open](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L276) | scoped | `mod+o` | Code → Choose project directory |
| [project.home](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L277) | hidden | `mod+alt+n` | — |
| [project.select](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L278) | row | `mod+shift+o` | Project menu |
| [view.zoomIn](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L280) | unlisted | `mod+=, mod+plus, mod+shift+=` | — |
| [view.zoomOut](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L281) | unlisted | `mod+-, mod+shift+-` | — |
| [view.resetZoom](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L282) | unlisted | `mod+0` | — |
| [permissions.autoaccept](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L284) | row | `mod+shift+a` | — |
| [input.focus](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L285) | row | `ctrl+l` | Focus message |
| [tab.new](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L286) | row | `mod+t, mod+n` | ⇧⌘N creates a chat |
| [tab.close](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L287) | row | `mod+w` | — |
| [tab.closeSession](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L289) | row | `mod+alt+w` | — |
| [tab.reopenClosed](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L290) | row | `mod+shift+t` | — |
| [tab.closedSearch](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L293) | row | `none` | — |
| [tab.prev](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L296) | scoped | `mod+alt+left, mod+shift+[, ctrl+shift+tab` | — |
| [tab.next](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L306) | scoped | `mod+alt+right, mod+shift+], ctrl+tab` | — |
| [session.previous](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L316) | row | `alt+up` | ⌥↑ |
| [session.next](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L317) | row | `alt+down` | ⌥↓ |
| [session.previous.unseen](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L318) | row | `shift+alt+up` | — |
| [session.next.unseen](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L319) | row | `shift+alt+down` | — |
| [session.jumpToMessage](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L321) | row | `mod+alt+g` | — |
| [message.previous](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L323) | row | `mod+alt+[` | — |
| [message.next](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L324) | row | `mod+alt+]` | — |
| [tab.1](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L325) | hidden | `mod+1` | — |
| [tab.2](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L326) | hidden | `mod+2` | — |
| [tab.3](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L327) | hidden | `mod+3` | — |
| [tab.4](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L328) | hidden | `mod+4` | — |
| [tab.5](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L329) | hidden | `mod+5` | — |
| [tab.6](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L330) | hidden | `mod+6` | — |
| [tab.7](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L331) | hidden | `mod+7` | — |
| [tab.8](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L332) | hidden | `mod+8` | — |
| [tab.9](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L333) | hidden | `mod+9` | — |
| [common.goBack](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L334) | row | `mod+[` | — |
| [common.goForward](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L335) | row | `mod+]` | — |
| [session.search](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L338) | row | `mod+f` | ⌘F searches across conversations |
| [session.find.next](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L339) | unlisted | `mod+g` | — |
| [session.find.previous](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L340) | unlisted | `mod+shift+g` | — |
| [session.background](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L341) | scoped | `ctrl+b` | — |
| [session.rename](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L342) | scoped | `ctrl+r` | Row → Rename |
| [session.archive](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L344) | row | `mod+shift+s` | Row → Archive |
| [model.choose](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L345) | row | `mod+'` | ⇧⌘M |
| [agent.cycle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L346) | row | `mod+.` | — |
| [agent.cycle.reverse](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L347) | row | `mod+shift+.` | — |
| [model.variant.cycle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L348) | row | `mod+shift+d` | — |
| [file.attach](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L350) | row | `mod+u` | ⇧⌘O |
| [prompt.dictate](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L352) | row | `mod+shift+m` | — |
| [prompt.submit](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L354) | scoped | `enter` | ⌘Return |
| [prompt.newline](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L356) | scoped | `shift+enter, alt+shift+enter` | Return |
| [prompt.submit.alternate](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L357) | scoped | `mod+enter, mod+shift+enter` | ⌘Return |
| [prompt.submit.first](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L358) | scoped | `alt+enter` | — |
| [prompt.submit.inPlace](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L359) | scoped | `ctrl+enter` | — |
| [edit.pastePlain](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L362) | hidden | `mod+shift+v` | — |
| [question.submit](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L363) | unlisted | `mod+enter, ctrl+enter, mod+shift+enter, ctrl+shift+enter` | — |
| [prompt.stop](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L366) | row | `escape, ctrl+g` | Escape |
| [file.open](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L367) | row | `mod+p` | Code → Choose file |
| [bottom.toggle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L371) | row | `mod+j` | — |
| [file.tab.new](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L372) | hidden | `mod+t` | — |
| [file.tab.prev](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L373) | hidden | `mod+shift+[` | — |
| [file.tab.next](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L374) | hidden | `mod+shift+]` | — |
| [fileTree.toggle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L375) | hidden | `mod+\\` | — |
| [edit.copy](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L376) | hidden | `mod+c` | Native copy |
| [terminal.copy](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L380) | hidden | `super+c, ctrl+shift+c` | — |
| [terminal.paste](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L381) | hidden | `super+v` | — |
| [terminal.selectAll](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L382) | hidden | `super+a` | — |
| [terminal.killLine](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L383) | hidden | `super+backspace` | — |
| [dev.knobs](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L384) | unlisted | `alt+shift+mod+k` | — |
| [dev.rewind](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L385) | hidden | `mod+alt+shift+r` | — |
| [dev.demo.replay](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L387) | hidden | `mod+alt+r` | — |
| [dev.demo.pause](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L388) | hidden | `mod+alt+p` | — |
| [window.new](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L390) | hidden | `none` | WindowGroup |
| [window.close](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L391) | hidden | `none` | System close |
| [window.toggleFullScreen](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L395) | hidden | `none` | — |
| [app.quit](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L399) | unlisted | `none` | System quit |
| [mcp.toggle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L406) | row | `mod+semicolon` | — |
| [session.branch.choose](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L409) | row | `mod+alt+b` | Message menu |
| [session.location.select](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L410) | row | `mod+alt+o` | — |
| [session.location.cycle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L411) | row | `mod+alt+l` | — |
| [context.addSelection](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L413) | row | `mod+shift+l` | — |
| [session.question.back](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L415) | scoped | `mod+[` | — |
| [settings.search.focus](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L416) | scoped | `mod+f` | — |
| [prompt.mode.toggle](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L418) | row | `mod+shift+x` | — |
| [sidebar.sections.new](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/crates/opencode-ui/src/keymap/mod.rs#L420) | hidden | `mod+g` | — |

## Provider registry

[Core loader](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/provider-packages.ts) and [package definitions](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/core/src/provider-packages.generated.ts) identify 133 package entries grouped under 35 provider IDs. This is a list of loaders. It does not prove a current subscription, model, endpoint or working account. The desktop connection flow [dispatches requests](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/connect/src/run.rs#L220) to a server. Mars sends only the selected credential and has no subscription login flow. All named cloud routes below require live verification. Metadata, routing and usage parsing are distinct checks.

| Provider ID | Loaders | APIs | Modalities | Credential types | Mars route for text |
|---|---:|---|---|---|---|
| alibaba | 6 | chat-completions, openai-embeddings, alibaba-images, messages, responses | language, embedding, image | api-key | — |
| amazon-bedrock | 5 | converse, responses, chat-completions, messages | language | sigv4 | — |
| anthropic | 1 | messages | language | auth-token | anthropic |
| anthropic-compatible | 1 | messages | language | auth-token | — |
| azure | 7 | responses, chat-completions, openai-decisions, openai-embeddings, openai-images, messages | language, decision, embedding, image | api-key | — |
| baseten | 2 | chat-completions, baseten-system-one | language, decision | api-key | — |
| byteplus | 1 | seedance-video | video | api-key | — |
| cerebras | 1 | chat-completions | language | api-key | — |
| cloudflare-ai-gateway | 2 | chat-completions, cloudflare-run-decisions | language, decision | api-key | — |
| cloudflare-workers-ai | 3 | chat-completions, cloudflare-run-decisions, cloudflare-workers-ai-images | language, decision, image | api-key | — |
| cohere | 3 | cohere-chat, chat-completions, openai-embeddings | language, embedding | api-key | — |
| deepgram | 1 | deepgram-transcription | transcription | api-key | — |
| deepinfra | 3 | chat-completions, openai-embeddings, openai-images | language, embedding, image | api-key | — |
| deepseek | 1 | chat-completions | language | api-key | deepseek |
| digitalocean | 5 | chat-completions, system-one, openai-embeddings, openai-images, responses | language, decision, embedding, image | api-key | — |
| fireworks | 2 | chat-completions, openai-embeddings | language, embedding | api-key | fireworks |
| google | 9 | generate-content, google-decisions, google-embed-content, google-images, interactions, interactions-images, google-speech, google-transcription, google-interactions-video | language, decision, embedding, image, speech, transcription, video | api-key | gemini |
| google-vertex | 14 | generate-content, messages, chat-completions, google-decisions, google-vertex-predict-embeddings, google-images, interactions, interactions-images, mistral-chat, responses, google-speech, google-transcription | language, decision, embedding, image, speech, transcription | access-token | — |
| groq | 1 | chat-completions | language | api-key | groq |
| meta | 6 | responses, chat-completions, meta-images, messages, meta-video | language, image, video | api-key | — |
| minimax | 6 | messages, chat-completions, minimax-images, responses, minimax-video | language, image, video | api-key | — |
| mistral | 1 | mistral-chat | language | api-key | mistral |
| moonshotai | 4 | chat-completions, messages, responses | language | api-key | — |
| openai | 8 | responses, chat-completions, openai-decisions, openai-embeddings, openai-images, openai-speech, openai-transcription | language, decision, embedding, image, speech, transcription | api-key | openai |
| openai-compatible | 7 | chat-completions, system-one, openai-embeddings, openai-images, responses, openai-speech, openai-transcription | language, decision, embedding, image, speech, transcription | api-key | local:PORT (loopback), public HTTPS /v1 with explicit key |
| opencode | 4 | chat-completions, system-one, openai-speech, openai-transcription | language, decision, speech, transcription | api-key | — |
| openrouter | 6 | chat-completions, system-one, openai-embeddings, openai-images, responses, openrouter-video | language, decision, embedding, image, video | api-key | openrouter |
| togetherai | 1 | chat-completions | language | api-key | together |
| typesafe-ai | 1 | system-one | decision | api-key | — |
| venice | 2 | chat-completions, responses | language | api-key | — |
| vercel-ai-gateway | 7 | messages, chat-completions, openai-decisions, openai-embeddings, openai-images, responses | language, decision, embedding, image | api-key | — |
| volcengine | 1 | seedance-video | video | api-key | — |
| xai | 4 | responses, xai-images, xai-speech, xai-video | language, image, speech, video | api-key | xai |
| zai | 3 | chat-completions, zai-images | language, image | api-key | — |
| zai-coding-plan | 4 | chat-completions, messages, responses | language | api-key | — |

Additional Mars routes include huggingface, local, llama.cpp, ollama and lmstudio. A missing mapping means no named native route was established here.

## Configuration and settings

The [top-level config schema](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/schema/src/config.ts) and [desktop Settings modules](https://github.com/anomalyco/opencode/blob/990ce89a6a615c017e76714a9612e4e5ae9bcf53/packages/desktop/features/settings/src/pages/mod.rs) have different scopes. The following list maps top-level fields, without treating referenced schemas as implemented in Mars.

| Upstream key | Closest Mars implementation | Outstanding scope |
|---|---|---|
| shell | No direct mapping | P2 · assess scope and permissions before adding |
| model | Model picker | Per-model overrides |
| default_agent | No direct mapping | P2 · assess scope and permissions before adding |
| update | Local build | Signed upgrades |
| share | No direct mapping | P2 · assess scope and permissions before adding |
| enterprise | No direct mapping | P2 · assess scope and permissions before adding |
| username | No direct mapping | P2 · assess scope and permissions before adding |
| timezone | No direct mapping | P2 · assess scope and permissions before adding |
| automations | Manual queue | Independent execution |
| permissions | Prompt and attachment approval | Durable scoped rules |
| policies | No direct mapping | P2 · assess scope and permissions before adding |
| agents | No direct mapping | P2 · assess scope and permissions before adding |
| snapshots | Vault backups | Source tree rollback |
| watcher | No direct mapping | P2 · assess scope and permissions before adding |
| formatter | No direct mapping | P2 · assess scope and permissions before adding |
| lsp | No direct mapping | P2 · assess scope and permissions before adding |
| media | Direct images for explicitly advertised vision models; OCR/PDF text via Attach | Audio, PDF payloads and richer media processing |
| tool_output | No direct mapping | P2 · assess scope and permissions before adding |
| mcp | No direct mapping | P2 · assess scope and permissions before adding |
| compaction | Bounded context only | Summarization and verification |
| skills | No direct mapping | P2 · assess scope and permissions before adding |
| commands | Native palette | User-defined commands |
| instructions | Manual preferences | Project-level instruction resolver |
| references | No direct mapping | P2 · assess scope and permissions before adding |
| websearch | No direct mapping | P2 · assess scope and permissions before adding |
| plugins | No direct mapping | P2 · assess scope and permissions before adding |
| worktree | No direct mapping | P2 · assess scope and permissions before adding |
| warming | No direct mapping | P2 · assess scope and permissions before adding |
| providers | ProviderEditor | Additional accounts and live gateway tests |
| identities | No direct mapping | P2 · assess scope and permissions before adding |
| experimental | No direct mapping | P2 · assess scope and permissions before adding |

## Mars-specific gates

- Provider metadata flags describe upstream APIs. The current composer sends text. OAuth, non-v1 gateway paths, pricing and live fallback are unverified or missing.
- The folder catalog is bounded. The direct worker runs once and exits. An independently operated server remains under its owner's control. Check model compatibility and unload behaviour separately for each runtime.
- The December 24 report records a Bonsai server result, incomplete Qwen shards and a mixed RSS sample. Run a new native conversation and single-instance soak before scoring the memory target.
- No unsandboxed plugin, terminal or model-controlled file writer is enabled. Code preview and manual task management do not establish tool execution.

## Native design coverage · Obsidian Precision

These statuses describe implementation. Physical visual and input acceptance is externally blocked. The two secondary design directions supply reading and telemetry guidance only.

| Screen or component | Status | Implementation and boundary |
|---|---|---|
| Obsidian dark and light | Existing but visually inconsistent, restyled | Dynamic colors, contrast borders, system fonts, template mark, window chrome, toolbar and resizable panes. Native controls retain OS appearance. |
| Conversation management | Existing and functional | Existing scoped pin, archive, rename, copy, move, duplicate, branch, export and recovery-first removal paths retained. Multi-window UI retest pending. |
| New conversation | Partially implemented | Bottom composer, command suggestions, reviewed text attachments, explicitly opted-in direct images for advertised vision models, explicit history. No arbitrary path autocomplete, PDF payload or live vision verification. |
| Long conversation | Partially implemented | Lazy timeline, code copy, formula wells, syntax styles, table rules. No complete TeX layout. |
| Onboarding | Existing but visually inconsistent, restyled | Storage and provider selection share working Keychain and vault actions. Live cloud validation requires credentials. |
| Model selector | Partially implemented | Search, manual IDs, favorites, recents, explicit local or cloud catalog requests, reported capabilities. No invented MLX runtime state or throughput. |
| Global command palette | Partially implemented | Commands and current project session titles, dedicated full-text search. No cross-project content search. |
| Model discovery and downloads | Partially implemented | GGUF and MLX candidate discovery, one-shot llama.cpp or installed mlx-lm via trusted Python on Apple Silicon. No bundled MLX runtime or live per-file transfer dashboard. |
| Agentic coding and approval | Partially implemented | Manual edits, exact review and exclusive export. No agent-written in-place patches, terminal or blanket permissions. |
| Projects, memory and automation | Partially implemented | Scoped project controls, edit and forget preferences, review queue with due time and priority. No autonomous scheduler. |
| MCP and extensions | Partial | Native server and policy sheet, approval-gated MCP calls; no OAuth or plugin host. |
| Native provider Settings | Partially implemented | Real credential actions, local scan, appearance and shortcuts. No OAuth or multiple account manager. |
| Privacy, diagnostics, About | Existing and functional | Encrypted backup and recovery, system and processor information, data location and application identity. No live footprint claims. |
| Physical acceptance | Externally blocked | Hosted view capture cannot check physical focus, pointer behavior, hardware performance or native inference. |
