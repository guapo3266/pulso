#!/bin/sh
# Selects Xcode 26 when it is not the runner's default
set -e
if ! xcodebuild -version | grep -q "Xcode 26"; then
  XCODE=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -n 1 || true)
  if [ -n "$XCODE" ]; then sudo xcode-select -s "$XCODE/Contents/Developer"; fi
fi
xcodebuild -version
swift --version
