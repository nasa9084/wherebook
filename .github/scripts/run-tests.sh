#!/bin/bash
# テストを iPhone のシミュレータで動かす。引数はスイートの名前（複数可）:
#   unit        ロジックのテスト（KeyboardUnitTests, AppUnitTests）
#   smoke       UI テストのうち、PR のたびに動かす少数（KeyboardSmokeUITests, AppSmokeUITests）
#   keyboard-ui キーボードの UI テストすべて
#   app-ui      アプリ本体の画面の UI テストすべて
#   ui          keyboard-ui と app-ui
#   standalone-ui 分けたアプリ（CapsuletsLite・足あと・キーボード）の起動の確かめ。別のスキーム StandaloneTests でビルドする
#   extension-e2e-touch / extension-e2e-flick / extension-e2e-dictionary  extension-e2e のうち、押せる範囲のテスト / 隣のキーまでのフリックのテスト / ユーザー辞書のテストだけ
#   extension-e2e 本物のキーボード拡張機能を Capsulets の欄で使う（スキーム ExtensionE2E）。シミュレータの設定でキーボードを有効にしてから動かす
#   all         unit と ui と standalone-ui と extension-e2e
# ビルドは最初に 1 回だけ行い（build-for-testing）、選んだスイートをまとめて test-without-building で動かす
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

# 入っている中でいちばん新しい iOS の、最初の iPhone を使う
UDID=$(xcrun simctl list devices available -j | jq -r '
  [.devices | to_entries[] | select(.key | contains("iOS")) ]
  | sort_by(.key | capture("iOS-(?<a>[0-9]+)-(?<b>[0-9]+)") | [(.a | tonumber), (.b | tonumber)])
  | last | .value | map(select(.name | startswith("iPhone"))) | first | .udid')
xcrun simctl list devices available | grep "$UDID"
xcrun simctl list runtimes

# xcodebuild の細かい出力（コンパイルのコマンドなど）は省く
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
  # 同じ derivedDataPath なので、変換エンジンなどは上のビルドの分をそのまま使う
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

# シミュレータはビルドが終わってから起動する。初回の起動はマシンを数分使い切るので、
# ビルドと同時に起動すると、ビルドが 2 分から 18 分に延びた（どちらにしても待つ時間は変わらない）
t=$SECONDS
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
summary "- シミュレータの起動: $((SECONDS - t)) 秒"
# ユニットテストと UI テストは別々の xcodebuild で動かす。続けて 1 回で動かすと、ユニットテストを載せていた
# テスト用アプリがまだ終わりきっていないうちに UI テストが同じアプリを起動しようとして、最初の起動に失敗することがあった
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
  # UI テストは、シミュレータがまれにアプリを起動できない（does not have a process ID）ことがあるので、
  # 失敗したテストだけもう 1 回動かす。本当の失敗は 2 回とも失敗するので、見逃さない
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
  # テストのバンドルごとの件数と時間（テストそのものにかかった時間）。
  # アプリのログと同じ行に混ざって出ることがあるので、行の途中からも探す
  grep -oE "Test Suite '[A-Za-z]+\.xctest' (passed|failed)|Executed [0-9]+ tests?, with [^)]*\) in [0-9.]+ \([0-9.]+\) seconds" \
    "build/$name.log" \
    | awk -F"'" '/^Test Suite/ { bundle = $2; next } bundle != "" { print "  - " bundle ": " $0; bundle = "" }' \
    | while read -r line; do summary "  $line"; done
  return "$result"
}

# Capsulets を入れて、そのキーボード拡張機能をシミュレータの設定で有効にする（設定アプリを操作しない）。
# 拡張機能の ID は、ビルドしたものから読む（project.yml で変わっても直さなくてよい）
enable_extension_keyboard() {
  local app_path
  app_path=$(ls -d build/DerivedData/Build/Products/Debug-iphonesimulator/Capsulets.app)
  local appex
  appex=$(ls -d "$app_path"/PlugIns/*.appex | head -1)
  local extension_id
  extension_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$appex/Info.plist")
  summary "- キーボード拡張機能: $extension_id"
  xcrun simctl install "$UDID" "$app_path"
  # 書く前の全体の領域にあったキーボードの設定（どの名前で入っているかを確かめるため）
  xcrun simctl spawn "$UDID" defaults read -g 2>/dev/null | grep -iE "keyboard|AppleLanguages|AppleLocale" | head -20 || true
  # 使えるキーボードを Capsulets のキーボード（と絵文字）だけにして、欄を選んだときに必ずそれが出るようにする。
  # どこに書けば効くかが iOS の版で違うので、設定アプリの領域と全体の領域（-g）の両方に書く
  for domain in com.apple.Preferences -g; do
    xcrun simctl spawn "$UDID" defaults write $domain AppleKeyboards -array "$extension_id" "emoji@sw=Emoji"
    xcrun simctl spawn "$UDID" defaults write $domain AppleKeyboardsExpanded -bool YES
    xcrun simctl spawn "$UDID" defaults write $domain KeyboardsCurrentAndNext -array "$extension_id" "emoji@sw=Emoji"
    xcrun simctl spawn "$UDID" defaults write $domain KeyboardLastUsed -string "$extension_id"
  done
  xcrun simctl spawn "$UDID" defaults write com.apple.Preferences DidShowContinuousPathIntroduction -bool YES
  xcrun simctl spawn "$UDID" defaults read com.apple.Preferences AppleKeyboards || true
  xcrun simctl spawn "$UDID" defaults read com.apple.Preferences 2>/dev/null | grep -iE "keyboard" | head -20 || true
  # 設定を読み直させるため、シミュレータを起動し直す
  xcrun simctl shutdown "$UDID"
  xcrun simctl boot "$UDID"
  xcrun simctl bootstatus "$UDID" -b >/dev/null
}

unit=()
ui=()
for suite in "${suites[@]}"; do
  if [ "$suite" = unit ]; then unit+=("$suite"); else ui+=("$suite"); fi
done
status=0
if [ ${#unit[@]} -gt 0 ]; then run_group unit-tests "${unit[@]}" || status=1; fi
# UI テストはスイートごとに別の xcodebuild で動かす（1 つのスイートでシミュレータの調子が悪くなっても、次に持ち越さない）
for suite in ${ui[@]+"${ui[@]}"}; do
  # 前のスイートのアプリを終わらせておく
  xcrun simctl terminate "$UDID" com.nasa9084.capsulets.KeyboardTestHost >/dev/null 2>&1 || true
  xcrun simctl terminate "$UDID" com.nasa9084.capsulets.AppTestHost >/dev/null 2>&1 || true
  case "$suite" in extension-e2e*) enable_extension_keyboard || status=1 ;; esac
  case "$suite" in
    keyboard-ui | app-ui)
      # テストのクラスごとに別の xcodebuild で動かす。シミュレータが固まってテストが時間切れになると、
      # xcodebuild はその回の残りのテストを動かさずに終わる（再試行もされない）ので、範囲を小さくしておく。
      # 失敗したクラスだけ、もう 1 回動かす。本当の失敗は 2 回とも失敗する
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
  if [ "$suite" = standalone-ui ]; then
    run_group ui-keyboard-app keyboard-app || status=1
  fi
done
exit $status
