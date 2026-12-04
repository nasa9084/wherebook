# App Store に出すまでに残っていること

Capsulets を App Store（途中で TestFlight）に出すための残りの作業と、だれがやるか（**本人** = 持ち主が Apple のアカウントや画面で行う / **コード** = このリポジトリの変更）。
2026-12-01 時点で Apple の文書を見て書いた。Apple の文書で確かめられなかったことは「未確認」、個人の見立ては「（意見）」と書いてある。

## 形と、いまのターゲット

最終的な形はまだ決まっていない。どちらにもすぐ移れるよう、`project.yml` に次のターゲットを用意してある（まだ配布しない。`build.yml` がビルドできるかだけを毎回確かめる）。

| ターゲット | 中身 | 許可・拡張機能 |
| --- | --- | --- |
| `Capsulets`（今のもの） | 3 つすべて。SideStore で配り続ける | 位置情報・キーボード拡張機能・App Group |
| `CapsuletsLite` | 小さな道具をまとめた Capsulets（今はごはんくじだけ。1 つならタブは出さない） | なし |
| `KeyboardApp` + `KeyboardAppExtension` | Kanaria（カナリア）: キーボードのアプリ | キーボード拡張機能・App Group（アプリと拡張機能だけ） |
| `LocationLogApp` | Wherebook（足あと）: 足あとのアプリ | 位置情報（常に）・裏での位置の記録 |

- 形 A（3 つに分ける）: `KeyboardApp`・`LocationLogApp` と、ごはんくじだけのアプリ。ごはんくじだけのアプリは `CapsuletsLite` に名前と ID を付ければよい（専用のターゲットは作っていない。`CapsuletsLite` が実質それなので）
- 形 B（キーボードと足あとを分け、Capsulets は道具のまとめ）: `KeyboardApp`・`LocationLogApp`・`CapsuletsLite`。新しい道具は `Sources/App/Capsulet.swift` の `CapsuletRegistry`（`CAPSULETS_LITE` の側）と `project.yml` の `CapsuletsLite` のソースに足す
- 名前と Bundle ID（`project.yml` の先頭の `*_BUNDLE_ID`、`Apps/*/ja.lproj/InfoPlist.strings`、`INFOPLIST_KEY_CFBundleDisplayName`）:

  | アプリ | Bundle ID | 名前（基本 / 日本語） |
  | --- | --- | --- |
  | Kanaria | `tech.web-apps.kanaria`、拡張機能 `tech.web-apps.kanaria.keyboard`、App Group `group.tech.web-apps.kanaria` | Kanaria / カナリア（設定アプリのキーボードの一覧も同じ） |
  | Wherebook | `tech.web-apps.wherebook`（App Group なし） | Wherebook / 足あと |
  | CapsuletsLite | `tech.web-apps.capsulets`（App Store に出す形が決まるまでは配布しない。SideStore で配る `Capsulets` 本体の `com.nasa9084.capsulets` とは別の ID） | Capsulets |

  （意見）Wherebook の日本語の名前は「足あと」のままにした。アプリの中の画面の題も「足あと」なので、ホーム画面の名前とそろう。ウェアブックは音だけで意味が伝わりにくい。App Store に出す名前（30 文字まで）は App Store Connect で別に決められる。App Store の名前は 30 文字まで（[App Review Guidelines 2.3.7](https://developer.apple.com/app-store/review/guidelines/)）で、ほかのアプリと重ねられない。Bundle ID は公開後に変えられない

### 道具をまとめたアプリか、1 つだけのアプリか（審査）

- 1 つの機能だけの小さなアプリでも禁止ではないが、「特に役に立たない・アプリらしくない」ものは通らないことがある（[4.2 Minimum Functionality](https://developer.apple.com/app-store/review/guidelines/)）。くじ引き・占い・簡単なタイマーのような、すでにたくさんある種類は「意味のある違い」がないと受け付けないと書かれている（4.3(b)）
- （意見）ごはんくじ単体は、4.2・4.3(b) で止められる心配がいちばん大きい。お店のリンク・プリセットなどの独自の部分を説明文とスクリーンショットで見せる必要がある。道具をまとめた Capsulets（形 B）の方が「十分に役に立つ」と言いやすい
- まとめたアプリを禁じる規定は見当たらない。禁じられているのは、リンクやほかのアプリを並べただけのもの（4.2.2、3.2.2(i)）。どの道具も作りかけでないこと（2.1）
- 同じアプリを Bundle ID を変えて何本も出すのは禁止（4.3(a)）。今の `Capsulets`（3 つすべて）と分けたアプリを両方 App Store に出すと、中身が重なるので出さない（`Capsulets` は SideStore 専用のまま）

## すべてのアプリに共通

| やること | だれ | 状態 |
| --- | --- | --- |
| Apple Developer Program に入る。名前と Bundle ID を決める | 本人 | 済（Kanaria・Wherebook。2026-12-04 に Bundle ID を `tech.web-apps.*` に決めた） |
| CI での署名と TestFlight への送信（下の「TestFlight へ送る」） | 本人（下の手順）＋コード | コードは済（`testflight.yml`）。本人の手順 1〜5 は済（2026-12-04）。残りは 6・7（main に入ったあとの実行） |
| プライバシーマニフェスト（`PrivacyInfo.xcprivacy`） | コード | 済（新しいターゲットのみ。下の「プライバシー」） |
| App Store Connect の「App のプライバシー」の回答 | 本人 | 未（「データの収集なし」で答えられる見込み） |
| プライバシーポリシーの URL（App Store Connect とアプリの中の両方に必要） | 本人（ページ）＋コード（アプリの中のリンク） | 未 |
| 輸出規制（暗号） | コード（済）＋本人が確認 | `ITSAppUsesNonExemptEncryption = NO` を付けた |
| サードパーティのライセンス表示 | コード | 未（下の「ライセンス」） |
| スクリーンショット・説明文・キーワード・カテゴリ・サポート URL・年齢区分 | 本人 | 未 |
| アイコン（今は 3 つとも Capsulets と同じ仮のもの） | 本人が決め、コードで差し替え | 未 |
| `Package.resolved` をコミットして、依存の版を固定する（今は変換エンジンだけ固定で、その依存は毎回解決し直している） | コード | 未 |

### TestFlight へ送る（Mac なし・CI だけで）

Kanaria と Wherebook だけ。`Capsulets` の未署名＋ad-hoc の IPA と SideStore の `source.json`（`build.yml`）は**そのまま**。

しくみ（コードは済）:

- `.github/workflows/testflight.yml`。Actions の画面から手で動かすときだけ動く（`workflow_dispatch`。PR・push では動かない）。main 以外を選んで動かしても、ジョブは飛ばされる
- 秘密の値は GitHub の Environment `testflight` に置き、見えるのはこのワークフローの `upload` ジョブだけ。`build.yml` のジョブ（PR で外のコードが動く）には渡らない。API キーは署名と送信のステップの中だけでファイルにし、終わったら消す
- 秘密の値かチーム ID が無いときは、何もせずに（エラーにせずに）終わる
- 署名: `xcodebuild archive` と `-exportArchive` に `-allowProvisioningUpdates -authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID` を付ける自動署名（[Apple Developer Forums](https://developer.apple.com/forums/thread/764554)、Apple の技術サポートの説明）。配布用の証明書は Apple 側のクラウド証明書（[Cloud-managed certificates](https://developer.apple.com/help/account/create-certificates/cloud-managed-certificates/)）で、秘密鍵は CI に来ない。プロファイルは xcodebuild が作る。書き出しの `destination` を `upload` にして、そのまま App Store Connect に送る
- 版は `1.0`、ビルド番号はこのワークフローの実行番号（送るたびに増える）
- チーム ID は `project.yml` の先頭の `APP_STORE_TEAM_ID`（`DEVELOPMENT_TEAM` に入る）。秘密ではないのでリポジトリに書く
- 残る心配: 署名のステップでは変換エンジン（版を固定した外のパッケージ）もビルドされるので、そのステップの中では API キーに届く。パッケージは秘密の値を渡す前に取ってくる。`Package.resolved` をコミットすると、依存の依存も固定できる（上の表）

API キーの役割（Apple の説明で確かめたこと）:

- [Program Roles](https://developer.apple.com/help/account/access/roles/) の表では、ビルドの送信（Upload builds）は Account Holder・Admin・App Manager・Developer、App ID の登録は Account Holder・Admin・App Manager・Developer（Developer は Certificates, Identifiers & Profiles の利用を許されたとき）、配布用のプロファイルの作成は Account Holder・Admin・App Manager、クラウド証明書（Developer ID 以外）の作成は Account Holder・Admin・App Manager・Developer
- ただしクラウド証明書を使うには、人ごとに「Access to Cloud Managed Distribution Certificate」を許す必要があり（上の Cloud-managed certificates のページ。「Additional permissions are available in App Store Connect」）、API キーにはこの許可を付ける欄がない。Admin 以外のキーでは「You haven't been given access to cloud-managed distribution certificates」で失敗し、Admin のキーでは通ったという報告がある（[Forums 698117](https://developer.apple.com/forums/thread/698117)。Apple の回答はない）
- **結論: チームキー（Team Key）を Admin の役割で作る。** App Manager でも表の上では足りるが、上の理由でクラウド証明書を使えない見込み。キーを作れるのは Account Holder と Admin
- （Admin のキーを置きたくない場合）配布用の証明書（.p12）とプロファイルを手で作って Secrets に置き、手動署名にすれば、送信だけなら App Manager のキーで足りる。Secrets が増え、証明書の期限（1 年）ごとに入れ替えが要る。今の workflow はこの形に対応していない

API でできること・手でやること（Apple の説明で確かめたこと）:

- **アプリ（App Store Connect の App レコード）: 手で作る。** App Store Connect API の Apps には作成（POST）がなく、読み取りと変更だけ。作り方は [Add a new app](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app) を指している（[Apps](https://developer.apple.com/documentation/appstoreconnectapi/apps)）。レコードが無いと送信は失敗する
- Bundle ID（App ID）: API で作れる（`POST /v1/bundleIds`）。自動署名の xcodebuild も無ければ作る。ただ、App Store Connect でアプリを作るときに Bundle ID を選ぶ必要があるので、先に手で作るのがいちばん簡単
- App Group: API には App Group の ID を登録する口がない（Bundle ID に `APP_GROUPS` の機能を付けることだけできる — [CapabilityType](https://developer.apple.com/documentation/appstoreconnectapi/capabilitytype)）。自動署名が作ってくれる場合もあるが、確実にするため手で作る

本人の手順（この順で。鍵の中身はチャットや PR に書かない）。**1〜5 は済（2026-12-04）。** チーム ID は `project.yml` に入れた。6 と 7 はこの PR が main に入ってから:

1. [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) → Identifiers
   0. **Apple に登録する ID は、大文字小文字まで `project.yml` と合わせる**（Bundle ID は大文字小文字を区別して照合される。拡張機能は小文字の `.keyboard`）
   1. App Groups を 1 つ登録: `group.tech.web-apps.kanaria`
   2. App IDs を 3 つ登録（Explicit）: `tech.web-apps.kanaria`、`tech.web-apps.kanaria.keyboard`、`tech.web-apps.wherebook`
   3. `tech.web-apps.kanaria` と `tech.web-apps.kanaria.keyboard` の Capabilities で App Groups をオンにし、`group.tech.web-apps.kanaria` を選ぶ（Wherebook は何もオンにしない）
2. [App Store Connect](https://appstoreconnect.apple.com/) → アプリ → ＋ → 新規 App を 2 つ。プラットフォーム iOS、言語は日本語、Bundle ID は上の `tech.web-apps.kanaria` と `tech.web-apps.wherebook`、SKU は自由（例 `kanaria`・`wherebook`）。名前は App Store に出す名前（ほかのアプリと重ねられない。使われていたら少し変える）
3. App Store Connect → ユーザとアクセス → 統合 → App Store Connect API → チームキー → ＋。名前は自由（例 `GitHub Actions`）、アクセスは **Admin**。作ったら次の 3 つを控える: キー ID、画面の上の Issuer ID、.p8 ファイル（**ダウンロードは 1 回だけ**）
3a. （自動署名の archive は開発用プロファイルも作るため）[Devices](https://developer.apple.com/account/resources/devices/list) に端末を 1 台以上登録する（iPhone の UDID。無いと「No profiles」になることがある）
4. GitHub → Settings → Environments → New environment → 名前 `testflight`
   1. Deployment branches and tags → Selected branches → `main` だけを足す
   2. Environment secrets に 3 つ足す: `ASC_KEY_ID`（キー ID）、`ASC_ISSUER_ID`（Issuer ID）、`ASC_KEY_P8`（.p8 をテキストで開いた中身すべて。`-----BEGIN PRIVATE KEY-----` から `-----END PRIVATE KEY-----` まで）
   3. （任意）Required reviewers に自分を入れると、動かすたびに承認してから鍵が渡る
5. チーム ID（[Membership details](https://developer.apple.com/account#MembershipDetailsCard) の Team ID、10 文字）を伝える。`project.yml` の `APP_STORE_TEAM_ID` に入れる PR を作る（自分で書いてもよい）
6. main に入ったら、Actions → 「Upload to TestFlight (Kanaria / Wherebook)」→ Run workflow（main、`both`）
7. 送ったビルドは App Store Connect の TestFlight に出る（処理に十数分かかる）。輸出規制の質問は `ITSAppUsesNonExemptEncryption = NO` で省ける。内部テスターに自分を足せば、TestFlight アプリから入れられる

うまくいかないとき:

- 「cloud-managed distribution certificates」の権限エラー: キーの役割が Admin か確かめる。Admin でも出るときは、Apple 側の権限の更新が要った例がある（[Forums 810658](https://developer.apple.com/forums/thread/810658)、Developer Technical Support に連絡して直った）
- 「No profiles for ...」: Devices に端末が 1 台も無いか、手順 1 の App ID と App Group（大文字小文字まで）がそろっているか、チーム ID が合っているかを確かめる
- 「No suitable application records were found」: 手順 2 のアプリが無いか、Bundle ID が違う

- Xcode: 2026-04-28 から、App Store Connect に送るアプリは Xcode 26 以降・iOS 26 SDK 以降でのビルドが必要（[Upcoming requirements](https://developer.apple.com/news/upcoming-requirements/?id=04282026a)）。いまの CI は入っている最新の Xcode（27）を使うので満たす。最低 OS は iOS 17.0 で、求められている iOS 13 以上を満たす
- ビルドのとき「All interface orientations must be supported unless the app requires full screen」の警告が出る（iPhone 専用・縦向きだけにしているため。今の Capsulets でも出ている）。App Store Connect に送るときに問題になるかは未確認

### プライバシー

- プライバシーマニフェスト: 新しいターゲットそれぞれ（拡張機能も 1 つの実行ファイルなので別に要る — [Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)）に `Apps/*/PrivacyInfo.xcprivacy` を入れた。どれも「追跡なし・収集なし」
  - コードの中で理由が要る API は UserDefaults だけ。アプリだけで読むもの（`CA92.1`）と、App Group で拡張機能と共有するもの（`1C8F.1`）。キーボード拡張機能は両方、キーボードのアプリは `1C8F.1`、足あと・CapsuletsLite は `CA92.1`
  - ファイルの日時・起動からの時間・空き容量・`activeInputModes` は使っていない（ファイルの大きさ `fileSizeKey` は対象外）
  - 未確認: 理由コードの文面と API の一覧は、Apple のページを直接開けず、Apple のページを写した一覧（[gist](https://gist.github.com/mironal/9169633fb09c06c2f8f781ebe01644b7)、2024-02）と [Microsoft の説明](https://learn.microsoft.com/dotnet/maui/ios/privacy-manifest)で確かめた。送信時に足りないと Apple からメールが来るので、そこで分かる
  - 変換エンジン（AzooKeyKanaKanjiConverter 0.11.2）とその依存（swift-tokenizers、Jinja）のソースに、理由が要る API は見つからなかった。パッケージにプライバシーマニフェストは入っていない
- 「App のプライバシー」の回答（**本人**）: 「収集」は端末の外に送ってアクセスできる状態にすることで、端末の中だけで扱うデータは「収集」に当たらない（[App privacy details](https://developer.apple.com/support/app-privacy-on-the-app-store)）。どのアプリも通信するコードがなく、データは端末の中だけなので「データの収集なし」で答えられる見込み
  - 足あとの位置の記録は端末の中だけ。バックアップの書き出しは、本人が「ファイル」で選んだ場所に保存するだけ
  - キーボード: 打った文字・変換の学習は拡張機能の中だけに残り、外に出ない。登録した単語（ユーザー辞書）は App Group（この端末の中）に置き、キーボードはそれを読むだけ。「変換の学習を消す」も端末の中だけで行う。どちらも「App のプライバシー」の答えは変わらない（データの収集なし）。ログ（`KeyboardLog`）には打った文字は入らない（件数・入力欄の種類・メモリ量だけ）
  - 注意: 変換エンジンの依存（swift-tokenizers の `Hub`）には Hugging Face からダウンロードするコードが入っている。いまの設定（Zenzai を使わない）では呼ばれないが、アプリには入る。Zenzai を有効にするときは見直す

## キーボードのアプリ

| やること | だれ |
| --- | --- |
| 使い始め方とフルアクセスの説明を画面に戻す（`docs/keyboard-guide.md` に外した文がある）。審査する人がキーボードの入れ方を分かるように、また何のためにフルアクセスを求めるかを説明するため | コード |
| フルアクセスなしでもキーボードとして使えることを実機で確かめる（4.4.1 は、フルアクセスなし・通信なしでも動くことを求めている） | 本人（実機） |
| `exit(0)` での再起動をどうするか決める | 本人＋コード |
| 審査メモ（通信しないこと、フルアクセスで何をするか） | 本人 |

- [4.4.1](https://developer.apple.com/app-store/review/guidelines/): 文字を入力できること、次のキーボードへ切り替えられること（地球儀キーあり）、フルアクセスなしでも動くこと、利用者の行動の記録はキーボードを良くするためだけ、設定アプリ以外のアプリを開かないこと。絵文字を入れるなら Sticker のガイドラインに従う（（意見）Unicode の絵文字を文字として打つだけなので、問題になりにくい）
- フルアクセスの用途は、タイプ音・クリップボードの入力・ログの書き込み。Apple の説明では、フルアクセスがなくても App Group は**読める**（書けない）（[Configuring open access](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard)）。定型文と設定は読むだけなので、フルアクセスなしでも使えるはず（未確認・実機で確かめる）
- `exit(0)`: メモリが増えたら、表示中のキーボードがないのを確かめてからプロセスを終わらせている。Apple は `exit` を呼ばないよう求めている（[QA1561](https://developer.apple.com/library/archive/qa/qa1561/_index.html)。アプリが落ちたように見え、保存されないことがあるため）。（意見）キーボードが閉じたあとなので利用者には見えず、審査で見つかる可能性は低いが、指摘されたら説明が要る。実機のログで、これが起きる回数を見てから決める
- 変換の学習データは引き継がない（下の「データの引き継ぎ」）
- 単語の登録（ユーザー辞書）と「変換の学習を消す」は、キーボードの画面にある。どちらもフルアクセスなしで使える（キーボードは App Group を読むだけ）。学習を消したかどうかがアプリに出るのは、フルアクセスがオンのときだけ（未確認・実機で確かめる）

## 足あとのアプリ

| やること | だれ |
| --- | --- |
| 「常に」の許可を求める前に、何のために使うかを画面で説明する | コード |
| 審査メモで裏で位置を使う理由を書く（記録を見せる画面の案内も） | 本人 |
| 「使用中のみ」や「許可しない」でも使えることを実機で確かめる | 本人（実機） |

- 裏での実行は本来の目的（位置）にだけ使う（[2.5.4](https://developer.apple.com/app-store/review/guidelines/)）。位置情報は機能に直接関係するときだけ使い、目的をアプリの中で説明する（5.1.5）。説明の文（`NSLocation…UsageDescription`）は入っている
- 許可しない人にも別の手段を用意するよう求めている（5.1.1(iv)）。「使用中のみ」でも開いている間は記録できる、と設定の画面に書いてある
- （意見）裏で位置を常に使うアプリは、審査で理由や動画を求められることが多い。記録が端末の外に出ないことを審査メモに書くとよい

## Capsulets（道具のまとめ）

- 位置情報・キーボード・App Group を外したので、許可を求めるものはない
- 旧アプリ「ごはんくじ」からの移行（`capsulets://import/...`）は入れていない（URL スキームなし）。ごはんくじのデータは書き出し・読み込みで移す
- 審査の見立ては上の「道具をまとめたアプリか、1 つだけのアプリか」

## データの引き継ぎ

有料のチームに切り替えると、同じ Bundle ID でも新しいアプリとして入る見込み（未確認）で、別のアプリからは互いの保存先を読めない。データはファイルの書き出し・読み込みで移す（自動の移行はしない）。

| アプリ | 書き出し・読み込み | 入らないもの |
| --- | --- | --- |
| 足あと | 足あとの設定 → バックアップ（今までどおり） | 記録の細かさの設定（選び直す） |
| ごはんくじ | 候補の見出しの「…」→ データを書き出す / 読み込む（置き換え） | なし |
| キーボード | キーボードの画面 → データの引き継ぎ（定型文と登録した単語は足す、設定は置き換え。単語は書き出しの版 2 から） | 変換の学習、フリック / QWERTY、最近使った絵文字 |

- 変換の学習: キーボード拡張機能の中（Application Support の `KanaKanji`）にあり、アプリからは読めない。移すには、拡張機能がフルアクセスのときに App Group へ写す仕組みが要る。中身は打った言葉の記録なので、ファイルにして外に出すのは避けた方がよい。（意見）学習は使っていれば戻るので、引き継がない

## ライセンス

アプリの中に、使っているものの著作権とライセンスの表示を入れる（**コード**。まだない）。

| もの | ライセンス |
| --- | --- |
| AzooKeyKanaKanjiConverter | MIT |
| azooKey の辞書（azooKey_dictionary_storage） | Apache-2.0 |
| azooKey の絵文字辞書（azooKey_emoji_dictionary_storage） | リポジトリにライセンスのファイルがない。Mozc と Unicode（CLDR）のデータから作られている。未確認 — 本人が作者に確かめるか、元データのライセンス（Mozc: BSD-3-Clause、Unicode License）を表示する |
| swift-tokenizers・Jinja | Apache-2.0 |
| swift-collections・swift-algorithms | Apache-2.0（未確認: 中身は見ていない） |
| `Keyboard/EmojiData.swift`・`EmojiNameData.swift` の元データ（unicode-emoji-json、emojibase-data） | 未確認（MIT と思われる。生成スクリプトは `tools/`） |

## 実機・有料アカウントでしか確かめられないこと

- 有料のチームで署名したアプリの App Group（`group.<キーボードの ID>`。entitlements で Bundle ID から作る）が、アプリと拡張機能で一致すること
- 分けたキーボードで、空の定型文リストにアプリの名前（「カナリア」）が出ること（拡張機能から入れ物のアプリの名前を読んでいる）
- フルアクセスなしでのキーボードの動き、足あとの「使用中のみ」での動き
- 書き出したファイルを別のアプリで読み込めること（「ファイル」・Google Drive 経由）
- CI からの署名と TestFlight への送信
