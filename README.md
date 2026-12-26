<p align="center">
  <img src="assets/logo.png" alt="Mars" width="128">
</p>

<h1 align="center">Mars</h1>

<p align="center">
  A native, local-first AI workspace for Apple Silicon.
</p>

<p align="center">
  <a href="https://github.com/krtvysinghhhh/Mars/actions/workflows/core.yml"><img src="https://github.com/krtvysinghhhh/Mars/actions/workflows/core.yml/badge.svg?branch=dev%2Fheadless-core" alt="Headless checks"></a>
  <a href="https://github.com/krtvysinghhhh/Mars/pull/1"><img src="https://img.shields.io/badge/development-dev%2Fheadless--core-2f3a4a" alt="Active development branch"></a>
  <img src="https://img.shields.io/badge/platform-macOS%20(Apple%20Silicon)-555555" alt="Platform">
  <img src="https://img.shields.io/badge/status-in%20development-7a5c2e" alt="Status">
</p>

## Overview

Mars is an offline-first AI workspace built around a Rust core and a native SwiftUI interface. The project is designed for private, project-scoped work on Apple Silicon: local model execution, explicit cloud routing, encrypted local history, and a small native surface instead of an Electron shell.

## Current status

The `main` branch contains the initial storage prototype and engineering specification. Active development is on [`dev/headless-core`](https://github.com/krtvysinghhhh/Mars/tree/dev/headless-core) (77 commits ahead of `main` at the time of this update) and is tracked in [PR #1](https://github.com/krtvysinghhhh/Mars/pull/1).

The development branch passes the repository's Ubuntu and macOS GitHub Actions checks. Physical Mac acceptance, live cloud-provider verification, and aggregate non-inference memory validation remain open. The historical 43 MB idle physical footprint recorded in earlier evidence does not establish a 100 MB active-workload target.

## What is implemented on `dev/headless-core`

| Area | Status | Notes |
| --- | --- | --- |
| Rust core library and CLI | Implemented | Storage, provider routing, local inference planning, context budgeting, attachment handling. |
| Native SwiftUI/AppKit macOS app | Implemented (development build) | Native workspace with project sidebar, conversation view, settings, and command/menu actions. |
| Encrypted local storage | Implemented | SQLCipher-backed vault with migration, verification, backup, restore, and export flows. |
| Project-scoped conversations | Implemented | Separate projects/sessions, history, drafts, recovery, and explicit deletion/export. |
| Local inference | Implemented (experimental) | GGUF/llama.cpp workflows, explicit port selection, model planning, streaming, cancellation. |
| Cloud provider routing | Implemented (experimental) | Explicit provider selection, Keychain-stored credentials, bounded catalog checks, no automatic fallback. |
| Streaming and cancellation | Implemented | Streamed responses with stop/cancel and draft recovery paths. |
| Image input | Implemented (gated) | Vision/OCR and direct image-input paths are present; availability depends on model/provider support. |
| Memory and task records | Implemented (development) | Project-scoped memory, task review, and literal research over stored documents. |
| MCP / sandboxed agent execution | Not implemented in the published development branch | Present only as local work in progress; not claimed as shipped. |

## Architecture

```mermaid
flowchart LR
    UI[SwiftUI macOS app] -->|framed JSON over stdio| Core[mars-core CLI / worker]
    Core --> Store[(SQLCipher vault)]
    Core --> Policy[Credential and routing policy]
    Core --> Local[Local llama.cpp / GGUF runtime]
    Core --> Cloud[Explicit cloud provider APIs]
    Core --> Attach[Reviewed text / image / PDF extraction]
    Store --> Projects[Projects, sessions, messages, drafts, memory]
```

The native app owns presentation and user intent. The Rust core owns storage, routing, provider requests, local runtime planning, and safety checks. The two layers communicate through a bounded local protocol.

## Technology stack

- Rust 1.88 for the core library, CLI, storage, routing, and provider/runtime logic.
- SwiftUI and AppKit for the native macOS interface.
- SQLCipher (bundled) for encrypted local storage.
- llama.cpp-compatible local inference paths for GGUF models.
- Python 3 for development checks and measurement scripts.

## Build from source (development branch)

The runnable application and full test suite live on `dev/headless-core`.

```sh
git clone https://github.com/krtvysinghhhh/Mars.git
cd Mars
git checkout dev/headless-core
sh scripts/verify.sh
```

macOS development app (requires Xcode and Rust 1.88):

```sh
sh scripts/mac.sh
open target/Mars.app
```

The macOS script creates an ad hoc signed local development app. Use disposable data until you have reviewed the storage and recovery behavior for your environment.

## Quick start (storage prototype on `main`)

The default branch contains the original storage prototype. It requires Python 3.9+ with SQLite FTS5.

```sh
python3 tests/storage.py -v
python3 tests/storage.py bench
```

The benchmark uses a fresh temporary WAL database with 100,000 short synthetic messages and measures warm query behavior. It excludes rendering, inference, startup, and full client memory.

## Supported platforms

| Platform | Status |
| --- | --- |
| macOS (Apple Silicon) | Primary development target. Native app build is validated in CI; physical device acceptance remains open. |
| macOS (Intel) | Not a verified target. |
| Linux | Rust core checks run in CI; native SwiftUI app is macOS-only. |
| Windows | Not supported. |

## Configuration

- Local models: managed outside Mars. Point the app/CLI at a trusted local OpenAI-compatible server or a trusted `llama.cpp` binary and GGUF file.
- Cloud providers: credentials are provided explicitly (environment variables for CLI, Keychain flow in the macOS app). No automatic cloud fallback.
- Storage: the development app stores data under `~/Library/Application Support/MarsDevelopment/` and uses a separate encrypted vault.
- Network: only configured provider endpoints and trusted local loopback addresses are used by design.

## Performance

Measured evidence is recorded in the development branch (`PERFORMANCE_REPORT.md`, `reports/`). The repository includes Linux query benchmarks, encrypted-search measurements, and RSS probes for selected workflows.

- The 100,000-message SQLite benchmark on `main` measures warm database query time only.
- Application memory and model inference memory are separate concerns. Model weights and inference runtime memory are not counted as "small app memory".
- No claim is made that the aggregate non-inference 100 MB target has been achieved under active workload.

## Security and privacy

- Local-first by default; cloud requests require explicit configuration and action.
- Credentials are intended to be stored in macOS Keychain in the native app flow; CLI uses explicit environment variables.
- Encrypted vault data requires the corresponding device key; backup files alone are not sufficient for recovery on another Mac.
- The project handles untrusted model output and untrusted attachment content as data, not instructions.
- See the development-branch [SECURITY_REPORT.md](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/SECURITY_REPORT.md) and [PRIVATE_STORAGE.md](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/PRIVATE_STORAGE.md) for current evidence and limits.

## Known limitations

- No signed, notarized, or release-ready macOS distribution artifact is published.
- Physical Apple Silicon acceptance (end-to-end native app soak, live cloud verification, accessibility pass) is not complete.
- The default branch does not contain the native app; use `dev/headless-core`.
- Local GGUF/llama.cpp workflows require trusted binaries/models and sufficient device memory.
- No software license has been selected for this repository yet.

## Roadmap

Near-term work is tracked in [PR #1](https://github.com/krtvysinghhhh/Mars/pull/1) and the development-branch reports. Priorities include physical Mac acceptance, provider verification, memory measurement under active use, and release packaging discipline.

## Documentation

- [Development branch](https://github.com/krtvysinghhhh/Mars/tree/dev/headless-core)
- [PR #1: development workspace](https://github.com/krtvysinghhhh/Mars/pull/1)
- [Engineering specification (main)](SPEC.md)
- [Architecture (dev)](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/ARCHITECTURE.md)
- [Model compatibility (dev)](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/MODEL_COMPATIBILITY.md)
- [Provider matrix (dev)](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/PROVIDER_MATRIX.md)
- [Test report (dev)](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/TEST_REPORT.md)
- [Performance report (dev)](https://github.com/krtvysinghhhh/Mars/blob/dev/headless-core/PERFORMANCE_REPORT.md)

## Contributing

The project is in active development. If you open an issue or PR, include the branch/commit, reproduction steps, and exact verification commands or logs. Do not include secrets, private keys, or personal data.

## License

No license has been selected yet. All rights are reserved by default until a license is added.
