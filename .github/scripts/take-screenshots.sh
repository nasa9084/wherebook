#!/bin/bash
# Take the App Store screenshots on an iPhone simulator with made-up records (Tests/Screenshots).
# Argument: which iPhone, as a regular expression on the simulator's name ("Pro Max$" for the large display,
# "Pro$" for the medium display, the one App Store Connect requires, "Duo$" for iPhone Duo).
# Second argument: the language of the app in the screenshots, ja (default) or en.
# Output: build/screenshots/*.png (named after the attachments, e.g. 01-by-time.png)
set -euo pipefail

DEVICE_PATTERN="${1:?Pass a pattern for the simulator name, such as "Pro Max$"}"
# Passed to the test as SCREENSHOT_LANGUAGE (xcodebuild hands TEST_RUNNER_-prefixed variables to the test runner)
export TEST_RUNNER_SCREENSHOT_LANGUAGE="${2:-ja}"
BUNDLE_ID=tech.web-apps.wherebook
# Ueno Park (DemoData.searchCenter)
LOCATION=35.7148,139.7731

# The newest iOS runtime on which an iPhone matching the pattern exists or can be created. General runtimes
# (such as "...iOS-27-2") come first; a device-specific one (such as "...iOS-27-2-iPhone19-4") is used only when
# no general runtime supports the device (as for iPhone Duo)
runtimes=$(xcrun simctl list runtimes available -j)
devices=$(xcrun simctl list devices available -j)
candidates=$(echo "$runtimes" | jq -r '[.runtimes[] | select(.platform == "iOS")]
  | sort_by([(.identifier | test("iOS-[0-9]+-[0-9]+$") | not), (.version | split(".") | map(-tonumber))]) | .[].identifier')
UDID=""
for runtime in $candidates; do
  UDID=$(echo "$devices" | jq -r --arg rt "$runtime" --arg p "$DEVICE_PATTERN" '.devices[$rt] // [] | map(select(.name | test("^iPhone.* " + $p))) | last | .udid // empty')
  if [ -n "$UDID" ]; then echo "Runtime: $runtime (existing simulator)"; break; fi
  devicetype=$(echo "$runtimes" | jq -r --arg rt "$runtime" --arg p "$DEVICE_PATTERN" '.runtimes[] | select(.identifier == $rt) | .supportedDeviceTypes
    | map(select(.name | test("^iPhone.* " + $p))) | last | .identifier // empty')
  if [ -n "$devicetype" ]; then
    echo "Runtime: $runtime, creating a simulator: $devicetype"
    UDID=$(xcrun simctl create "Screenshots" "$devicetype" "$runtime")
    break
  fi
done
[ -n "$UDID" ] || {
  echo "::error::No iPhone matching \"$DEVICE_PATTERN\" on any runtime"
  echo "$runtimes" | jq -r '.runtimes[] | select(.platform == "iOS") | .identifier + ": " + ([.supportedDeviceTypes[].name] | join(", "))'
  exit 1
}
xcrun simctl list devices | grep "$UDID"

destination=(-project Wherebook.xcodeproj -scheme Screenshots -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData)
mkdir -p build
xcodebuild build-for-testing "${destination[@]}" -resultBundlePath build/screenshots-build.xcresult 2>&1 \
  | grep -E "error:|warning: .*DemoData|BUILD (SUCCEEDED|FAILED)" || true

"$(dirname "$0")/turn-off-simulator-services.sh" "$UDID"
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

# The simulator sometimes fails to launch the app ("did not return a process handle"); run the test again once then
xcodebuild test-without-building "${destination[@]}" -retry-tests-on-failure -test-iterations 2 -collect-test-diagnostics never \
  -resultBundlePath build/screenshots.xcresult 2>&1 \
  | grep -E "Test (Case|Suite)|error|XCTAssert|^\[screen\]" || true

# Crash reports of the app during the test, if any (the simulator's apps report to the Mac's DiagnosticReports)
for report in $(find ~/Library/Logs/DiagnosticReports -name 'LocationLogApp*' -newer build/screenshots-build.xcresult 2>/dev/null); do
  echo "::group::Crash report: $report"
  python3 - "$report" <<'PY' || head -c 6000 "$report"
import json, sys
text = open(sys.argv[1]).read()
header, _, body = text.partition("\n")
report = json.loads(body)
print(json.dumps(report.get("exception"), indent=1), report.get("termination"), sep="\n")
for thread in report.get("threads", []):
    if thread.get("triggered"):
        images = report.get("usedImages", [])
        for frame in thread.get("frames", [])[:25]:
            image = images[frame.get("imageIndex", 0)].get("name", "?") if images else "?"
            print(image, frame.get("symbol", "?"), frame.get("sourceFile", ""), frame.get("sourceLine", ""))
PY
  echo "::endgroup::"
done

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
count=$(ls build/screenshots | wc -l | tr -d ' ')
[ "$count" -eq 5 ] || { echo "::error::$count of 5 screenshots were taken (see the test log above)"; exit 1; }
