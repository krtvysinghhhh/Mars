# Mars

Offline-first AI workspace for Apple Silicon. The first development milestone covers storage and performance measurement. This repository currently contains a working SQLite storage prototype and the [engineering specification](SPEC.md). There is no runnable desktop app yet.

## Reproduce the storage checks

Use Python 3.9+ with SQLite FTS5. Python is used only for development tests. Run from the repository root.

    python3 tests/storage.py -v
    python3 tests/storage.py bench

Tests cover project-scoped retrieval, edit indexing, cascading deletion, rollback and bounded paging. The benchmark builds a fresh temporary WAL database of 100,000 short synthetic messages and times 200 queries per operation after insertion. Search terms each match 100 messages and return 50 previews. See [the first Linux measurement](reports/storage-linux.json). This measures warm database queries including Python row conversion. It excludes rendering, inference, startup and full client memory.

The initial migration expects a fresh database. Use synthetic data only during this phase. License selection is pending dependency review.
