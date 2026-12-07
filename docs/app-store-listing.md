# App Store listing (draft)

What to enter in App Store Connect for the first release. The app's UI is Japanese only, so the listing is Japanese (primary language) and the review notes are in English. Everything here is a draft for the owner to adjust; limits are from App Store Connect's field help.

## App information

| Field | Value |
| --- | --- |
| Name (30 characters) | Wherebook |
| Subtitle (30 characters) | 通った場所を、地図と日時で見返す |
| Primary category | Navigation（ナビゲーション） |
| Secondary category | Travel（旅行） |
| Content rights | Does not contain third-party content (map tiles come from Apple Maps through MapKit) |
| Age rating | Answer "None" / "No" to every question; expected to be 4+ (opinion) |
| Privacy policy URL | https://privacy.web-apps.tech/#wherebook |
| Support URL | https://wherebook.web-apps.tech/ |
| Marketing URL (optional) | https://wherebook.web-apps.tech/ |
| Copyright | 2026 Masahiro Nomiya |
| Availability | Japan only to start with (opinion: the UI is Japanese only) |
| Price | Free |

(opinion) Navigation vs. Lifestyle: location-history apps are usually listed under Navigation or Travel; Lifestyle is also reasonable. The category can be changed later with a new version.

## Version information (1.0)

### Promotional text (170 characters; can be changed without a new version)

いつ、どこを通ったか。iPhone が自動で記録して、地図と日時からいつでも見返せます。記録はこの iPhone の中に保存。自分の Google Drive への自動バックアップもできます。

### Description (4000 characters)

Wherebook は、通った場所をバックグラウンドで記録して、あとから地図と日時で見返せるアプリです。

「あの日はどこに寄ったっけ」「この場所に来たのはいつだったか」を、自分の記録からすぐに調べられます。

■ 時間から調べる
日付と時刻の範囲を選ぶと、その間に通った道のりを地図に表示します。スライダーで時間を動かせば、どこにいたかを順に追えます。

■ 地図から調べる
地図を動かして調べたい場所を中心に合わせ、範囲（100 m〜1 km）を選ぶと、そこにいた日時の一覧を表示します。日時を選ぶと、その前後の移動を「時間から」で確認できます。

■ 記録の細かさを選べる
・移動のあらまし：数百 m〜数 km おきに記録します。バッテリー消費はごく小さめです。
・通った道まで：移動中は約 20 m おきに記録します。止まっている間の GPS の休止は iOS に任せます。
アプリを閉じている間も記録を続けるには、位置情報を「常に」許可してください。「使用中のみ」でも、アプリを開いている間は記録できます。

■ 記録はこの iPhone の中に
記録は端末の中に保存し、開発者のサーバーには送りません。アカウント登録も不要です。

■ バックアップ
・すべての記録を 1 つのファイルに書き出して、「ファイル」で選んだ場所に保存できます。読み込むと、まだない記録だけが追加されます。
・自分の Google Drive へ、月ごとのファイルで自動バックアップできます（毎日・毎週・毎月、時刻も指定可。Wi-Fi のときだけ送る設定もあります）。Wherebook が見られるのは、Wherebook が作ったフォルダとファイルだけです。

■ 古い記録の整理
1 年より前の記録や、すべての記録をまとめて削除できます。

※ バックグラウンドでの位置情報の利用は、バッテリーの消費につながることがあります。

### Keywords (100 characters, comma-separated, no spaces)

位置情報,記録,ログ,ライフログ,移動履歴,行動記録,足あと,タイムライン,GPS,地図,ロケーション,どこ行った,思い出

(The app name and category words are indexed anyway, so they are not repeated here.)

### What's new

Leave empty for the first version (it is not shown for 1.0).

## Screenshots

- Required (as of 2026-12): **iPhone with Dynamic Island (medium display)**, 1179 × 2556 or 1206 × 2622 portrait, 1 to 10 images. The large-display set (1260 × 2736, 1290 × 2796 or 1320 × 2868) is optional. Each image must go to the slot of its own size, or App Store Connect rejects it as an invalid size ([Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/screenshot-specifications))
- iPhone Duo screenshots (1398 × 2034 outer, 2007 × 2853 inner) are optional for now; the page says they become required from April 2027 for apps built with the iOS 27.1 SDK or later
- Taken in CI with made-up records: Actions → Screenshots → Run workflow. The `screenshots-medium` artifact is the required set, `screenshots-large` the large-display one
- Set (5 images): the by-time screen with a day's route; the by-map search; the recording-detail settings; the per-day counts; the Google Drive backup settings

## App Review information

- Sign-in required: No (the app works without any account; the Google sign-in is only for the optional backup)
- Contact: the owner's name, phone and email (entered in App Store Connect; not written here)

### Notes (English)

Wherebook records the user's location in the background and lets them look back at where they have been, by time range or by place on a map. It is a personal location history; it has no account and no server of its own.

Why background location ("Always"): recording continues while the app is closed. The app uses significant-change location monitoring (and, in the "detailed" mode, CLLocationUpdate live updates with a CLBackgroundActivitySession while moving) only to record location points. Nothing else runs in the background except the optional backup described below. With "While Using", the app still records while it is open; with "Don't Allow", the app can still show previously recorded or imported data.

Where the data goes: records are stored only on the device. They leave it only when the user (a) exports a backup file to a location they choose in Files, or (b) signs in with Google and turns on the automatic backup, which uploads monthly files directly to the user's own Google Drive (scope drive.file; only files the app created). The developer never receives any data.

How to try it (the UI is in Japanese):
1. Tap the gear icon at the top right to open Settings.
2. Under 記録の細かさ (recording detail), choose 通った道まで (detailed) or 移動のあらまし (coarse), and allow location access ("Always" for background recording).
3. Move around (or simulate a route), then go back. The 時間から (by time) tab shows the route for the selected time range on the map; in the 地図から (by place) tab, move the map so the place is under the "+" in the center, pick a radius, and tap この場所にいた日時を探す (find when I was here) to list the times; tapping one opens that time range in the by-time tab.
4. Optional: Settings → Google Drive へ自動でバックアップ → Google でログイン, then 今すぐバックアップ (back up now).

Privacy policy: https://privacy.web-apps.tech/#wherebook
