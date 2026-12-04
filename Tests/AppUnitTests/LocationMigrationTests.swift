import CoreLocation
import SwiftData
import XCTest
@testable import AppTestHost

/// The decision part of the procedure for moving the Ashiato store from the App Group into the app
@MainActor
final class LocationStoreMigrationTests: XCTestCase {
    private typealias Migration = LocationStoreMigration

    private let group = URL(filePath: "/var/mobile/Containers/Shared/AppGroup/ABC/", directoryHint: .isDirectory)
    private var documented: URL {
        group.appending(path: "Library/Application Support/default.store", directoryHint: .notDirectory)
    }
    private let outside = URL(filePath: "/var/mobile/Containers/Data/Application/XYZ/Library/Application Support/default.store")

    // MARK: - plan

    func testPlanForAllCombinations() {
        let old = URL(filePath: "/old/default.store")
        XCTAssertEqual(Migration.plan(old: .exists(old), newReady: true), .cleanUpOld(old))
        XCTAssertEqual(Migration.plan(old: .exists(old), newReady: false), .migrate(old))
        XCTAssertEqual(Migration.plan(old: .absent, newReady: true), .useNew)
        XCTAssertEqual(Migration.plan(old: .absent, newReady: false), .useNew)
        XCTAssertEqual(Migration.plan(old: .unknown, newReady: true), .useNew)
        XCTAssertEqual(Migration.plan(old: .unknown, newReady: false), .useDefault)
    }

    // MARK: - locateOldStore

    func testNoGroupIsUnknown() {
        XCTAssertEqual(Migration.locateOldStore(groupURL: nil, configuredURL: documented) { _ in true }, .unknown)
    }

    func testConfiguredInsideGroupThatExists() {
        let configured = group.appending(path: "Library/Application Support/other.store")
        let found = Migration.locateOldStore(groupURL: group, configuredURL: configured) { $0 == configured }
        XCTAssertEqual(found, .exists(configured))
    }

    func testConfiguredIsPreferredWhenBothExist() {
        let configured = group.appending(path: "Library/Application Support/other.store")
        XCTAssertEqual(Migration.locateOldStore(groupURL: group, configuredURL: configured) { _ in true }, .exists(configured))
    }

    func testOnlyDocumentedPathExists() {
        let configured = group.appending(path: "Library/Application Support/other.store")
        let found = Migration.locateOldStore(groupURL: group, configuredURL: configured) { $0.path == self.documented.path }
        XCTAssertEqual(found, .exists(documented))
    }

    func testNothingExistsWithConfiguredInsideGroupIsAbsent() {
        XCTAssertEqual(Migration.locateOldStore(groupURL: group, configuredURL: documented) { _ in false }, .absent)
    }

    func testNothingExistsWithConfiguredOutsideGroupIsUnknown() {
        XCTAssertEqual(Migration.locateOldStore(groupURL: group, configuredURL: outside) { _ in false }, .unknown)
    }

    /// Files outside the App Group are not made candidates even if they exist (records inside the app are not treated as the "original record")
    func testURLOutsideGroupIsNeverACandidate() {
        let found = Migration.locateOldStore(groupURL: group, configuredURL: outside) { $0.path == self.outside.path }
        XCTAssertEqual(found, .unknown)
    }

    func testConfiguredUnderPrivateVarCountsAsInsideGroup() {
        let configured = URL(filePath: "/private" + documented.path)
        let found = Migration.locateOldStore(groupURL: group, configuredURL: configured) { $0 == configured }
        XCTAssertEqual(found, .exists(configured))
    }

    // MARK: - isInside / storeFiles / isVerified

    func testIsInside() {
        func inside(_ path: String, _ directory: String) -> Bool {
            Migration.isInside(URL(filePath: path), directory: URL(filePath: directory))
        }
        XCTAssertTrue(inside("/private/var/a/b/c", "/var/a/b"))
        XCTAssertTrue(inside("/var/a/b/c", "/private/var/a/b"))
        XCTAssertTrue(inside("/var/a/b/c", "/var/a/b/"))
        XCTAssertTrue(inside("/var/a/b/c/d.store", "/var/a/b"))
        // A neighboring folder that merely begins with the same name is not inside
        XCTAssertFalse(inside("/a/bc/x", "/a/b"))
        XCTAssertFalse(inside("/a/b", "/a/b"))
        XCTAssertFalse(inside("/other/x", "/a/b"))
    }

    func testStoreFilesAreMainWalShmInOrder() {
        let files = Migration.storeFiles(for: URL(filePath: "/x/y/default.store"))
        XCTAssertEqual(files.map(\.path), ["/x/y/default.store", "/x/y/default.store-wal", "/x/y/default.store-shm"])
    }

    func testIsVerified() {
        let old = Migration.Counts(points: 10, visits: 3)
        XCTAssertFalse(Migration.isVerified(old: old, new: .init(points: 9, visits: 3)))
        XCTAssertFalse(Migration.isVerified(old: old, new: .init(points: 10, visits: 2)))
        XCTAssertTrue(Migration.isVerified(old: old, new: .init(points: 10, visits: 3)))
        XCTAssertTrue(Migration.isVerified(old: old, new: .init(points: 11, visits: 5)))
    }

    /// The explanation shown on the settings screen does not include file locations or names
    func testStatusTextHasNoPath() {
        let code = "NSCocoaErrorDomain 513"
        let counts = Migration.Counts(points: 1, visits: 2)
        let all: [Migration.Status] = [
            .copyFailed(code), .openCopyFailed(code), .openOldFailed(code),
            .countMismatch(old: counts, new: .init(points: 0, visits: 0)),
            .markFailed(code), .removeOldFailed(code), .cleanUpFailed(code), .oldNotLocated, .openFailed(code),
        ]
        for status in all {
            XCTAssertFalse(status.text.isEmpty, "\(status)")
            XCTAssertFalse(status.text.contains("/"), "場所が入っている: \(status.text)")
            XCTAssertFalse(status.text.contains("default.store"), "ファイル名が入っている: \(status.text)")
        }
    }

    func testErrorCodeHasOnlyDomainAndCode() {
        let error = NSError(domain: "NSCocoaErrorDomain", code: 4, userInfo: [NSFilePathErrorKey: "/secret/default.store"])
        XCTAssertEqual(Migration.errorCode(error), "NSCocoaErrorDomain 4")
    }
}

/// Stays at the same place that follow one another are merged into one (decided by distance and the time between them)
@MainActor
final class StayMergeTests: LocationStoreTestCase {
    private func stay(end minutes: Double?, north meters: Double?) -> TimelineRow {
        TimelineRow(
            kind: .stay, start: time(0), end: minutes.map(time), title: LocationQueries.stayTitle, detail: "",
            coordinate: meters.map(coordinate(north:))
        )
    }

    func testIsSamePlace() {
        XCTAssertTrue(LocationQueries.isSamePlace(coordinate(north: 0), coordinate(north: 0)))
        XCTAssertTrue(LocationQueries.isSamePlace(coordinate(north: 0), coordinate(north: 90)))
        XCTAssertFalse(LocationQueries.isSamePlace(coordinate(north: 0), coordinate(north: 120)))
    }

    func testShouldMergeStay() {
        let last = stay(end: 60, north: 0)
        XCTAssertTrue(LocationQueries.shouldMergeStay(last, arrival: time(65), coordinate: coordinate(north: 50)))
        XCTAssertFalse(LocationQueries.shouldMergeStay(last, arrival: time(71), coordinate: coordinate(north: 0)), "10 分以上あいた")
        XCTAssertFalse(LocationQueries.shouldMergeStay(last, arrival: time(65), coordinate: coordinate(north: 150)), "100 m 以上離れた")
        XCTAssertFalse(LocationQueries.shouldMergeStay(stay(end: nil, north: 0), arrival: time(65), coordinate: coordinate(north: 0)))
        XCTAssertFalse(LocationQueries.shouldMergeStay(stay(end: 60, north: nil), arrival: time(65), coordinate: coordinate(north: 0)))
        let move = TimelineRow(kind: .move, start: time(0), end: time(60), title: "移動", detail: "", coordinate: coordinate(north: 0))
        XCTAssertFalse(LocationQueries.shouldMergeStay(move, arrival: time(65), coordinate: coordinate(north: 0)))
    }

    private func timeline() -> [TimelineRow] {
        try? store.modelContext.save()
        return LocationQueries.timeline(from: time(-60), to: time(300)).rows
    }

    func testCloseBackToBackStaysAreMerged() {
        addVisit(from: 0, to: 60)
        addVisit(from: 65, to: 120, north: 30)
        let rows = timeline()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.start, time(0))
        XCTAssertEqual(rows.first?.end, time(120))
        XCTAssertEqual(rows.first?.detail, "2時間")
    }

    func testStaysFarApartAreNotMerged() {
        addVisit(from: 0, to: 60)
        addVisit(from: 62, to: 120, north: 150)
        XCTAssertEqual(timeline().map(\.kind), [.stay, .stay])
    }

    func testStaysWithLongGapAreNotMerged() {
        addVisit(from: 0, to: 60)
        addVisit(from: 75, to: 120, north: 10)
        XCTAssertEqual(timeline().map(\.kind), [.stay, .stay])
    }

    func testMergeKeepsStayingWhenLaterStayIsOpen() {
        addVisit(from: 0, to: 60)
        addVisit(from: 65, to: nil, north: 20)
        let rows = timeline()
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows.first?.end)
        XCTAssertEqual(rows.first?.detail, "滞在中")
    }
}

/// Exporting and importing records used by backup and store migration (checked with an in-memory store)
@MainActor
final class BackupContextTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private let base = 1_768_003_200.0

    override func setUp() async throws {
        let configuration = ModelConfiguration(schema: LocationStoreMigration.schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: LocationStoreMigration.schema, configurations: configuration)
    }

    override func tearDown() async throws {
        container = nil
    }

    func testTimeKeyDoesNotTrapOnBrokenValues() {
        XCTAssertEqual(LocationBackup.timeKey(.nan), 0)
        XCTAssertEqual(LocationBackup.timeKey(.infinity), 0)
        XCTAssertEqual(LocationBackup.timeKey(-.infinity), 0)
        XCTAssertEqual(LocationBackup.timeKey(1e300), 9_000_000_000_000_000)
        XCTAssertEqual(LocationBackup.timeKey(-1e300), -9_000_000_000_000_000)
        XCTAssertEqual(LocationBackup.timeKey(1.5), 1500)
        XCTAssertEqual(LocationBackup.timeKey(base), Int64(base) * 1000)
    }

    private func backup() -> LocationBackup {
        LocationBackup(
            exportedAt: Date(timeIntervalSince1970: base),
            points: [
                .init(t: base, lat: 43, lon: 141, acc: 5, bg: false),
                .init(t: base + 60, lat: 43.01, lon: 141, acc: 5, bg: true),
            ],
            visits: [
                .init(arrival: base, departure: base + 600, lat: 43, lon: 141, acc: 20),
                .init(arrival: base + 3600, departure: nil, lat: 43.1, lon: 141, acc: 20),
            ]
        )
    }

    func testInsertMissingTwiceAddsNothingTheSecondTime() throws {
        let first = try LocationBackup.insertMissing(backup(), into: context)
        XCTAssertEqual(first.points, 2)
        XCTAssertEqual(first.visits, 2)
        try context.save()
        let second = try LocationBackup.insertMissing(backup(), into: context)
        XCTAssertEqual(second.points, 0)
        XCTAssertEqual(second.visits, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<LocationPoint>()), 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<StayVisit>()), 2)
    }

    /// Files exported by earlier versions (with place names) can also be read, but the names are not imported
    func testOldBackupWithNameIsReadButNameIsNotImported() throws {
        let json = """
        {"version":1,"exportedAt":\(base),"points":[],
         "visits":[{"arrival":\(base),"departure":\(base + 600),"lat":43,"lon":141,"acc":20,"name":"家"}]}
        """
        let read = try LocationBackup(fileData: Data(json.utf8))
        XCTAssertEqual(read.visits.first?.name, "家")
        _ = try LocationBackup.insertMissing(read.sanitized().backup, into: context)
        let visits = try context.fetch(FetchDescriptor<StayVisit>())
        XCTAssertEqual(visits.count, 1)
        XCTAssertNil(visits.first?.placeName)
    }

    func testMakeWritesNoName() throws {
        _ = try LocationBackup.insertMissing(backup(), into: context)
        // Even if a name attached by an earlier version remains in the store, it is not exported
        for visit in try context.fetch(FetchDescriptor<StayVisit>()) {
            visit.placeName = "前の版の名前"
        }
        try context.save()
        let made = try LocationBackup.make(from: context)
        XCTAssertEqual(made.points.count, 2)
        XCTAssertEqual(made.visits.count, 2)
        XCTAssertTrue(made.visits.allSatisfy { $0.name == nil })
        let json = String(decoding: try JSONEncoder().encode(made), as: UTF8.self)
        XCTAssertFalse(json.contains("前の版の名前"))
        // Putting the exported data into another store gives the same count
        let other = try ModelContainer(
            for: LocationStoreMigration.schema,
            configurations: ModelConfiguration(schema: LocationStoreMigration.schema, isStoredInMemoryOnly: true)
        )
        let added = try LocationBackup.insertMissing(try LocationBackup(fileData: made.fileData()), into: other.mainContext)
        XCTAssertEqual(added.points, 2)
        XCTAssertEqual(added.visits, 2)
    }
}
