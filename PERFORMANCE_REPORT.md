# Performance evidence

On Linux x86_64, sh scripts/verify.sh produced an optimized CLI. Run python3 scripts/measure.py /absolute/path/to/llama-cli /absolute/path/to/stories260K.gguf. This samples /proc RSS for each direct process with a 2 ms sleep between scans. Only use this script on Linux. Each sample can miss short peaks and shared pages can be counted twice.

reports/gguf-linux.json records three fresh worker launches at cf273d4, llama.cpp b5401, CPU, 1,185,376-byte GGUF, 292,800 parameters. TTFT was not instrumented. The model is a smoke test. These rates cannot predict practical chat-model throughput.

| Run | Wall ms | Load ms | Prompt tokens/s | Decode tokens/s | Client bytes | Worker bytes | Combined bytes |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 611.23 | 159.29 | 6090.13 | 823.31 | 2260992 | 36810752 | 39071744 |
| 2 | 1228.97 | 111.79 | 965.44 | 284.33 | 2232320 | 36896768 | 39129088 |
| 3 | 515.46 | 181.58 | 7763.98 | 1585.40 | 2236416 | 36958208 | 39194624 |

The prompt had only five tokens. CPU contention and caching are uncontrolled. Worker figures include resident model pages. File size does not measure resident weight memory. No Metal, MLX, energy, thermal or physical M2 results are available.

The stalled mock request cancelled in 22.13 ms in one Linux run of cargo test --test transport -- --nocapture. Baseline cancellation depended on a blocking read. No paired baseline time exists.

python3 tests/storage.py bench uses 100,000 synthetic messages and 200 warm samples per query. Search p95 was 0.937 ms in the original fixture, 5.779 ms under load and 2.096 ms on repeat. Page p95 on repeat was 0.427 ms. The repeat was slower than the original. This harness measures migration 001 queries only. See reports/storage-repeat.json. No end-to-end speed gain is established. The 100,000,000-byte client gate remains open.

Development evidence at `c2effff` on Linux x86_64. Reproduce with `sh scripts/verify.sh`. [Test limits](TEST_REPORT.md) · [Open gates](REMEDIATION_STATUS.md)
