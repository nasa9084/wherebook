#!/bin/bash
# テストを iPhone のシミュレータで動かす。引数はスイートの名前（複数可）:
#   unit        ロジックのテスト（KeyboardUnitTests, AppUnitTests）
#   smoke       UI テストのうち、PR のたびに動かす少数（KeyboardSmokeUITests, AppSmokeUITests）
#   keyboard-ui キーボードの UI テストすべて
#   app-ui      アプリ本体の画面の UI テストすべて
#   ui          keyboard-ui と app-ui
#   all         unit と ui
# ビルドは最初に 1 回だけ行い（build-for-testing）、スイートごとに test-without-building で動かす。
# どれかのスイートが失敗しても残りは動かし、最後に失敗として終わる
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
# シミュレータの起動には数分かかるので、ビルドの間に済ませておく
start=$SECONDS
xcrun simctl boot "$UDID" >/dev/null 2>&1 &

# xcodebuild の細かい出力（コンパイルのコマンドなど）は省く
quiet() {
  grep -vE "^\s*(Compile|SwiftCompile|SwiftDriver|Ld |CodeSign|ProcessInfoPlist|Copy|CpResource|builtin-|cd |export |/Applications/Xcode|SwiftEmitModule|SwiftMergeGeneratedHeaders|ExtractAppIntentsMetadata|write-file|mkdir|Touch|RegisterExecutionPolicyException|Validate|GenerateAssetSymbols|ScanDependencies|ClangStatCache|SwiftExplicitDependency|ProcessProductPackaging|EmitSwiftModule|CreateBuildDirectory|GenerateDSYMFile|Linking|Signing)" || true
}

common=(-project Capsulets.xcodeproj -scheme Tests -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath build/DerivedData)

mkdir -p build
t=$SECONDS
xcodebuild build-for-testing "${common[@]}" -resultBundlePath build/build.xcresult 2>&1 | quiet
summary "- ビルド: $((SECONDS - t)) 秒"

t=$SECONDS
xcrun simctl bootstatus "$UDID" -b >/dev/null
summary "- シミュレータの起動を待った時間: $((SECONDS - t)) 秒（起動の開始から $((SECONDS - start)) 秒）"

failed=()
for suite in "${suites[@]}"; do
  t=$SECONDS
  # shellcheck disable=SC2046
  if xcodebuild test-without-building "${common[@]}" $(only_testing "$suite") \
      -parallel-testing-enabled NO \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 180 \
      -resultBundlePath "build/$suite.xcresult" 2>&1 | quiet; then
    summary "- $suite: 成功（$((SECONDS - t)) 秒）"
  else
    summary "- $suite: **失敗**（$((SECONDS - t)) 秒）"
    failed+=("$suite")
  fi
done

if [ ${#failed[@]} -gt 0 ]; then
  echo "失敗したスイート: ${failed[*]}" >&2
  exit 1
fi
