# Wherebook

自作の位置情報の記録アプリ（iOS）。位置をバックグラウンドで記録して、時間から・地図から調べる。記録するのは位置の点だけで、滞在（CLVisit）は記録しない。記録は端末の中だけに保存する。

アプリは `LocationLogApp`。

| | Bundle ID |
| --- | --- |
| アプリ | `tech.web-apps.wherebook` |

App Group はない（共有する拡張機能がないため）。

## インストール

TestFlight で配る（App Store に出す準備中。残りは `docs/app-store-readiness.md`）。

1. TestFlight アプリから Wherebook を入れる
2. 位置情報の許可は「常に」を選ぶと、アプリを閉じている間も記録できる（「使用中のみ」でも開いている間は記録できる）

Capsulets（SideStore）の「足あと」から移るときは、Capsulets の足あと → 設定 → バックアップ で書き出し、Wherebook の同じ欄で読み込む（Wherebook が書き出すファイルの名前は `wherebook-<日付>.json`。Capsulets が書き出した名前のファイルも読み込める）。滞在を含む古いバックアップも読み込めるが、滞在の部分は読み込まずに捨てる（点だけ入る）。以前の版が端末に残した滞在の記録は、起動したときに一度だけ消す。

## 裏での記録

位置情報が「常に」のとき、「移動のあらまし」「通った道まで」のどちらでも、大きな位置の変化（`startMonitoringSignificantLocationChanges`）で iOS がアプリを裏で起こす（終了されていても起動し直す）。起動すると `LocationRecorder.start()` が記録を再開する。

## 構成

- `project.yml` — XcodeGen の定義（Actions 上で `Wherebook.xcodeproj` を生成する。プロジェクトファイルはコミットしない）
- `Apps/LocationLogApp/` — アプリの `@main`、`Info.plist`（位置情報の説明・裏での実行）、プライバシーマニフェスト
- `Sources/Wherebook/` — 画面・記録・保存・検索・バックアップ。記録は Application Support の `LocationLog/default.store`、設定はアプリの中の UserDefaults に保存する
- `Tests/` — テスト（`docs/testing.md`）

## CI

- `.github/workflows/build.yml` — PR と main への push で、署名なしの Release ビルドと、アプリの Info.plist の確認。何も配布しない
- `.github/workflows/test.yml` — PR と push では `unit app-launch`、毎晩と手動の `all`（`docs/testing.md`）
- `.github/workflows/testflight.yml` — 手動でだけ動く。main から署名して TestFlight へ送る（Environment `testflight` の秘密の値を使う）。ビルド番号は実行番号＋100

## 履歴

このリポジトリは [nasa9084/capsulets](https://github.com/nasa9084/capsulets) の `aad80714bd8cc67e672a45653e5f517cd4df32e7` から、足あとに関わるファイルの履歴ごと `git filter-repo` で分けたもの。
分ける前のコミットのメッセージにある PR の番号は `nasa9084/capsulets#<番号>` に書き換えてある（capsulets の PR を指す）。
