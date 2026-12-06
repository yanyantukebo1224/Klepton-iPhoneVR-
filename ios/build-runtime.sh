#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

make ios-device

FRAMEWORK="ios/build/KleptonRuntime.framework"
rm -rf "$FRAMEWORK"
mkdir -p "$FRAMEWORK/Headers"
cp build/ios/libklepton.dylib "$FRAMEWORK/KleptonRuntime"
cp visionos/Sources/kl_app.h "$FRAMEWORK/Headers/kl_app.h"
cat > "$FRAMEWORK/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>KleptonRuntime</string>
  <key>CFBundleIdentifier</key><string>dev.klepton.runtime.ios</string>
  <key>CFBundleName</key><string>KleptonRuntime</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>MinimumOSVersion</key><string>17.0</string>
</dict>
</plist>
PLIST
echo "Created $FRAMEWORK"
