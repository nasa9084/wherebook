#!/bin/bash
# Run the tests on an iPhone simulator. Arguments are suite names (one or more):
#   unit        logic tests (AppUnitTests)
#   app-launch  launch check of Wherebook itself (LocationLogAppUITests). Built with a separate scheme, AppLaunchTests
#   all         unit and app-launch
# Build once up front (build-for-testing), then run the chosen suites together with test-without-building
set -euo pipefail

suites=()
for name in "$@"; do
  case "$name" in
    all) suites+=(unit app-launch) ;;
    unit | app-launch) suites+=("$name") ;;
    *) echo "Unknown suite: $name" >&2; exit 2 ;;
  esac
done
[ ${#suites[@]} -gt 0 ] || { echo "Specify at least one suite" >&2; exit 2; }

only_testing() {
  case "$1" in
    unit) echo "-only-testing:AppUnitTests" ;;
    app-launch) echo "-only-testing:LocationLogAppUITests" ;;
  esac
}

summary() {
  echo "$1"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$1" >> "$GITHUB_STEP_SUMMARY"; fi
}

# Use the first iPhone of the newest installed iOS
UDID=$(xcrun simctl list devices available -j | jq -r '
  [.devices | to_entries[] | select(.key | contains("iOS")) ]
  | sort_by(.key | capture("iOS-(?<a>[0-9]+)-(?<b>[0-9]+)") | [(.a | tonumber), (.b | tonumber)])
  | last | .value | map(select(.name | startswith("iPhone"))) | first | .udid')
xcrun simctl list devices available | grep "$UDID"
xcrun simctl list runtimes

# Omit xcodebuild's verbose output (compile commands and so on)
quiet() {
  grep --line-buffered -vE "^\s*(Compile|SwiftCompile|SwiftDriver|Ld |CodeSign|ProcessInfoPlist|Copy|CpResource|builtin-|cd |export |/Applications/Xcode|SwiftEmitModule|SwiftMergeGeneratedHeaders|ExtractAppIntentsMetadata|write-file|mkdir|Touch|RegisterExecutionPolicyException|Validate|GenerateAssetSymbols|ScanDependencies|ClangStatCache|SwiftExplicitDependency|ProcessProductPackaging|EmitSwiftModule|CreateBuildDirectory|GenerateDSYMFile|Linking|Signing)" || true
}

destination=(-project Wherebook.xcodeproj -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData)
common=(-scheme Tests "${destination[@]}")
app_launch=(-scheme AppLaunchTests "${destination[@]}")
wants_app_launch=false
for suite in "${suites[@]}"; do
  if [ "$suite" = app-launch ]; then wants_app_launch=true; fi
done

mkdir -p build
summary "### Durations (suites: ${suites[*]})"
t=$SECONDS
xcodebuild build-for-testing "${common[@]}" -resultBundlePath build/build.xcresult 2>&1 | quiet
summary "- Build: $((SECONDS - t)) s"
if [ "$wants_app_launch" = true ]; then
  # Same derivedDataPath, so what was built above is reused
  t=$SECONDS
  xcodebuild build-for-testing "${app_launch[@]}" -resultBundlePath build/build-app-launch.xcresult 2>&1 | quiet
  summary "- Wherebook app build: $((SECONDS - t)) s"
fi

# Boot the simulator after the build finishes. The first boot uses up the machine for a few minutes,
# and booting during the build stretched it from 2 to 18 minutes (the total wait is the same either way)
t=$SECONDS
.github/scripts/turn-off-simulator-services.sh "$UDID"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
summary "- Simulator boot: $((SECONDS - t)) s"
# Run unit tests and UI tests in separate xcodebuild invocations. Running them back to back in one go sometimes failed the first launch:
# the UI test tried to launch the same app while the test app that hosted the unit tests had not fully exited yet
run_group() {
  local name="$1"
  shift
  local only=()
  for suite in "$@"; do
    # shellcheck disable=SC2207
    only+=($(only_testing "$suite"))
  done
  local t=$SECONDS
  local result=0
  local retry=()
  # The simulator occasionally fails to launch the app in UI tests (does not have a process ID),
  # so rerun only the failed tests once. A real failure fails both times, so it is not missed
  if [ "${name#ui-}" != "$name" ]; then retry=(-retry-tests-on-failure -test-iterations 2); fi
  local scheme=("${common[@]}")
  if [ "$name" = ui-app-launch ]; then scheme=("${app_launch[@]}"); fi
  xcodebuild test-without-building "${scheme[@]}" "${only[@]}" ${retry[@]+"${retry[@]}"} \
    -parallel-testing-enabled NO \
    -collect-test-diagnostics never \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
    -resultBundlePath "build/$name.xcresult" 2>&1 | quiet | tee "build/$name.log" || result=$?
  if [ "$result" -eq 0 ]; then
    summary "- ${name} ($*): passed, $((SECONDS - t)) s (including app setup)"
  else
    summary "- ${name} ($*): **failed**, $((SECONDS - t)) s (including app setup)"
  fi
  # Per-bundle test counts and times (the time the tests themselves took).
  # They can be mixed into the same line as app logs, so also search from the middle of a line
  grep -oE "Test Suite '[A-Za-z]+\.xctest' (passed|failed)|Executed [0-9]+ tests?, with [^)]*\) in [0-9.]+ \([0-9.]+\) seconds" \
    "build/$name.log" \
    | awk -F"'" '/^Test Suite/ { bundle = $2; next } bundle != "" { print "  - " bundle ": " $0; bundle = "" }' \
    | while read -r line; do summary "  $line"; done
  return "$result"
}

unit=()
ui=()
for suite in "${suites[@]}"; do
  if [ "$suite" = unit ]; then unit+=("$suite"); else ui+=("$suite"); fi
done
status=0
if [ ${#unit[@]} -gt 0 ]; then run_group unit-tests "${unit[@]}" || status=1; fi
# Run each UI test suite in its own xcodebuild (so a simulator problem in one suite does not carry over to the next)
for suite in ${ui[@]+"${ui[@]}"}; do
  # Terminate the app from the previous suite
  xcrun simctl terminate "$UDID" tech.web-apps.wherebook.tests.AppTestHost >/dev/null 2>&1 || true
  run_group "ui-$suite" "$suite" || status=1
done
exit $status
