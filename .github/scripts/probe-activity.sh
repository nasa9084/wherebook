#!/bin/bash
# Run Tests/ActivityProbe on an iPhone with a Dynamic Island while its location moves. Output: build/probe/*.png and the log
set -euo pipefail

BUNDLE_ID=tech.web-apps.wherebook
UDID=$(xcrun simctl list devices available -j | jq -r '
  [.devices | to_entries[] | select(.key | contains("iOS"))]
  | sort_by(.key | capture("iOS-(?<a>[0-9]+)-(?<b>[0-9]+)") | [(.a | tonumber), (.b | tonumber)])
  | [.[].value[] | select(.name | test("^iPhone.* Pro$"))] | last | .udid')
xcrun simctl list devices | grep "$UDID"

destination=(-project Wherebook.xcodeproj -scheme ActivityProbe -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData)
mkdir -p build/probe
xcodebuild build-for-testing "${destination[@]}" 2>&1 | grep -E "error:|warning: .*Activity|BUILD (SUCCEEDED|FAILED)"
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
app=$(find build/DerivedData/Build/Products/Debug-iphonesimulator -maxdepth 1 -name "*.app" ! -name "*Runner*" | head -1)
xcrun simctl install "$UDID" "$app"
xcrun simctl privacy "$UDID" grant location-always "$BUNDLE_ID"
# About 45 km north from Ueno Park at 10 m/s, long enough for the whole run
xcrun simctl location "$UDID" start --speed=10 --interval=1 35.7148,139.7731 36.1200,139.7731

# The first launch on a fresh simulator is slow enough to fail the first test: get it over with
xcrun simctl launch "$UDID" "$BUNDLE_ID" || true
sleep 45
xcrun simctl terminate "$UDID" "$BUNDLE_ID" || true

xcodebuild test-without-building "${destination[@]}" -parallel-testing-enabled NO -collect-test-diagnostics never -retry-tests-on-failure -test-iterations 2 \
  -resultBundlePath build/probe.xcresult 2>&1 | grep -E "Test Case|error|\[probe\]" | tee build/probe/log.txt || true
xcrun simctl spawn "$UDID" log show --last 25m --style compact \
  --predicate 'process == "LocationLogApp" AND (subsystem CONTAINS "CoreLocation" OR subsystem CONTAINS "activitykit")' \
  2>/dev/null | tail -n 3000 > build/probe/system-log.txt || true

xcrun xcresulttool export attachments --path build/probe.xcresult --output-path build/attachments
jq -r '.[].attachments[] | [.exportedFileName, .suggestedHumanReadableName] | @tsv' build/attachments/manifest.json \
  | while IFS=$'\t' read -r file name; do
      # Only this test's own screenshots, not Xcode's attachments (whose names an artifact may not contain)
      base="${name%%_*}"
      if [[ "$base" =~ ^[a-z-]+-[0-9]-[a-z-]+$ ]]; then cp "build/attachments/$file" "build/probe/$base.png"; fi
    done
ls build/probe
