#!/bin/bash
# 指定したスキームのテストを、iPhone のシミュレータで動かす
set -euo pipefail
SCHEME="$1"

newest=$(ls -d /Applications/Xcode_*.app | sort -V | tail -1)
sudo xcode-select -s "$newest/Contents/Developer"
xcodebuild -version

brew install xcodegen
xcodegen generate

# 入っている中でいちばん新しい iOS の、最初の iPhone を使う
UDID=$(xcrun simctl list devices available -j | jq -r '
  [.devices | to_entries[] | select(.key | contains("iOS")) ]
  | sort_by(.key | capture("iOS-(?<a>[0-9]+)-(?<b>[0-9]+)") | [(.a | tonumber), (.b | tonumber)])
  | last | .value | map(select(.name | startswith("iPhone"))) | first | .udid')
echo "Simulator: $UDID"
xcrun simctl list devices available | grep "$UDID"

set -o pipefail
xcodebuild test \
  -project Capsulets.xcodeproj \
  -scheme "$SCHEME" \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build/DerivedData \
  -resultBundlePath "build/$SCHEME.xcresult" \
  2>&1 | grep -vE "^\s*(Compile|SwiftCompile|SwiftDriver|Ld |CodeSign|ProcessInfoPlist|Copy|CpResource|builtin-|cd |export |/Applications/Xcode|SwiftEmitModule|SwiftMergeGeneratedHeaders|ExtractAppIntentsMetadata|write-file|mkdir|Touch|RegisterExecutionPolicyException|Validate|GenerateAssetSymbols|ScanDependencies|ClangStatCache|SwiftExplicitDependency|ProcessProductPackaging|EmitSwiftModule|CreateBuildDirectory|GenerateDSYMFile|Linking|Signing)" 
