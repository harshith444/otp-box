#!/bin/bash
# Builds "OTP Box.app" in the build folder. Uses only Apple's own tools.
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple's developer tools are missing. Run: xcode-select --install"
  exit 1
fi
. ./tools.sh
APP="build/OTP Box.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
"${SWIFT[@]}" -O -module-name OTPBox \
  App/*.swift Start/main.swift -o "$APP/Contents/MacOS/OTPBox"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>OTP Box</string>
<key>CFBundleIdentifier</key><string>local.otpbox</string>
<key>CFBundleExecutable</key><string>OTPBox</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --options runtime --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built: $PWD/$APP"
