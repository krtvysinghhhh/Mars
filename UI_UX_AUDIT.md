# UI/UX audit — Mars for macOS

Re-audited 2026-12-23 on the physical M2 (macOS 27.2.1) against the current working tree
(`2a44f50` + the visual-reconstruction changes). Evidence: source inspection of
`macos/Mars.swift`, live screenshots of the running app in dark and light appearance, and
the Swift runner integration in `tests/RunnerCheck.swift`.

## Findings and dispositions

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
| 13 | No VoiceOver pass, no reduced-motion/transparency verification | Medium | Labels added for the new controls; a full pass still needs a dedicated accessibility session (see ACCESSIBILITY_REPORT.md). |

## Not changed deliberately

- Provider/model binding, vault controls, attachment review, permission toggles and all
  backend operations: they encode security decisions (explicit consent, credential
  binding) and were preserved.
- Temporary chat always resets to normal mode at launch: it bypasses local storage and
  must stay an explicit per-request choice.

## Remaining UX work (ordered)

1. Optimistic rendering of the outgoing user message while a reply streams (today it
   appears when the completed turn is reloaded from the vault).
2. Feedback or queueing when Send is pressed while a helper run is in flight (the send is
   dropped silently, the draft is kept).
3. Edit/regenerate/branch and jump-to-latest in the timeline.
4. Draft retention per section/session.
5. Physical VoiceOver/keyboard-only pass; increased contrast and large-text checks.
