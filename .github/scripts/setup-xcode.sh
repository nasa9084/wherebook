#!/bin/bash
# Prepare a test job: select the newest Xcode, install XcodeGen, and generate the project.
# Download a pinned XcodeGen version and verify its contents against the expected hash before using it (same version as build.yml)
set -euo pipefail

XCODEGEN_VERSION="2.48.0"
XCODEGEN_SHA256="620c9f0dc10849f94728ab5df52d225ebab8187439dd6fee1925e59e80dff892"

newest=$(ls -d /Applications/Xcode_*.app | sort -V | tail -1)
sudo xcode-select -s "$newest/Contents/Developer"
xcodebuild -version

tmp="${RUNNER_TEMP:-/tmp}"
curl -fsSL -o "$tmp/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip"
echo "$XCODEGEN_SHA256  $tmp/xcodegen.zip" | shasum -a 256 -c -
rm -rf "$tmp/xcodegen"
unzip -q "$tmp/xcodegen.zip" -d "$tmp"
"$tmp/xcodegen/bin/xcodegen" generate
