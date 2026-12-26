# Release notes — development builds (not a release)

Mars is published only as draft-PR development builds. Nothing here is a signed
or notarized release; see REMEDIATION_STATUS.md for gates.

## 0.1.0-dev — current development head (`d437fea`, 2026-12-25)

### Highlights

- Obsidian Precision design system applied across workspaces, composer, Settings
  (dark/light semantic tokens, 720 pt reading column, 680 pt composer).
- Full conversation workflows: searchable history (FTS), pin/archive/rename,
  branching/regeneration review, bounded timeline rendering (markdown, code,
  tables, math; links rendered inert).
- Providers: searchable model selector with favorites/recents, loopback ports
  (`local:<port>`), explicit HTTPS gateways, Keychain-only credentials,
  per-message network consent.
- Local inference: GGUF folder discovery (canonical, no-follow), memory-aware
  plan/select, one direct worker at a time, loopback server streaming.
- Coding-adjacent tools: scoped file review, reviewed multi-file attachments,
  save-new-only code export, editable project memory, task scheduling/priority
  (execution intentionally disabled).

### Known limitations

- Automatic task/agent execution, terminal, MCP/plugins: not implemented.
- Slash commands, @-mentions, prompt history, image/PDF attachments: not implemented.
- Qwen 35B shards on this machine are incomplete (part 1 of 2); Bonsai 9B requires
  the existing patched llama-server runtime (stock llama.cpp rejects its tensors).
- 60-minute soak and the final physical acceptance pass at this head are pending.
- Ad-hoc signed development bundle only; Developer ID/notarization outstanding.

### Verification

See TEST_REPORT.md and PHYSICAL_ACCEPTANCE_REPORT.md for exact commands, counts
and CI runs per head. PR #1 stays draft until explicit release approval.
