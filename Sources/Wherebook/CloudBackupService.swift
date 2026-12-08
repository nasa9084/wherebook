import BackgroundTasks
import Foundation
import SwiftData
import UIKit

/// A calendar month of records, saved to Google Drive or iCloud Drive as one file such as "2026-12.json.gz"
struct BackupMonth: Hashable, Comparable {
    let year: Int
    let month: Int

    init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    init(containing date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        year = parts.year ?? 1970
        month = parts.month ?? 1
    }

    var fileName: String { String(format: "%04ld-%02ld.json.gz", year, month) }

    var previous: BackupMonth { month == 1 ? BackupMonth(year: year - 1, month: 12) : BackupMonth(year: year, month: month - 1) }
    var next: BackupMonth { month == 12 ? BackupMonth(year: year + 1, month: 1) : BackupMonth(year: year, month: month + 1) }

    /// The first moment of the month, in local time
    func start(calendar: Calendar = .current) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: 1))
    }

    /// Every month from `first` through `last`
    static func range(from first: BackupMonth, through last: BackupMonth) -> [BackupMonth] {
        var months: [BackupMonth] = []
        var month = first
        while month <= last {
            months.append(month)
            month = month.next
        }
        return months
    }

    static func < (lhs: BackupMonth, rhs: BackupMonth) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }
}

extension LocationBackup {
    /// The records of one month, in the same format as the manual export (so the file can be imported as it is)
    @MainActor
    static func make(from context: ModelContext, month: BackupMonth, calendar: Calendar = .current) throws -> LocationBackup {
        guard let start = month.start(calendar: calendar), let end = month.next.start(calendar: calendar) else {
            return LocationBackup(exportedAt: Date(), points: [])
        }
        let descriptor = FetchDescriptor<LocationPoint>(
            predicate: #Predicate<LocationPoint> { $0.timestamp >= start && $0.timestamp < end },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        let points = try context.fetch(descriptor)
        return LocationBackup(
            exportedAt: Date(),
            points: points.map {
                LocationBackup.Point(
                    t: $0.timestamp.timeIntervalSince1970, lat: $0.latitude, lon: $0.longitude,
                    acc: $0.accuracy, bg: $0.recordedInBackground
                )
            }
        )
    }
}

/// Sends the monthly backup files to the chosen destination (Google Drive or iCloud Drive): when the scheduled time has passed (checked when the app opens,
/// when iOS wakes it for a location, and from a background app refresh), or right away from the settings screen
@MainActor
final class CloudBackupService: ObservableObject {
    static let shared = CloudBackupService()
    nonisolated static let taskIdentifier = "tech.web-apps.wherebook.backup"

    /// Wait this long after a failed automatic attempt before trying again
    static let retryInterval: TimeInterval = 15 * 60

    @Published private(set) var isRunning = false

    private let settings = CloudBackupSettings.shared
    private let auth = GoogleAuth.shared
    private let storage = SettingsStorage(prefix: "cloudBackup")

    /// Whether the chosen destination can be used now (signed in to Google, or to iCloud with iCloud Drive on)
    var isReady: Bool {
        switch settings.destination {
        case .googleDrive: auth.isSignedIn
        case .iCloudDrive: ICloudBackupStore.isAccountAvailable
        }
    }

    /// Saved as "completeFolderID" when every month has been saved to iCloud Drive (a Drive folder ID never looks like this).
    /// One key for both destinations: after switching, the new destination gets every month again, so no month is missing there
    nonisolated static let iCloudCompleteMarker = "icloud"

    /// Months to send. The first time a folder is used, every month that has records; after that, this month and last month
    static func monthsToSend(oldest: Date?, now: Date, sendEverything: Bool, calendar: Calendar = .current) -> [BackupMonth] {
        let current = BackupMonth(containing: now, calendar: calendar)
        guard sendEverything, let oldest else { return [current.previous, current] }
        let first = min(BackupMonth(containing: oldest, calendar: calendar), current.previous)
        return BackupMonth.range(from: first, through: current)
    }

    // MARK: - Triggers

    /// Start an automatic backup if one is due. Cheap to call often
    func runIfDue(now: Date = Date()) {
        guard settings.isDue(now: now), isReady, !isRunning else { return }
        if let lastAttempt = storage.date("lastAttempt"), now.timeIntervalSince(lastAttempt) < Self.retryInterval,
           lastAttempt > (settings.lastSuccess ?? .distantPast) {
            return
        }
        Task { await run(manual: false) }
    }

    /// Send now. A manual run ignores the Wi-Fi-only setting (the user asked for it explicitly).
    /// The Wi-Fi-only setting applies to Google Drive only: iCloud uploads are done by iOS under its own iCloud settings
    @discardableResult
    func run(manual: Bool) async -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        storage.setDate(Date(), "lastAttempt")
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Wherebook backup")
        defer {
            isRunning = false
            scheduleBackgroundRefresh()
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
            }
        }

        do {
            switch settings.destination {
            case .googleDrive: try await sendToGoogleDrive(manual: manual)
            case .iCloudDrive: try await saveToICloudDrive()
            }
            settings.lastSuccess = Date()
            settings.lastError = nil
            return true
        } catch {
            settings.lastError = Self.message(for: error)
            return false
        }
    }

    private func sendToGoogleDrive(manual: Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        let cellularAllowed = manual || !settings.wifiOnly
        configuration.allowsCellularAccess = cellularAllowed
        configuration.allowsExpensiveNetworkAccess = cellularAllowed
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let drive = GoogleDriveClient(auth: auth, session: session)
        let folder = try await resolveFolder(drive)
        let sendEverything = storage.string("completeFolderID") != folder
        let months = Self.monthsToSend(oldest: LocationStore.shared.oldestDate, now: Date(), sendEverything: sendEverything)
        for month in months {
            try Task.checkCancellation()
            let backup = try LocationBackup.make(from: LocationStore.shared.modelContext, month: month)
            guard !backup.points.isEmpty else { continue }
            try await drive.upload(backup.fileData(), name: month.fileName, mimeType: "application/gzip", folder: folder)
        }
        storage.set(folder, "completeFolderID")
    }

    /// Write the monthly files to iCloud Drive › Wherebook. iOS uploads them afterwards
    private func saveToICloudDrive() async throws {
        let store = try await ICloudBackupStore.open()
        // Everything again if the last complete run went elsewhere, or if the folder was emptied
        var sendEverything = storage.string("completeFolderID") != Self.iCloudCompleteMarker
        if !sendEverything {
            sendEverything = try await !store.hasBackupFiles()
        }
        let months = Self.monthsToSend(oldest: LocationStore.shared.oldestDate, now: Date(), sendEverything: sendEverything)
        for month in months {
            try Task.checkCancellation()
            let backup = try LocationBackup.make(from: LocationStore.shared.modelContext, month: month)
            guard !backup.points.isEmpty else { continue }
            try await store.save(backup.fileData(), name: month.fileName)
        }
        storage.set(Self.iCloudCompleteMarker, "completeFolderID")
    }

    /// The destination folder. A folder found before is reused while the path setting is unchanged,
    /// even if the user moved it in Drive; if it was deleted or trashed, the path is looked up (and created) again
    private func resolveFolder(_ drive: GoogleDriveClient) async throws -> String {
        let path = settings.folderComponents
        let pathKey = path.joined(separator: "/")
        if storage.string("folderPath") == pathKey, let id = storage.string("folderID"), try await drive.folderIsUsable(id: id) {
            return id
        }
        let id = try await drive.folder(path: path)
        storage.set(id, "folderID")
        storage.set(pathKey, "folderPath")
        return id
    }

    static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            if urlError.networkUnavailableReason == .cellular || urlError.networkUnavailableReason == .expensive {
                return String(localized: "Wi-Fi につながっていないので、つながってから送ります。")
            }
            if urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost || urlError.code == .timedOut {
                return String(localized: "インターネットにつながらなかったので、あとでもう一度送ります。")
            }
            if urlError.code == .cancelled {
                return String(localized: "送っている途中で止まりました。あとでもう一度送ります。")
            }
        }
        if let iCloudError = error as? ICloudBackupStore.ICloudError {
            return iCloudError.localizedDescription
        }
        if error is CancellationError {
            return String(localized: "送っている途中で止まりました。あとでもう一度送ります。")
        }
        return String(localized: "送れませんでした: \(error.localizedDescription)")
    }

    // MARK: - Background app refresh

    /// Must be called before the app finishes launching (from the App's init)
    nonisolated static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            MainActor.assumeIsolated {
                CloudBackupService.shared.handle(task)
            }
        }
    }

    private func handle(_ task: BGTask) {
        guard settings.isDue(), isReady else {
            scheduleBackgroundRefresh()
            task.setTaskCompleted(success: true)
            return
        }
        let work = Task { await run(manual: false) }
        task.expirationHandler = { work.cancel() }
        Task {
            let success = await work.value
            task.setTaskCompleted(success: success)
        }
    }

    /// Ask iOS for a background refresh at the next scheduled time (iOS decides when it actually runs)
    func scheduleBackgroundRefresh(now: Date = Date()) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        guard settings.isEnabled, isReady else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = settings.isDue(now: now)
            ? now.addingTimeInterval(Self.retryInterval)
            : settings.schedule.nextOccurrence(after: now)
        try? BGTaskScheduler.shared.submit(request)
    }
}
