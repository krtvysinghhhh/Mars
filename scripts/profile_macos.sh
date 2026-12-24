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

# Launch directly so an existing Mars window cannot be mistaken for the test.
"$app/Contents/MacOS/Mars" >/dev/null 2>&1 &
pid=$!
echo "Mars PID: $pid"
status=0
sample_rss() {
  python3 scripts/client_rss.py "$pid" --seconds "$1" || status=$?
  kill -0 "$pid" || { echo "Mars exited. Discard this run."; exit 1; }
}
echo "== Launch RSS (first five seconds of sampling, transient peaks can be missed) =="
sample_rss 5
echo "== Idle RSS (60 seconds, leave the app untouched) =="
sample_rss 60
echo "== Idle app CPU and compressed memory =="
/usr/bin/top -l 2 -pid "$pid" -stats pid,cpu,mem,cmprs || { echo "top unavailable"; status=1; }
echo "== Idle app footprint (RSS differs from physical footprint) =="
if command -v footprint >/dev/null 2>&1 && result=$(footprint "$pid" 2>/dev/null); then
  printf '%s\n' "$result" | head -20
else
  echo "footprint unavailable for PID"
  status=1
fi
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
exit "$status"
