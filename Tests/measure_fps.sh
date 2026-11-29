#!/bin/bash
# Remote-desktop encode-load benchmark. Run on the Mac HOSTING the virtual
# display while a remote client is connected. See README.md in this folder.
#
# Usage:  bash Tests/fps-benchmark/measure.sh
# Optional env:
#   CLIENT_HOST=sss          ssh alias of the remote client (set to '' to skip)
#   SAMPLES=3                number of CPU samples
#   INTERVAL=2               seconds between samples
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SLOG="${HOME}/Library/Logs/RustDesk/server/RustDesk_rCURRENT.log"
CLIENT_HOST="${CLIENT_HOST-sss}"
SAMPLES="${SAMPLES-3}"
INTERVAL="${INTERVAL-2}"

fail_count() { grep -c "encode fail" "$SLOG" 2>/dev/null || echo 0; }
ram_fail_count() { grep -c "RAM encode failed" "$SLOG" 2>/dev/null || echo 0; }

echo "=== log: $SLOG ==="
echo "=== start: encode_fail=$(fail_count) RAM_encode_failed=$(ram_fail_count) ==="
echo "=== recent encoders ==="
grep "new encoder" "$SLOG" 2>/dev/null | tail -4 | \
  sed -E 's/.*new encoder: ([A-Z]+)\(.*width: ([0-9]+), height: ([0-9]+).*/\1 \2x\3/'

swift "$HERE/load_window.swift" >/dev/null 2>&1 &
LOAD_PID=$!
trap 'kill $LOAD_PID 2>/dev/null 2>&1; wait $LOAD_PID 2>/dev/null' EXIT

for i in $(seq 1 "$SAMPLES"); do
  sleep "$INTERVAL"
  echo "--- CPU sample $i ---"
  # top via localhost ssh: the tool sandbox can hide ps/top output.
  ssh -o BatchMode=yes localhost \
    'top -l 2 -n 8 -stats pid,command,cpu 2>/dev/null | tail -9' 2>/dev/null
done

kill "$LOAD_PID" 2>/dev/null 2>&1
wait "$LOAD_PID" 2>/dev/null
trap - EXIT

echo "=== end: encode_fail=$(fail_count) RAM_encode_failed=$(ram_fail_count) ==="
if [ -n "$CLIENT_HOST" ]; then
  echo "=== client requested fps (not measured) ==="
  ssh -o BatchMode=yes "$CLIENT_HOST" \
    'grep "Set fps to" "$HOME/Library/Logs/RustDesk/RustDesk_rCURRENT.log" | tail -4' 2>/dev/null
fi
