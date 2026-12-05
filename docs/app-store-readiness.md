# App Store に出すまでに残っていること

Wherebook を App Store（途中で TestFlight）に出すための残りの作業と、だれがやるか（**本人** = 持ち主が Apple のアカウントや画面で行う / **コード** = このリポジトリの変更）。
2026-12-01 時点で Apple の文書を見て書いた（nasa9084/capsulets の同じ文書から、Wherebook の分だけを移した）。Apple の文書で確かめられなかったことは「未確認」、個人の見立ては「（意見）」と書いてある。

## ターゲットと ID

| ターゲット | 中身 | 許可・拡張機能 |
| --- | --- | --- |
| `LocationLogApp` | Wherebook: 足あとのアプリ | 位置情報（常に）・裏での位置の記録（大きな位置の変化での起動。滞在の監視はしない）。App Group・拡張機能なし |

- Bundle ID は `tech.web-apps.wherebook`（`project.yml` の先頭の `LOCATIONLOG_APP_BUNDLE_ID`）。App Group はない
- ホーム画面の名前は、日本語を含むすべての言語で Wherebook（`INFOPLIST_KEY_CFBundleDisplayName`。言語別の `InfoPlist.strings` は置かない）。アプリの中の画面の題は別に決める。App Store に出す名前（30 文字まで）は App Store Connect で別に決められる
- App Store の名前は 30 文字まで（[App Review Guidelines 2.3.7](https://developer.apple.com/app-store/review/guidelines/)）で、ほかのアプリと重ねられない。Bundle ID は公開後に変えられない
- このリポジトリは nasa9084/capsulets から分けた。Kanaria（キーボード）・Capsulets の分はそれぞれのリポジトリにある

## 共通

| やること | だれ | 状態 |
| --- | --- | --- |
| Apple Developer Program に入る。名前と Bundle ID を決める | 本人 | 済（2026-12-04 に Bundle ID を `tech.web-apps.wherebook` に決めた） |
| CI での署名と TestFlight への送信（下の「TestFlight へ送る」） | 本人（下の手順）＋コード | コードは済（`testflight.yml`）。本人の手順 1〜5 は済（2026-12-04）。残りは 6・7 |
| プライバシーマニフェスト（`PrivacyInfo.xcprivacy`） | コード | 済（下の「プライバシー」） |
| App Store Connect の「App のプライバシー」の回答 | 本人 | 未（「データの収集なし」で答えられる見込み） |
| プライバシーポリシーの URL（App Store Connect とアプリの中の両方に必要） | 本人（ページ）＋コード（アプリの中のリンク） | 未 |
| 輸出規制（暗号） | コード（済）＋本人が確認 | `ITSAppUsesNonExemptEncryption = NO` を付けた |
| スクリーンショット・説明文・キーワード・カテゴリ・サポート URL・年齢区分 | 本人 | 未 |
| アイコン（今は仮のもの） | 本人が決め、コードで差し替え | 未 |

### TestFlight へ送る（Mac なし・CI だけで）

しくみ（コードは済）:

- `.github/workflows/testflight.yml`。Actions の画面から手で動かすときだけ動く（`workflow_dispatch`。PR・push では動かない）。main 以外を選んで動かしても、ジョブは飛ばされる
- 秘密の値は GitHub の Environment `testflight` に置き、見えるのはこのワークフローの `upload` ジョブだけ。`build.yml`・`test.yml` のジョブ（PR で外のコードが動く）には渡らない。API キーは署名と送信のステップの中だけでファイルにし、終わったら消す
- 秘密の値かチーム ID が無いときは、何もせずに（エラーにせずに）終わる
- 署名: `xcodebuild archive` は署名しない（`CODE_SIGNING_ALLOWED=NO`。API キーも渡さない）。署名するのは `-exportArchive` だけで、`-allowProvisioningUpdates -authenticationKeyPath/-authenticationKeyID/-authenticationKeyIssuerID` を付けた自動署名（method `app-store-connect`）。配布用の証明書は Apple 側のクラウド証明書（[Cloud-managed certificates](https://developer.apple.com/help/account/create-certificates/cloud-managed-certificates/)）で、秘密鍵は CI に来ない。プロファイルは xcodebuild が作る。書き出しの `destination` を `upload` にして、そのまま App Store Connect に送る
  - archive で署名すると「Apple Development」の証明書が要り、毎回まっさらな CI のマシンには秘密鍵が無いので、xcodebuild が実行のたびに開発用の証明書を API で作り、上限に達して失敗した（2026-12）。archive だけ `CODE_SIGN_IDENTITY="Apple Distribution"` にする手は、自動署名では「conflicting code signing identity」で通らない（[Forums 713058](https://developer.apple.com/forums/thread/713058)）
  - 書き出しは archive の署名に入っている entitlements しか引き継がない（署名の無いものは App Group などが落ちる）。そのため archive のあと、各バンドルをそのターゲットの entitlements で ad-hoc 署名（証明書なし）してから書き出す。entitlements の `$(…)` はビルド設定で展開し、署名に入ったことを確かめる
- 版は `1.0`、ビルド番号はこのワークフローの実行番号＋100（`BUILD_NUMBER_OFFSET`。最初のビルド 1〜4 は nasa9084/capsulets から送ったので、それより大きくするため）。送るたびに増える。失敗した実行の「Re-run」は同じ番号になるので、送り直すときは新しく Run workflow する
- チーム ID は `project.yml` の先頭の `APP_STORE_TEAM_ID`（`DEVELOPMENT_TEAM` に入る）。秘密ではないのでリポジトリに書く
- 外のパッケージには依存していないので、署名のステップで外のコードがビルドされることはない

API キーの役割（Apple の説明で確かめたこと）:

- [Program Roles](https://developer.apple.com/help/account/access/roles/) の表では、ビルドの送信（Upload builds）は Account Holder・Admin・App Manager・Developer、App ID の登録は Account Holder・Admin・App Manager・Developer（Developer は Certificates, Identifiers & Profiles の利用を許されたとき）、配布用のプロファイルの作成は Account Holder・Admin・App Manager、クラウド証明書（Developer ID 以外）の作成は Account Holder・Admin・App Manager・Developer
- ただしクラウド証明書を使うには、人ごとに「Access to Cloud Managed Distribution Certificate」を許す必要があり（上の Cloud-managed certificates のページ。「Additional permissions are available in App Store Connect」）、API キーにはこの許可を付ける欄がない。Admin 以外のキーでは「You haven't been given access to cloud-managed distribution certificates」で失敗し、Admin のキーでは通ったという報告がある（[Forums 698117](https://developer.apple.com/forums/thread/698117)。Apple の回答はない）
- **結論: チームキー（Team Key）を Admin の役割で作る。** App Manager でも表の上では足りるが、上の理由でクラウド証明書を使えない見込み。キーを作れるのは Account Holder と Admin
- （Admin のキーを置きたくない場合）配布用の証明書（.p12）とプロファイルを手で作って Secrets に置き、手動署名にすれば、送信だけなら App Manager のキーで足りる。Secrets が増え、証明書の期限（1 年）ごとに入れ替えが要る。今の workflow はこの形に対応していない

API でできること・手でやること（Apple の説明で確かめたこと）:

- **アプリ（App Store Connect の App レコード）: 手で作る。** App Store Connect API の Apps には作成（POST）がなく、読み取りと変更だけ。作り方は [Add a new app](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app) を指している（[Apps](https://developer.apple.com/documentation/appstoreconnectapi/apps)）。レコードが無いと送信は失敗する
- Bundle ID（App ID）: API で作れる（`POST /v1/bundleIds`）。自動署名の xcodebuild も無ければ作る。ただ、App Store Connect でアプリを作るときに Bundle ID を選ぶ必要があるので、先に手で作るのがいちばん簡単
- App Group: Wherebook は使わない

本人の手順（この順で。鍵の中身はチャットや PR に書かない）。**1〜5 は済（2026-12-04）。** Apple 側（1〜3a）は nasa9084/capsulets のときに Kanaria の分と一緒に済ませた。4 の Environment はこのリポジトリにもある。チーム ID は `project.yml` に入れた:

1. [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) → Identifiers
   0. **Apple に登録する ID は、大文字小文字まで `project.yml` と合わせる**（Bundle ID は大文字小文字を区別して照合される）
   1. App IDs を登録（Explicit）: `tech.web-apps.wherebook`。Capabilities は何もオンにしない（App Group なし）
2. [App Store Connect](https://appstoreconnect.apple.com/) → アプリ → ＋ → 新規 App を作る。プラットフォーム iOS、言語は日本語、Bundle ID は上の `tech.web-apps.wherebook`、SKU は自由（例 `wherebook`）。名前は App Store に出す名前（ほかのアプリと重ねられない。使われていたら少し変える）
3. App Store Connect → ユーザとアクセス → 統合 → App Store Connect API → チームキー → ＋。名前は自由（例 `GitHub Actions`）、アクセスは **Admin**。作ったら次の 3 つを控える: キー ID、画面の上の Issuer ID、.p8 ファイル（**ダウンロードは 1 回だけ**）
3a. （不要になった）以前は archive が開発用プロファイルを作るため [Devices](https://developer.apple.com/account/resources/devices/list) に端末の登録が要った。いまの archive は署名しないので要らない
4. GitHub → Settings → Environments → New environment → 名前 `testflight`
   1. Deployment branches and tags → Selected branches → `main` だけを足す
   2. Environment secrets に 3 つ足す: `ASC_KEY_ID`（キー ID）、`ASC_ISSUER_ID`（Issuer ID）、`ASC_KEY_P8`（.p8 をテキストで開いた中身すべて。`-----BEGIN PRIVATE KEY-----` から `-----END PRIVATE KEY-----` まで）
   3. （任意）Required reviewers に自分を入れると、動かすたびに承認してから鍵が渡る
5. チーム ID（[Membership details](https://developer.apple.com/account#MembershipDetailsCard) の Team ID、10 文字）を伝える。`project.yml` の `APP_STORE_TEAM_ID` に入れる PR を作る（自分で書いてもよい）
6. Actions → 「Upload to TestFlight (Wherebook)」→ Run workflow（main）
7. 送ったビルドは App Store Connect の TestFlight に出る（処理に十数分かかる）。輸出規制の質問は `ITSAppUsesNonExemptEncryption = NO` で省ける。内部テスターに自分を足せば、TestFlight アプリから入れられる

うまくいかないとき:

- 「cloud-managed distribution certificates」の権限エラー: キーの役割が Admin か確かめる。Admin でも出るときは、Apple 側の権限の更新が要った例がある（[Forums 810658](https://developer.apple.com/forums/thread/810658)、Developer Technical Support に連絡して直った）
- 「No profiles for ...」: 手順 1 の App ID（大文字小文字まで）がそろっているか、チーム ID が合っているかを確かめる
- 「maximum number of certificates」: 以前の archive が作った開発用の証明書（Certificates の一覧で「Created via API」の Apple Development）がたまっている。使っていないものを Revoke する（App Store に出したアプリには影響しない）
- 「No suitable application records were found」: 手順 2 のアプリが無いか、Bundle ID が違う

- Xcode: 2026-04-28 から、App Store Connect に送るアプリは Xcode 26 以降・iOS 26 SDK 以降でのビルドが必要（[Upcoming requirements](https://developer.apple.com/news/upcoming-requirements/?id=04282026a)）。いまの CI は入っている最新の Xcode（27）を使うので満たす。最低 OS は iOS 17.0 で、求められている iOS 13 以上を満たす
- ビルドのとき「All interface orientations must be supported unless the app requires full screen」の警告が出る（iPhone 専用・縦向きだけにしているため）。App Store Connect に送るときに問題になるかは未確認

### プライバシー

- プライバシーマニフェスト: `Apps/LocationLogApp/PrivacyInfo.xcprivacy` を入れた（[Describing use of required reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)）。「追跡なし・収集なし」
  - コードの中で理由が要る API は UserDefaults だけ（アプリだけで読むもの、`CA92.1`）
  - ファイルの日時・起動からの時間・空き容量は使っていない（ファイルの大きさ `fileSizeKey` は対象外）
  - 未確認: 理由コードの文面と API の一覧は、Apple のページを直接開けず、Apple のページを写した一覧（[gist](https://gist.github.com/mironal/9169633fb09c06c2f8f781ebe01644b7)、2024-02）と [Microsoft の説明](https://learn.microsoft.com/dotnet/maui/ios/privacy-manifest)で確かめた。送信時に足りないと Apple からメールが来るので、そこで分かる
- 「App のプライバシー」の回答（**本人**）: 「収集」は端末の外に送ってアクセスできる状態にすることで、端末の中だけで扱うデータは「収集」に当たらない（[App privacy details](https://developer.apple.com/support/app-privacy-on-the-app-store)）。通信するコードがなく、データは端末の中だけなので「データの収集なし」で答えられる見込み
  - 記録するのは位置の点だけ（滞在は記録しない。以前の版の滞在の記録は起動時に消す）。足あとの位置の記録は端末の中だけ。バックアップの書き出しは、本人が「ファイル」で選んだ場所に保存するだけ

## 足あとのアプリ

| やること | だれ |
| --- | --- |
| 「常に」の許可を求める前に、何のために使うかを画面で説明する | コード |
| 審査メモで裏で位置を使う理由を書く（記録を見せる画面の案内も） | 本人 |
| 「使用中のみ」や「許可しない」でも使えることを実機で確かめる | 本人（実機） |

- 裏での実行は本来の目的（位置）にだけ使う（[2.5.4](https://developer.apple.com/app-store/review/guidelines/)）。位置情報は機能に直接関係するときだけ使い、目的をアプリの中で説明する（5.1.5）。説明の文（`NSLocation…UsageDescription`）は入っている
- 許可しない人にも別の手段を用意するよう求めている（5.1.1(iv)）。「使用中のみ」でも開いている間は記録できる、と設定の画面に書いてある
- （意見）裏で位置を常に使うアプリは、審査で理由や動画を求められることが多い。記録が端末の外に出ないことを審査メモに書くとよい

## データの引き継ぎ

有料のチームに切り替えると、同じ Bundle ID でも新しいアプリとして入る見込み（未確認）で、別のアプリからは互いの保存先を読めない。データはファイルの書き出し・読み込みで移す（自動の移行はしない）。

| アプリ | 書き出し・読み込み | 入らないもの |
| --- | --- | --- |
| 足あと | 足あとの設定 → バックアップ（今までどおり） | 記録の細かさの設定（選び直す） |

SideStore の Capsulets の「足あと」からは、そこのバックアップを書き出して、このアプリで読み込む。

## 実機・有料アカウントでしか確かめられないこと

- 「使用中のみ」での足あとの動き
- 書き出したファイルを別のアプリで読み込めること（「ファイル」・Google Drive 経由）
- CI からの署名と TestFlight への送信
