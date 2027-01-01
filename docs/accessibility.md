# Accessibility report

Status: **source-level work plus on-screen light/dark inspection; no VoiceOver or
keyboard-only pass has run.** Nothing below claims a completed audit.
Last updated 2026-12-23 on the physical M2 (macOS 27.2.1).

## Implemented

- Every icon-only control in the redesigned UI carries an explicit accessibility label:
  send ("Send message"), stop ("Stop generating"), attach ("Attach text file"), Tools,
  model selector, sidebar toggle, dismiss-error, brand mark ("Mars").
- The composer `TextEditor` is labeled "Message"; section inputs are labeled
  "<section> input"; the search field announces its scope.
- Conversations are real buttons with text titles (never color alone); selection is the
  system selection fill plus the highlighted row.
- Hidden shortcut-only buttons are excluded from the accessibility tree.
- Full keyboard map (Cmd+N/K/F/Shift+F/,/1–4, Cmd+Option+S/I, Cmd+Return send, Escape stop).
- Light and dark appearance both verified visually by screenshot; appearance follows the
  system and no color scheme or accent is forced.
- No app-defined animations beyond scroll-to-latest, so Reduce Motion has little to
  suppress; Reduce Transparency applies naturally because no custom vibrancy is forced.
- Confirmation dialogs (attachment review, conversation removal) use native title and
  message text.

## Known gaps

- Fixed font sizes in the chat and composer (15 pt body, 11–13 pt captions) do not follow
  accessibility text sizing; large-text layouts are unverified.
- The custom token palette has not been measured against WCAG contrast ratios, in normal
  or increased-contrast mode.
- VoiceOver navigation order, rotor actions and announcements for streaming updates have
  not been tested.
- Keyboard-only completion of the full journey (create session → attach → review → send →
  stop → recover draft) has not been performed end to end.

## Open gates

1. VoiceOver navigation order and rotor pass over every screen.
2. Keyboard-only completion of the full send/stop/recover journey.
3. Increased-contrast and Reduce Motion/Transparency verification in light and dark.
4. Large accessibility text sizes: sidebar truncation and the 760 pt minimum width.
