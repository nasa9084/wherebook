#!/bin/bash
# テストを iPhone のシミュレータで動かす。引数はスイートの名前（複数可）:
#   unit        ロジックのテスト（KeyboardUnitTests, AppUnitTests）
#   smoke       UI テストのうち、PR のたびに動かす少数（KeyboardSmokeUITests, AppSmokeUITests）
#   keyboard-ui キーボードの UI テストすべて
#   app-ui      アプリ本体の画面の UI テストすべて
#   ui          keyboard-ui と app-ui
#   all         unit と ui
# ビルドは最初に 1 回だけ行い（build-for-testing）、選んだスイートをまとめて test-without-building で動かす
set -euo pipefail

suites=()
for name in "$@"; do
  case "$name" in
    ui) suites+=(keyboard-ui app-ui) ;;
    all) suites+=(unit keyboard-ui app-ui) ;;
    unit | smoke | keyboard-ui | app-ui) suites+=("$name") ;;
    *) echo "知らないスイート: $name" >&2; exit 2 ;;
  esac
done
[ ${#suites[@]} -gt 0 ] || { echo "スイートを指定してください" >&2; exit 2; }

only_testing() {
  case "$1" in
    unit) echo "-only-testing:KeyboardUnitTests -only-testing:AppUnitTests" ;;
    smoke) echo "-only-testing:KeyboardUITests/KeyboardSmokeUITests -only-testing:AppUITests/AppSmokeUITests" ;;
    keyboard-ui) echo "-only-testing:KeyboardUITests" ;;
    app-ui) echo "-only-testing:AppUITests" ;;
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

common=(-project Capsulets.xcodeproj -scheme Tests -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData)

mkdir -p build
summary "### 所要時間（スイート: ${suites[*]}）"
t=$SECONDS
xcodebuild build-for-testing "${common[@]}" -resultBundlePath build/build.xcresult 2>&1 | quiet
summary "- ビルド: $((SECONDS - t)) 秒"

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
  xcodebuild test-without-building "${common[@]}" "${only[@]}" ${retry[@]+"${retry[@]}"} \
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
  run_group "ui-$suite" "$suite" || status=1
done
exit $status
