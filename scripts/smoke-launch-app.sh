#!/usr/bin/env bash
# Launch a packaged Margins.app and fail if it exits during startup.
# Hides SwiftPM's .build directory first so the binary can't lean on absolute build-time resource paths
# (which exist on the build machine but never on a user's Mac) — this is how release builds actually run.
#   scripts/smoke-launch-app.sh [path/to/Margins.app] [seconds]
set -euo pipefail
cd "$(dirname "$0")/.."

APP=${1:-build/Margins.app}
SECONDS_ALIVE=${2:-8}
BIN="$APP/Contents/MacOS/Margins"
[[ -x "$BIN" ]] || { echo "smoke: no executable at $BIN" >&2; exit 1; }

HIDDEN=""
PID=""
LOG=$(mktemp)
cleanup() {
  [[ -n "$PID" ]] && kill "$PID" 2>/dev/null || true
  [[ -n "$HIDDEN" ]] && mv "$HIDDEN" .build
  rm -f "$LOG"
}
trap cleanup EXIT
if [[ -d .build ]]; then
  HIDDEN=".build-smoke-hidden.$$"
  mv .build "$HIDDEN"
fi

"$BIN" >"$LOG" 2>&1 &
PID=$!
sleep "$SECONDS_ALIVE"
if ! kill -0 "$PID" 2>/dev/null; then
  wait "$PID" && STATUS=0 || STATUS=$?
  PID=""
  echo "smoke: Margins exited during startup (status $STATUS)" >&2
  cat "$LOG" >&2
  exit 1
fi
if grep -q "editor resources not found" "$LOG"; then
  echo "smoke: Margins launched but could not find its editor resources" >&2
  cat "$LOG" >&2
  exit 1
fi
echo "smoke: Margins stayed up for ${SECONDS_ALIVE}s with editor resources found"
