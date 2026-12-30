#!/bin/sh
# Downloads XcodeGen's own binary (pinned by hash) and generates Pulso.xcodeproj
set -e
DIR="${RUNNER_TEMP:-/tmp}"
# Now and then a Mac takes a while to reach GitHub
curl -fsSL --connect-timeout 20 --retry 6 --retry-all-errors -o "$DIR/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip"
echo "$XCODEGEN_SHA256  $DIR/xcodegen.zip" | shasum -a 256 -c
unzip -qo "$DIR/xcodegen.zip" -d "$DIR"
"$DIR/xcodegen/bin/xcodegen" generate
