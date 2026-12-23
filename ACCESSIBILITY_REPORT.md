# Accessibility report

Status: **source-level improvements only; no VoiceOver or keyboard-only device pass has run**
(this host has no Xcode; see MACOS_VALIDATION_REPORT.md). Nothing below claims a completed audit.

## Implemented in the native slice

- Sidebar section rows are real buttons with text labels and SF Symbols; each carries an
  explicit accessibility label. Selection is conveyed by the system selection background, not
  color alone (text label is always present).
- New controls (New conversation, sidebar search, Inspector toggle, palette actions) have
  accessibility labels; the search field announces its scope ("in the current project").
- Hidden shortcut-only buttons are excluded from the accessibility tree.
- Full keyboard map (Cmd+N/K/F/Shift+F/,/1–4, Cmd+Option+S/I, Cmd+Return send, Escape stop)
  with a searchable-in-code reference in DESIGN_SYSTEM.md.
- No custom colors, fonts, or animations were introduced: system appearance, Dynamic Type,
  Reduce Motion, and Reduce Transparency behaviors are inherited from SwiftUI/AppKit.

## Pre-existing surface (unchanged, needs a device pass)

- Mode/provider pickers and consent toggles are native controls with text labels.
- The output region is selectable text (`textSelection(.enabled)`).
- Many existing buttons rely on their visible titles as labels; icon-free design helps, but a
  VoiceOver rotor/ordering pass is still required.
- Confirmation dialogs present native title + message text.

## Open gates

1. VoiceOver navigation order and rotor pass over every section.
2. Keyboard-only completion of: create session → attach → review → send → stop → recover draft.
3. Increased-contrast and Reduce Motion/Transparency visual verification in light and dark mode.
4. Large accessibility text sizes: check sidebar truncation and 720 pt minimum window width.
