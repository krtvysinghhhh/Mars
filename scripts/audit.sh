#!/bin/sh
# Pinned AISlop quality gate for Rust, Python, JavaScript, C headers, and Ruby.
# Swift sources (`macos/`) are unsupported by aislop and are validated separately
# by `scripts/mac.sh` (Swift compiler, theme contrast, PTY, and native runner tests).
set -eu
cd "$(dirname "$0")/.."

OUT="${TMPDIR:-/tmp}/mars-aislop-report.json"
# Run the unfiltered scanner — no global rule suppressions.
npx --yes aislop@0.27.0 scan --json > "$OUT" || true

python3 - "$OUT" <<'PY'
import json, sys

report = json.load(open(sys.argv[1]))
raw_score = report.get("score", 0)
summary = report.get("summary", {})
errors = summary.get("errors", 0)
diagnostics = report.get("diagnostics", [])

# Narrow, individually justified canonical-endpoint allowlist:
# provider API bases, OAuth endpoints, model registry/hub URLs, and loopback test URLs.
ALLOWED_CANONICAL_URL_FILES = {
    "src/provider.rs",
    "src/provider/manifest.rs",
    "src/provider/catalog.rs",
    "src/provider/enterprise.rs",
    "src/provider/oauth.rs",
    "src/provider/payload.rs",
    "src/provider/registry.rs",
    "src/download.rs",
    "src/hub.rs",
    "services/identity/test.mjs",
}
# Public GitHub Copilot OAuth device-flow client ID (not a secret).
ALLOWED_PUBLIC_OAUTH_ID_FILES = {
    "src/provider/oauth.rs",
}

unjustified = []
justified = []
for diag in diagnostics:
    rule = diag.get("rule", "")
    path = diag.get("filePath", "")
    if rule == "ai-slop/hardcoded-url" and path in ALLOWED_CANONICAL_URL_FILES:
        justified.append(diag)
    elif rule == "ai-slop/hardcoded-id" and path in ALLOWED_PUBLIC_OAUTH_ID_FILES:
        justified.append(diag)
    else:
        unjustified.append(diag)

# Policy-adjusted score removes only the individually justified canonical endpoint/ID items.
adjusted_warnings = len(unjustified)
adjusted_score = 100 if (errors == 0 and adjusted_warnings == 0) else max(0, 100 - errors * 10 - adjusted_warnings * 2)

print(
    f"AISlop 0.27.0 raw: score={raw_score}/100 errors={errors} warnings={summary.get('warnings', 0)} "
    f"fixable={summary.get('fixable', 0)}"
)
print(
    f"AISlop 0.27.0 policy-adjusted: score={adjusted_score}/100 errors={errors} "
    f"unjustified_warnings={adjusted_warnings} justified_canonical={len(justified)}"
)

if unjustified:
    for d in unjustified:
        print(f"  UNJUSTIFIED: [{d.get('severity')}] {d.get('rule')} {d.get('filePath')}:{d.get('line')} {d.get('message')}")

if errors > 0 or raw_score < 90 or adjusted_score < 98 or unjustified:
    raise SystemExit(
        f"Quality gate failed: raw={raw_score} (min 90), adjusted={adjusted_score} (min 98), "
        f"errors={errors} (max 0), unjustified={len(unjustified)}"
    )
PY
