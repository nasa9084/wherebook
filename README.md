# Capsulets

自分用の小さなアプリ（capsulet）をひとつにまとめたiOSアプリ。画面下部のタブで capsulet を切り替える。

| capsulet | 内容 |
| --- | --- |
| ごはんくじ | 食事の候補を複数選んで、ボタンを押すとその中から1つ選ばれる |
| 足あと | 位置をバックグラウンドで記録して、時間から・地図から調べる。記録は端末の中だけに保存 |
| キーボード | 日本語入力キーボード（フリック）の使い方と試し打ち、定型文の登録。キーボード本体は拡張機能 `CapsuletsKeyboard` |

GitHub Actionsで未署名のIPAをビルドし、SideStoreで無料Apple IDで署名してiPhoneにインストールする。

## 構成

- `project.yml` — XcodeGenの定義（Actions上で `.xcodeproj` を生成する。プロジェクトファイルはコミットしない）
- `Sources/App/` — タブの土台。`Capsulet.swift` の `CapsuletRegistry` に並べたものがタブになる
- `Sources/Capsulets/<名前>/` — 各 capsulet の画面
- `Shared/` — データまわりのコード（ウィジェットを作るときは拡張機能と共有する）
  - `AppGroup.swift` — 共有の保存先。capsulet ごとに `CapsuletStorage(prefix:)` でキーに接頭辞を付ける
  - `Shared/<名前>/` — 各 capsulet のデータ
- `Keyboard/` — 日本語入力キーボード（拡張機能）。かな漢字変換は [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter) を使う
- `tools/draw_icon.py` — アイコン（`icon.png` と AppIcon）を生成する
- `.github/workflows/build.yml` — mainへのpushでビルドし、次を行う
  - `build-<番号>` リリースに `Capsulets.ipa` を添付
  - `source` リリースの `source.json`（SideStore用ソース）を最新ビルドで上書き

## 分けたアプリ（準備中）

App Store に出すために、同じソースから別のアプリも作れるようにしてある（まだ配布しない。`build.yml` がビルドできるかだけを確かめる）。

- Kanaria（カナリア）: キーボードだけ。ターゲットは `KeyboardApp`（＋ `KeyboardAppExtension`）、`Apps/KeyboardApp/`。Bundle ID `tech.web-apps.kanaria`（拡張機能 `tech.web-apps.kanaria.Keyboard`）
- Wherebook（足あと）: 足あとだけ。ターゲットは `LocationLogApp`、`Apps/LocationLogApp/`。Bundle ID `tech.web-apps.wherebook`
- `CapsuletsLite`: キーボードと足あとを外した Capsulets（今はごはんくじだけ。Bundle ID `tech.web-apps.capsulets`）
- Bundle ID とチーム ID は `project.yml` の先頭。Kanaria と Wherebook は `.github/workflows/testflight.yml` を手で動かすと TestFlight へ送れる（準備ができるまでは何もせずに終わる）。残っている作業は `docs/app-store-readiness.md`

## capsulet の足し方

1. `Sources/Capsulets/<名前>/` に画面を作る
2. `Sources/App/Capsulet.swift` の `CapsuletRegistry.all` に追加する（タブ名・SF Symbolsのアイコン・画面）。`CapsuletsLite` にも入れるなら、`CAPSULETS_LITE` の側の一覧と、`project.yml` の `CapsuletsLite` のソースにも足す
3. 保存するデータがあれば `CapsuletStorage(prefix: "<名前>")` を使う（`@AppStorage` を使うときもキーに `<名前>.` を付ける）
4. ウィジェットを作るなら、すべての capsulet で1つのウィジェット拡張機能にまとめる（App IDを増やさないため）。ごはんくじのウィジェットを入れていたときの構成は git の履歴にある

## 外からのデータ読み込み

`capsulets://import/<capsulet id>?data=<base64url の JSON>` を開くと、確認ダイアログのあとでその capsulet にデータを読み込む（`Capsulet` の `importer` で受け付ける）。

- 旧アプリ「ごはんくじ」（nasa9084/fortune-meal）のメニューの「Capsulets へ移行」がこれを使う

## インストール

1. リポジトリは**public**のままにする（SideStoreが認証なしでリリースからダウンロードするため）
2. SideStoreの Sources → ＋ で次のURLを追加し、「Capsulets」をインストール
   `https://github.com/nasa9084/capsulets/releases/download/source/source.json`
3. 初回のダイアログでは「Keep App Extensions (Register App ID for Each Extension)」を選ぶ
4. キーボードを使うには、設定 → 一般 → キーボード → キーボード → 新しいキーボードを追加 で「Capsulets」を選ぶ

## 更新

- mainにpushするとビルド番号が上がる。SideStoreの「My Apps」を下に引っぱって更新するとアップデートが表示される（タップで更新）

## 注意

- 無料Apple IDでは同時に有効なアプリが3つまで（SideStore自身を含む）。App IDは本体とキーボードで2つ使う
