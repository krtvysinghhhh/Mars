<p align="center">
  <img src="assets/brand/mars-logo-master.png" alt="Mars app icon" width="112" height="112">
</p>

<h1 align="center">Mars</h1>

<p align="center">
  A native macOS workspace for local models, cloud chat and coding on Apple silicon.
</p>

Mars keeps conversations, files and reusable instructions together by project.
Run a model on your Mac or choose a cloud provider for a conversation. When
working on code, you can attach selected context, inspect a proposed change
and review the diff before it reaches your project.

## Install from source

On Apple silicon with macOS 13 or later, install Xcode, Rust with Cargo,
and Python 3 with SQLite FTS5. From the root of this checkout run

```sh
sh scripts/mac.sh
open target/Mars.app
```

The build uses Sparkle and may download dependencies. To install under
`~/Applications`, quit Mars and run `bash scripts/install.sh`. See the
[release guide](docs/releasing.md) for packaged builds.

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

Read the [storage guide](docs/storage.md), [backup format](docs/backup.md)
and [security policy](SECURITY.md) before moving data between Macs.

## Development

The [SwiftUI app](macos) calls the [Rust core](src). Run `sh scripts/verify.sh`
for core and integration checks. Start with [development](docs/development.md),
[architecture](docs/architecture.md) and [contributing](CONTRIBUTING.md).

## License

Mars is available under the [MIT License](LICENSE). Third-party dependencies
and model weights remain subject to their respective licenses.
