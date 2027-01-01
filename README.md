<p align="center">
  <img src="assets/brand/mars-logo.svg" width="124" height="124" alt="Mars">
</p>

<h1 align="center">Mars</h1>

<p align="center">
  <a href="https://github.com/krtvysinghhhh/Mars/tree/v0.3.1"><img src="assets/brand/version.svg" height="32" alt="Mars v0.3.1 source"></a>&nbsp;
  <a href="#install"><img src="assets/brand/platform.svg" height="32" alt="Requires macOS 13 or later on Apple silicon"></a>
</p>

<p align="center">
  A native Mac app for chatting with AI and working on code.
  <br>
  Run models on your Mac or connect a cloud provider.
</p>

<p align="center">
  <a href="#install">Install</a> &nbsp;·&nbsp;
  <a href="#connect-a-model">Connect a model</a> &nbsp;·&nbsp;
  <a href="#code-with-marsian">Marsian</a> &nbsp;·&nbsp;
  <a href="#privacy-and-backups">Privacy</a> &nbsp;·&nbsp;
  <a href="#development">Development</a>
</p>

## Install

Mars runs on **Apple silicon Macs with macOS 13 Ventura or later**. Check
[GitHub Releases](https://github.com/krtvysinghhhh/Mars/releases) for packaged
builds and release notes.

### Build from source

Install Xcode and its command line tools, Rust with Cargo, and Python 3.11+
with SQLite FTS5 support. To build the current development version, run

```sh
git clone https://github.com/krtvysinghhhh/Mars.git
cd Mars
sh scripts/mac.sh
open target/Mars.app
```

The first build downloads dependencies, including Sparkle. To install the app
in `~/Applications`, quit Mars and run `bash scripts/install.sh`. The installer
keeps a backup of your previous installation.

## Connect a model

| Model source | Getting started |
| --- | --- |
| Local server | Start a model in Ollama or LM Studio. In Chat, open the model picker and select the matching connection and model. |
| GGUF file | Open **Models → Discover**, compare memory estimates and download a compatible variant. Select it in **Installed** and configure a local runtime. |
| Cloud provider | Open the provider settings, choose a provider and select **Test and save** after entering your credentials. Choose a model in Chat. Provider charges may apply. |

Press **Return** to send a message, **Shift–Return** to add a line, or **Stop**
to interrupt a response. Keep related conversations, files and instructions
together in a project.

[Local model compatibility](docs/models.md) · [Provider setup](docs/providers.md)

## Code with Marsian

Open a trusted project folder in **Marsian** and choose a model that supports
tools. For a first task, try tracing how a message moves through Mars.

1. In **Plan**, enter `@file:src/main.rs` on its own line and review the preview.
2. Ask *Where does the app handle a cancelled request? Show me the relevant functions and suggest a regression test.*
3. Switch to **Build** to make the change. Review tool requests and inspect the diff before approving edits.
4. Run the test in **Terminal**. Shells run with your account permissions and remain under your control.

See the [workspace guide](docs/workspace.md) for project access, file previews
and recovery.

## Privacy and backups

Mars stores private conversation history in a SQLCipher vault and credentials
in macOS Keychain. Keep the vault key available when moving to another Mac.

Local inference can run offline after setup. Model downloads, catalog searches,
cloud requests and remote tools use the network. Review attached files and
conversation context before sending them to a cloud provider.

**Account exports can contain unencrypted conversation text.** Protect exported
files separately from the app.

[Storage](docs/storage.md) · [Backup format](docs/backup.md) · [Security policy](SECURITY.md)

## Development

The [SwiftUI and AppKit interface](macos) launches a [Rust helper](src) for
model requests, storage and workspace operations. Run `sh scripts/verify.sh`
from the repository root to check the core and integration tests.

[Architecture](docs/architecture.md) · [Development setup](docs/development.md) · [Contributing](CONTRIBUTING.md) · [Release guide](docs/releasing.md)

## License

Mars is available under the [MIT License](LICENSE). Third-party dependencies
and model weights retain their own licenses.
