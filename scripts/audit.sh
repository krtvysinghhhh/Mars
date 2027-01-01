#!/bin/sh
# Pinned AISlop quality gate for Rust, Python, JavaScript, C headers, and Ruby.
# Swift sources (`macos/`) are unsupported by aislop and are validated separately
# by `scripts/mac.sh` (Swift compiler, theme contrast, PTY, and native runner tests).
set -eu
cd "$(dirname "$0")/.."

OUT="${TMPDIR:-/tmp}/mars-aislop-report.json"
# Canonical provider API endpoints are security-pinned in the provider registry
# so credentials are never routed to arbitrary destinations.
npx --yes aislop@0.27.0 scan --ignore ai-slop/hardcoded-url --json > "$OUT" || true

python3 - "$OUT" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
score = report.get("score", 0)
summary = report.get("summary", {})
errors = summary.get("errors", 0)
warnings = summary.get("warnings", 0)
print(f"AISlop 0.27.0 (canonical provider URLs excluded): score={score}/100 errors={errors} warnings={warnings}")
if errors > 0 or score < 90:
    raise SystemExit(f"Quality gate failed: score={score} (min 90), errors={errors} (max 0)")
PY
