<p align="center">
  <img src="assets/brand/mars-logo-master.png" alt="Mars app icon" width="112" height="112">
</p>

<h1 align="center">Mars</h1>

<p align="center">
  A native macOS workspace for local models, cloud chat and coding on Apple silicon.
</p>

<p align="center">
  <a href="https://github.com/krtvysinghhhh/Mars/releases/tag/v0.2.0"><img alt="Preview 0.2.0" src="https://img.shields.io/badge/preview-0.2.0-d97745"></a>
  <img alt="macOS 13 and later" src="https://img.shields.io/badge/macOS-13%2B-343842">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple_silicon-arm64-343842">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-287760"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#first-conversation">First conversation</a> ·
  <a href="#coding-with-marsian">Marsian</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#privacy-and-backups">Privacy</a>
</p>

Mars keeps conversations, files and reusable instructions together by project.
Run a model on your Mac or choose a cloud provider for a conversation. When
working on code, you can attach selected context, inspect a proposed change
and review the diff before it reaches your project.

> **Which version should I use?** Homebrew and the ZIP install the
> [0.2.0 preview](https://github.com/krtvysinghhhh/Mars/releases/tag/v0.2.0).
> The [desktop branch](https://github.com/krtvysinghhhh/Mars/tree/release/mars-desktop-integration)
> includes newer features such as model fit indicators in search, the interactive
> terminal, dictation and Swift inspection. [Build from source](#build-from-source)
> to try those features.

## Install

Requires an Apple silicon Mac running macOS 13 Ventura or later. Local model
memory and disk requirements vary by model, quantization and context length.

### Homebrew

Mars ships as a [Homebrew cask](https://github.com/krtvysinghhhh/homebrew-mars/blob/main/Casks/mars.rb)
for the desktop application. Use the fully qualified name to select the Mars tap.

```sh
brew tap krtvysinghhhh/mars
brew install --cask krtvysinghhhh/mars/mars
open -a Mars
```

<details>
<summary>Check the version, upgrade or uninstall</summary>

Inspect the package and its installation path.

```sh
brew info --cask krtvysinghhhh/mars/mars
```

Quit Mars before upgrading.

```sh
brew update
brew upgrade --cask krtvysinghhhh/mars/mars
```

To remove the application while keeping your local data, run this separately.

```sh
brew uninstall --cask krtvysinghhhh/mars/mars
```

</details>

### Manual installation

1. Download [Mars-0.2.0-arm64.zip](https://github.com/krtvysinghhhh/Mars/releases/download/v0.2.0/Mars-0.2.0-arm64.zip) and [SHA256SUMS](https://github.com/krtvysinghhhh/Mars/releases/download/v0.2.0/SHA256SUMS) into the same folder.
2. In Terminal, open that folder and run the command below. Continue only if the ZIP reports `OK`.
3. Unzip the archive and move `Mars.app` into Applications.

```sh
shasum -a 256 -c SHA256SUMS
```

The preview is **ad-hoc signed and has not been notarized by Apple**. macOS
may block the first launch. Check the release source and checksum before
deciding whether to open it. Avoid installing a second copy if you already
manage Mars with Homebrew.

## First conversation

| To use | Start here |
| --- | --- |
| A local server | Start your model in Ollama, LM Studio or a compatible local server. Open Chat, select the matching connection and choose a loaded model. |
| A GGUF file | Open **Models → Discover**, search for a model and inspect its variants. Confirm the file size and license before downloading. Select the file in **Installed** and configure a compatible local runtime. |
| A cloud model | Open the model picker in Chat, choose a provider, save its API key and select a model. Provider charges may apply. |

Try a short prompt such as *Explain how a Swift actor protects mutable state.*
Press **Return** to send or **Shift–Return** for a new line. Use **Stop** to
interrupt a response. A model appearing in the catalog only confirms discovery.
A successful reply verifies the connection.

### Choosing a local model

On the desktop branch, each supported search result suggests a specific GGUF
file. Select the repository name to compare other variants. Mars checks the
published size against disk space and estimates memory use for a 4,096-token
context, including a runtime reserve.

| Indicator | Meaning |
| --- | --- |
| ✓ Recommended or likely fits | The estimated footprint leaves memory available for macOS and other apps. |
| ✕ Limited headroom or too large | Try a smaller model or a lower-bit quantization. |
| ✕ Not enough disk | Free space or choose a smaller download. |
| ? Unknown | Mars lacks enough information to estimate fit. |

Fit is an estimate. The runtime must also support the model architecture.
Downloaded weights have their own licenses. See [model compatibility](MODEL_COMPATIBILITY.md)
and the [provider matrix](PROVIDER_MATRIX.md).

## Coding with Marsian

A typical workflow on the desktop branch starts with a question about a
trusted folder and ends with a reviewed change.

1. Open **Marsian**, choose a project folder and select a model with tool support.
2. Start in **Plan** to investigate the project. Use `/files` or `/find` to locate relevant code.
3. Put `@file:src/main.rs` on its own line to preview that file before including it.
4. Switch to **Build** when ready to make changes. Review tool requests and inspect file diffs before approving.
5. Use `/changes` to inspect staged and working changes. Run your tests in **Terminal**.

Press **⌘K** in Marsian for the command palette. Use `/sessions` to find a
conversation, `/library` to reuse a prompt or assistant, and `/compact` to
prepare an editable summary of the loaded messages.

The Git inspector is read-only. Swift inspection uses local SourceKit on one
editor buffer. Interactive terminals run with your account permissions.
Agent tools cannot type into those shells.

## Privacy and backups

- Mars stores private history in a SQLCipher vault and uses macOS Keychain for credentials. Keep the corresponding vault key available when planning recovery.
- Local inference can work offline once the model and runtime are installed. Catalog searches, downloads, cloud inference and configured remote tools use the network.
- Review attachments, previous messages and project instructions before sending them to a cloud provider.
- **Account exports can contain unencrypted conversation text.** Protect exported files separately. A checksum detects changes but does not encrypt the contents.

Read the [storage guide](PRIVATE_STORAGE.md), [backup format](https://github.com/krtvysinghhhh/Mars/blob/release/mars-desktop-integration/BACKUP_FORMAT.md)
and [security policy](SECURITY.md) before moving data between Macs.

## Build from source

Use an Apple silicon Mac with Xcode and its command-line tools, Rust with
Cargo, rustfmt and Clippy, and Python 3 with SQLite FTS5 support.

```sh
git clone --branch release/mars-desktop-integration https://github.com/krtvysinghhhh/Mars.git
cd Mars
sh scripts/mac.sh
open target/Mars.app
```

To install a source build in `~/Applications`, quit Mars and run
`bash scripts/install.sh`. The installer rebuilds and verifies the app and
keeps the previous user installation in
`~/Library/Application Support/Mars/Backups.noindex/Mars.app`.

### Architecture and verification

| Component | Responsibility |
| --- | --- |
| [macos](https://github.com/krtvysinghhhh/Mars/tree/release/mars-desktop-integration/macos) | SwiftUI and AppKit interface, editor, terminal, speech and Keychain integration |
| [src](https://github.com/krtvysinghhhh/Mars/tree/release/mars-desktop-integration/src) | Rust core, encrypted storage, provider requests, model downloads and workspace permissions |
| [tests](https://github.com/krtvysinghhhh/Mars/tree/release/mars-desktop-integration/tests) | Rust, Python and Swift tests using disposable projects and local provider fixtures |

Run the core checks from the repository root.

```sh
sh scripts/verify.sh
```

The macOS build script also runs native integration tests. See the
[architecture](ARCHITECTURE.md), [development guide](DEVELOPMENT.md),
[test report](TEST_REPORT.md) and [performance measurements](PERFORMANCE_REPORT.md).

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.
For desktop changes, target `release/mars-desktop-integration`. Include the
macOS version, chip, memory, steps to reproduce and the checks you ran.
Remove credentials, private paths and conversation contents from logs.
Report vulnerabilities through the [security policy](SECURITY.md).

## License

Mars is available under the [MIT License](LICENSE). Third-party dependencies
and model weights remain subject to their respective licenses.
