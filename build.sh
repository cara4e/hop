#!/bin/sh
set -eu
cd "$(dirname "$0")"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
out="${1:-build}"
app="$out/Hop.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/module-cache"
cp Info.plist "$app/Contents/Info.plist"
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
xcrun actool Resources/Assets.xcassets --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 13.0 >/dev/null

xcrun swiftc -swift-version 5 -parse-as-library \
  -target "$(uname -m)-apple-macos13" \
  -module-cache-path "$out/module-cache" \
  -O Sources/*.swift \
  -o "$app/Contents/MacOS/Hop"

identity=${DEVELOPER_ID_APPLICATION:-}
timestamp=--timestamp
if [ -z "$identity" ]; then
  identity=$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ { id=$2; n++ } END { if (n==1) print id }')
  timestamp=--timestamp=none
fi
if [ -n "$identity" ] && [ "$identity" != "-" ]; then
  codesign --force --options runtime "$timestamp" --sign "$identity" "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
echo "Built $app"
