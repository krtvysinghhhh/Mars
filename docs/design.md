# Design system (native macOS)

Objective: a calm, first-party macOS workspace for private chat. SwiftUI/AppKit only —
no decorative chrome beyond the official Mars
artwork. Source is split by feature under `macos/features/` (Theme, Runner, Workspace,
Composer, Messages, Marsian, Plugins, ModelHub, Providers, ProviderEditor, Settings,
Vault, AgentSettings, CodeReview, Schedules, HubDetail); `macos/mars.swift` is only the
app scene. Build scripts compile every feature file together as one module.

## Themes

`MarsTheme` (`macos/features/theme.swift`) is the single source of truth, persisted as
JSON in defaults key `mars.theme.v1`, with per-theme overrides and reset.

Built-in styles: System, Obsidian, Pure Black, Moonlight, Midnight Blue, Rose,
Soft Light, Custom. Each palette carries main/sidebar/composer surfaces, accent and
ambient-glow colors, glow intensity (0–0.16), text contrast (0.82–1.0), spacing density
(0.8–1.25) and appearance mode (system/light/dark). Surface colors outside a readable
luminance range fall back to a safe light/dark value; the accent is likewise clamped
for contrast in `MarsTheme.accent`.

`DesignTokens` provides the shared adaptive fallbacks (`workspace`, `sidebar`,
`selected`, `hover`, `border`, `primaryText`, `secondaryText`, `mutedText`, `ink`,
`onInk`, `error`) and metrics: `readingColumn` 720pt, `composerWidth` 680pt,
`rowHeight` 28pt, `rowRadius` 6pt. Views should prefer theme surfaces
(`theme.main/sidebar/composer/accent`) over raw tokens.

The ambient glow is one static `RadialGradient` over the main surface — stronger on
the empty conversation, weaker during chat. It is never animated and ignores hits.

## Typography

System font (San Francisco) throughout; SF Mono for code (`Font.mono` is system 12pt
monospaced). Body and composer text use `Font.body` (15pt prose via `DesignTokens.prose`).
Welcome heading: "Welcome", 28–36pt medium, tracking −0.8, primary at 85% opacity,
adaptive to available width — no name, punctuation or subtitle. Sidebar controls are
13pt; captions 11–12pt. Fixed sizes remain a known Dynamic Type limitation.

## Layout

- Window: default 1280×840, minimum 920×620.
- Sidebar order: New Chat, Marsian, Memory, Images, New Projects, Plugins, Models;
  then search, current project, pinned and recent conversations; Settings anchored at
  the bottom. Draggable 60–420pt (icon-only below 120pt, with tooltips), default 230pt,
  double-click divider restores 230pt. Width persists per-window (scene storage) with a
  shared fallback; it is written only when a drag ends or via accessibility adjustment.
- Reading column capped at 720pt, composer at 680pt, both centered.
- Composer: borderless rounded surface, auto-growing editor, icon-only toolbar
  (Image, Attach, Tools, Key, Send/Stop), placeholder "Ask Mars anything...".
  The key opens the provider/model popover; a filled key means a stream succeeded
  for that route/slot/model this session.
- Empty/error states must explain the next action in plain text; disabled controls are
  paired with a reason (tooltip or caption) rather than failing silently.
- Settings is a native sidebar of pages (General, Appearance, Providers & Accounts,
  Models, Local Inference, Agent & Tools, MCP, Memory, Privacy & Data, Shortcuts,
  Diagnostics, About) in a scrollable detail pane.

## Motion and interaction

Animations are restrained (sidebar motion ≈180ms ease, composer height ≈140ms),
disabled under Reduce Motion, and streaming tokens never animate layout. Focus returns
to the composer after popovers/palette close. Keyboard: Cmd+N new chat, Cmd+K palette,
Cmd+F search, Cmd+, settings, Cmd+Return send, Esc/⌘. stop, Cmd+/ sidebar, Cmd+\ inspector.

## Security presentation

Consent dialogs, cloud-send approval, plugin-install confirmation, MCP approval and
agent edit review are part of the design: destructive or credential-touching actions
always explain destination and scope before proceeding. Diff review separates hunks
with context lines and flags bidirectional control characters explicitly. Markdown
links are disabled in rendered messages.

## Design parity matrix — Stitch Obsidian Precision archive

Source: `stitch_mars_macos_ai_client_design_system.zip` (15 screen/HTML pairs +
`mars_native_macos_design_system.md` + `mars_swiftui_appkit_rust_handoff_spec.md`),
inspected 2026-12-25 at HEAD `d437fea`. Direction: Obsidian Precision (dark/light),
with Alabaster Editorial reading proportions and HUD Command density. Implementation
is native SwiftUI/AppKit + Rust; no HTML is embedded in the app.

Tokens in `DesignTokens` (macos/mars.swift) already match the spec hex values:
workspace `#FFFFFF`/`#141313`, sidebar `#F7F3F2`/`#191819`, well `#FFFFFF`/`#0E0E0E`,
hover `#F1EDED`/`#201F20`, selected `#EBE7E7`/`#2B2A2A`, border `#E2E0E4`/`#2C2B2E`
(with increased-contrast boost), on-surface `#1C1B1C`/`#E5E2E1`, ink `#18181B`/`#E4E1E6`.
Reading column 720 pt (wide content), composer 680 pt, prose 14 pt, mono 12 pt,
row height 28 pt. App icon, sidebar, empty state and About use the supplied full-colour
MARS logo without template tinting.

| # | Design screen | Mars implementation | Status | Remaining delta |
|---|---|---|---|---|
| 1 | Obsidian Precision dark (main conversation) | Chat workspace: sidebar, toolbar chip, timeline, composer | implemented | Inspector width/focus-restore details pending physical pass |
| 2 | Obsidian Precision light | Same workspace, light tokens | implemented | Recheck after toolbar-background change in physical pass |
| 3 | Alabaster Editorial light (direction variant) | Not adopted as primary | reference only | Editorial proportions (680 pt prose) already reflected in composer/reading widths |
| 4 | HUD Command dark (direction variant) | Not adopted as primary | reference only | Density ideas reflected in Diagnostics/usage lines |
| 5 | New conversation + @ autocomplete | Empty state + composer; file attach with review; Tools menu | partial | `@` mention popover and `/` commands not implemented (see reports/opencode.md) |
| 6 | Long conversation (markdown/math/tables/code) | Bounded `MessageBlock` renderer, LazyVStack, jump-to-latest | implemented | Verified physically 2026-12-24 on earlier build; recheck at HEAD in final pass |
| 7 | Onboarding / provider setup | Onboarding sheet (Private storage + Provider setup), key-prefix hint, Keychain save | partial | No endpoint auto-detection beyond prefix hint + gateway field; no discovered-model pricing rows |
| 8 | Global search + command palette (⌘K) | Cmd+K sheet (sections/actions), ⌘F sidebar FTS search | implemented | Palette tested on 2026-12-24. Fuzzy filtering was added later and needs a separate test. |
| 9 | Searchable model selector (local/MLX) | Model chip popover: search field, provider sections, favorites/recents, custom ID, loopback ports | implemented | Physical recheck at HEAD pending |
| 10 | Local model discovery + downloads | Settings → Local models folder scan (canonical paths), Downloads workspace, GGUF plan/select | partial | Download progress exists for the download op; no in-app model store |
| 11 | Agentic coding + tool approval | Code workspace: scoped preview, reviewed export (save-new-only), approval dialogs for attachments/removal | partial | No in-place patch application, terminal, or agent executor (deliberately disabled) |
| 12 | Projects, memory, automation | Project switcher, Memory section with editable rows, Tasks scheduling/priority (manual) | partial | Automations are scheduled tasks only; no triggers/runs UI like the mock |
| 13 | MCP servers / plugins / extensions | None (Settings has no extensions page) | missing / out of scope | No plugin runtime by design; see reports/opencode.md |
| 14 | Native provider & model settings | Settings scene: Providers & keys editor, Local models tab, gateway/endpoint fields | implemented | Live-provider authentication unverified (no approved credentials) |
| 15 | Privacy, diagnostics, About | Settings tabs: Diagnostics (system/memory/arch), About (MARS logo 48 pt, version), vault verify/backup/restore | partial | No “Strict Local-Only (Airgap)” toggle — cloud calls require explicit network consent per message instead; no backup timestamp metadata |

### Cross-cutting spec items

- Logo: supplied full-colour MARS logo at 16/24/30/48/104 pt — implemented.
- Shortcuts from spec §7: ⌘N ✓, ⇧⌘N ✓ (new window), ⌘K ✓, ⇧⌘M ✓, ⌘/ ✓, ⌘\\ ✓,
  ⌘, ✓, ⌘. ✓ abort, ⌘↵ ✓ send, ⌥↑/↓ conversation traversal ✓ (beyond spec),
  ⇧⌘O attach ✓. All are listed in the in-app Shortcuts tab and wired to actions.
- Sidebar: 220–300 pt resizable (spec 200–320), width persisted, collapsible.
  Double-click divider reset to 240 pt: not implemented.
- Window: spec default 1280×840, min 920×620 — Mars uses 1120×760 default,
  760×520 minimum (pre-existing; changing defaults is a product decision, not done).
- Inspector: spec 320–560 pt — Mars inspector is 260 pt fixed; widening is future work.
- Accessibility: labels on icon controls, AXGroup-ish containment on message rows;
  VoiceOver pass still open (docs/accessibility.md).
- Motion: no decorative animation; streaming throttled ≥120 ms. Spec durations
  (80/140/180 ms) are system-default in SwiftUI and not individually tuned.

## UI/UX audit — Mars for macOS

Re-audited 2026-12-23 on the physical M2 (macOS 27.2.1) against the current working tree
(`2a44f50` + the visual-reconstruction changes). Evidence: source inspection of
`macos/mars.swift`, live screenshots of the running app in dark and light appearance, and
the Swift runner integration in `tests/runnercheck.swift`.

### Findings and dispositions

| # | Finding | Severity | Disposition |
|---|---|---:|---|
| 1 | Segmented picker as primary navigation; not a sidebar, not collapsible, wastes vertical space | High | Replaced with `NavigationSplitView` sidebar (SF Symbols, system selection). Verified on screen. |
| 2 | No keyboard map except Cmd+Return/Esc; no Cmd+N/K/F/,, palette, sidebar toggle | High | Hidden shortcut buttons wired to real actions (new conversation, palette, search focus, section jumps, sidebar/inspector toggles). |
| 3 | No settings surface as a distinct window | Medium | `Settings` scene added; provider, vault, project and advanced actions live there. Verified by screenshot. |
| 4 | Project/Session text fields sat above every section, including Settings | Medium | Moved into the sidebar scope; conversation list drives session selection. |
| 5 | Streaming snapshot decoded the entire accumulated buffer every 80 ms (O(n²) over a response) | High | Reader decodes only new bytes, holds back a split UTF-8 scalar, publishes at ≥120 ms; final value decoded from the full buffer. |
| 6 | No conversation search affordance although the backend exposes scoped `find` | Medium | Sidebar search submits a real scoped search (`db … find TERM`). |
| 7 | No inspector/context surface | Low | Lazy trailing inspector (provider/model/scope/activity/usage/attachment), off by default. |
| 8 | Output is a single `Text`; no per-message actions or timeline | Medium | Chat now renders the encrypted timeline (stable IDs, bounded page, Copy per message). Edit/regenerate/branch remain open. |
| 9 | `onChange(of: section)` clears input/output on section switch, discarding drafts | Medium | Unchanged (deliberate scope hygiene); per-section draft retention remains open. |
| 10 | Raw backend controls visible as primary UI | High | Workspace now exposes consumer workflows: conversations auto-create on the first turn, history lists from the vault, drafts are checked, model selection is a searchable chip/popover. |
| 11 | Startup did not resume the last conversation | Medium | One-shot resume of the most recent non-empty conversation when the restored session is unknown; never interrupts a chat or an unsent draft. Verified on screen. |
| 12 | Sent text stayed in the composer; failed chat runs were invisible when the timeline was non-empty | Medium | Both fixed: the composer clears once a message is dispatched, and chat failures surface in a dismissible error banner. |
| 13 | No VoiceOver pass, no reduced-motion/transparency verification | Medium | Labels added for the new controls; a full pass still needs a dedicated accessibility session (see docs/accessibility.md). |

### Not changed deliberately

- Provider/model binding, vault controls, attachment review, permission toggles and all
  backend operations: they encode security decisions (explicit consent, credential
  binding) and were preserved.
- Temporary chat always resets to normal mode at launch: it bypasses local storage and
  must stay an explicit per-request choice.

### Remaining UX work (ordered)

1. Optimistic rendering of the outgoing user message while a reply streams (today it
   appears when the completed turn is reloaded from the vault).
2. Feedback or queueing when Send is pressed while a helper run is in flight (the send is
   dropped silently, the draft is kept).
3. Edit/regenerate/branch and jump-to-latest in the timeline.
4. Draft retention per section/session.
5. Physical VoiceOver/keyboard-only pass; increased contrast and large-text checks.
