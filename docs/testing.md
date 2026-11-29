# テスト

Mac がないので、テストは GitHub Actions（`.github/workflows/test.yml`）の上だけで動かす。

## テストの種類

| ターゲット | 中身 | 載せるアプリ |
| --- | --- | --- |
| `KeyboardUnitTests` | キーボードのロジック（変換・確定・部分確定・矢印・削除・配列の切り替え・補完・絵文字の名前・定型文・設定） | `KeyboardTestHost` |
| `KeyboardUITests` | キーボードの画面を実際にタップ・フリックする | `KeyboardTestHost` |
| `AppUnitTests` | アプリ本体のロジック（足あとの検索・バックアップ・保存、ごはんくじのデータ、設定の保存） | `AppTestHost` |
| `AppUITests` | アプリ本体の画面（ごはんくじ、キーボードの設定・定型文・ログ） | `AppTestHost` |

- `KeyboardTestHost` は、キーボードの画面を入力欄のまね（`FakeTextProxy`）と一緒にふつうのアプリに置いたもの
- `AppTestHost` は、アプリ本体の画面をキーボード拡張機能なしで置いたもの。変換エンジンを使わない
- どちらもテスト用で、配布する IPA には入らない。テストはすべて `Tests` スキームで動かす

## いつ何が動くか

| いつ | スイート | 待ち時間の目安 |
| --- | --- | --- |
| PR と main への push | `unit smoke` | 約 X 分 |
| 毎晩 2:00（日本時間） | `all` | 約 X 分 |
| 手動 | 選んだもの | — |

- スイート
  - `unit`: `KeyboardUnitTests` と `AppUnitTests`
  - `smoke`: UI テストのうち `KeyboardSmokeUITests` と `AppSmokeUITests`（ふだんの入力の基本だけ）
  - `keyboard-ui` / `app-ui`: それぞれの UI テストすべて。`ui` は両方、`all` は `unit` と `ui`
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
