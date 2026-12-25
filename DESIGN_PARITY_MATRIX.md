# Design parity matrix — Stitch Obsidian Precision archive

Source: `stitch_mars_macos_ai_client_design_system.zip` (15 screen/HTML pairs +
`mars_native_macos_design_system.md` + `mars_swiftui_appkit_rust_handoff_spec.md`),
inspected 2026-12-25 at HEAD `d437fea`. Direction: Obsidian Precision (dark/light),
with Alabaster Editorial reading proportions and HUD Command density. Implementation
is native SwiftUI/AppKit + Rust; no HTML is embedded in the app.

Tokens in `DesignTokens` (macos/Mars.swift) already match the spec hex values:
workspace `#FFFFFF`/`#141313`, sidebar `#F7F3F2`/`#191819`, well `#FFFFFF`/`#0E0E0E`,
hover `#F1EDED`/`#201F20`, selected `#EBE7E7`/`#2B2A2A`, border `#E2E0E4`/`#2C2B2E`
(with increased-contrast boost), on-surface `#1C1B1C`/`#E5E2E1`, ink `#18181B`/`#E4E1E6`.
Reading column 720 pt (wide content), composer 680 pt, prose 14 pt, mono 12 pt,
row height 28 pt, row radius 6 pt. App icon/sidebar/empty-state/About use the supplied
planetary artwork (template-tinted), per the logo rules in the spec.

| # | Design screen | Mars implementation | Status | Remaining delta |
|---|---|---|---|---|
| 1 | Obsidian Precision dark (main conversation) | Chat workspace: sidebar, toolbar chip, timeline, composer | implemented | Inspector width/focus-restore details pending physical pass |
| 2 | Obsidian Precision light | Same workspace, light tokens | implemented | Recheck after toolbar-background change in physical pass |
| 3 | Alabaster Editorial light (direction variant) | Not adopted as primary | reference only | Editorial proportions (680 pt prose) already reflected in composer/reading widths |
| 4 | HUD Command dark (direction variant) | Not adopted as primary | reference only | Density ideas reflected in Diagnostics/usage lines |
| 5 | New conversation + @ autocomplete | Empty state + composer; file attach with review; Tools menu | partial | `@` mention popover and `/` commands not implemented (see OPENCODE_PARITY_MATRIX.md) |
| 6 | Long conversation (markdown/math/tables/code) | Bounded `MessageBlock` renderer, LazyVStack, jump-to-latest | implemented | Verified physically 2026-12-24 on earlier build; recheck at HEAD in final pass |
| 7 | Onboarding / provider setup | Onboarding sheet (Private storage + Provider setup), key-prefix hint, Keychain save | partial | No endpoint auto-detection beyond prefix hint + gateway field; no discovered-model pricing rows |
| 8 | Global search + command palette (⌘K) | Cmd+K sheet (sections/actions), ⌘F sidebar FTS search | implemented | Palette verified physically 2026-12-24; fuzzy filtering added by Codex, recheck pending |
| 9 | Searchable model selector (local/MLX) | Model chip popover: search field, provider sections, favorites/recents, custom ID, loopback ports | implemented | Physical recheck at HEAD pending |
| 10 | Local model discovery + downloads | Settings → Local models folder scan (canonical paths), Downloads workspace, GGUF plan/select | partial | Download progress exists for the download op; no in-app model store |
| 11 | Agentic coding + tool approval | Code workspace: scoped preview, reviewed export (save-new-only), approval dialogs for attachments/removal | partial | No in-place patch application, terminal, or agent executor (deliberately disabled) |
| 12 | Projects, memory, automation | Project switcher, Memory section with editable rows, Tasks scheduling/priority (manual) | partial | Automations are scheduled tasks only; no triggers/runs UI like the mock |
| 13 | MCP servers / plugins / extensions | None (Settings has no extensions page) | missing / out of scope | No plugin runtime by design; see OPENCODE_PARITY_MATRIX.md |
| 14 | Native provider & model settings | Settings scene: Providers & keys editor, Local models tab, gateway/endpoint fields | implemented | Live-provider authentication unverified (no approved credentials) |
| 15 | Privacy, diagnostics, About | Settings tabs: Diagnostics (system/memory/arch), About (brandmark 48 pt, version), vault verify/backup/restore | partial | No “Strict Local-Only (Airgap)” toggle — cloud calls require explicit network consent per message instead; no backup timestamp metadata |

## Cross-cutting spec items

- Logo: template-rendered planetary mark at 16/24/30/48/104 pt — implemented.
- Shortcuts from spec §7: ⌘N ✓, ⇧⌘N ✓ (new window), ⌘K ✓, ⇧⌘M ✓, ⌘/ ✓, ⌘\\ ✓,
  ⌘, ✓, ⌘. ✓ abort, ⌘↵ ✓ send, ⌥↑/↓ conversation traversal ✓ (beyond spec),
  ⇧⌘O attach ✓. All are listed in the in-app Shortcuts tab and wired to actions.
- Sidebar: 220–300 pt resizable (spec 200–320), width persisted, collapsible.
  Double-click divider reset to 240 pt: not implemented.
- Window: spec default 1280×840, min 920×620 — Mars uses 1120×760 default,
  760×520 minimum (pre-existing; changing defaults is a product decision, not done).
- Inspector: spec 320–560 pt — Mars inspector is 260 pt fixed; widening is future work.
- Accessibility: labels on icon controls, AXGroup-ish containment on message rows;
  VoiceOver pass still open (ACCESSIBILITY_REPORT.md).
- Motion: no decorative animation; streaming throttled ≥120 ms. Spec durations
  (80/140/180 ms) are system-default in SwiftUI and not individually tuned.
