#!/bin/sh
# Physical-Mac performance harness. Run on the reference M2 with Xcode installed.
# Every unavailable tool is reported explicitly; nothing here fabricates a measurement.
set -eu
cd "$(dirname "$0")/.."
test "$(uname -s)" = Darwin || { echo "macOS required"; exit 1; }
echo "== Environment =="
sw_vers
system_profiler SPHardwareDataType 2>/dev/null | grep -E 'Chip:|Memory:' || true
xcode-select -p
if xcodebuild -version >/dev/null 2>&1; then
  xcodebuild -version | head -2
  HAVE_XCODE=1
else
  echo "Xcode not selected; Instruments traces are BLOCKED on this host"
  HAVE_XCODE=0
fi

echo "== Build =="
sh scripts/mac.sh
app=target/Mars.app
test -d "$app" || { echo "Mars.app missing after build"; exit 1; }

pid_of() { pgrep -x Mars | head -1; }
"$app/Contents/MacOS/Mars" >/dev/null 2>&1 &
sleep 5
pid=$(pid_of || true)
if [ -z "$pid" ]; then echo "Mars did not stay running; inspect launch errors"; exit 1; fi
echo "Mars PID: $pid"

echo "== Idle footprint (footprint(1)); RSS differs from physical footprint =="
if command -v footprint >/dev/null 2>&1; then
  footprint "$pid" 2>/dev/null | head -20 || echo "footprint unavailable for PID"
fi
echo "== Descendant RSS sampling (synthetic client_rss tests also cover classification) =="
python3 scripts/client_rss.py "$pid" --seconds 60 || true

if [ "$HAVE_XCODE" = 1 ]; then
  echo "== Instruments (manual; GUI required) =="
  echo "Open Instruments: Allocations + Leaks on Mars, run idle/chat scenarios,"
  echo "then Time Profiler for streaming. Record traces outside the checkout."
  open -a Instruments || true
else
  echo "Instruments: BLOCKED (no Xcode)"
fi
echo "Record results in PERFORMANCE_REPORT.md with exact commit, scenario and tool versions."
echo "Do not claim the 100 MB ceiling without aggregate client + helper measurements."
