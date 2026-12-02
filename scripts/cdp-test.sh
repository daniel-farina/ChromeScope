#!/bin/bash
# Runs the CDP client against a THROWAWAY headless Chrome with a temporary user-data-dir. It never touches the user's
# Chrome: a separate process, a separate data directory, killed by its exact pid. Needs Google Chrome installed.
set -euo pipefail
cd "$(dirname "$0")/.."
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
[[ -x "$CHROME" ]] || { echo "Google Chrome not found"; exit 2; }
WORK=$(mktemp -d)
mkdir "$WORK/src" "$WORK/profile"
cp Sources/Models.swift Sources/TabLogic.swift Sources/TabMerge.swift Sources/CDP.swift "$WORK/src/"
cp Tests/CDPTest.swift "$WORK/src/main.swift"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name CDPTest "$WORK"/src/*.swift -o "$WORK/cdptest"
"$CHROME" --headless=new --remote-debugging-port=0 --user-data-dir="$WORK/profile" --no-first-run --no-default-browser-check \
  --disable-gpu --disable-extensions --disable-background-networking about:blank >"$WORK/chrome.log" 2>&1 &
PID=$!
cleanup() { kill "$PID" 2>/dev/null || true; sleep 1; kill -9 "$PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
for _ in $(seq 1 60); do [[ -s "$WORK/profile/DevToolsActivePort" ]] && break; sleep 0.25; done
[[ -s "$WORK/profile/DevToolsActivePort" ]] || { echo "throwaway Chrome did not start"; exit 1; }
"$WORK/cdptest" "$WORK/profile/DevToolsActivePort"
