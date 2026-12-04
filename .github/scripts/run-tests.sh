#!/bin/bash
# Run the tests on an iPhone simulator. Arguments are suite names (one or more):
#   unit        logic tests (KeyboardUnitTests, AppUnitTests)
#   smoke       the few UI tests that run on every PR (KeyboardSmokeUITests, AppSmokeUITests)
#   keyboard-ui all keyboard UI tests
#   app-ui      all UI tests for the app's screens
#   ui          keyboard-ui and app-ui
#   standalone-ui launch checks for the split-out apps (CapsuletsLite, location log, keyboard). Built with a separate scheme, StandaloneTests
#   extension-e2e-touch / extension-e2e-flick / extension-e2e-dictionary  only the tappable part of extension-e2e / the flick test up to the neighboring key / the user dictionary test
#   extension-e2e uses the real keyboard extension in a Capsulets text field (scheme ExtensionE2E). Enable the keyboard in the simulator settings before running
#   all         unit, ui, standalone-ui and extension-e2e
# Build once up front (build-for-testing), then run the chosen suites together with test-without-building
set -euo pipefail

suites=()
for name in "$@"; do
  case "$name" in
    ui) suites+=(keyboard-ui app-ui) ;;
    all) suites+=(unit keyboard-ui app-ui standalone-ui extension-e2e) ;;
    unit | smoke | keyboard-ui | app-ui | standalone-ui | extension-e2e | extension-e2e-touch | extension-e2e-flick | extension-e2e-dictionary) suites+=("$name") ;;
    *) echo "知らないスイート: $name" >&2; exit 2 ;;
  esac
done
[ ${#suites[@]} -gt 0 ] || { echo "スイートを指定してください" >&2; exit 2; }

only_testing() {
  case "$1" in
    unit) echo "-only-testing:KeyboardUnitTests -only-testing:AppUnitTests" ;;
    smoke) echo "-only-testing:KeyboardUITests/KeyboardSmokeUITests -only-testing:KeyboardUITests/CandidateHitAreaSmokeUITests -only-testing:AppUITests/AppSmokeUITests" ;;
    keyboard-ui) echo "-only-testing:KeyboardUITests" ;;
    app-ui) echo "-only-testing:AppUITests" ;;
    standalone-ui) echo "-only-testing:CapsuletsLiteUITests -only-testing:LocationLogAppUITests" ;;
    keyboard-app) echo "-only-testing:KeyboardAppUITests" ;;
    extension-e2e) echo "-only-testing:KeyboardExtensionE2ETests" ;;
    extension-e2e-touch) echo "-only-testing:KeyboardExtensionE2ETests/KeyboardExtensionE2ETests" ;;
    extension-e2e-flick) echo "-only-testing:KeyboardExtensionE2ETests/KeyboardExtensionFlickE2ETests" ;;
    extension-e2e-dictionary) echo "-only-testing:KeyboardExtensionE2ETests/KeyboardExtensionUserDictionaryE2ETests" ;;
    class:*) echo "-only-testing:${1#class:}" ;;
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

destination=(-project Capsulets.xcodeproj -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData)
common=(-scheme Tests "${destination[@]}")
standalone=(-scheme StandaloneTests "${destination[@]}")
keyboard_app=(-scheme KeyboardAppTests "${destination[@]}")
extension_e2e=(-scheme ExtensionE2E "${destination[@]}")
wants_standalone=false
wants_e2e=false
for suite in "${suites[@]}"; do
  if [ "$suite" = standalone-ui ]; then wants_standalone=true; fi
  case "$suite" in extension-e2e*) wants_e2e=true ;; esac
done

mkdir -p build
summary "### 所要時間（スイート: ${suites[*]}）"
t=$SECONDS
xcodebuild build-for-testing "${common[@]}" -resultBundlePath build/build.xcresult 2>&1 | quiet
summary "- ビルド: $((SECONDS - t)) 秒"
if [ "$wants_standalone" = true ]; then
  # Same derivedDataPath, so the conversion engine and the rest are reused from the build above
  t=$SECONDS
  xcodebuild build-for-testing "${standalone[@]}" -resultBundlePath build/build-standalone.xcresult 2>&1 | quiet
  summary "- 分けたアプリ（CapsuletsLite・足あと）のビルド: $((SECONDS - t)) 秒"
  t=$SECONDS
  xcodebuild build-for-testing "${keyboard_app[@]}" -resultBundlePath build/build-keyboard-app.xcresult 2>&1 | quiet
  summary "- キーボードのアプリのビルド: $((SECONDS - t)) 秒"
fi

if [ "$wants_e2e" = true ]; then
  t=$SECONDS
  xcodebuild build-for-testing "${extension_e2e[@]}" -resultBundlePath build/build-e2e.xcresult 2>&1 | quiet
  summary "- Capsulets（キーボード拡張機能入り）のビルド: $((SECONDS - t)) 秒"
fi

# Boot the simulator after the build finishes. The first boot uses up the machine for a few minutes,
# and booting during the build stretched it from 2 to 18 minutes (the total wait is the same either way)
t=$SECONDS
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
summary "- シミュレータの起動: $((SECONDS - t)) 秒"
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
  if [ "$name" = ui-standalone-ui ]; then scheme=("${standalone[@]}"); fi
  if [ "$name" = ui-keyboard-app ]; then scheme=("${keyboard_app[@]}"); fi
  case "$name" in ui-extension-e2e*) scheme=("${extension_e2e[@]}") ;; esac
  xcodebuild test-without-building "${scheme[@]}" "${only[@]}" ${retry[@]+"${retry[@]}"} \
    -parallel-testing-enabled NO \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
    -resultBundlePath "build/$name.xcresult" 2>&1 | quiet | tee "build/$name.log" || result=$?
  if [ "$result" -eq 0 ]; then
    summary "- ${name}（$*）: 成功、$((SECONDS - t)) 秒 （アプリの準備を含む）"
  else
    summary "- ${name}（$*）: **失敗**、$((SECONDS - t)) 秒 （アプリの準備を含む）"
  fi
  # Per-bundle test counts and times (the time the tests themselves took).
  # They can be mixed into the same line as app logs, so also search from the middle of a line
  grep -oE "Test Suite '[A-Za-z]+\.xctest' (passed|failed)|Executed [0-9]+ tests?, with [^)]*\) in [0-9.]+ \([0-9.]+\) seconds" \
    "build/$name.log" \
    | awk -F"'" '/^Test Suite/ { bundle = $2; next } bundle != "" { print "  - " bundle ": " $0; bundle = "" }' \
    | while read -r line; do summary "  $line"; done
  return "$result"
}

# Install Capsulets and enable its keyboard extension in the simulator settings (without driving the Settings app).
# Read the extension ID from the built product (no need to fix it when project.yml changes)
enable_extension_keyboard() {
  local app_path
  app_path=$(ls -d build/DerivedData/Build/Products/Debug-iphonesimulator/Capsulets.app)
  local appex
  appex=$(ls -d "$app_path"/PlugIns/*.appex | head -1)
  local extension_id
  extension_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$appex/Info.plist")
  summary "- キーボード拡張機能: $extension_id"
  xcrun simctl install "$UDID" "$app_path"
  # The keyboard settings in the global domain from before writing (to check under which names they are installed)
  xcrun simctl spawn "$UDID" defaults read -g 2>/dev/null | grep -iE "keyboard|AppleLanguages|AppleLocale" | head -20 || true
  # Limit the available keyboards to the Capsulets keyboard (and emoji) so it always appears when a field is selected.
  # Where a write takes effect differs by iOS version, so write to both the Settings app's domain and the global domain (-g)
  for domain in com.apple.Preferences -g; do
    xcrun simctl spawn "$UDID" defaults write $domain AppleKeyboards -array "$extension_id" "emoji@sw=Emoji"
    xcrun simctl spawn "$UDID" defaults write $domain AppleKeyboardsExpanded -bool YES
    xcrun simctl spawn "$UDID" defaults write $domain KeyboardsCurrentAndNext -array "$extension_id" "emoji@sw=Emoji"
    xcrun simctl spawn "$UDID" defaults write $domain KeyboardLastUsed -string "$extension_id"
  done
  xcrun simctl spawn "$UDID" defaults write com.apple.Preferences DidShowContinuousPathIntroduction -bool YES
  xcrun simctl spawn "$UDID" defaults read com.apple.Preferences AppleKeyboards || true
  xcrun simctl spawn "$UDID" defaults read com.apple.Preferences 2>/dev/null | grep -iE "keyboard" | head -20 || true
  # Restart the simulator to make it reload the settings
  xcrun simctl shutdown "$UDID"
  xcrun simctl boot "$UDID"
  xcrun simctl bootstatus "$UDID" -b >/dev/null
}

# After an extension E2E suite: what the keyboard extension logged and how its processes ended
# (XCTest reports any end of the extension, including exit(0), as "Critical process ... crashed")
dump_extension_diagnostics() {
  local since="${E2E_LOG_SINCE:-2h}"
  echo "::group::キーボード拡張機能のログ（$1）"
  xcrun simctl spawn "$UDID" log show --last "$since" --style compact \
    --predicate 'eventMessage CONTAINS "KeyboardLog " OR (eventMessage CONTAINS[c] "CapsuletsKeyboard" AND (eventMessage CONTAINS[c] "exit" OR eventMessage CONTAINS[c] "terminat" OR eventMessage CONTAINS[c] "crash" OR eventMessage CONTAINS[c] "jetsam" OR eventMessage CONTAINS[c] "kill"))' \
    2>/dev/null | grep -E "KeyboardLog |CapsuletsKeyboard" | tail -1500 || true
  echo "::endgroup::"
  echo "::group::キーボード拡張機能のクラッシュレポート（$1）"
  local report
  for report in $(ls -t ~/Library/Logs/DiagnosticReports/CapsuletsKeyboard* 2>/dev/null | head -5); do
    echo "== $report"
    head -c 20000 "$report"
    echo
  done
  echo "::endgroup::"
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
  xcrun simctl terminate "$UDID" com.nasa9084.capsulets.KeyboardTestHost >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" com.nasa9084.capsulets.AppTestHost >/dev/null 2>&1 || true
  case "$suite" in extension-e2e*) enable_extension_keyboard || status=1 ;; esac
  case "$suite" in
    keyboard-ui | app-ui)
      # Run each test class in its own xcodebuild. If the simulator hangs and a test times out,
      # xcodebuild ends without running the rest of that run (and does not retry), so keep the scope small.
      # Rerun only the failed classes once. A real failure fails both times
      target=$([ "$suite" = keyboard-ui ] && echo KeyboardUITests || echo AppUITests)
      for class in $(grep -hoE "^final class [A-Za-z]+UITests" "Tests/$target"/*.swift | awk '{print $3}' | sort); do
        if ! run_group "ui-$class" "class:$target/$class"; then
          summary "  - $class をもう 1 回動かす"
          xcrun simctl terminate "$UDID" com.nasa9084.capsulets.KeyboardTestHost >/dev/null 2>&1 || true
          xcrun simctl terminate "$UDID" com.nasa9084.capsulets.AppTestHost >/dev/null 2>&1 || true
          run_group "ui-$class-again" "class:$target/$class" || status=1
        fi
      done
      ;;
    *) run_group "ui-$suite" "$suite" || status=1 ;;
  esac
  case "$suite" in extension-e2e*) dump_extension_diagnostics "$suite" ;; esac
  if [ "$suite" = standalone-ui ]; then
    run_group ui-keyboard-app keyboard-app || status=1
  fi
done
exit $status
