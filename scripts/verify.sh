#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo build --locked
cargo test --locked
python3 tests/account_backup.py
python3 tests/storage.py
python3 tests/cli.py
python3 tests/vault.py
python3 -B tests/library.py
cargo build --release --locked
PROFILE=release python3 tests/cli.py
PROFILE=release python3 tests/vault.py
python3 tests/runner_check.py --protocol
python3 tests/attachment.py
python3 tests/client_rss.py
python3 tests/plugins.py

python3 tests/physical.py
python3 tests/mcp.py
python3 -B tests/provider_reports.py
python3 scripts/generate_provider_reports.py --check
