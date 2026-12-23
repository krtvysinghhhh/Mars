# Design system (native macOS)

Objective: first-party macOS behavior using system components only. No custom drawing,
gradients, glass, or decorative chrome is introduced by the app itself.

## Tokens and components

- Color: system semantic colors only (`Color.secondary`, `Color(nsColor:)`) plus the system
  sidebar selection color. Appearance follows the system (light/dark, increased contrast) —
  the app sets no `preferredColorScheme` and no accent override.
- Typography: Dynamic Type via system fonts (`.headline`, `.callout`, `.caption`). No custom
  font sizes that ignore accessibility text sizing.
- Navigation: `NavigationSplitView` with a `.sidebar`-style list. Section rows are
  `Label(title, systemImage:)` with SF Symbols; selection uses the system selection background.
- Materials/transparency: sidebar and window materials are system defaults; nothing forces
  vibrancy or transparency, so Reduce Transparency settings apply naturally.
- Motion: no app-defined animations. Streaming updates are throttled (≥120 ms between
  published snapshots) and never resize layout discontinuously.
- Controls: native `Button`, `Menu`, `Picker`, `TextField`, `SecureField`, `TextEditor`,
  `Toggle`, `ProgressView`, `confirmationDialog`, `sheet`, `NSOpenPanel`/`NSSavePanel`.

## Layout rules

- Sidebar column: min 180, ideal 220, max 320 pt, collapsible via Cmd+Option+S.
- Inspector: hidden by default, created lazily when toggled (Cmd+Option+I), fixed 260 pt.
- Detail minimum window size 720×500 pt (unchanged from the development workspace).
- Content scrolls in exactly one `ScrollView` in the detail column.

## Accessibility defaults

- Every icon-only or symbol-bearing control carries an explicit accessibility label.
- Hidden shortcut buttons are removed from the accessibility tree (`accessibilityHidden`).
- Keyboard map: Cmd+N new conversation, Cmd+K palette, Cmd+F / Cmd+Shift+F focus search,
  Cmd+, Settings, Cmd+1…4 Chat/Code/Research/Tasks, Cmd+Option+S sidebar, Cmd+Option+I
  inspector, Cmd+Return send, Escape stop (cancel action).
