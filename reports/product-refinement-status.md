# Mars — Product Refinement & Design Audit Ledger

Branch: `refine/mars-0.3.0-product`
Baseline: `254aa85` (`release/mars-0.3.0-rc`)
Verified environment: macOS 27.3.1 (arm64, Apple M2, 8 GB), Swift 6.4.4, Rust 1.100.1

## Status Legend
- `Fixed and verified`
- `Implemented, native verification pending`
- `Already correct`
- `Partially resolved`
- `External dependency blocked`
- `Requires further investigation`

---

## P0 — Functional Correctness & Auth

| ID | Priority | Summary | Status | Relevant Files | Verification Evidence | Commit | Blocker |
|---|---|---|---|---|---|---|---|
| C19 | P0 | Gemini model selectable without configured key -> 401 on send | Implemented, native verification pending | `macos/Features/runner.swift`, `macos/Features/workspace.swift` | Removed `if addresses.isEmpty` fallback in `Runner.connectedCatalogs`; added stale cloud-route guard in `refreshConnectedCatalogs`; Swift typecheck passed | Pending commit | — |
| C20 | P0 | Second Gemini model (`GEMINI 4 ARGON`) fails 401 on send without key | Implemented, native verification pending | `macos/Features/runner.swift`, `macos/Features/workspace.swift` | Same root cause as C19 (`catalog.v1|gemini` surfaced without Keychain key); Swift typecheck passed | Pending commit | — |
| C21 | P0 | SmolLM2 135M unrelated cheese/recipe response on "Hi" | Partially resolved | `src/local.rs`, `macos/Features/localserver.swift` | Verified `llama-server` multi-turn SmolLM2 E2E passes; `llama-completion` wraps history in single user turn; 135M model quality limit also applies | — | Small 135M model quality limit |
| C22 | P0 | `Token usage unavailable` clutter in top-right toolbar | Implemented, native verification pending | `macos/Features/runner.swift` | Removed fallback `"Token usage unavailable"` string in `runner.swift`; Swift typecheck passed | Pending commit | — |
| AC01 | P0 | Google sign-in disabled in Settings -> Account | External dependency blocked | `macos/Features/accountservice.swift` | PKCE + `ASWebAuthenticationSession` implemented; clarified unavailable message | Pending commit | External `MarsAccountOrigin` OAuth service not configured |
| AC02 | P0 | GitHub sign-in disabled in Settings -> Account | External dependency blocked | `macos/Features/accountservice.swift` | PKCE + `ASWebAuthenticationSession` implemented; clarified unavailable message | Pending commit | External `MarsAccountOrigin` OAuth service not configured |

---

## Phase A — Design System, Typography, Layout & Color

| Group | Priority | Scope | Status | Relevant Files | Verification Evidence | Commit | Blocker |
|---|---|---|---|---|---|---|---|
| G | P1/P2 | Shared design tokens, spacing, radii, typography, focus rings | Implemented, native verification pending | `macos/Features/theme.swift` | Added `managementMaxWidth`, `sectionSpacing`, `cardPadding`, `panelRadius`, `controlRadius`, `sectionHeading`; Swift typecheck passed | Pending commit | — |
| CL | P1/P2 | Color & surfaces: unify blue/pink accents, reduce glow, contrast, status symbols | Implemented, native verification pending | `macos/Features/theme.swift`, `macos/Features/plugins.swift`, `macos/Features/composer.swift` | Reduced default glow (`0.015` / max `0.08`); unified `DesignTokens.ink` on primary buttons; replaced colored dot with status symbol | Pending commit | — |

---

## Phase B — Navigation, Conversation, Composer, Welcome & Marsian

| Group | Priority | Scope | Status | Relevant Files | Verification Evidence | Commit | Blocker |
|---|---|---|---|---|---|---|---|
| S | P1/P2 | Sidebar hierarchy, Terminal placement, search separator, overflow, collapsed mode | Implemented, native verification pending | `macos/Features/workspace.swift` | Promoted `Mars` wordmark to `.title3`; moved `Terminal` into `Workspace` section separate from `Library`; Swift typecheck passed | Pending commit | — |
| C | P1/P2 | Conversation reading column, historical model attribution, failure recovery, toolbar cleanup | Implemented, native verification pending | `macos/Features/runner.swift`, `macos/Features/workspace.swift` | Removed `Token usage unavailable` toolbar clutter; hid `Share` on empty chats | Pending commit | — |
| CO | P1/P2 | Unified Chat/Marsian composer, visible Send/Stop, single attachment entry, readable model name, status text | Implemented, native verification pending | `macos/Features/composer.swift` | Consolidated attachment menu (`Add files or images…`), visible empty-state Send border, status symbol, trimmed noisy GGUF tags | Pending commit | — |
| W | P1/P2 | Welcome screen cohesion, vertical spacing, hide Share on empty chat | Implemented, native verification pending | `macos/Features/composer.swift`, `macos/Features/workspace.swift` | Tightened `EmptyConversationView` greeting + subtitle + composer spacing; hid `ShareLink` when timeline is empty | Pending commit | — |
| MA | P1/P2 | Marsian distinct agent workspace (capabilities, scope, mode, visible Send) | Implemented, native verification pending | `macos/Features/marsian.swift` | Added workspace scope/mode summary and descriptive empty state above composer | Pending commit | — |

---

## Phase C — Library & Terminal Workspaces

| Group | Priority | Scope | Status | Relevant Files | Verification Evidence | Commit | Blocker |
|---|---|---|---|---|---|---|---|
| ME | P1/P2 | User-oriented Memory management, natural labels, separate from project creation | Implemented, native verification pending | `macos/Features/workspace.swift` | Replaced `Preference value/name` with `What to remember` / `Memory label`, `Save memory`, `Delete…`, and scope header | Pending commit | — |
| F | P1/P2 | File library: single `Add files…` action, remove redundant `Add image…` | Implemented, native verification pending | `macos/Features/workspace.swift` | Consolidated to single `Add files…` button in `filesPage` | Pending commit | — |
| PR | P1/P2 | Projects workspace: auto-list existing projects, separate Open and Create, Personal workspace label | Implemented, native verification pending | `macos/Features/workspace.swift` | Separated `Open` and `Create`, auto-loaded `runner.projectIDs` on appear, distinguished Personal workspace | Pending commit | — |
| PL | P1/P2 | Plugins: installed plugins primary, clear Create disclosure & MCP distinction, unified accent | Implemented, native verification pending | `macos/Features/plugins.swift` | Moved `Installed` to top, put `Create a plugin` in `DisclosureGroup`, removed pink `.tint(theme.accent)` | Pending commit | — |
| MO | P1/P2 | Models discovery & hardware estimates | Already correct | `macos/Features/modelhub.swift`, `macos/Features/hubdetail.swift` | Existing Discover/Installed/Downloads + RAM estimates verified in codebase | — | — |
| T | P1/P2 | Terminal workspace: meaningful folder label, clean Open button | Implemented, native verification pending | `macos/Features/terminal.swift` | Replaced raw `/var/folders/...` display with `"Personal workspace (no project folder selected)"` + tooltip | Pending commit | — |

---

## Phase D — Settings Architecture & Screens

| Group | Priority | Scope | Status | Relevant Files | Verification Evidence | Commit | Blocker |
|---|---|---|---|---|---|---|---|
| ST | P1/P2 | Reorganize Settings IA (11 user-intent categories), fix clipped `About`, shared headers | Implemented, native verification pending | `macos/Features/settings.swift` | Consolidated 15 tabs into 11 user-intent categories; removed duplicate subtitles | Pending commit | — |
| GE | P1/P2 | General settings: move context margin/output budget to Advanced, clarify reset scope | Implemented, native verification pending | `macos/Features/settings.swift` | Moved `Context safety margin` & `Output budget` to `AdvancedPreferences`; clarified `Clear recent models` | Pending commit | — |
| CM | P1/P2 | Chat Models settings: remove repeated header, consolidated under `Models` | Implemented, native verification pending | `macos/Features/chatmodels.swift`, `macos/Features/settings.swift` | Removed duplicate `"Chat Models"` title; integrated with Favorites & Find local models | Pending commit | — |
| LA | P1/P2 | Local Account & Backup: tuck UUID/created date into technical details, clear encrypted vs plain JSON | Implemented, native verification pending | `macos/Features/localaccount.swift` | Moved `Profile ID` & `Created` into `DisclosureGroup("Technical details")`; renamed `Export Encrypted Backup…` / `Export Plain JSON…` | Pending commit | — |
| AC | P1/P2 | Account: clear explanation of Google/GitHub sign-in & local profile independence | Implemented, native verification pending | `macos/Features/accountservice.swift`, `macos/Features/settings.swift` | Consolidated with Account settings; clarified unavailable message | Pending commit | External `MarsAccountOrigin` |
| AP | P1/P2 | Appearance: clear mode vs theme, representative preview, numeric slider values | Implemented, native verification pending | `macos/Features/theme.swift` | Grouped Appearance mode, Typography, Accent & colors, Advanced customization disclosure with `%`/`x` readouts, and rich sidebar+chat+composer preview | Pending commit | — |
| PA | P1/P2 | Providers & Accounts (`Connections`): account lifecycle, health states, clear credentials | Already correct | `macos/Features/providereditor.swift`, `macos/Features/providers.swift` | Existing Connections view supports 74+ providers, multi-account slots, test connection, saved models | — | — |
| MS | P1/P2 | Models settings: consolidated with Chat Models & Favorites | Implemented, native verification pending | `macos/Features/settings.swift` | Merged into `Models` settings category | Pending commit | — |
| LI | P1/P2 | Local Inference: consolidated into `Models` (`Find local models`) | Implemented, native verification pending | `macos/Features/settings.swift` | Merged into `Models` settings category | Pending commit | — |
| AT | P1/P2 | Agent & Tools: `"Remove saved file access"`, consolidated with MCP under `Agents & Integrations` | Implemented, native verification pending | `macos/Features/settings.swift` | Renamed button and merged with MCP servers | Pending commit | — |

---

## Cross-Cutting Concerns

| Area | Priority | Scope | Status | Relevant Files | Verification Evidence | Commit | Blocker |
|---|---|---|---|---|---|---|---|
| Typography | P1/P2 | Semantic scale, Small–Extra Large scaling, Markdown readability | Partially resolved | `macos/Features/theme.swift` | `dynamicTypeSize` wired across workspace & Settings | — | — |
| Microcopy | P2 | Plain human English across labels, buttons, empty states | Implemented, native verification pending | `macos/Features/*.swift` | Replaced `"Preference value"`, `"Open or create"`, `"Revoke remembered local reads"`, `"Token usage unavailable"` | Pending commit | — |
| IA | P1 | Consolidated Settings (11 categories) & Sidebar (`Workspace` vs `Library`) | Implemented, native verification pending | `macos/Features/settings.swift`, `macos/Features/workspace.swift` | Swift typecheck passed | Pending commit | — |
| Accessibility | P2 | VoiceOver labels, keyboard navigation, non-color status, Reduce Motion | Partially resolved | `macos/Features/composer.swift`, `macos/Features/theme.swift` | Added status symbol in composer; preserved `accessibilityLabel`s | — | Full VoiceOver session not run |
| Missing Evidence | P2/P3 | Collapsed sidebar, light mode, smaller windows, streaming, populated states | Requires further investigation | Native app build | Pending `scripts/mac.sh` build & launch verification | — | — |
