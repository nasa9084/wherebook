import BackgroundTasks
import CryptoKit
import Foundation
import SwiftData
import UIKit

/// A calendar month of records, saved to Google Drive or iCloud Drive as one file such as "2026-12.json.gz".
/// Months are split in UTC, so a point belongs to the same file wherever the iPhone is. With local months, a point
/// near the turn of a month moved to another month's file after travelling across time zones, and could end up in
/// a file that was no longer re-sent (in no file at all)
struct BackupMonth: Hashable, Comparable {
    let year: Int
    let month: Int

    /// The calendar that splits records into monthly files: Gregorian, UTC
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    init(containing date: Date, calendar: Calendar = BackupMonth.calendar) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        year = parts.year ?? 1970
        month = parts.month ?? 1
    }

    var fileName: String { String(format: "%04ld-%02ld.json.gz", year, month) }

    var previous: BackupMonth { month == 1 ? BackupMonth(year: year - 1, month: 12) : BackupMonth(year: year, month: month - 1) }
    var next: BackupMonth { month == 12 ? BackupMonth(year: year + 1, month: 1) : BackupMonth(year: year, month: month + 1) }

    /// The first moment of the month (00:00 UTC on the 1st)
    func start(calendar: Calendar = BackupMonth.calendar) -> Date? {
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
    static func make(
        from context: ModelContext, month: BackupMonth, calendar: Calendar = BackupMonth.calendar
    ) throws -> LocationBackup {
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

    /// Months to send. The first time a folder is used, every month that has records; after that, this month and last month,
    /// and every month since the last successful run when that was longer ago (the backup was off, or signed out, for months)
    static func monthsToSend(
        oldest: Date?, now: Date, sendEverything: Bool, lastSuccess: Date? = nil, calendar: Calendar = BackupMonth.calendar
    ) -> [BackupMonth] {
        let current = BackupMonth(containing: now, calendar: calendar)
        if sendEverything {
            guard let oldest else { return [current.previous, current] }
            let first = min(BackupMonth(containing: oldest, calendar: calendar), current.previous)
            return BackupMonth.range(from: first, through: current)
        }
        var first = current.previous
        if let lastSuccess {
            first = min(first, BackupMonth(containing: lastSuccess, calendar: calendar))
        }
        // Never before the oldest record: those months are empty
        if let oldest {
            first = max(first, min(BackupMonth(containing: oldest, calendar: calendar), current.previous))
        }
        return BackupMonth.range(from: first, through: current)
    }

    /// Forget that every month has been sent, so the next run sends every month again.
    /// Called after an import, which can add points to months that are no longer re-sent
    nonisolated static func markIncomplete() {
        SettingsStorage(prefix: "cloudBackup").set(nil, "completeFolderID")
    }

    /// Versions up to 1.2 split the months in the iPhone's local time. The first run after the change to UTC sends
    /// every month again, so every file at the destination is rewritten with UTC months. Nothing is lost on the way:
    /// each old file's records are taken in before it is replaced, and a file whose month has no records here is left alone.
    /// Harmless on a new install (every month is sent on the first run anyway). Returns whether it changed anything
    @discardableResult
    nonisolated static func migrateMonthBoundary(storage: SettingsStorage = SettingsStorage(prefix: "cloudBackup")) -> Bool {
        guard storage.string("monthBoundary") != "utc" else { return false }
        storage.set(nil, "completeFolderID")
        storage.set("utc", "monthBoundary")
        return true
    }

    // MARK: - Triggers

    /// Start an automatic backup if one is due. Cheap to call often
    func runIfDue(now: Date = Date()) {
        // With the records only in memory for this launch (the store could not be opened), a monthly file would hold
        // just this launch's points and replace the fuller one already saved
        guard settings.isDue(now: now), isReady, !isRunning, LocationStore.shared.isPersistent else { return }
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
        guard LocationStore.shared.isPersistent else {
            settings.lastError = String(localized: "記録を開けなかったので、バックアップを送りませんでした。")
            return false
        }
        isRunning = true
        storage.setDate(Date(), "lastAttempt")
        let destination = settings.destination
        let sending = Task {
            switch destination {
            case .googleDrive: try await self.sendToGoogleDrive(manual: manual)
            case .iCloudDrive: try await self.saveToICloudDrive()
            }
        }
        // When iOS's background time runs out, stop sending and give the time back at once. Otherwise iOS terminates
        // the app, and recording stops until the next location notification. What was not sent goes with the next run
        let backgroundTime = BackgroundTime()
        backgroundTime.begin { sending.cancel() }
        defer {
            isRunning = false
            scheduleBackgroundRefresh()
            backgroundTime.end()
        }

        do {
            // Cancelling this run (the background refresh ran out of time) also stops the sending
            try await withTaskCancellationHandler {
                try await sending.value
            } onCancel: {
                sending.cancel()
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
        Self.migrateMonthBoundary(storage: storage)
        var takenIn = 0
        let sendEverything = storage.string("completeFolderID") != folder
        let months = Self.monthsToSend(
            oldest: LocationStore.shared.oldestDate, now: Date(), sendEverything: sendEverything, lastSuccess: settings.lastSuccess
        )
        var sent = SentFiles(storage: storage, place: folder)
        for month in months {
            try Task.checkCancellation()
            // A month with no records here is left alone: nothing is written, so nothing can be lost
            guard try !LocationBackup.make(from: LocationStore.shared.modelContext, month: month).points.isEmpty else { continue }
            // Replacing the file would drop whatever it holds that this iPhone does not have (after moving to a new
            // iPhone or reinstalling, or when another device backs up to the same folder). So when the file there is
            // not the one this iPhone last sent, take its records in first. Drive's own SHA-256 of the file is compared
            // with the SHA-256 of what was sent, so the usual run downloads nothing
            let existing = try await drive.findFile(named: month.fileName, in: folder)
            if let existing, Self.needsMerge(remoteChecksum: existing.sha256Checksum, sentChecksum: sent.checksum(of: month.fileName)) {
                let remote = try await drive.download(id: existing.id, maxSize: LocationBackup.maxFileSize)
                takenIn += try takeIn(remote)
            }
            let data = try LocationBackup.make(from: LocationStore.shared.modelContext, month: month).fileData()
            try await drive.upload(
                data, name: month.fileName, mimeType: "application/gzip", folder: folder, replacing: existing?.id
            )
            sent.setChecksum(Self.sha256Hex(data), of: month.fileName)
        }
        // Records taken in can belong to months this run did not write (older than the oldest record was, or a
        // neighbouring month of a file split in local time). Then every month goes again next time; that run finds
        // its own files there and downloads nothing
        if takenIn == 0 {
            storage.set(folder, "completeFolderID")
        }
    }

    /// Write the monthly files to iCloud Drive › Wherebook. iOS uploads them afterwards
    private func saveToICloudDrive() async throws {
        let store = try await ICloudBackupStore.open()
        Self.migrateMonthBoundary(storage: storage)
        var takenIn = 0
        // Everything again if the last complete run went elsewhere, or if the folder was emptied
        var sendEverything = storage.string("completeFolderID") != Self.iCloudCompleteMarker
        if !sendEverything {
            sendEverything = try await !store.hasBackupFiles()
        }
        let months = Self.monthsToSend(
            oldest: LocationStore.shared.oldestDate, now: Date(), sendEverything: sendEverything, lastSuccess: settings.lastSuccess
        )
        for month in months {
            try Task.checkCancellation()
            guard try !LocationBackup.make(from: LocationStore.shared.modelContext, month: month).points.isEmpty else { continue }
            // As with Google Drive, take in what the file already holds before replacing it. The file is on this
            // iPhone (iOS fetches it first if it was moved off to iCloud), so it is simply read every time
            if let existing = try await store.read(name: month.fileName) {
                takenIn += try takeIn(existing)
            }
            let backup = try LocationBackup.make(from: LocationStore.shared.modelContext, month: month)
            try await store.save(backup.fileData(), name: month.fileName)
        }
        if takenIn == 0 {
            storage.set(Self.iCloudCompleteMarker, "completeFolderID")
        }
    }

    /// Add the records of a backup file found at the destination to the store (only the ones missing here).
    /// A file that cannot be read as a backup is skipped: it is about to be replaced, and it has nothing to take
    /// Returns the number of records added
    private func takeIn(_ fileData: Data) throws -> Int {
        guard fileData.count <= LocationBackup.maxFileSize,
              let backup = try? LocationBackup(fileData: fileData).sanitized().backup else { return 0 }
        return try LocationStore.shared.merge(backup)
    }

    /// Whether the file at the destination must be read before it is replaced: always, unless it is known to be
    /// exactly what this iPhone last sent
    nonisolated static func needsMerge(remoteChecksum: String?, sentChecksum: String?) -> Bool {
        guard let remoteChecksum, let sentChecksum else { return true }
        return remoteChecksum.lowercased() != sentChecksum.lowercased()
    }

    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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

/// The SHA-256 of each monthly file as this iPhone last sent it to one place (a Drive folder), kept in the settings.
/// Sending to another place starts it empty, so every file found there is read before it is replaced
struct SentFiles {
    private let storage: SettingsStorage
    private let place: String
    private var checksums: [String: String]

    init(storage: SettingsStorage, place: String) {
        self.storage = storage
        self.place = place
        if storage.string("sentFilesPlace") == place, let text = storage.string("sentFiles"),
           let saved = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)) {
            checksums = saved
        } else {
            checksums = [:]
        }
    }

    func checksum(of name: String) -> String? { checksums[name] }

    mutating func setChecksum(_ checksum: String, of name: String) {
        checksums[name] = checksum
        guard let data = try? JSONEncoder().encode(checksums) else { return }
        storage.set(String(decoding: data, as: UTF8.self), "sentFiles")
        storage.set(place, "sentFilesPlace")
    }
}

/// Background time borrowed from iOS for one backup run, given back when the run ends or when iOS says it has run out
@MainActor
private final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    func begin(onExpiration: @escaping @MainActor () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Wherebook backup") { [weak self] in
            // iOS calls this on the main thread
            MainActor.assumeIsolated {
                onExpiration()
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
