#!/bin/bash
# Compiles the pure logic files together with the unit tests and runs them.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
mkdir "$OUT/t"
cp Sources/Models.swift Sources/Stores.swift Sources/Onboarding.swift Sources/TabLogic.swift Sources/TabMerge.swift Sources/HistoryLogic.swift Sources/HistoryDB.swift Sources/SessionTitles.swift Sources/ProcessIdentity.swift "$OUT/t/"
cp Tests/Tests.swift "$OUT/t/main.swift"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-name Tests -lsqlite3 "$OUT"/t/*.swift -o "$OUT/tests"
"$OUT/tests"
