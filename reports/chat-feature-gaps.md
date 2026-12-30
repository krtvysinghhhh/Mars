# Where Mars still differs from OpenCode, T3 Code and Jan

Scope is the macOS desktop integration branch, including the GGUF Chat changes. This is a workflow comparison based on project documentation, upstream source inventories and Mars source inspection. It does not certify every version, platform or paid plan. “Missing” means I found no corresponding user workflow. “Partial” names both the working part and the gap. Interfaces, test fixtures and internal types are not counted as separate features.

## OpenCode

| Workflow | Mars coverage and remaining work |
|---|---|
| [Terminal client](https://opencode.ai/) | **Missing**. The Mars core accepts commands and the app has a PTY. Neither provides a complete interactive coding client inside an external terminal. |
| [Mobile client](https://opencode.ai/) | **Missing**. No companion for continuing desktop coding sessions by phone. |
| [Windows and Linux desktop](https://opencode.ai/) | **Missing**. The SwiftUI desktop shell requires macOS. |
| [Embedded browser](https://opencode.ai/) | **Missing**. File previews do not provide tabs for browsing and testing a running site. |
| [Session API](https://opencode.ai/docs/server/) | **Missing**. No independently hosted session and agent service for third-party clients. |
| [SDK](https://opencode.ai/) | **Missing**. No supported client SDK for controlling a running workspace and subscribing to events. |
| [Parallel sessions](https://opencode.ai/) | **Partial**. Windows and sessions exist. There is no consolidated view for launching and supervising multiple agents on one project. |
| [Agent definitions](https://opencode.ai/docs/agents/) | **Partial**. Marsian has instructions and model preferences. Missing named agents with per-agent prompts, tools, model and permission rules loaded from project files. |
| [Subagents](https://opencode.ai/docs/agents/) | **Missing**. No parent task delegating to specialized child agents and collecting their results with separate context. |
| [Custom commands](https://opencode.ai/docs/commands/) | **Partial**. Mars has fixed commands and reviewed file filters. Missing file-defined command templates, argument expansion, command output injection and background execution. |
| [Language servers](https://opencode.ai/docs/lsp/) | **Partial**. Swift inspection exists. Missing configurable server routing for other languages and automatic diagnostics across the project. This comparison uses the upstream V1 reference. |
| [Editor integration](https://opencode.ai/docs/ide/) | **Missing**. No companion extension for opening a session from the editor and passing selections and line references. V1 reference. |
| [Plugin lifecycle](https://opencode.ai/docs/build/plugins/server/) | **Partial**. Mars validates and runs constrained manifests. Missing programmable hooks into session events, agent definitions and provider behavior. |
| [MCP authorization](https://opencode.ai/docs/mcp-servers/) | **Partial**. Mars supports local and HTTP tools. Missing client registration, browser OAuth flow and remote authorization management for MCP servers. |
| [Subscription access](https://opencode.ai/) | **Partial**. Provider keys and account login exist. No equivalent connection through ChatGPT subscriptions and GitHub Copilot entitlements. |
| [Provider catalog](https://opencode.ai/) | **Partial**. Explicit routes and compatible gateways exist. No equivalent breadth of preconfigured provider definitions and automatic Models.dev coverage. |

Mars evidence includes [workspace](../macos/Features/Workspace.swift), [commands](../macos/Features/MarsianCommands.swift), [Swift inspection](../macos/Features/SwiftInspection.swift), [agent](../src/agent.rs), [MCP](../src/mcp.rs), [plugins](../src/plugins.rs) and [providers](../src/provider.rs). The [OpenCode inventory](native-coding-inventory.csv) records upstream paths. Its 543 entries include internal symbols.

## T3 Code

| Workflow | Mars coverage and remaining work |
|---|---|
| [Signed-in coding agents](https://github.com/pingdotgg/t3code) | **Missing**. No common runtime driving already authenticated external coding agents through their native sessions. |
| [Agent handoff](https://github.com/pingdotgg/t3code) | **Partial**. Mars can send selected excerpts and change models. It cannot hand off a live task between separate coding agent runtimes with tool history intact. |
| [Web client](https://github.com/pingdotgg/t3code) | **Missing**. No web client sharing the desktop thread store. |
| [Phone clients](https://github.com/pingdotgg/t3code) | **Missing**. No iOS or Android thread client. |
| [Host service](https://github.com/pingdotgg/t3code/blob/main/docs/user/remote-access.md) | **Missing**. No persistent headless host with authenticated remote thread access. |
| [Machine pairing](https://github.com/pingdotgg/t3code/blob/main/docs/user/remote-access.md) | **Missing**. No one-time pairing links, device approvals and remote environment management. |
| [Connection recovery](https://github.com/pingdotgg/t3code/blob/main/docs/user/remote-access.md) | **Missing**. No route discovery or reconnect across LAN, Tailscale, VPN, SSH and relay connections. |
| [Thread worktrees](https://github.com/pingdotgg/t3code) | **Partial**. Mars reads existing linked worktrees. Missing create, isolate, attach, switch, protect dirty trees and clean up per thread. |
| [Git publishing](https://github.com/pingdotgg/t3code) | **Partial**. Diff inspection exists. Missing integrated staging, branch management, commit and push from review. |
| [Pull requests](https://github.com/pingdotgg/t3code) | **Missing**. No integrated creation and inspection of pull requests across forges. |
| [Checkpoints](t3code-feature-inventory.csv) | **Partial**. Draft recovery and conversation forks exist. Missing full working tree snapshots tied to agent turns and coordinated restoration. |
| [ACP adapters](t3code-feature-inventory.csv) | **Missing**. No Agent Client Protocol adapter for bringing a compatible coding agent into a thread. |
| [1Password](t3code-feature-inventory.csv) | **Missing**. Keychain support does not resolve vault references from 1Password. |
| [Web preview](t3code-feature-inventory.csv) | **Missing**. No live site preview with URL bar, refresh, zoom, find and element picking for prompts. |
| [History migration](t3code-feature-inventory.csv) | **Missing**. No importer for existing Claude coding sessions. |
| [Feedback](t3code-feature-inventory.csv) | **Missing**. No integrated feedback queue linked to issue triage. |

Source-only rows reference the upstream paths in the [37-workflow T3 inventory](t3code-feature-inventory.csv). They are lower confidence than the documented rows. Mars evidence includes [Git inspection](../src/workspace.rs), [review](../macos/Features/CodeReview.swift), [handoff](../macos/Features/Handoff.swift), [session storage](../src/store.rs) and [terminal](../macos/Features/Terminal.swift).

## Jan

| Workflow | Mars coverage and remaining work |
|---|---|
| [Bundled engine](https://www.jan.ai/changelog/2026-10-08-jan-v0.8.5) | **Partial**. Mars finds an installed llama-completion and starts a worker per turn. Missing an embedded, versioned runtime and guided first-run engine setup. |
| [Model lifecycle](https://docs.jan.ai/desktop/settings) | **Partial**. Download, remove and run exist. Missing persistent model loading, readiness, explicit unloading and reuse between requests. |
| [Authenticated downloads](https://docs.jan.ai/desktop/manage-models) | **Partial**. Public GGUF downloads work. Missing a Hugging Face token workflow for gated repositories. |
| [Local inference API](https://docs.jan.ai/desktop/api-server) | **Missing**. No OpenAI-compatible server other applications can call. Connecting to an existing local server is supported. |
| [Server administration](https://docs.jan.ai/desktop/api-server) | **Missing**. No listener address, port, prefix, key, trusted hosts, CORS, timeout or verbose request logs for a hosted API. |
| [Server tool execution](https://docs.jan.ai/desktop/api-server) | **Missing**. No option to execute tool calls on behalf of API clients. |
| [Assistants](https://docs.jan.ai/desktop/assistants) | **Partial**. Marsian has editable instructions. Missing a reusable assistant library, in-chat assistant switching and project assignments. |
| [Sampling](https://docs.jan.ai/desktop/model-parameters) | **Missing**. No per-model temperature, top-k, top-p and min-p controls. |
| [Repetition](https://docs.jan.ai/desktop/model-parameters) | **Missing**. No repeat window, repeat penalty or remote presence and frequency controls. |
| [Mirostat](https://docs.jan.ai/desktop/model-parameters) | **Missing**. No adaptive sampler mode, learning rate and target entropy controls. |
| [Constrained output](https://docs.jan.ai/desktop/model-parameters) | **Missing**. No local GBNF grammar or JSON Schema file selector for restricting generated tokens. |
| [Hardware tuning](https://docs.jan.ai/desktop/model-parameters) | **Partial**. Memory estimation and a manual Metal request exist. Missing layer count and independent model context presets for chat. |
| [Network settings](https://docs.jan.ai/desktop/settings) | **Missing**. No app-level HTTPS proxy configuration. |
| [Data management](https://docs.jan.ai/desktop/settings) | **Partial**. Vault backup and restore exist. Missing a guided data-directory move and comprehensive factory reset. |
| [Cross-platform desktop](https://github.com/janhq/jan) | **Missing**. No Windows or Linux desktop packages. |

Mars evidence includes [model hub](../macos/Features/ModelHub.swift), [selection](../macos/Features/ChatModels.swift), [worker](../src/local.rs), [memory planning](../src/local/plan.rs), [downloads](../src/download.rs) and [settings](../macos/Features/Settings.swift).

## What the local test establishes

The local regression uses an isolated vault, real GGUF weights, a saved turn, transcript readback, temporary mode, history and disabled memory. It does not validate the output quality of every quantization, all cloud model entitlements, or keyboard focus across every macOS version. Test those separately before claiming parity.
