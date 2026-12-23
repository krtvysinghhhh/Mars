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

## End-to-end CLI search

At c2effff on Linux, python3 scripts/bench_cli.py created a v1 database of 100,000 messages, ran one release CLI search including migration to v4 (35.21 ms), then launched 30 more CLI processes for distinct searches. The median including process startup and JSON decoding was 13.58 ms, p95 39.35 ms and maximum 49.48 ms. Every result page had 50 rows from the expected session and term. SQLite integrity_check passed. See reports/cli-linux.json. The earlier informal CLI p95 was 19.48 ms under different conditions. Timing varies with host load and the migration trial is new. A controlled regression investigation is open.

## CLI checkpoint at 2cfcb4c

Linux x86_64 release build with 100,000 synthetic messages. The final search run measured 10.88 ms for migration plus first search, then 4.47 ms median, 11.61 ms p95 and 17.72 ms maximum over 30 fresh processes. Integrity passed. An earlier run at 4bb9d71 had 3.83 ms median and 10.67 ms p95. Host load varied. See reports/search-linux.json for the final samples.

Run python3 scripts/bench_rss.py after the release build. A small C launcher records wait4 peak RSS separately for each child, reducing contamination by Python's pre-exec footprint. The first trial with this launcher peaked at 6,160,384 bytes. The final trial in reports/rss-cli-linux.json measured the following.

| Operation | Peak child RSS in bytes |
|---|---:|
| Migration and first search | 5,210,112 |
| Search | 5,283,840 |
| History page | 4,235,264 |
| Export | 6,193,152 |

The 26,566,874-byte export passed ordered ID and terminal count checks. This test fails above 100,000,000 bytes for any measured child. Aggregate client memory, GUI overhead, streaming, inference workers, CPU, GPU, energy and physical Apple Silicon remain unmeasured in this run.
