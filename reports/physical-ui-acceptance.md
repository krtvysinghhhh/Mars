# Physical UI acceptance

Installed build launched and screenshotted on this Mac (2026-12-29):

- Chat/sidebar (earlier screenshots): hierarchy, one-line labels, borderless
  search, minimal composer verified visually.
- Welcome: "How can I help, Bunny?" verified.
- Contextual error row (Retry/Change model/Details) verified on a real draft.
- Terminal: PTY page exercised on the installed build — live zsh prompt
  rendered, typed input echoed by the shell ("Running" state shown);
  screenshot /tmp/mars-term6.png (build 8be1ce2).

Not physically exercised this pass: streaming/cancellation against a live
provider, all four text sizes × light/dark matrix, 920×620 and 1280×840
resizes, compact sidebar toggle cycle, VoiceOver pass. Recorded as UNTESTED,
not passed.

## Installed ARM64 build e4cc55a · 29 December 2026

- Opened Dictate in Chat. The language control displayed English (India) after the locale fix. Insert started disabled. Entering a synthetic transcript enabled Insert, which placed the text in the unsent composer. Cleared the draft and verified that Send disabled again. No audio was recorded or message sent.
- Started a zsh tab in the temporary folder. Entered `echo $((123 * 456))` and observed 56088 and a new prompt. Searching for the result showed navigation controls. A deliberately absent query displayed No match. Cleared search, closed the tab, confirmed termination and observed the empty terminal screen.
- Returning to Chat timed out in Computer Use once. A subsequent accessibility read confirmed the Chat composer with Send disabled. The source of the delay is unresolved.
- On predecessor 3a6ffdf, entering a synthetic assistant name and 17-character body enabled Save and Use on next send. Done prompted to discard unsaved changes. Discard returned to Marsian without storing the assistant.
