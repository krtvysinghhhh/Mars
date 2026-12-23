# Design system (native macOS)

Objective: a calm, first-party macOS workspace for private chat. The app is written in
SwiftUI/AppKit with one small adaptive token palette; there is no web view, no bundled
framework and no decorative chrome beyond the official Mars artwork.

## Tokens

`DesignTokens` (macos/Mars.swift) resolves every color through `NSColor(name:)` per
appearance, so light and dark use the same semantic names and the app never forces a
color scheme.

| Token | Light | Dark | Use |
|---|---|---|---|
| `workspace` | `#FFFFFF` | `#101012` | detail background |
| `sidebar` | `#F4F4F6` | `#171719` | sidebar background |
| `elevated` | `#FFFFFF` | `#1C1C1F` | composer, popovers |
| `hover` | `#ECECF0` | `#262628` | hover fills, disabled send |
| `selected` | `#E3E3E8` | `#2B2B2E` | selected conversation row |
| `border` | `#D9D9DE` | `#343437` | hairlines, composer outline |
| `primaryText` | `#1C1C1E` | `#F2F2F3` | titles, assistant text, send fill |
| `secondaryText` | `#6E6E73` | `#A1A1A6` | labels, icons, Copy |
| `mutedText` | `#8E8E93` | `#77777D` | placeholders, footer note |

Layout constants: `readingColumn` 740 pt, `composerWidth` 700 pt.

## Components

- `BrandMark`: official planetary artwork (`macos/logo.png`, alpha-cropped to
  `macos/brandmark.png` by `scripts/make_brandmark.swift`) rendered as a template image so
  it tints with the current text color. Used in the sidebar header, empty state and About.
- `SidebarRow`: icon + title button with hover and selection fills.
- `WorkspaceToolbar`: model chip (provider dot, model name, provider) opening a searchable
  model popover, plus a sidebar toggle.
- `ChatComposer`: auto-growing `TextEditor` (52–170 pt), attach, Tools menu, and a
  send/stop circle button. Cmd+Return sends; Escape stops.
- `MessageRow`: right-aligned user bubble, plain assistant text, per-message Copy.
- `EmptyConversationView`: brand mark, "What's on your mind?", composer.
- Error banner above the composer for failed chat runs, dismissible.
- Settings scene (`Settings { }`) reusing the in-window settings page.

## Layout rules

- Initial window 1120×760; minimum 760×520.
- Sidebar ~240 pt (min 180, ideal 220, max 320), collapsible via the toolbar button or
  Cmd+Option+S.
- Reading column capped at 740 pt, composer at 700 pt, both centered.
- Inspector hidden by default (Cmd+Option+I), 260 pt when shown.
- One ScrollView per column.

## Typography

System font only: 31 pt medium for the empty-state headline, 15 pt body/composer, 13 pt
controls, 11–12 pt captions. Dynamic Type is inherited from the system font styles where
semantic styles are used; the fixed sizes above are a known accessibility limitation.

## Motion

No app-defined animation beyond animated scroll-to-latest. Streaming snapshots are
throttled (≥120 ms) and never resize layout discontinuously.

## Keyboard map

Cmd+N new conversation, Cmd+K palette, Cmd+F / Cmd+Shift+F focus search, Cmd+, Settings,
Cmd+1…4 Chat/Code/Research/Tasks, Cmd+Option+S sidebar, Cmd+Option+I inspector,
Cmd+Return send, Escape stop (cancel action).
