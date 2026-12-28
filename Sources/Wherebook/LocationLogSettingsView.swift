import CoreLocation
import SwiftUI

/// Recording detail, location permission, and the number of accumulated records and deleting them
struct LocationLogSettingsView: View {
    @ObservedObject private var recorder = LocationRecorder.shared

    @State private var pointCount = 0
    @State private var oldestDate: Date?
    @State private var isConfirmingDeleteOld = false
    @State private var isConfirmingDeleteAll = false
    @State private var backupDocument: LocationBackupDocument?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var backupMessage: String?
    /// A backup is being written or read (done off the main thread; the buttons wait for it)
    @State private var isBackupWorking = false
    @AppStorage("locationLog.lastBackup") private var lastBackup = 0.0

    var body: some View {
        Form {
            Section {
                Picker("記録の細かさ", selection: $recorder.mode) {
                    ForEach(LocationRecorder.Mode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("記録の細かさ")
            } footer: {
                Text(recorder.mode.detail)
            }

            if recorder.mode == .detailed, recorder.activityTrial == .off {
                Section {
                    Toggle("記録中の表示を出す", isOn: $recorder.showsIndicator)
                } footer: {
                    if recorder.showsIndicator {
                        Text("アプリを閉じている間、ダイナミックアイランド（ステータスバー）に位置情報を使用中の表示が出ます。")
                    } else {
                        Text("表示を出さない方法で記録します。止まっている間は iOS が GPS を休ませ、大きく動いたときに再開するため、動き出しの数百 m は記録されないことがあります。位置情報が「使用中のみ」の許可だと、iOS が表示を出します。")
                    }
                }
            }

            if recorder.mode == .detailed {
                Section {
                    Picker("Live Activity（試作）", selection: $recorder.activityTrial) {
                        ForEach(LocationRecorder.ActivityTrial.allCases) { trial in
                            Text(trial.title).tag(trial)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if recorder.activityTrial == .activityOnly, let date = recorder.lastFallback {
                        LabeledContent("通常の記録に切り替わった日時", value: LocationQueries.dateTimeText(date))
                    }
                } header: {
                    Text("Live Activity（試作）")
                } footer: {
                    Text("今日の移動距離をダイナミックアイランドとロック画面に出します。8時間たつか、ロック画面で消すと終わり、次にアプリを開いたときにまた出ます。")
                }
            }

            Section {
                LabeledContent("位置情報の許可", value: authorizationText)
                if recorder.authorization == .notDetermined || recorder.authorization == .authorizedWhenInUse {
                    Button("許可を求める") {
                        recorder.requestAuthorizationIfNeeded()
                    }
                }
                Button("iOS の設定を開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } footer: {
                Text("アプリを閉じている間も記録するには、位置情報を「常に」許可する必要があります。「使用中のみ」では、アプリを開いている間しか記録されません。")
            }

            Section("記録") {
                LabeledContent("記録した点", value: String(localized: "\(pointCount)件"))
                LabeledContent("保存場所", value: LocationStore.shared.storeLocationText)
                if let status = LocationStore.shared.statusText {
                    Text(status)
                        .font(.lineSeed(.footnote))
                        .foregroundStyle(.secondary)
                }
                if let oldestDate {
                    LabeledContent("いちばん古い記録", value: LocationQueries.dateText(oldestDate))
                }
                NavigationLink("最近記録した点を見る") {
                    LocationPointListView()
                }
                NavigationLink("1日ごとの記録数を見る") {
                    DailyCountListView()
                }
            }

            Section {
                Button("バックアップを書き出す") {
                    Task { await exportBackup() }
                }
                .disabled(isBackupWorking)
                Button("バックアップから読み込む") {
                    isImporting = true
                }
                .disabled(isBackupWorking)
                if isBackupWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("処理しています…")
                            .foregroundStyle(.secondary)
                    }
                }
                if lastBackup > 0 {
                    LabeledContent(
                        "最後に書き出した日",
                        value: LocationQueries.dateText(Date(timeIntervalSince1970: lastBackup))
                    )
                }
                NavigationLink("Google Drive・iCloud へ自動でバックアップ") {
                    CloudBackupSettingsView()
                }
                NavigationLink("Pathtraq から移行") {
                    PathtraqImportView()
                }
                if let backupMessage {
                    Text(backupMessage)
                        .font(.lineSeed(.footnote))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("バックアップ")
            } footer: {
                Text("すべての記録を 1 つのファイルにして、「ファイル」で選んだ場所（Google Drive、iCloud Drive など）に保存します。読み込むと、いまの記録にない分だけが足されます。自動バックアップの月ごとのファイルも、まとめて選んで読み込めます。")
            }

            Section {
                Button("1年より前の記録を削除", role: .destructive) {
                    isConfirmingDeleteOld = true
                }
                Button("すべての記録を削除", role: .destructive) {
                    isConfirmingDeleteAll = true
                }
            } footer: {
                Text("記録はこの iPhone の中に保存しています。外に出るのは、上のバックアップを書き出したときと、Google Drive・iCloud Drive への自動バックアップを使うときだけです。")
            }

            Section("このアプリについて") {
                Link("プライバシーポリシー", destination: URL(string: "https://privacy.web-apps.tech/#wherebook")!)
                Link("サポート・お問い合わせ", destination: URL(string: "https://wherebook.web-apps.tech/")!)
                Link("ご意見・不具合を送る", destination: FeedbackLink.url)
                LabeledContent("バージョン", value: appVersion)
                NavigationLink("フォントのライセンス") {
                    FontLicenseView()
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("1年より前の記録を削除しますか？", isPresented: $isConfirmingDeleteOld, titleVisibility: .visible) {
            Button("削除", role: .destructive) {
                let cutoff = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
                LocationStore.shared.delete(before: cutoff)
                reloadCounts()
            }
        } message: {
            Text("元に戻せません。")
        }
        .confirmationDialog("すべての記録を削除しますか？", isPresented: $isConfirmingDeleteAll, titleVisibility: .visible) {
            Button("すべて削除", role: .destructive) {
                LocationStore.shared.deleteAll()
                reloadCounts()
            }
        } message: {
            Text("元に戻せません。")
        }
        .onAppear(perform: reloadCounts)
        .fileExporter(
            isPresented: $isExporting,
            document: backupDocument,
            contentType: .gzip,
            defaultFilename: backupFilename
        ) { result in
            switch result {
            case .success:
                lastBackup = Date().timeIntervalSince1970
                backupMessage = String(localized: "書き出しました。")
            case .failure(let error):
                backupMessage = String(localized: "書き出せませんでした: \(error.localizedDescription)")
            }
            backupDocument = nil
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.gzip, .json], allowsMultipleSelection: true) { result in
            Task { await importBackup(result) }
        }
    }

    /// "1.0 (110)"
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var backupFilename: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "wherebook-\(formatter.string(from: Date())).json"
    }

    private func exportBackup() async {
        isBackupWorking = true
        backupMessage = nil
        defer { isBackupWorking = false }
        do {
            backupDocument = LocationBackupDocument(data: try await LocationStore.shared.exportBackupData())
            isExporting = true
        } catch {
            backupMessage = String(localized: "書き出せませんでした: \(error.localizedDescription)")
        }
    }

    private func importBackup(_ result: Result<[URL], Error>) async {
        isBackupWorking = true
        backupMessage = nil
        defer { isBackupWorking = false }
        do {
            var added = 0
            var dropped = 0
            // Several files can be chosen at once (the monthly files of the automatic backup)
            for url in try result.get() {
                // The procedure for reading a file outside the app that was chosen in "Files"
                let isScoped = url.startAccessingSecurityScopedResource()
                defer {
                    if isScoped {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                // Reject files that are too large before reading (so the app does not run out of memory and crash)
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= LocationBackup.maxFileSize else { throw LocationBackup.BackupError.tooLarge }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let (addedHere, droppedHere) = try await LocationStore.shared.importBackup(fileData: data)
                added += addedHere
                dropped += droppedHere
                if addedHere > 0 {
                    // Months that are no longer re-sent may have new points: send every month again next time
                    CloudBackupService.markIncomplete()
                }
            }
            backupMessage = String(localized: "読み込みました（点 \(added)件を追加）。")
                + (dropped > 0 ? String(localized: "値がおかしい記録 \(dropped)件は読み込みませんでした。") : "")
            reloadCounts()
        } catch {
            backupMessage = String(localized: "読み込めませんでした: \(error.localizedDescription)")
            reloadCounts()
        }
    }

    private var authorizationText: String {
        switch recorder.authorization {
        case .authorizedAlways: String(localized: "常に")
        case .authorizedWhenInUse: String(localized: "使用中のみ")
        case .denied: String(localized: "許可しない")
        case .restricted: String(localized: "制限あり")
        case .notDetermined: String(localized: "未設定")
        @unknown default: String(localized: "不明")
        }
    }

    private func reloadCounts() {
        let store = LocationStore.shared
        pointCount = store.pointCount
        oldestDate = store.oldestDate
    }
}

/// List the recorded points newest first (a screen to check that recording is working properly)
struct LocationPointListView: View {
    @State private var points: [LocationPoint] = []

    var body: some View {
        List(points) { point in
            VStack(alignment: .leading, spacing: 2) {
                Text(LocationQueries.preciseText(point.timestamp))
                Text(detail(for: point))
                    .font(.lineSeed(.footnote))
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("最近記録した点")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            points = LocationStore.shared.recentPoints(limit: 300)
        }
    }

    private func detail(for point: LocationPoint) -> String {
        // Points moved from another app have no accuracy (saved as a negative value)
        guard point.accuracy >= 0 else {
            return point.recordedInBackground
                ? String(localized: "誤差 不明・アプリを閉じている間に記録")
                : String(localized: "誤差 不明・アプリを開いている間に記録")
        }
        let meters = LocationQueries.safeInt(point.accuracy)
        return point.recordedInBackground
            ? String(localized: "誤差 約\(meters) m・アプリを閉じている間に記録")
            : String(localized: "誤差 約\(meters) m・アプリを開いている間に記録")
    }
}
