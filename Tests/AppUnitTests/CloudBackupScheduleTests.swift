import XCTest
@testable import AppTestHost

final class CloudBackupScheduleTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func schedule(_ frequency: CloudBackupSchedule.Frequency, hour: Int = 3, minute: Int = 30, weekday: Int = 1, day: Int = 1) -> CloudBackupSchedule {
        CloudBackupSchedule(frequency: frequency, hour: hour, minute: minute, weekday: weekday, dayOfMonth: day)
    }

    // MARK: - Daily

    func testDailyLatestIsTodayAfterTheTimeAndYesterdayBefore() {
        let daily = schedule(.daily)
        XCTAssertEqual(daily.latestOccurrence(onOrBefore: date(2026, 12, 5, 10), calendar: utc), date(2026, 12, 5, 3, 30))
        XCTAssertEqual(daily.latestOccurrence(onOrBefore: date(2026, 12, 5, 3, 29), calendar: utc), date(2026, 12, 4, 3, 30))
        XCTAssertEqual(daily.latestOccurrence(onOrBefore: date(2026, 12, 5, 3, 30), calendar: utc), date(2026, 12, 5, 3, 30))
    }

    func testDailyNext() {
        let daily = schedule(.daily)
        XCTAssertEqual(daily.nextOccurrence(after: date(2026, 12, 5, 1), calendar: utc), date(2026, 12, 5, 3, 30))
        XCTAssertEqual(daily.nextOccurrence(after: date(2026, 12, 5, 3, 30), calendar: utc), date(2026, 12, 6, 3, 30))
    }

    // MARK: - Weekly

    func testWeekly() {
        // 2026/12/5 is a Saturday (weekday 7); Sunday is weekday 1
        let sunday = schedule(.weekly, weekday: 1)
        XCTAssertEqual(sunday.latestOccurrence(onOrBefore: date(2026, 12, 5, 12), calendar: utc), date(2026, 11, 29, 3, 30))
        XCTAssertEqual(sunday.nextOccurrence(after: date(2026, 12, 5, 12), calendar: utc), date(2026, 12, 6, 3, 30))

        let saturday = schedule(.weekly, weekday: 7)
        XCTAssertEqual(saturday.latestOccurrence(onOrBefore: date(2026, 12, 5, 12), calendar: utc), date(2026, 12, 5, 3, 30))
        XCTAssertEqual(saturday.latestOccurrence(onOrBefore: date(2026, 12, 5, 1), calendar: utc), date(2026, 11, 28, 3, 30))
        XCTAssertEqual(saturday.nextOccurrence(after: date(2026, 12, 5, 12), calendar: utc), date(2026, 12, 12, 3, 30))
    }

    // MARK: - Monthly

    func testMonthly() {
        let fifteenth = schedule(.monthly, day: 15)
        XCTAssertEqual(fifteenth.latestOccurrence(onOrBefore: date(2026, 12, 5), calendar: utc), date(2026, 11, 15, 3, 30))
        XCTAssertEqual(fifteenth.latestOccurrence(onOrBefore: date(2026, 12, 20), calendar: utc), date(2026, 12, 15, 3, 30))
        XCTAssertEqual(fifteenth.nextOccurrence(after: date(2026, 12, 20), calendar: utc), date(2027, 1, 15, 3, 30))
    }

    func testMonthlyDayMissingInMonthUsesLastDay() {
        let thirtyFirst = schedule(.monthly, day: 31)
        XCTAssertEqual(thirtyFirst.nextOccurrence(after: date(2027, 2, 1), calendar: utc), date(2027, 2, 28, 3, 30))
        XCTAssertEqual(thirtyFirst.latestOccurrence(onOrBefore: date(2027, 3, 5), calendar: utc), date(2027, 2, 28, 3, 30))
        XCTAssertEqual(thirtyFirst.nextOccurrence(after: date(2026, 11, 1), calendar: utc), date(2026, 11, 30, 3, 30))
    }

    // MARK: - Due

    func testIsDue() {
        let daily = schedule(.daily)
        let now = date(2026, 12, 5, 10)
        XCTAssertTrue(daily.isDue(lastSuccess: nil, now: now, calendar: utc))
        XCTAssertTrue(daily.isDue(lastSuccess: date(2026, 12, 5, 3), now: now, calendar: utc))
        XCTAssertFalse(daily.isDue(lastSuccess: date(2026, 12, 5, 4), now: now, calendar: utc))

        let monthly = schedule(.monthly, day: 1)
        XCTAssertFalse(monthly.isDue(lastSuccess: date(2026, 12, 2), now: now, calendar: utc))
        XCTAssertTrue(monthly.isDue(lastSuccess: date(2026, 11, 30), now: now, calendar: utc))
    }
}

@MainActor
final class CloudBackupSettingsTests: XCTestCase {
    private let prefix = "test.cloudBackup"

    override func setUp() async throws {
        clear()
    }

    override func tearDown() async throws {
        clear()
    }

    private func clear() {
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix + ".") {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    func testDefaults() {
        let settings = CloudBackupSettings(storage: SettingsStorage(prefix: prefix))
        XCTAssertFalse(settings.isEnabled)
        XCTAssertTrue(settings.wifiOnly)
        XCTAssertEqual(settings.folderName, "Wherebook")
        XCTAssertNil(settings.lastSuccess)
        XCTAssertEqual(settings.schedule, CloudBackupSchedule())
        XCTAssertFalse(settings.isDue())
    }

    func testValuesAreSavedAndLoaded() {
        let storage = SettingsStorage(prefix: prefix)
        let settings = CloudBackupSettings(storage: storage)
        settings.isEnabled = true
        settings.wifiOnly = false
        settings.folderName = "Backups"
        settings.schedule = CloudBackupSchedule(frequency: .weekly, hour: 22, minute: 45, weekday: 3, dayOfMonth: 31)
        let success = Date(timeIntervalSince1970: 1_768_003_200)
        settings.lastSuccess = success

        let loaded = CloudBackupSettings(storage: storage)
        XCTAssertTrue(loaded.isEnabled)
        XCTAssertFalse(loaded.wifiOnly)
        XCTAssertEqual(loaded.folderName, "Backups")
        XCTAssertEqual(loaded.schedule, CloudBackupSchedule(frequency: .weekly, hour: 22, minute: 45, weekday: 3, dayOfMonth: 31))
        XCTAssertEqual(loaded.lastSuccess, success)
    }

    func testDestination() {
        let storage = SettingsStorage(prefix: prefix)
        let settings = CloudBackupSettings(storage: storage)
        // Existing users (who never chose) stay on Google Drive
        XCTAssertEqual(settings.destination, .googleDrive)
        settings.lastSuccess = Date(timeIntervalSince1970: 1_768_003_200)
        settings.lastError = "error"

        // Changing it saves it, and clears the last success so the new destination is backed up at the next chance
        settings.destination = .iCloudDrive
        XCTAssertNil(settings.lastSuccess)
        XCTAssertNil(settings.lastError)
        XCTAssertEqual(CloudBackupSettings(storage: storage).destination, .iCloudDrive)

        // Setting the same value again keeps the last success
        let success = Date(timeIntervalSince1970: 1_768_100_000)
        settings.lastSuccess = success
        settings.destination = .iCloudDrive
        XCTAssertEqual(settings.lastSuccess, success)

        storage.set("dropbox", "destination")
        XCTAssertEqual(CloudBackupSettings(storage: storage).destination, .googleDrive)
    }

    func testBrokenSavedValuesFallBack() {
        let storage = SettingsStorage(prefix: prefix)
        storage.setInt(99, "hour")
        storage.setInt(0, "weekday")
        storage.set("yearly", "frequency")
        let loaded = CloudBackupSettings(storage: storage)
        XCTAssertEqual(loaded.schedule, CloudBackupSchedule())
    }

    func testFolderPath() {
        XCTAssertEqual(CloudBackupSettings.folderComponents("backups/wherebook"), ["backups", "wherebook"])
        XCTAssertEqual(CloudBackupSettings.folderComponents(" /backups // where book / "), ["backups", "where book"])
        XCTAssertEqual(CloudBackupSettings.folderComponents("  My Backups  "), ["My Backups"])
        XCTAssertEqual(CloudBackupSettings.folderComponents("   "), ["Wherebook"])
        XCTAssertEqual(CloudBackupSettings.folderComponents("/ / /"), ["Wherebook"])
        XCTAssertEqual(CloudBackupSettings.folderComponents("a/b/c/d/e/f/g"), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(CloudBackupSettings.folderComponents(String(repeating: "a", count: 300)).first?.count, 100)
        XCTAssertEqual(CloudBackupSettings.cleanFolderPath(" /backups // wherebook/ "), "backups/wherebook")
    }
}
