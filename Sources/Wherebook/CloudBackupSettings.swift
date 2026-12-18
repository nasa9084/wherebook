import AuthenticationServices
import Combine
import Foundation
import SwiftUI

/// When automatic cloud backups run
struct CloudBackupSchedule: Equatable {
    enum Frequency: String, CaseIterable, Identifiable {
        case daily
        case weekly
        case monthly

        var id: String { rawValue }

        var title: String {
            switch self {
            case .daily: String(localized: "毎日")
            case .weekly: String(localized: "毎週")
            case .monthly: String(localized: "毎月")
            }
        }
    }

    var frequency: Frequency = .daily
    var hour = 3
    var minute = 0
    /// 1 = Sunday ... 7 = Saturday (Calendar's weekday)
    var weekday = 1
    /// 1...31. In months without that day, the last day of the month is used
    var dayOfMonth = 1

    /// The latest scheduled time at or before `now`
    func latestOccurrence(onOrBefore now: Date, calendar: Calendar = .current) -> Date? {
        switch frequency {
        case .daily:
            for daysBack in 0...1 {
                if let time = time(onDayOffset: -daysBack, from: now, calendar: calendar), time <= now {
                    return time
                }
            }
        case .weekly:
            for daysBack in 0...7 {
                guard let time = time(onDayOffset: -daysBack, from: now, calendar: calendar) else { continue }
                if calendar.component(.weekday, from: time) == weekday, time <= now {
                    return time
                }
            }
        case .monthly:
            for monthsBack in 0...1 {
                if let time = monthlyTime(monthOffset: -monthsBack, from: now, calendar: calendar), time <= now {
                    return time
                }
            }
        }
        return nil
    }

    /// The first scheduled time after `now`
    func nextOccurrence(after now: Date, calendar: Calendar = .current) -> Date? {
        switch frequency {
        case .daily:
            for days in 0...1 {
                if let time = time(onDayOffset: days, from: now, calendar: calendar), time > now {
                    return time
                }
            }
        case .weekly:
            for days in 0...7 {
                guard let time = time(onDayOffset: days, from: now, calendar: calendar) else { continue }
                if calendar.component(.weekday, from: time) == weekday, time > now {
                    return time
                }
            }
        case .monthly:
            for months in 0...1 {
                if let time = monthlyTime(monthOffset: months, from: now, calendar: calendar), time > now {
                    return time
                }
            }
        }
        return nil
    }

    /// Whether a backup should run now: never backed up yet, or the last success was before the latest scheduled time
    func isDue(lastSuccess: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard let lastSuccess else { return true }
        guard let latest = latestOccurrence(onOrBefore: now, calendar: calendar) else { return false }
        return lastSuccess < latest
    }

    private func time(onDayOffset days: Int, from now: Date, calendar: Calendar) -> Date? {
        guard let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    private func monthlyTime(monthOffset months: Int, from now: Date, calendar: Calendar) -> Date? {
        let thisMonth = calendar.dateComponents([.year, .month], from: now)
        guard let monthStart = calendar.date(from: thisMonth),
              let month = calendar.date(byAdding: .month, value: months, to: monthStart),
              let days = calendar.range(of: .day, in: .month, for: month)
        else { return nil }
        let day = min(max(dayOfMonth, 1), days.count)
        guard let date = calendar.date(byAdding: .day, value: day - 1, to: month) else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date)
    }
}

/// Where automatic backups go
enum CloudBackupDestination: String, CaseIterable, Identifiable {
    case googleDrive
    case iCloudDrive

    var id: String { rawValue }

    /// Product names, the same in every language
    var title: String {
        switch self {
        case .googleDrive: "Google Drive"
        case .iCloudDrive: "iCloud Drive"
        }
    }
}

/// Settings for automatic backups to Google Drive or iCloud Drive, saved in UserDefaults under "cloudBackup."
@MainActor
final class CloudBackupSettings: ObservableObject {
    static let shared = CloudBackupSettings()
    nonisolated static let defaultFolderName = "Wherebook"

    private let storage: SettingsStorage

    @Published var isEnabled: Bool { didSet { storage.setBool(isEnabled, "enabled") } }
    /// Changing it clears the last success, so the new destination gets a backup at the next chance rather than at the next scheduled time
    @Published var destination: CloudBackupDestination {
        didSet {
            storage.set(destination.rawValue, "destination")
            if destination != oldValue {
                lastSuccess = nil
                lastError = nil
            }
        }
    }
    @Published var folderName: String { didSet { storage.set(folderName, "folderName") } }
    @Published var wifiOnly: Bool { didSet { storage.setBool(wifiOnly, "wifiOnly") } }
    @Published var schedule: CloudBackupSchedule { didSet { saveSchedule() } }
    @Published var lastSuccess: Date? { didSet { storage.setDate(lastSuccess, "lastSuccess") } }
    @Published var lastError: String? { didSet { storage.set(lastError, "lastError") } }

    /// The folder path actually used, cleaned up (see cleanFolderPath)
    var effectiveFolderName: String {
        Self.cleanFolderPath(folderName)
    }

    /// The folders to go down through from My Drive, e.g. ["backups", "wherebook"]
    var folderComponents: [String] {
        Self.folderComponents(folderName)
    }

    init(storage: SettingsStorage = SettingsStorage(prefix: "cloudBackup")) {
        self.storage = storage
        isEnabled = storage.bool("enabled") ?? false
        // Google Drive when never chosen (it was the only destination before iCloud Drive was added)
        destination = storage.string("destination").flatMap(CloudBackupDestination.init(rawValue:)) ?? .googleDrive
        folderName = storage.string("folderName") ?? Self.defaultFolderName
        wifiOnly = storage.bool("wifiOnly") ?? true
        lastSuccess = storage.date("lastSuccess")
        lastError = storage.string("lastError")
        var schedule = CloudBackupSchedule()
        if let raw = storage.string("frequency"), let frequency = CloudBackupSchedule.Frequency(rawValue: raw) {
            schedule.frequency = frequency
        }
        schedule.hour = Self.clamp(storage.int("hour"), 0...23, default: schedule.hour)
        schedule.minute = Self.clamp(storage.int("minute"), 0...59, default: schedule.minute)
        schedule.weekday = Self.clamp(storage.int("weekday"), 1...7, default: schedule.weekday)
        schedule.dayOfMonth = Self.clamp(storage.int("dayOfMonth"), 1...31, default: schedule.dayOfMonth)
        self.schedule = schedule
    }

    func isDue(now: Date = Date()) -> Bool {
        isEnabled && schedule.isDue(lastSuccess: lastSuccess, now: now)
    }

    /// The deepest folder path allowed
    nonisolated static let maxFolderDepth = 5

    /// Split a path like "backups/wherebook" into folder names. Blank parts are dropped, each name is trimmed
    /// and cut to 100 characters, and at most maxFolderDepth levels are kept. Empty means the default folder
    nonisolated static func folderComponents(_ path: String) -> [String] {
        let parts = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [defaultFolderName] : Array(parts.prefix(maxFolderDepth))
    }

    nonisolated static func cleanFolderPath(_ path: String) -> String {
        folderComponents(path).joined(separator: "/")
    }

    private func saveSchedule() {
        storage.set(schedule.frequency.rawValue, "frequency")
        storage.setInt(schedule.hour, "hour")
        storage.setInt(schedule.minute, "minute")
        storage.setInt(schedule.weekday, "weekday")
        storage.setInt(schedule.dayOfMonth, "dayOfMonth")
    }

    private static func clamp(_ value: Int?, _ range: ClosedRange<Int>, default fallback: Int) -> Int {
        guard let value, range.contains(value) else { return fallback }
        return value
    }
}

/// Settings screen for automatic backups to Google Drive or iCloud Drive
struct CloudBackupSettingsView: View {
    @ObservedObject private var settings = CloudBackupSettings.shared
    @ObservedObject private var auth = GoogleAuth.shared
    @ObservedObject private var service = CloudBackupService.shared
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @State private var accountMessage: String?
    @State private var isConfirmingSignOut = false
    @State private var iCloudAvailable = ICloudBackupStore.isAccountAvailable

    var body: some View {
        Form {
            Section {
                Picker("保存先", selection: $settings.destination) {
                    ForEach(CloudBackupDestination.allCases) { destination in
                        Text(destination.title).tag(destination)
                    }
                }
            } footer: {
                Text("保存先を変えると、次の機会に新しい保存先へすべての月を送ります（前の保存先のファイルはそのまま残ります）。")
            }

            switch settings.destination {
            case .googleDrive:
                googleAccountSection
            case .iCloudDrive:
                iCloudSection
            }

            Section {
                Toggle("自動でバックアップする", isOn: $settings.isEnabled)
                Button(service.isRunning ? String(localized: "送っています…") : String(localized: "今すぐバックアップ")) {
                    Task { await service.run(manual: true) }
                }
                .disabled(!service.isReady || service.isRunning)
            } footer: {
                switch settings.destination {
                case .googleDrive:
                    Text("記録を月ごとのファイル（「2026-12.json.gz」など）にして、Google Drive の指定したフォルダへ送ります。そのフォルダに初めて送るときはすべての月を、それからは今月と先月のファイルを送るたびに新しくします。「今すぐバックアップ」は Wi-Fi の設定にかかわらず送ります。")
                        + Text("月は協定世界時（UTC）で区切ります。")
                case .iCloudDrive:
                    Text("記録を月ごとのファイル（「2026-12.json.gz」など）にして、iCloud Drive の「Wherebook」フォルダに保存します。初めて保存するときと、フォルダが空のときはすべての月を、それからは今月と先月のファイルを保存するたびに新しくします。")
                        + Text("月は協定世界時（UTC）で区切ります。")
                }
            }

            if settings.destination == .googleDrive {
                Section {
                    TextField(CloudBackupSettings.defaultFolderName, text: $settings.folderName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("フォルダ")
                } footer: {
                    Text("マイドライブからの場所を「backups/wherebook」のように「/」で区切って書くと、その順にフォルダを作ってその中に送ります（\(CloudBackupSettings.maxFolderDepth)階層まで）。変えると、次からは新しい場所に送ります（前のフォルダはそのまま残ります）。Wherebook が作ったフォルダしか使えないので、同じ名前のフォルダを自分で作ってあっても、別に作られます。Wherebook が作ったフォルダは、Google Drive で別の場所へ移したり名前を変えたりしても、ここを変えない限りそのまま使い続けます。ゴミ箱に入れたり削除したりすると、次に送るときにここに書いた場所へもう一度作ります。")
                }
            }

            Section {
                Picker("頻度", selection: $settings.schedule.frequency) {
                    ForEach(CloudBackupSchedule.Frequency.allCases) { frequency in
                        Text(frequency.title).tag(frequency)
                    }
                }
                switch settings.schedule.frequency {
                case .daily:
                    EmptyView()
                case .weekly:
                    Picker("曜日", selection: $settings.schedule.weekday) {
                        ForEach(1...7, id: \.self) { weekday in
                            Text(Self.weekdayName(weekday)).tag(weekday)
                        }
                    }
                case .monthly:
                    Picker("日付", selection: $settings.schedule.dayOfMonth) {
                        ForEach(1...31, id: \.self) { day in
                            Text("\(day)日").tag(day)
                        }
                    }
                }
                DatePicker("時刻", selection: timeBinding, displayedComponents: .hourAndMinute)
                if settings.destination == .googleDrive {
                    Toggle("Wi-Fi のときだけ", isOn: $settings.wifiOnly)
                }
            } header: {
                Text("タイミング")
            } footer: {
                Text(timingFooter)
            }

            Section("状態") {
                if settings.isEnabled, !service.isReady {
                    Text(settings.destination == .googleDrive
                         ? String(localized: "Google でログインすると、自動バックアップが始まります。")
                         : String(localized: "iCloud にサインインすると、自動バックアップが始まります。"))
                        .font(.lineSeed(.footnote))
                        .foregroundStyle(.orange)
                }
                LabeledContent("最後に送った日時", value: settings.lastSuccess.map(LocationQueries.dateTimeText) ?? String(localized: "まだありません"))
                if settings.isEnabled, let next = settings.schedule.nextOccurrence(after: Date()) {
                    LabeledContent("次の予定", value: LocationQueries.dateTimeText(next))
                }
                if let lastError = settings.lastError {
                    Text(lastError)
                        .font(.lineSeed(.footnote))
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("自動バックアップ")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("ログアウトしますか？", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
            Button("ログアウト", role: .destructive) {
                Task {
                    await auth.signOut()
                    service.scheduleBackgroundRefresh()
                    accountMessage = nil
                }
            }
        } message: {
            Text("自動バックアップは、もう一度ログインするまで止まります。")
        }
        .onChange(of: settings.isEnabled) {
            service.scheduleBackgroundRefresh()
            service.runIfDue()
        }
        .onChange(of: settings.destination) {
            service.scheduleBackgroundRefresh()
            service.runIfDue()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUbiquityIdentityDidChange)) { _ in
            iCloudAvailable = ICloudBackupStore.isAccountAvailable
            service.scheduleBackgroundRefresh()
        }
        .onAppear {
            iCloudAvailable = ICloudBackupStore.isAccountAvailable
        }
        .onDisappear {
            // Save the cleaned-up name so the screen shows what is actually used
            let cleaned = settings.effectiveFolderName
            if settings.folderName != cleaned {
                settings.folderName = cleaned
            }
            service.scheduleBackgroundRefresh()
        }
    }

    private var googleAccountSection: some View {
        Section {
            if auth.isSignedIn {
                LabeledContent("Google アカウント", value: String(localized: "ログイン済み"))
                Button("ログアウト", role: .destructive) {
                    isConfirmingSignOut = true
                }
            } else {
                Button("Google でログイン") {
                    Task { await signIn() }
                }
            }
            if let accountMessage {
                Text(accountMessage)
                    .font(.lineSeed(.footnote))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Google アカウント")
        } footer: {
            Text("Wherebook が見られるのは、Wherebook が Google Drive に作ったフォルダとファイルだけです。ほかのファイルは見えません。ログアウトすると、Wherebook と Google アカウントの連携を解除します（Drive に送ったファイルは残ります）。")
        }
    }

    private var iCloudSection: some View {
        Section {
            LabeledContent("iCloud Drive", value: iCloudAvailable ? String(localized: "使えます") : String(localized: "使えません"))
            if !iCloudAvailable {
                Text("iOS の「設定」で iCloud にサインインし、iCloud Drive をオンにしてください。")
                    .font(.lineSeed(.footnote))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("iCloud")
        } footer: {
            Text("「ファイル」アプリの「iCloud Drive」→「Wherebook」フォルダに保存します。Wherebook が書き込むのはこの iPhone の中までで、iCloud へのアップロードは iOS が行います（モバイル通信を使うかどうかは、iOS の iCloud の設定に従います）。保存先のファイルは、ほかの Apple のデバイスからも見られます。")
        }
    }

    private func signIn() async {
        let request = GoogleAuth.makeRequest()
        do {
            let callback = try await webAuthenticationSession.authenticate(
                using: request.url, callbackURLScheme: GoogleAuth.callbackScheme
            )
            try await auth.completeSignIn(callback: callback, request: request)
            accountMessage = nil
            service.scheduleBackgroundRefresh()
            service.runIfDue()
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            accountMessage = nil
        } catch GoogleAuth.AuthError.cancelled {
            accountMessage = nil
        } catch {
            accountMessage = error.localizedDescription
        }
    }

    private var timingFooter: String {
        var text = String(localized: "iOS ではアプリを決まった時刻に起こせないので、指定した時刻を過ぎてから、アプリを開いたときや裏で起こされたときに送ります。")
        if settings.schedule.frequency == .monthly {
            text += String(localized: "その月にない日付（31日など）を選ぶと、月末に送ります。")
        }
        if settings.destination == .googleDrive, settings.wifiOnly {
            text += String(localized: "Wi-Fi につながっていないときは、つながるまで待ちます。")
        }
        return text
    }

    private var timeBinding: Binding<Date> {
        Binding {
            Calendar.current.date(
                bySettingHour: settings.schedule.hour, minute: settings.schedule.minute, second: 0, of: Date()
            ) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            settings.schedule.hour = parts.hour ?? 0
            settings.schedule.minute = parts.minute ?? 0
        }
    }

    private static func weekdayName(_ weekday: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        return calendar.weekdaySymbols[weekday - 1]
    }
}
