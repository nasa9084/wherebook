#!/bin/bash
# Take the App Store screenshots on an iPhone simulator with made-up records (Tests/Screenshots).
# Argument: which iPhone, as a regular expression on the simulator's name ("Pro Max$" for the large display,
# "Pro$" for the medium display, the one App Store Connect requires).
# Output: build/screenshots/*.png (named after the attachments, e.g. 01-by-time.png)
set -euo pipefail

DEVICE_PATTERN="${1:?Pass a pattern for the simulator name, such as "Pro Max$"}"
BUNDLE_ID=tech.web-apps.wherebook
# Ueno Park (DemoData.searchCenter)
LOCATION=35.7148,139.7731

# The newest general iOS runtime (not a device-specific one such as "...iOS-27-2-iPhone19-4"), and on it an iPhone matching the pattern
runtimes=$(xcrun simctl list runtimes available -j)
runtime=$(echo "$runtimes" | jq -r '[.runtimes[] | select(.platform == "iOS" and (.identifier | test("iOS-[0-9]+-[0-9]+$")))] | sort_by(.version | split(".") | map(tonumber)) | last | .identifier')
echo "Runtime: $runtime"
UDID=$(xcrun simctl list devices available -j | jq -r --arg rt "$runtime" --arg p "$DEVICE_PATTERN" '.devices[$rt] // [] | map(select(.name | test("^iPhone.* " + $p))) | last | .udid // empty')
if [ -z "$UDID" ]; then
  # Only device types this runtime supports
  devicetype=$(echo "$runtimes" | jq -r --arg rt "$runtime" --arg p "$DEVICE_PATTERN" '.runtimes[] | select(.identifier == $rt) | .supportedDeviceTypes
    | map(select(.name | test("^iPhone.* " + $p))) | last | .identifier // empty')
  echo "Creating a simulator: $devicetype"
  [ -n "$devicetype" ] || { echo "::error::No iPhone matching \"$DEVICE_PATTERN\" for $runtime"; echo "$runtimes" | jq -r '.runtimes[] | select(.identifier == "'"$runtime"'") | .supportedDeviceTypes[].name'; exit 1; }
  UDID=$(xcrun simctl create "Screenshots" "$devicetype" "$runtime")
fi
xcrun simctl list devices | grep "$UDID"

destination=(-project Wherebook.xcodeproj -scheme Screenshots -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData)
mkdir -p build
xcodebuild build-for-testing "${destination[@]}" -resultBundlePath build/screenshots-build.xcresult 2>&1 \
  | grep -E "error:|warning: .*DemoData|BUILD (SUCCEEDED|FAILED)" || true

xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
# A clean status bar (Apple's usual 9:41, full battery and signal)
xcrun simctl status_bar "$UDID" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
xcrun simctl location "$UDID" set "$LOCATION"

# Install the app and grant "Always" location access, so no permission dialog appears
app=$(find build/DerivedData/Build/Products/Debug-iphonesimulator -maxdepth 1 -name "*.app" ! -name "*Runner*" | head -1)
xcrun simctl install "$UDID" "$app"
xcrun simctl privacy "$UDID" grant location-always "$BUNDLE_ID"

xcodebuild test-without-building "${destination[@]}" -resultBundlePath build/screenshots.xcresult 2>&1 \
  | grep -E "Test (Case|Suite)|error|XCTAssert" || true

rm -rf build/attachments build/screenshots
mkdir -p build/screenshots
xcrun xcresulttool export attachments --path build/screenshots.xcresult --output-path build/attachments
# Rename the exported files after the attachment names
jq -r '.[].attachments[] | [.exportedFileName, .suggestedHumanReadableName] | @tsv' build/attachments/manifest.json \
  | while IFS=$'\t' read -r file name; do
      # Only the screenshots this test named (such as "01-by-time"), not Xcode's own attachments
      base="${name%%_*}"
      base="${base%.png}"
      if [[ "$base" =~ ^[0-9][0-9]-[a-z-]+$ ]]; then cp "build/attachments/$file" "build/screenshots/$base.png"; fi
    done
for f in build/screenshots/*.png; do
  echo "$f: $(sips -g pixelWidth -g pixelHeight "$f" | awk '/pixel/ { printf "%s ", $2 }')"
done
[ -n "$(ls build/screenshots)" ] || { echo "::error::No screenshots were taken"; exit 1; }
