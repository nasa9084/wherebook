# テスト

Mac がないので、テストは GitHub Actions（`.github/workflows/test.yml`）の上だけで動かす。

## テストの種類

| ターゲット | 中身 | 載せるアプリ |
| --- | --- | --- |
| `KeyboardUnitTests` | キーボードのロジック（変換・確定・部分確定・矢印・削除・配列の切り替え・補完・絵文字の名前・定型文・設定） | `KeyboardTestHost` |
| `KeyboardUITests` | キーボードの画面を実際にタップ・フリックする | `KeyboardTestHost` |
| `AppUnitTests` | アプリ本体のロジック（足あとの検索・バックアップ・保存先の移し替え、ごはんくじのデータ、設定の保存、データの引き継ぎのファイル） | `AppTestHost` |
| `AppUITests` | アプリ本体の画面（ごはんくじ、キーボードの設定・定型文・ログ、データの引き継ぎの入口） | `AppTestHost` |
| `CapsuletsLiteUITests` | CapsuletsLite が起動して、ごはんくじの画面が出る（タブなし） | `CapsuletsLite`（配布するものと同じターゲット） |
| `LocationLogAppUITests` | 足あとのアプリが起動して画面が出る。起動しても、設定を開いても、位置情報の許可を求めない | `LocationLogApp` |
| `KeyboardAppUITests` | キーボードのアプリが起動して、設定の画面が出る（キーボード拡張機能そのものは動かさない） | `KeyboardApp` |

- `KeyboardTestHost` は、キーボードの画面を入力欄のまね（`FakeTextProxy`）と一緒にふつうのアプリに置いたもの
- `AppTestHost` は、アプリ本体の画面をキーボード拡張機能なしで置いたもの。変換エンジンを使わない
- どちらもテスト用で、配布する IPA には入らない。テストはすべて `Tests` スキームで動かす
- `AppTestHost` は Capsulets と同じ設定（App Group あり、`CAPSULETS_LITE` なし）でビルドする。
  分けたアプリだけで使う `CAPSULETS_LITE` / `NO_APP_GROUP` のコードは、分けたアプリそのものを起動するテスト（`standalone-ui`）でだけ動く
- 分けたアプリのテストは、起動するアプリをテストのターゲット（`project.yml` の dependencies）で決める（`XCUIApplication()`）。
  Bundle ID はテストに書かないので、`project.yml` の先頭で ID を変えてもテストは直さなくてよい
- 分けたアプリのテストは、PR で使う `Tests` スキームとは別のスキーム（`StandaloneTests`、`KeyboardAppTests`）でビルドする

## ビルドの確認（`.github/workflows/build.yml`）

テストとは別に、`build.yml` も PR のたびに動く（main への push のときだけ配布まで進む）。

- `build` ジョブ: Capsulets の IPA を作り、続けて分けたアプリ（スキーム `StandaloneApps`: CapsuletsLite・KeyboardApp・LocationLogApp）をビルドする。分けたアプリは配布しない
- そのあと、分けたアプリの Info.plist などを確かめる（PrivacyInfo.xcprivacy があること、位置情報の許可と裏での実行は足あとのアプリだけ、拡張機能はキーボードのアプリだけ、など）。違っていればジョブが失敗する
- `publish` ジョブ（リリースへの書き込み）は main への push のときだけ動く
- テストのワークフローとは何も共有しない（キャッシュも成果物も渡さない）

## いつ何が動くか

| いつ | スイート | かかる時間（実測） |
| --- | --- | --- |
| PR と main への push | `unit smoke` | 約 11〜18 分 |
| 毎晩 2:23（日本時間） | `all` | 約 25〜45 分 |
| 手動 | 選んだもの | — |

内訳（実測のおおよそ）

| 段階 | 時間 |
| --- | --- |
| 準備（Xcode の選択・XcodeGen・プロジェクト生成） | 約 5 秒 |
| ビルド（`build-for-testing`、テスト用アプリ 2 つと変換エンジン） | 約 2〜3 分 |
| シミュレータの起動（毎回まっさらなので初回の起動になる） | 約 1.5〜4 分 |
| 最初のテストが始まるまで（アプリの入れ込みなど） | 約 1〜5 分 |
| `unit`（約 170 件） | テストそのものは約 30 秒 |
| `smoke`（UI 8 件） | 約 2〜4 分 |
| `keyboard-ui`（48 件） | 約 14〜25 分 |
| `app-ui`（13 件） | 約 5〜7 分 |

- 時間は Actions の実行の Summary（Run の所要時間）にも出る
- シミュレータの起動はマシンを使い切るので、ビルドと同時に起動すると、かえって全体が遅くなった（ビルドが 2 分から 18 分に延びた）
- 同じ環境変数で起動する UI テストは、アプリを起動し直さず、テスト用アプリの「リセット」で起動直後の状態に戻して続ける（1 件あたり 10 秒以上速い）

- スイート
  - `unit`: `KeyboardUnitTests` と `AppUnitTests`
  - `smoke`: UI テストのうち `KeyboardSmokeUITests` と `AppSmokeUITests`（ふだんの入力の基本だけ）
  - `keyboard-ui` / `app-ui`: それぞれの UI テストすべて。`ui` は両方
  - `standalone-ui`: 分けたアプリ（CapsuletsLite・足あと・キーボード）の起動の確かめ。毎晩と手動だけで動く
  - `all` は `unit`・`ui`・`standalone-ui`
- ユニットテストと UI テストの各スイートは、別々の `xcodebuild test-without-building` で動かす（ビルドは 1 回だけ）
- UI テストは、失敗したものだけもう 1 回動かす（シミュレータがまれにアプリを起動できないため）。2 回とも失敗したら失敗になる。もう 1 回で通ったテストはログの `Test Case ... failed` で分かる
- 毎晩の実行が失敗すると、Actions に失敗した実行として残る
- リポジトリの変数 `UI_TESTS_ON_PUSH` を `false` にすると、PR と push では `smoke` も止まり `unit` だけになる
- 失敗したときは、実行の Artifacts の `test-results` に `.xcresult` が入っている

## 手で動かす

Actions → Test → Run workflow で、ブランチと「動かすスイート」（空白区切り、例: `keyboard-ui`）を入れる。

```sh
gh workflow run test.yml --ref <ブランチ> -f suites="unit keyboard-ui"
```

## テストの足し方

- ロジックで確かめられるものは、ユニットテスト（`Tests/*UnitTests/`）に書く。速くて安定する
- 指の動き・画面の配置でしか確かめられないものだけ、UI テスト（`Tests/*UITests/`）に書く
  - キーには `accessibilityIdentifier` が付いている（`flick-<中央の文字>`、`key-<文字>`、`delete`、`globe`、`candidate-<番号>` など）
  - 起動時の状態は環境変数で渡す（`KeyboardUITestCase.launch` の `before` / `settings`、`AppUITestCase.launch`）
  - 決まった時間待つのではなく、表示が変わるのを待つ（`waitForCommitted` など）
- 新しいテストのクラスは、既存のスイートに自動で入る（`unit` はターゲットごと、UI はターゲットごと）。PR で毎回動かしたいものだけ `*SmokeUITests` に入れる。smoke は数を増やさない
- 新しいファイルは `project.yml` のフォルダに置けば、そのターゲットに入る
- 製品のコードにテスト用のしかけを足すときは、`KeyboardState.proxyOverride` のように、テストが設定しない限り何も変わらない形にする
