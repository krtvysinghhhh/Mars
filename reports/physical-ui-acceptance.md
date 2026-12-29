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
