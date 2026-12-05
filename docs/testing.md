# テスト

Mac がないので、テストは GitHub Actions（`.github/workflows/test.yml`）の上だけで動かす。

## テストの種類

| ターゲット | 中身 | 載せるアプリ |
| --- | --- | --- |
| `AppUnitTests` | アプリ本体のロジック（足あとの検索・バックアップ・保存先の移し替え） | `AppTestHost` |
| `LocationLogAppUITests` | Wherebook が起動して画面が出る。起動しても、設定を開いても、位置情報の許可を求めない | `LocationLogApp`（配布するものと同じターゲット） |

- `AppTestHost` は、アプリ本体のロジックをふつうのアプリに置いたもの（Wherebook と同じ `NO_APP_GROUP` でビルドする）。画面はなく、位置の記録も始めない
- テスト用で、配布するアプリには入らない。Bundle ID は `tech.web-apps.wherebook.tests.*`（シミュレータでだけ使う）
- `LocationLogApp` を起動するテストは、起動するアプリをテストのターゲット（`project.yml` の dependencies）で決める（`XCUIApplication()`）。
  Bundle ID はテストに書かないので、`project.yml` の先頭で ID を変えてもテストは直さなくてよい
- `LocationLogApp` を起動するテストは、PR で使う `Tests` スキームとは別のスキーム（`AppLaunchTests`）でビルドする

## ビルドの確認（`.github/workflows/build.yml`）

テストとは別に、`build.yml` も PR と main への push のたびに動く。何も配布しない（配布は `testflight.yml` を手で動かしたときだけ）。

- `build` ジョブ: Wherebook（スキーム `Wherebook`）を署名なしの Release でビルドする
- そのあと、アプリの Info.plist などを確かめる（PrivacyInfo.xcprivacy があること、iPhone だけ、Bundle ID、位置情報の説明と裏での位置の記録、拡張機能がないこと、ホーム画面の名前が Wherebook で言語別の上書きがないこと、など）。違っていればジョブが失敗する
- テストのワークフローとは何も共有しない（キャッシュも成果物も渡さない）

## いつ何が動くか

| いつ | スイート |
| --- | --- |
| PR と main への push | `unit app-launch` |
| 毎晩 2:23（日本時間） | `all`（スイートごとに別のジョブ） |
| 手動 | 選んだもの |

- 外のパッケージに依存しないので、ビルドは短い。かかる時間は Actions の実行の Summary（Run の所要時間）に出る
- スイート
  - `unit`: `AppUnitTests`
  - `app-launch`: Wherebook（`LocationLogApp`）そのものの起動の確かめ
  - `all` は `unit` と `app-launch`
- ユニットテストと UI テストの各スイートは、別々の `xcodebuild test-without-building` で動かす（ビルドは 1 回だけ）
- UI テストは、失敗したものだけもう 1 回動かす（シミュレータがまれにアプリを起動できないため）。2 回とも失敗したら失敗になる。もう 1 回で通ったテストはログの `Test Case ... failed` で分かる
- 毎晩の実行が失敗すると、Actions に失敗した実行として残る
- リポジトリの変数 `UI_TESTS_ON_PUSH` を `false` にすると、PR と push では `app-launch` も止まり `unit` だけになる
- 失敗したときは、実行の Artifacts の `test-results` に `.xcresult` が入っている

## 手で動かす

Actions → Test → Run workflow で、ブランチと「動かすスイート」（空白区切り、例: `unit app-launch`）を入れる。

```sh
gh workflow run test.yml --ref <ブランチ> -f suites="unit app-launch"
```

## テストの足し方

- ロジックで確かめられるものは、ユニットテスト（`Tests/AppUnitTests/`）に書く。速くて安定する
- 画面を実際に操作しないと確かめられないものだけ、UI テストに書く。決まった時間待つのではなく、表示が変わるのを待つ
- 新しいテストのクラスは、既存のスイートに自動で入る
- 新しいファイルは `project.yml` のフォルダに置けば、そのターゲットに入る
- 製品のコードにテスト用のしかけを足すときは、テストが設定しない限り何も変わらない形にする
