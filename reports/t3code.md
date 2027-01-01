# Mars and T3 Code

> Historical evidence applies to the revisions and environments described below. Recheck open issues against the target build.

The [initial inventory](t3code-feature-inventory.csv) groups T3 Code into
37 areas. The [comparison ledger](unified-feature-matrix.csv) adds individual
commands and service operations from [the reviewed revision](https://github.com/pingdotgg/t3code/tree/e18f0ff0d634ad18896e6ff39819d0084ede6836).
Several rows describe different layers of the same operation.

| Area | What Mars supports | Remaining work |
|---|---|---|
| Terminal | Local PTYs, resize, search, copy and interruption | Remote streams and full VT support |
| Git | Local status, staged and working diffs, linked worktree inspection | Worktree creation, commits and remote operations |
| Providers | Model discovery, streaming and reasoning controls | ACP and live provider qualification |
| Agents | Plan and Build modes, approval prompts and bounded delegation | Independent child recovery |
| Schedules | Persistent review queue | Unattended execution |
| Speech | Dictation panel, language choice, transcript editing and insertion | Microphone acceptance on supported hardware |
| Remote access | Local workspaces only | Pairing, relay and reconnection |
| Updates | Manual Homebrew workflow | In-app updates |

See [desktop acceptance results](macos.md) for the tested builds and [test coverage](../docs/testing.md) for the automated checks.
