# Design system (native macOS)

Objective: a calm, first-party macOS workspace for private chat. SwiftUI/AppKit only —
no WebViews, no bundled frameworks, no decorative chrome beyond the official Mars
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
