# Mars — Windows Backend & Platform Portability Audit

- **Branch**: `platform/windows-foundation`
- **Baseline commit**: `93ecf2b`
- **Rust toolchain**: `rustc 1.100.1` (`edition = "2021"`, `mars-core` v0.3.0)
- **Host execution environment**: macOS Apple Silicon (`Darwin 27.3.0 arm64`) — native Windows execution verified via GitHub Actions `windows-latest` runners (`x86_64-pc-windows-msvc`) and local `cargo check --target x86_64-pc-windows-msvc`.

## 1. Cargo Dependency Portability

| Crate | Version | Classification | Notes |
|---|---|---|---|
| `serde_json` | `1` | Fully portable | Pure Rust JSON serialization |
| `rusqlite` (`bundled-sqlcipher`) | `0.37` | Portable with configuration | Compiles SQLCipher from bundled C sources on MSVC (`x86_64-pc-windows-msvc`, `aarch64-pc-windows-msvc`) |
| `reqwest` (`rustls-tls`) | `0.12` | Fully portable | Uses `rustls`, zero OpenSSL dependency |
| `tokio` (`rt-multi-thread`) | `1` | Fully portable | Native IOCP reactor on Windows |
| `sha2` | `0.10` | Fully portable | Pure Rust SHA-256 |
| `zeroize` | `1` | Fully portable | Pure Rust memory zeroization |
| `libc` | `0.2` | Requires platform adapter | Used in Unix-only fd/signal/rlimit/flock calls; gated under `#[cfg(unix)]` with Windows Win32/std equivalents in `src/platform/` |

## 2. Module-by-Module Platform Dependency Inventory

| Subsystem | Source Files | Platform Dependency | Classification | Windows Strategy |
|---|---|---|---|---|
| Vault & SQLite storage | `src/store.rs`, `src/store/*.rs` | `OpenOptionsExt` (Unix mode `0600`) | Portable with configuration | `#[cfg(unix)]` permissions + Windows NTFS user-profile ACLs via `src/platform/fs.rs` |
| Providers & OAuth | `src/provider/*.rs` | `libc::flock` in `oauth.rs`, `OpenOptionsExt` in `registry.rs` | Requires platform adapter | `src/platform/fs.rs` cross-platform lock file + atomic replace |
| Policy & path containment | `src/policy.rs` | `openat`, `O_NOFOLLOW`, `O_DIRECTORY` | Requires platform adapter | `src/platform/fs.rs` Windows reparse-point / junction / UNC / reserved-name / canonical containment |
| Process execution & sandbox | `src/exec.rs`, `src/exec/guard.rs` | `/usr/bin/sandbox-exec`, `setpgid`, `setrlimit`, `killpg` | Requires alternative implementation | Windows `CreateProcess` with structured argv, scrubbed env, bounded stdout/stderr, timeout, and Job Object (`KILL_ON_JOB_CLOSE`) process-tree termination; fail-closed sandbox policy |
| Code Mode | `src/codemode.rs` | `/usr/bin/sandbox-exec` (Seatbelt) | Requires alternative implementation | Fail closed when macOS Seatbelt is unavailable; Windows restricted Job Object + scrubbed env + workspace containment |
| Workspace & Git index | `src/workspace/index.rs`, `src/workspace/editor.rs`, `src/agent/guard.rs` | `MetadataExt`, `FileExt`, `CC_SHA1`, `libz` FFI | Requires platform adapter | Portable pure-Rust SHA-1 + `src/platform/fs.rs` file identity & atomic write helpers on Windows |
| Local model catalog & inference | `src/local.rs`, `src/local/catalog.rs`, `src/local/server.rs` | `fdopendir`, `readdir`, `fstatat`, `CommandExt` | Requires platform adapter | Safe non-following recursive walk rejecting reparse points/junctions + Windows `llama-server.exe` process management (CPU/CUDA/Vulkan detection) |
| Memory files | `src/memory_files.rs` | `DirBuilderExt`, `OpenOptionsExt` | Portable with configuration | `#[cfg(unix)]` mode bits + Windows safe atomic temp-file replacement |
| Downloads & Images | `src/download.rs`, `src/image.rs` | `flock`, `openat` | Portable with configuration | `src/platform/fs.rs` cross-platform safe open & lock |
| Native Desktop UI | `macos/mars.swift`, `macos/Features/*.swift` | SwiftUI, AppKit, Keychain, Sparkle 2, Homebrew | Requires alternative implementation | Native WinUI 3 / C# / XAML app (`windows/Mars.App/`), Windows Credential Manager + DPAPI, ConPTY terminal, Windows Update (MSIX/Velopack/AppInstaller + WinGet detection) |
| Document OCR / PDF | `macos/extract.swift` | Apple Vision / PDFKit | Requires alternative implementation | Windows `Windows.Media.Ocr` + `Windows.Data.Pdf` in `windows/Mars.App/Services/DocumentExtractor.cs` |
| Terminal | `macos/Features/terminal.swift` | Unix `forkpty` | Requires alternative implementation | Native Windows ConPTY (`CreatePseudoConsole`) supporting PowerShell 7, Windows PowerShell, `cmd.exe`, Git Bash, and WSL |
| Software Updates | `macos/Features/updater.swift`, `scripts/mac.sh` | Sparkle 2, Homebrew Cask | Requires alternative implementation | Separate Windows update feed (`https://marsbykrtvysingh.web.app/windows/appcast.json`), Authenticode/SHA-256 verification, WinGet detection, shared activity guard |
