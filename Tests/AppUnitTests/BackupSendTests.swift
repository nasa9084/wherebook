import XCTest
@testable import AppTestHost

/// A destination kept in memory: the files by name, and which of them each run read and wrote
@MainActor
final class FakeBackupDestination: BackupDestination {
    var place: String
    var givesChecksums: Bool
    var files: [String: Data] = [:]
    var reads: [String] = []
    var writes: [String] = []

    init(place: String = "folderA", givesChecksums: Bool = true) {
        self.place = place
        self.givesChecksums = givesChecksums
    }

    func backupFiles() async throws -> [String: BackupFile] {
        Dictionary(uniqueKeysWithValues: files.map { name, data in
            (name, BackupFile(name: name, id: name, checksum: givesChecksums ? CloudBackupService.sha256Hex(data) : nil))
        })
    }

    func read(_ file: BackupFile) async throws -> Data? {
        reads.append(file.name)
        return files[file.id]
    }

    func write(_ data: Data, name: String, replacing existing: BackupFile?) async throws {
        XCTAssertEqual(existing?.name, files[name] == nil ? nil : name, "a file that is there must be replaced, not added")
        writes.append(name)
        files[name] = data
    }

    /// Forget what earlier runs read and wrote
    func startRun() {
        reads = []
        writes = []
    }

    func points(in name: String) throws -> [Double] {
        try LocationBackup(fileData: XCTUnwrap(files[name])).points.map(\.t).sorted()
    }
}

/// The whole sending flow (`CloudBackupService.send`), the same for Google Drive and iCloud Drive, against a fake destination
final class BackupSendTests: LocationStoreTestCase {
    private let storage = SettingsStorage(prefix: "backupSendTest")
    private let keys = ["completeFolderID", "monthBoundary", "sentFiles", "sentFilesPlace"]

    override func setUp() async throws {
        try await super.setUp()
        keys.forEach { storage.set(nil, $0) }
    }

    override func tearDown() async throws {
        keys.forEach { storage.set(nil, $0) }
        try await super.tearDown()
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        BackupMonth.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func addPoint(on day: Date) {
        store.modelContext.insert(LocationPoint(
            timestamp: day, latitude: 43, longitude: 141, accuracy: 10, recordedInBackground: false
        ))
        try? store.modelContext.save()
    }

    private func fileData(_ days: [Date]) throws -> Data {
        try LocationBackup(
            exportedAt: Date(),
            points: days.map { LocationBackup.Point(t: $0.timeIntervalSince1970, lat: 43, lon: 141, acc: 10, bg: false) }
        ).fileData()
    }

    private func send(to destination: FakeBackupDestination, lastSuccess: Date? = nil, now: Date) async throws {
        destination.startRun()
        try await CloudBackupService.send(to: destination, store: store, storage: storage, lastSuccess: lastSuccess, now: now)
    }

    /// The first run to a folder writes every month that has records, and remembers that the folder is complete
    func testFirstRunWritesEveryMonthWithRecords() async throws {
        addPoint(on: date(2025, 11, 20))
        addPoint(on: date(2026, 1, 5))
        let destination = FakeBackupDestination()

        try await send(to: destination, now: date(2026, 1, 15))

        // December has no records here, so nothing is written for it
        XCTAssertEqual(destination.writes, ["2025-11.json.gz", "2026-01.json.gz"])
        XCTAssertEqual(destination.reads, [])
        XCTAssertEqual(try destination.points(in: "2026-01.json.gz"), [date(2026, 1, 5).timeIntervalSince1970])
        XCTAssertEqual(storage.string("completeFolderID"), "folderA")
    }

    /// The usual run writes this month and last month, and reads nothing that is still what this iPhone sent
    func testUsualRunReadsNothingItSentItself() async throws {
        addPoint(on: date(2025, 11, 20))
        addPoint(on: date(2026, 1, 5))
        let destination = FakeBackupDestination()
        try await send(to: destination, now: date(2026, 1, 15))

        addPoint(on: date(2026, 1, 16))
        try await send(to: destination, lastSuccess: date(2026, 1, 15), now: date(2026, 1, 16))

        XCTAssertEqual(destination.writes, ["2026-01.json.gz"])
        XCTAssertEqual(destination.reads, [])
        XCTAssertEqual(try destination.points(in: "2026-01.json.gz").count, 2)
    }

    /// A file that changed since this iPhone sent it (another device, or a reinstall) is read, and its records are
    /// taken in before it is replaced. The next run then goes over every month again
    func testChangedFileIsTakenInBeforeItIsReplaced() async throws {
        addPoint(on: date(2025, 11, 20))
        addPoint(on: date(2026, 1, 5))
        let destination = FakeBackupDestination()
        try await send(to: destination, now: date(2026, 1, 15))

        destination.files["2026-01.json.gz"] = try fileData([date(2026, 1, 5), date(2026, 1, 7)])
        try await send(to: destination, lastSuccess: date(2026, 1, 15), now: date(2026, 1, 16))

        XCTAssertEqual(destination.reads, ["2026-01.json.gz"])
        XCTAssertEqual(store.pointCount, 3)
        XCTAssertEqual(
            try destination.points(in: "2026-01.json.gz"),
            [date(2026, 1, 5).timeIntervalSince1970, date(2026, 1, 7).timeIntervalSince1970]
        )
        XCTAssertNil(storage.string("completeFolderID"))

        try await send(to: destination, lastSuccess: date(2026, 1, 16), now: date(2026, 1, 17))
        XCTAssertEqual(destination.writes, ["2025-11.json.gz", "2026-01.json.gz"])
        XCTAssertEqual(destination.reads, [])
        XCTAssertEqual(storage.string("completeFolderID"), "folderA")
    }

    /// Without checksums (iCloud Drive), the file is read every time before it is replaced
    func testDestinationWithoutChecksumsIsReadEveryTime() async throws {
        addPoint(on: date(2026, 1, 5))
        let destination = FakeBackupDestination(place: CloudBackupService.iCloudCompleteMarker, givesChecksums: false)
        try await send(to: destination, now: date(2026, 1, 15))
        try await send(to: destination, lastSuccess: date(2026, 1, 15), now: date(2026, 1, 16))

        XCTAssertEqual(destination.reads, ["2026-01.json.gz"])
        XCTAssertEqual(destination.writes, ["2026-01.json.gz"])
        // Nothing new was found, so the folder is still complete; and nothing is remembered as sent
        XCTAssertEqual(storage.string("completeFolderID"), CloudBackupService.iCloudCompleteMarker)
        XCTAssertNil(storage.string("sentFiles"))
    }

    /// An emptied folder gets every month again
    func testEmptiedFolderGetsEveryMonth() async throws {
        addPoint(on: date(2025, 11, 20))
        addPoint(on: date(2026, 1, 5))
        let destination = FakeBackupDestination()
        try await send(to: destination, now: date(2026, 1, 15))

        destination.files = [:]
        try await send(to: destination, lastSuccess: date(2026, 1, 15), now: date(2026, 1, 16))
        XCTAssertEqual(destination.writes, ["2025-11.json.gz", "2026-01.json.gz"])
    }

    /// Another folder gets every month, and its files are read first: what was sent to the first folder says nothing about them
    func testAnotherFolderGetsEveryMonthAndIsReadFirst() async throws {
        addPoint(on: date(2025, 11, 20))
        addPoint(on: date(2026, 1, 5))
        let first = FakeBackupDestination(place: "folderA")
        try await send(to: first, now: date(2026, 1, 15))

        let second = FakeBackupDestination(place: "folderB")
        second.files = first.files
        try await send(to: second, lastSuccess: date(2026, 1, 15), now: date(2026, 1, 16))
        XCTAssertEqual(second.reads.sorted(), ["2025-11.json.gz", "2026-01.json.gz"])
        XCTAssertEqual(second.writes, ["2025-11.json.gz", "2026-01.json.gz"])
        XCTAssertEqual(storage.string("completeFolderID"), "folderB")
    }

    /// A month with no records here is neither read nor written, so its file stays as it is
    func testMonthWithoutRecordsHereIsLeftAlone() async throws {
        addPoint(on: date(2026, 1, 5))
        let destination = FakeBackupDestination()
        let december = try fileData([date(2025, 12, 24)])
        destination.files["2025-12.json.gz"] = december

        try await send(to: destination, now: date(2026, 1, 15))
        XCTAssertEqual(destination.writes, ["2026-01.json.gz"])
        XCTAssertEqual(destination.reads, [])
        XCTAssertEqual(destination.files["2025-12.json.gz"], december)
    }

    /// The first run after the change to UTC months sends every month again, even to a folder that was complete
    func testFirstRunWithUTCMonthsSendsEveryMonth() async throws {
        addPoint(on: date(2025, 11, 20))
        addPoint(on: date(2026, 1, 5))
        let destination = FakeBackupDestination()
        try await send(to: destination, now: date(2026, 1, 15))

        storage.set(nil, "monthBoundary")
        try await send(to: destination, lastSuccess: date(2026, 1, 15), now: date(2026, 1, 16))
        XCTAssertEqual(destination.writes, ["2025-11.json.gz", "2026-01.json.gz"])
    }
}
