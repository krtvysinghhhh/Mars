# Model compatibility

VERIFIED for CPU text generation with llama.cpp b5401 llama-cli and [stories260K.gguf](https://huggingface.co/ggml-org/models/blob/main/tinyllamas/stories260K.gguf) only. See reports/gguf-linux.json for the exact file hash. No weights are distributed. Review each model license separately.

    printf 'Once upon a time\n' > /tmp/mars-example-prompt.txt
    target/release/mars-core gguf /absolute/path/to/llama-cli /absolute/path/to/model.gguf /tmp/mars-example-prompt.txt

For a trusted direct HTTPS URL, pass the URL via stdin and select a private directory, independently obtained checksum and exact byte count.

    printf '%s' "$MODEL_URL" | target/release/mars-core download "$PRIVATE_DIR" "$SHA256" "$BYTES"

Repeat with the same checksum to resume. A server ignoring Range restarts the transfer. A redirect fails. Cancellation by terminating the command leaves a partial file. The local header check accepts little-endian GGUF v2/v3. Specific architectures depend on the supplied executable. Context sizing is experimental. Model catalog, MLX, Metal profiling and resident model scheduling remain open.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](testing.md) · [Open gates](../reports/qualification.md)

## Direct local completion

In the Mac Local workspace, select a trusted llama-cli executable and an existing GGUF. Estimate memory before approving one temporary completion. The worker runs with the permissions of your account. Only select trusted files in a private folder. The prompt travels over stdin. The app discards worker diagnostics and sends no provider key or saved conversation. The model and executable paths are visible in worker arguments.

The development CLI supports the same path. Supply the host's physical memory in bytes. Example for 8 GiB of installed memory follows.

    target/release/mars-core gguf-plan /absolute/path/model.gguf 8589934592
    printf 'Once upon a time\n' | target/release/mars-core gguf-stdin /absolute/path/llama-cli /absolute/path/model.gguf 8589934592 cpu

The planner reads at most 32 MiB of v2 or v3 metadata for selected standard-attention architectures. It estimates the file size plus f16 K and V dimensions, layers, KV heads, context and 512 MiB scratch allowance. It selects 2048, 1024 or 512 tokens within the declared training context and half of the supplied physical memory. It rejects missing dimensions, overflow and oversized plans. It rechecks a 64-hex-character filename stem against the file SHA-256. Other filenames have no pinned digest. This check does not authenticate a publisher or validate tensor layouts.

The worker receives a fixed 256-token generation limit, no context shifting, and zero offload layers by default. Apple Silicon can request 999 layers for an engine built with Metal. Offload and actual residency depend on the engine. Planning is an estimate only. It does not account for live pressure, other processes or multiple windows. There is no MLX path or guaranteed memory ceiling. Only the b5401 CPU path with stories260K has real generation evidence. The new Swift controls and Metal path need Mac testing.

## Choosing variants

Select two to eight trusted single-file GGUF quantizations of the same model in the Local file picker. Mars reads one candidate at a time and skips options over budget or with an unrecognized quantization. It rejects malformed metadata and mismatched architecture or attention dimensions among eligible options. Matching dimensions cannot prove identical base weights, tokenizer or training. The user must confirm the selected model and executable before starting inference.

The heuristic prioritizes larger planned context, then Q8_0, Q6_K, Q5_K_M, Q5_K_S, Q4_K_M, Q4_K_S, Q4_0 and Q3_K_M in order using llama.cpp b5401 file-type identifiers. Ties prefer the smaller estimate. This does not convert weights, download a model or measure quality. Choose one file to override the heuristic.

Within one Mars app process all windows share one direct worker slot until the process exits and its output drains. Stop the current generation before switching models. Separate app instances, CLI invocations and external servers do not share this guard.

## Finding existing files

In Local, choose Scan local folder and select a trusted directory such as your AI folder. This only reads directory metadata. Mars lists candidate GGUF files and executable llama-cli files. The scan skips hidden entries, links, known ggml-vocab files and other devices. It stops at four levels below the chosen directory, 4,096 entries or 64 results. Narrow the selection for partial results. File names are hints. Choosing a model runs the metadata planner, which can reject unsupported architectures. Choosing a tool never executes it. Confirm the exact paths before approving a run. The one-shot engine exits after completion.

For an already running server, use the Chat model picker and enter a port explicitly. Mars cannot unload a server owned by another application. No OpenCode settings or model downloads are required. MLX model directories and specialized quantizations need a compatible server or engine.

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
Downloaded weights have their own licenses. See the [provider matrix](providers.md).
