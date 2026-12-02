#!/bin/bash
# Validates the session-file parser against files written by a THROWAWAY headless Chrome (temporary data dir, made-up
# page titles). Never touches the user's Chrome or profiles.
set -euo pipefail
cd "$(dirname "$0")/.."
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
WORK=$(mktemp -d); mkdir "$WORK/src" "$WORK/profile"
cp Sources/Models.swift Sources/TabLogic.swift Sources/TabMerge.swift Sources/CDP.swift Sources/SessionTitles.swift "$WORK/src/"
cp Tests/SessionFormatTest.swift "$WORK/src/main.swift"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name SessionFormatTest "$WORK"/src/*.swift -o "$WORK/sft"
"$CHROME" --headless=new --remote-debugging-port=0 --user-data-dir="$WORK/profile" --no-first-run --no-default-browser-check --disable-gpu --disable-extensions about:blank >"$WORK/chrome.log" 2>&1 &
PID=$!
cleanup() { kill "$PID" 2>/dev/null || true; sleep 1; kill -9 "$PID" 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
for _ in $(seq 1 60); do [[ -s "$WORK/profile/DevToolsActivePort" ]] && break; sleep 0.25; done
"$WORK/sft" "$WORK/profile/DevToolsActivePort" "$WORK/profile/Default"
