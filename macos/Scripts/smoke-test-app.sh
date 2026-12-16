#!/usr/bin/env bash
# Launches a built CCRec.app on an empty store, and fails when it does not keep running or does not
# start its engine. What only a bundled app does, such as asking to send notifications, no unit test runs.
#   macos/Scripts/smoke-test-app.sh macos/dist/CCRec.app
set -euo pipefail

APP="${1:?usage: smoke-test-app.sh <CCRec.app>}"
DIR="$(mktemp -d)"
env CCREC_HOME="$DIR/home" CLAUDE_CONFIG_DIR="$DIR/claude" \
  "$APP/Contents/MacOS/CCRec" -hasCompletedOnboarding YES >"$DIR/log" 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true; rm -rf "$DIR"' EXIT

fail() {
  echo "smoke test: $1" >&2
  tail -20 "$DIR/log" >&2
  exit 1
}

started=""
for _ in $(seq 60); do
  kill -0 "$PID" 2>/dev/null || fail "the app ended soon after it was launched"
  if pgrep -P "$PID" java >/dev/null; then started=yes; break; fi
  sleep 1
done
[[ -n "$started" ]] || fail "the app did not start its engine"
for _ in $(seq 15); do
  sleep 1
  kill -0 "$PID" 2>/dev/null || fail "the app ended soon after it was launched"
done
echo "smoke test: $APP keeps running"
