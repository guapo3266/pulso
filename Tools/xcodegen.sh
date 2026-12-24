#!/bin/sh
# Downloads XcodeGen's own binary (pinned by hash) and generates Pulso.xcodeproj
set -e
DIR="${RUNNER_TEMP:-/tmp}"
curl -fsSL -o "$DIR/xcodegen.zip" "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip"
echo "$XCODEGEN_SHA256  $DIR/xcodegen.zip" | shasum -a 256 -c
unzip -qo "$DIR/xcodegen.zip" -d "$DIR"
"$DIR/xcodegen/bin/xcodegen" generate
