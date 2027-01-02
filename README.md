<p align="center">
  <img src="assets/brand/mars-logo.svg" width="108" height="108" alt="Mars app icon">
</p>

<h1 align="center">Mars</h1>

<p align="center">
  <a href="https://github.com/krtvysinghhhh/Mars/releases/tag/v0.3.1"><img src="assets/brand/version.svg" height="32" alt="Mars v0.3.1 preview release"></a>&nbsp;
  <a href="#install"><img src="assets/brand/platform.svg" height="32" alt="macOS 13 or later on Apple silicon"></a>
</p>

<p align="center">
  <strong>Chat with local models and work on code in one native Mac app.</strong><br>
  Check how much memory a model needs, bring in a project, and review changes before applying them.
</p>

<p align="center">
  <a href="#install"><strong>Install the preview</strong></a> &nbsp;·&nbsp;
  <a href="#connect-a-model">Connect a model</a> &nbsp;·&nbsp;
  <a href="#code-with-marsian">Marsian</a> &nbsp;·&nbsp;
  <a href="https://github.com/krtvysinghhhh/Mars/releases">Releases</a>
</p>

https://github.com/user-attachments/assets/b541478e-3698-4efa-9793-f365a9804805

<p align="center">
  <a href="https://github.com/user-attachments/assets/b541478e-3698-4efa-9793-f365a9804805">Watch the 32-second tour</a> · Recorded on a development build
</p>

## Install

**Apple silicon · macOS 13 Ventura or later** &nbsp; [Release notes](docs/release-notes.md) · [Checksums](https://github.com/krtvysinghhhh/Mars/releases/download/v0.3.1/SHA256SUMS)

> [!IMPORTANT]
> Mars v0.3.1 is a preview. It uses an ad hoc signature and has not been notarized by Apple. macOS may block the app on first launch.

**Homebrew**

```sh
brew install --cask krtvysinghhhh/mars/mars
```

**Manual install** · [Download Mars 0.3.1 for Mac](https://github.com/krtvysinghhhh/Mars/releases/download/v0.3.1/Mars-0.3.1-arm64.zip). Save the [checksum file](https://github.com/krtvysinghhhh/Mars/releases/download/v0.3.1/SHA256SUMS) beside the ZIP, then run `shasum -a 256 -c SHA256SUMS` in that folder. Once the ZIP checks out, extract it and move `Mars.app` to Applications.

<details>
<summary>Updating an existing installation</summary>

Back up your vault before updating. Keep the original key and a copy of the previous app. Older builds may be unable to open an upgraded vault.

```sh
brew update
brew upgrade --cask krtvysinghhhh/mars/mars
```

For a manual update, quit Mars and replace the app with the verified download.

</details>

## Connect a model

Choose **Continue on this Mac** to start without an account. You can use a local runtime or connect a cloud provider.

| If you have… | Start here |
| --- | --- |
| Ollama or LM Studio | Start the local server with a model loaded. Open the model picker in Chat and select that connection. |
| A Mac and no model yet | In **Models → Discover**, search for a GGUF model. Compare the estimated RAM with your Mac’s memory, download a compatible variant, and configure a [local runtime](docs/models.md). |
| A cloud API key | Open **Settings → Connections**, select your provider and choose **Test and save**. Pick a model in Chat. [Provider setup](docs/providers.md) |

Press **Return** to send, **Shift–Return** for a new line, and **Stop** to interrupt a reply. Use **⌘K** for commands and **⌘F** to find a conversation.

## Code with Marsian

Open a trusted project folder and choose a model that supports tools. To try a small change in this repository, switch to **Plan** and enter

```text
@file:src/main.rs
Trace how a cancelled request reaches the UI. Suggest a regression test.
```

Review the file preview and the proposed plan. Switch to **Build** when you want Marsian to edit files. Check each tool request and read the diff before approving changes. Run the test yourself in **Terminal**.

[Workspace guide](docs/workspace.md) · [Model compatibility](docs/models.md)

## Privacy and backups

- **On this Mac** — Local inference can work offline after setup. Mars stores private chat history in a SQLCipher vault and keeps credentials in macOS Keychain.
- **Over the network** — Catalog searches, downloads, remote tools and cloud requests use the network. Check the selected provider, attachments and context before sending. Provider charges may apply.
- **When exporting** — Account exports can include unencrypted conversations. Protect them separately and keep your vault key when moving to a new Mac.

[Storage](docs/storage.md) · [Backup format](docs/backup.md) · [Security policy](SECURITY.md)

## Development

The [SwiftUI and AppKit interface](macos) uses a [Rust core](src) for inference, storage and workspace operations. Building from source requires Xcode and its command line tools, Rust with Cargo, and Python 3.11+ with SQLite FTS5.

```sh
git clone https://github.com/krtvysinghhhh/Mars.git
cd Mars
sh scripts/mac.sh
open target/Mars.app
```

The first build downloads dependencies including Sparkle. Run `sh scripts/verify.sh` for the core and integration checks. To install a local build in `~/Applications`, quit Mars and run `bash scripts/install.sh`.

[Development setup](docs/development.md) · [Architecture](docs/architecture.md) · [Contributing](CONTRIBUTING.md) · [Release guide](docs/releasing.md)

## License

Mars is available under the [MIT License](LICENSE). Third-party dependencies and model weights retain their own licenses.
