#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

out="build/tests"
mkdir -p "$out" "$out/module-cache"

xcrun swiftc -swift-version 5 -parse-as-library \
  -target "$(uname -m)-apple-macos13" \
  -module-cache-path "$out/module-cache" \
  Sources/HopLog.swift \
  Sources/Localization.swift \
  Sources/Traffic.swift \
  Sources/Monitor.swift \
  Tests/HopTests.swift \
  -o "$out/HopTests"

"$out/HopTests"
