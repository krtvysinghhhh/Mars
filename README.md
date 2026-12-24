# Mars

<img src="macos/logo.png" alt="Mars planetary icon" width="96">

Development build of an offline-first AI workspace for Apple Silicon. This branch includes a Rust CLI, library and experimental SwiftUI workspace. See the [specification](SPEC.md) for the intended product and [implementation status](reports/STATUS.md) for current limits.

## Reproduce the storage checks

Use Python 3.11+ with SQLite FTS5. Python is used only for development tests. Run from the repository root.

    python3 tests/storage.py -v
    python3 tests/storage.py bench

Tests cover project-scoped retrieval, edit indexing, cascading deletion, rollback and bounded paging. The benchmark builds a fresh temporary WAL database of 100,000 short synthetic messages and times 200 queries per operation after insertion. Search terms each match 100 messages and return 50 previews. See [the first Linux measurement](reports/storage-linux.json). This measures warm database queries including Python row conversion. It excludes rendering, inference, startup and full client memory.

The initial migration expects a fresh database. Use synthetic data only during this phase. License selection is pending dependency review.

## Run the development build

Install Rust with rustfmt and Clippy, Python 3 with SQLite FTS5, and a native C build toolchain. Linux builds of bundled SQLCipher also require OpenSSL development headers and libcrypto. Rust 1.88 was used for development. Run these commands in the repository root.

    sh scripts/verify.sh
    bin=target/release/mars-core
    db=$(mktemp -d)/demo.sqlite
    "$bin" db "$db" demo create first
    printf 'Which model is loaded?' | "$bin" db "$db" demo append first user
    "$bin" db "$db" demo history first
    "$bin" db "$db" demo find model
    printf 'Concise' | "$bin" db "$db" demo remember style
    "$bin" db "$db" demo recall style
    "$bin" db "$db" demo forget style
    printf 'Mars has two moons.' | "$bin" db "$db" demo import Notes
    "$bin" db "$db" demo cite moons
    "$bin" preview . src/lib.rs

Only use disposable data. This development database stores plaintext. Search returns up to 50 message previews. Cite returns up to ten literal excerpts with document IDs and titles.

### Single-turn inference

With a trusted OpenAI-compatible server already running on 127.0.0.1 port 8080, substitute a supported model ID.

    printf 'What is a compiler?' | target/release/mars-core ask local MODEL_ID

For a trusted llama.cpp installation, use an absolute executable path and an existing plain text prompt file. This runs a separate process with inherited terminal output, a 2048-token context and up to 256 generated tokens. Only use trusted models that fit the device. The header check does not establish safety or model compatibility.

    target/release/mars-core gguf /absolute/path/to/llama-completion model.gguf prompt.txt

To explicitly send stdin to a cloud provider, set only the matching environment variable in a trusted shell. The pattern is MARS_PROVIDER_KEY in uppercase, for example MARS_ANTHROPIC_KEY. Never put secrets in project files. Supported experimental names are openai, anthropic, gemini, xai, groq, mistral, deepseek openrouter, together, fireworks and huggingface. Requests can incur charges. No automatic cloud fallback occurs.

    printf 'Explain the water cycle.' | target/release/mars-core ask anthropic MODEL_ID

The ask command sends only its stdin prompt and does not load or save history. The local database commands run separately. Run checks using synthetic data before trying any provider.

## Mac development app

On a Mac with Xcode and Rust 1.88, run `sh scripts/mac.sh` then `open target/Mars.app`. This creates an ad hoc signed local app. Open Settings and choose Create encrypted vault or Migrate a copy. Choose New conversation, then open the model picker. Start a compatible local server separately. The development app uses port 8080 for local, 11434 for Ollama and 1234 for LM Studio. For another trusted OpenAI-compatible loopback server enter its numeric port and choose Connect. Select a returned model ID. A local proxy can forward prompts externally. Verify its configuration before using private data. Mars does not own or unload independently managed servers. Use Settings to store a test key if needed. Sending a cloud prompt requires explicit consent. Prompt only saves the exchange locally. Include history shares up to 12 recent user and assistant pairs once, including exchanges with other providers. Temporary skips local persistence and history. Provider retention policies still apply. Use Command-Return to send and Escape to stop. App data is stored in ~/Library/Application Support/MarsDevelopment. The app uses a separate encrypted history.mars vault. Old history.sqlite files, their sidecars and existing JSONL exports remain plaintext. Use synthetic data until Mac Keychain and recovery tests pass.

### Backup and recovery

Close old versions before migration. In Settings, use Verify and Back up, then Restore a copy. Select the restored vault and check the conversations before relying on it. Restore creates a new file and leaves the current vault untouched. The Session menu exports an encrypted conversation or removes it after saving a verified recovery copy. Resolve outstanding drafts first.

**Keep the original Keychain entry.** The same device key is required for all encrypted vaults, backups and exports. A file alone cannot restore data after key loss or on another Mac. See [private storage](PRIVATE_STORAGE.md).

In Chat, inspect Draft after cancellation. Keep partial reply commits that text. Discard draft removes the partial reply after confirmation and keeps the original question. Tasks only records work for review. Code reads a selected file. Research looks for literal text within stored documents. The developer interface displays raw results. See [development instructions](DEVELOPMENT.md) and [release gates](RELEASE_GUIDE.md).

## Persistent CLI session

After creating the demo session above, use these commands on a disposable database. Each command is independent. Recover or discard only an interrupted draft.

    printf 'Hello' | "$bin" chat "$db" demo first local:8080 MODEL_ID
    printf 'What did I say?' | "$bin" chat "$db" demo first local:8080 MODEL_ID --history
    "$bin" db "$db" demo draft first
    "$bin" db "$db" demo recover first
    "$bin" db "$db" demo discard first
    "$bin" db "$db" demo memories

See [model compatibility](MODEL_COMPATIBILITY.md) for checksummed downloads and [provider matrix](PROVIDER_MATRIX.md) for integration status.

History is scoped to the selected project and session. It stops at an incomplete pair, a system or tool record, 65,536 history bytes or 262,144 combined text bytes. Preferences and documents are excluded. These limits do not guarantee that a particular model has enough context.

Development evidence on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)

## Legacy plaintext CLI export

For disposable unencrypted test databases only, run the following command with a new path inside a trusted private directory.

    "$bin" db "$db" demo export first /private/path/chat.jsonl

The transcript contains a mars.chat.v1 header, ordered messages with their IDs, roles and complete bodies, then a final message count. It includes all committed roles, including tool and system records. Check the count and successful exit before using it. Interrupted writes can leave an incomplete file. The helper refuses existing destinations, creates Unix files with owner-only permissions and writes plaintext. Drafts, preferences, documents and other conversations stay out of the transcript. This export does not include attachments or provide restore functionality.

### Reviewed text attachments

Choose Chat, select the destination and message mode, then Attach text. Select a UTF-8 TXT, MD or CSV file up to 64 KiB from a trusted directory. Review the filename and text in the outgoing JSON. Check for secrets yourself. Send asks for confirmation. Editing the original file will not refresh the copy. Remove it and attach again to update. Switching scope or mode clears the staged copy.

Saved messages include this text in history and encrypted exports. Temporary skips Mars history. Providers may retain either request. Attachments are untrusted text and can influence the response.

### Direct inference

Use Local with a trusted llama-cli and GGUF. Read [model compatibility](MODEL_COMPATIBILITY.md) before running an executable. The worker has your account permissions. Metal is experimental.

### Reuse a local model

Choose Local → Scan local folder to list existing GGUF and llama-cli candidates. Review the selected paths, estimate memory and explicitly approve a one-shot completion. This workflow does not require a download. Use Chat → model picker → Connect instead for conversation history with a trusted running loopback server. See [model compatibility](MODEL_COMPATIBILITY.md) for limits.

### Work without starting a chat

With an encrypted vault, open the project button in the sidebar or use Memory, Tasks or Research. Enter a project name and choose Open or create. List projects shows the first 100 eligible identifiers. Tasks → Recent tasks shows up to 50 latest entries. Review events and confirm cancellation for pending work. No unattended execution is enabled. Research returns literal excerpts from text you stored.
