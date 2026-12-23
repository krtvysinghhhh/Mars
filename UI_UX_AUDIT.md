# UI/UX audit — development workspace (macOS)

Audited at `941016f` + uncommitted native slice. Evidence: source inspection of
`macos/Mars.swift`; no physical UI session has run (no Xcode on this host).

## Findings and dispositions

| # | Finding | Severity | Disposition |
|---|---|---:|---|
| 1 | Segmented picker as primary navigation; not a sidebar, not collapsible, wastes vertical space | High | Replaced with `NavigationSplitView` sidebar (SF Symbols, system selection). |
| 2 | No keyboard map except Cmd+Return/Esc; no Cmd+N/K/F/,, palette, sidebar toggle | High | Added hidden shortcut buttons wired to real actions (new conversation, palette, search focus, section jumps, sidebar/inspector toggles). |
| 3 | No settings surface as a distinct window; vault/key controls buried in a section | Medium | Still an in-window section (see limits). Cmd+, jumps to it. A `Settings` scene is future work requiring shared state extraction. |
| 4 | Project/Session text fields sat above every section, including Settings | Medium | Moved into the sidebar where they always describe the active conversation scope. |
| 5 | Streaming snapshot decoded the entire accumulated buffer every 80 ms (O(n²) over a response) | High | Reader now decodes only newly arrived bytes, holding back a split UTF-8 scalar; publish throttled to 120 ms; final value still decoded from the full buffer. |
| 6 | No conversation search affordance although the backend exposes scoped `find` | Medium | Sidebar search field submits a real scoped search (`db … find TERM`). |
| 7 | No inspector/context surface | Low | Lazy trailing inspector (provider/model/scope/activity/usage/attachment state), off by default. |
| 8 | Output is a single `Text` in a `ScrollView`; no per-message actions, virtualization, or jump-to-latest | Medium | Partially addressed: Chat now has a lazy timeline (stable IDs, bounded 50-message/4 MiB page from the new `timeline` operation, copy per message, truncation flagged). Edit/regenerate/jump-to-latest and full markdown rendering remain open. |
| 9 | `onChange(of: section)` clears input/output on every section switch, discarding composed drafts | Medium | Unchanged (deliberate scope hygiene); revisit with per-section draft retention. |
| 10 | Direct local execution button is wide and emphatic relative to its expert-only role | Low | Unchanged this slice; visual de-emphasis belongs with the message-model work. |
| 11 | No VoiceOver pass, no reduced-motion/transparency verification | Medium | Labels added for new controls; full pass blocked on physical/Xcode validation (ACCESSIBILITY_REPORT.md). |

## Not changed deliberately

- Provider/model row, vault controls, attachment review flow, permission toggles, and all
  backend operations: they encode security decisions (explicit consent, credential binding)
  and were preserved verbatim.
- Window minimum size and the single-scroll output region.

## Remaining UX work (ordered)

1. List-backed conversation view with per-message actions (copy/edit/regenerate/branch),
   jump-to-latest, and preserved scroll position during streaming.
2. Real `Settings` scene with shared vault state.
3. Draft retention per section/session; composer auto-sizing beyond the fixed editor height.
4. Physical VoiceOver/keyboard-only pass; light/dark and increased-contrast visual checks.
