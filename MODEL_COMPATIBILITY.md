# Model compatibility

VERIFIED for CPU text generation with llama.cpp b5401 llama-cli and [stories260K.gguf](https://huggingface.co/ggml-org/models/blob/main/tinyllamas/stories260K.gguf) only. See reports/gguf-linux.json for the exact file hash. No weights are distributed. Review each model license separately.

    printf 'Once upon a time\n' > /tmp/mars-example-prompt.txt
    target/release/mars-core gguf /absolute/path/to/llama-cli /absolute/path/to/model.gguf /tmp/mars-example-prompt.txt

For a trusted direct HTTPS URL, pass the URL via stdin and select a private directory, independently obtained checksum and exact byte count.

    printf '%s' "$MODEL_URL" | target/release/mars-core download "$PRIVATE_DIR" "$SHA256" "$BYTES"

Repeat with the same checksum to resume. A server ignoring Range restarts the transfer. A redirect fails. Cancellation by terminating the command leaves a partial file. The local header check accepts little-endian GGUF v2/v3. Specific architectures depend on the supplied executable. Model catalog, automatic tuning, MLX, Metal profiling and resident model scheduling are NOT STARTED.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)
