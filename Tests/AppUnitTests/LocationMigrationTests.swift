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
        let old = Migration.Counts(points: 10)
        XCTAssertFalse(Migration.isVerified(old: old, new: .init(points: 9)))
        XCTAssertTrue(Migration.isVerified(old: old, new: .init(points: 10)))
        XCTAssertTrue(Migration.isVerified(old: old, new: .init(points: 11)))
    }

    /// The explanation shown on the settings screen does not include file locations or names
    func testStatusTextHasNoPath() {
        let code = "NSCocoaErrorDomain 513"
        let counts = Migration.Counts(points: 1)
        let all: [Migration.Status] = [
            .copyFailed(code), .openCopyFailed(code), .openOldFailed(code),
            .countMismatch(old: counts, new: .init(points: 0)),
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
            ]
        )
    }

    private func insertLegacyVisits(_ count: Int) throws {
        for index in 0..<count {
            context.insert(StayVisit(
                arrival: Date(timeIntervalSince1970: base + Double(index) * 3600), departure: index == 0 ? nil : Date(timeIntervalSince1970: base + Double(index) * 3600 + 600),
                latitude: 43, longitude: 141, accuracy: 20
            ))
        }
        try context.save()
    }

    func testInsertMissingTwiceAddsNothingTheSecondTime() throws {
        XCTAssertEqual(try LocationBackup.insertMissing(backup(), into: context), 2)
        try context.save()
        XCTAssertEqual(try LocationBackup.insertMissing(backup(), into: context), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<LocationPoint>()), 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<StayVisit>()), 0)
    }

    /// Files exported by earlier versions (with stays and place names) can be read, but the stays are ignored
    func testOldBackupWithVisitsIsReadButVisitsAreNotImported() throws {
        let json = """
        {"version":1,"exportedAt":\(base),
         "points":[{"t":\(base),"lat":43,"lon":141,"acc":5,"bg":false}],
         "visits":[{"arrival":\(base),"departure":\(base + 600),"lat":43,"lon":141,"acc":20,"name":"家"}]}
        """
        let read = try LocationBackup(fileData: Data(json.utf8))
        XCTAssertEqual(try LocationBackup.insertMissing(read.sanitized().backup, into: context), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<LocationPoint>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<StayVisit>()), 0)
    }

    func testMakeWritesPointsOnly() throws {
        _ = try LocationBackup.insertMissing(backup(), into: context)
        try insertLegacyVisits(2)
        let made = try LocationBackup.make(from: context)
        XCTAssertEqual(made.points.count, 2)
        let json = String(decoding: try JSONEncoder().encode(made), as: UTF8.self)
        XCTAssertFalse(json.contains("visits"))
        // Putting the exported data into another store gives the same count
        let other = try ModelContainer(
            for: LocationStoreMigration.schema,
            configurations: ModelConfiguration(schema: LocationStoreMigration.schema, isStoredInMemoryOnly: true)
        )
        XCTAssertEqual(try LocationBackup.insertMissing(try LocationBackup(fileData: made.fileData()), into: other.mainContext), 2)
    }

    // MARK: - Deleting stays left by earlier versions

    /// The cleanup run at launch deletes every existing stay record and keeps the points
    func testPurgeDeletesExistingVisitsAndKeepsPoints() throws {
        _ = try LocationBackup.insertMissing(backup(), into: context)
        try insertLegacyVisits(3)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<StayVisit>()), 3)
        XCTAssertEqual(try LocationStore.purgeLegacyVisits(in: context), 3)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<StayVisit>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<LocationPoint>()), 2)
        XCTAssertEqual(try LocationStore.purgeLegacyVisits(in: context), 0)
    }
}
