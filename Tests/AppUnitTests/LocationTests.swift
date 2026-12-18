import CoreLocation
import XCTest
@testable import AppTestHost

/// The test base. Start with Wherebook's records emptied
@MainActor
class LocationStoreTestCase: XCTestCase {
    var store: LocationStore { LocationStore.shared }
    /// The reference time (2026/1/10 0:00 UTC)
    let base = Date(timeIntervalSince1970: 1_768_003_200)

    override func setUp() async throws {
        store.deleteAll()
    }

    override func tearDown() async throws {
        store.deleteAll()
    }

    func time(_ minutes: Double) -> Date {
        base.addingTimeInterval(minutes * 60)
    }

    /// A point meters north of around Sapporo Station
    func coordinate(north meters: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: 43.0687 + meters / 111_000, longitude: 141.3508)
    }

    func addPoint(at minutes: Double, north meters: Double) {
        let place = coordinate(north: meters)
        store.modelContext.insert(LocationPoint(
            timestamp: time(minutes), latitude: place.latitude, longitude: place.longitude,
            accuracy: 10, recordedInBackground: false
        ))
    }

    /// A stay record as written by earlier versions (only used to check that it is deleted)
    @discardableResult
    func addLegacyVisit(from arrival: Double, to departure: Double?, north meters: Double = 0) -> StayVisit {
        let place = coordinate(north: meters)
        let visit = StayVisit(
            arrival: time(arrival), departure: departure.map(time),
            latitude: place.latitude, longitude: place.longitude, accuracy: 20
        )
        store.modelContext.insert(visit)
        return visit
    }
}

/// Looking up by period (built from points only)
final class TimelineQueryTests: LocationStoreTestCase {
    private func timeline() -> TimelineResult {
        try? store.modelContext.save()
        return LocationQueries.timeline(from: time(-60), to: time(300))
    }

    func testPointsAreCountedAndSampled() {
        addPoint(at: 10, north: 0)
        addPoint(at: 20, north: 1000)
        let result = timeline()
        XCTAssertEqual(result.pointCount, 2)
        XCTAssertEqual(result.samples.count, 2)
        XCTAssertEqual(result.samples.map(\.time), [time(10), time(20)])
    }

    func testPointsOutsidePeriodAreIgnored() {
        addPoint(at: -300, north: 0)
        addPoint(at: -290, north: 5000)
        XCTAssertEqual(timeline().pointCount, 0)
    }

    /// Stay records left by earlier versions do not appear anywhere
    func testLegacyVisitsAreIgnored() {
        addLegacyVisit(from: 0, to: 60)
        addPoint(at: 10, north: 0)
        addPoint(at: 20, north: 1000)
        XCTAssertEqual(timeline().pointCount, 2)
        XCTAssertEqual(LocationQueries.periods(near: coordinate(north: 0), radius: 200).count, 1)
    }

    func testPeriodsNearPlaceGroupNearbyPoints() {
        addPoint(at: 0, north: 0)
        addPoint(at: 10, north: 20)
        addPoint(at: 100, north: 5000)
        addPoint(at: 200, north: 10)
        addPoint(at: 210, north: 20)
        try? store.modelContext.save()
        let periods = LocationQueries.periods(near: coordinate(north: 0), radius: 200)
        // Newest first
        XCTAssertEqual(periods.count, 2)
        XCTAssertEqual(periods[0].start, time(200))
        XCTAssertEqual(periods[0].end, time(210))
        XCTAssertEqual(periods[1].start, time(0))
        XCTAssertEqual(periods[1].end, time(10))
    }
}

/// "The place the person was at that time", used by the time slider
final class TimelineCoordinateTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_768_003_200)

    private func sample(_ minutes: Double, _ latitude: Double) -> TimelineResult.Sample {
        TimelineResult.Sample(
            time: base.addingTimeInterval(minutes * 60),
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 141)
        )
    }

    private func latitude(_ result: TimelineResult, at minutes: Double) -> Double? {
        result.coordinate(at: base.addingTimeInterval(minutes * 60))?.latitude
    }

    func testEmptyHasNoCoordinate() {
        XCTAssertNil(TimelineResult().coordinate(at: base))
    }

    func testBeforeFirstAndAfterLastClamp() {
        let result = TimelineResult(samples: [sample(0, 43), sample(5, 44)])
        XCTAssertEqual(latitude(result, at: -10), 43)
        XCTAssertEqual(latitude(result, at: 100), 44)
    }

    func testInterpolatesBetweenCloseSamples() {
        let result = TimelineResult(samples: [sample(0, 43), sample(4, 44), sample(8, 46)])
        XCTAssertEqual(latitude(result, at: 2) ?? 0, 43.5, accuracy: 1e-9)
        XCTAssertEqual(latitude(result, at: 6) ?? 0, 45, accuracy: 1e-9)
        XCTAssertEqual(latitude(result, at: 4) ?? 0, 44, accuracy: 1e-9)
    }

    /// While the records are 10 minutes or more apart, the person is assumed to have stayed where they were before the gap
    func testLongGapStaysAtPreviousPlace() {
        let result = TimelineResult(samples: [sample(0, 43), sample(30, 44)])
        XCTAssertEqual(latitude(result, at: 15), 43)
    }

    func testSingleSample() {
        let result = TimelineResult(samples: [sample(0, 43)])
        XCTAssertEqual(latitude(result, at: -1), 43)
        XCTAssertEqual(latitude(result, at: 1), 43)
    }
}

/// Display strings. Must not crash even with corrupted records (very large numbers or non-numeric values)
@MainActor
final class LocationTextTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_768_003_200)

    func testDurationText() {
        XCTAssertEqual(LocationQueries.durationText(from: base, to: base), "0分")
        XCTAssertEqual(LocationQueries.durationText(from: base, to: base.addingTimeInterval(59 * 60)), "59分")
        XCTAssertEqual(LocationQueries.durationText(from: base, to: base.addingTimeInterval(60 * 60)), "1時間")
        XCTAssertEqual(LocationQueries.durationText(from: base, to: base.addingTimeInterval(90 * 60)), "1時間30分")
        XCTAssertEqual(LocationQueries.durationText(from: base, to: base.addingTimeInterval(-600)), "0分")
    }

    func testDurationTextWithHugeDates() {
        _ = LocationQueries.durationText(from: .distantPast, to: .distantFuture)
        _ = LocationQueries.durationText(from: base, to: Date(timeIntervalSince1970: 1e300))
        _ = LocationQueries.durationText(from: Date(timeIntervalSince1970: -1e300), to: base)
        XCTAssertEqual(LocationQueries.durationText(from: Date(timeIntervalSince1970: 1e300), to: base), "0分")
    }

    func testDistanceText() {
        XCTAssertEqual(LocationQueries.distanceText(5), "0 m")
        XCTAssertEqual(LocationQueries.distanceText(999), "990 m")
        XCTAssertEqual(LocationQueries.distanceText(1234), "1.2 km")
        XCTAssertEqual(LocationQueries.distanceText(-50), "0 m")
    }

    func testDistanceTextWithBrokenValues() {
        _ = LocationQueries.distanceText(.nan)
        _ = LocationQueries.distanceText(.infinity)
        XCTAssertEqual(LocationQueries.distanceText(-.infinity), "0 m")
        _ = LocationQueries.distanceText(1e300)
        _ = LocationQueries.distanceText(-1e300)
    }

    func testSafeInt() {
        XCTAssertEqual(LocationQueries.safeInt(3.7), 3)
        XCTAssertEqual(LocationQueries.safeInt(-3), 0)
        XCTAssertEqual(LocationQueries.safeInt(.nan), 0)
        XCTAssertEqual(LocationQueries.safeInt(.infinity), 0)
        XCTAssertEqual(LocationQueries.safeInt(-.infinity), 0)
        XCTAssertEqual(LocationQueries.safeInt(1e300), 1_000_000_000)
        XCTAssertEqual(LocationQueries.safeInt(Double(Int.max)), 1_000_000_000)
    }

    func testRangeText() {
        let start = base
        XCTAssertTrue(LocationQueries.rangeText(from: start, to: nil, showsDate: false).hasSuffix("〜"))
        let sameDay = LocationQueries.rangeText(from: start, to: start.addingTimeInterval(3600), showsDate: false)
        XCTAssertFalse(sameDay.contains("/"), sameDay)
        let nextDay = LocationQueries.rangeText(from: start, to: start.addingTimeInterval(86_400 * 2), showsDate: false)
        XCTAssertTrue(nextDay.contains("/"), nextDay)
    }
}

/// Saving locations (removing duplicates) and deleting records
final class LocationStoreRecordingTests: LocationStoreTestCase {
    /// Use well-separated times for each test (the store remembers the time of the last saved point)
    private static var day = 0

    private func location(at date: Date, north meters: Double = 0, accuracy: Double = 10) -> CLLocation {
        CLLocation(
            coordinate: coordinate(north: meters), altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 10,
            timestamp: date
        )
    }

    private func uniqueBase() -> Date {
        Self.day += 1
        return Date(timeIntervalSince1970: 1_800_000_000 + Double(Self.day) * 86_400)
    }

    func testSamePlaceWithinFiveSecondsIsDropped() {
        let start = uniqueBase()
        store.add(location(at: start))
        store.add(location(at: start.addingTimeInterval(3)))
        XCTAssertEqual(store.pointCount, 1)
        store.add(location(at: start.addingTimeInterval(10)))
        XCTAssertEqual(store.pointCount, 2)
    }

    /// At speed the points of "down to the path taken" are 20 m apart and less than five seconds apart: all are kept
    func testFastMoveWithinFiveSecondsIsKept() {
        let start = uniqueBase()
        store.add(location(at: start))
        store.add(location(at: start.addingTimeInterval(1), north: 25))
        store.add(location(at: start.addingTimeInterval(2), north: 50))
        XCTAssertEqual(store.pointCount, 3)
    }

    /// A rough fix within its own error of the last point is the same place, however far apart the coordinates look
    func testDuplicateAllowsForTheErrorOfTheNewPoint() {
        let start = uniqueBase()
        let last = location(at: start)
        XCTAssertTrue(LocationStore.isDuplicate(location(at: start.addingTimeInterval(2), north: 300, accuracy: 500), of: last))
        XCTAssertFalse(LocationStore.isDuplicate(location(at: start.addingTimeInterval(2), north: 300, accuracy: 100), of: last))
        XCTAssertFalse(LocationStore.isDuplicate(location(at: start.addingTimeInterval(5), north: 0), of: last))
        XCTAssertFalse(LocationStore.isDuplicate(last, of: nil))
    }

    func testDeleteBefore() {
        addPoint(at: 0, north: 0)
        addPoint(at: 100, north: 0)
        try? store.modelContext.save()
        store.delete(before: time(50))
        XCTAssertEqual(store.pointCount, 1)
    }

    /// Stay records written by earlier versions are all deleted by the cleanup, and points are left alone
    func testPurgeLegacyVisitsDeletesThemAndKeepsPoints() throws {
        addPoint(at: 0, north: 0)
        addLegacyVisit(from: 10, to: 20)
        addLegacyVisit(from: 30, to: nil, north: 500)
        try store.modelContext.save()
        XCTAssertEqual(store.legacyVisitCount, 2)
        XCTAssertEqual(try LocationStore.purgeLegacyVisits(in: store.modelContext), 2)
        XCTAssertEqual(store.legacyVisitCount, 0)
        XCTAssertEqual(store.pointCount, 1)
        // Running it again is harmless
        XCTAssertEqual(try LocationStore.purgeLegacyVisits(in: store.modelContext), 0)
    }
}

/// Deciding whether a new location is a move worth recording ("down to the path taken")
final class LocationRecorderMovementTests: XCTestCase {
    private func location(north meters: Double, accuracy: Double) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 43.0687 + meters / 111_000, longitude: 141.3508),
            altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: Date()
        )
    }

    func testFirstLocationIsAlwaysAMove() {
        XCTAssertTrue(LocationRecorder.isMovement(from: nil, to: location(north: 0, accuracy: 80)))
    }

    func testMoveMustExceedTheThresholdAndTheError() {
        let anchor = location(north: 0, accuracy: 5)
        // Within the 20 m threshold
        XCTAssertFalse(LocationRecorder.isMovement(from: anchor, to: location(north: 10, accuracy: 5)))
        XCTAssertTrue(LocationRecorder.isMovement(from: anchor, to: location(north: 30, accuracy: 5)))
        // A rough fix (80 m error) 60 m away is within its own error: the device may not have moved
        XCTAssertFalse(LocationRecorder.isMovement(from: anchor, to: location(north: 60, accuracy: 80)))
        XCTAssertTrue(LocationRecorder.isMovement(from: anchor, to: location(north: 120, accuracy: 80)))
    }
}

/// Telling why the records could not be opened or saved
@MainActor
final class LocationStoreCauseTests: XCTestCase {
    private typealias Opener = LocationStoreOpener

    private let plenty: Int64 = 5 * 1024 * 1024 * 1024
    private let someError = NSError(domain: "SwiftData.SwiftDataError", code: 1)

    private func circumstances(
        free: Int64?, unlocked: Bool = true, readable: Bool = true
    ) -> LocationStoreOpener.Circumstances {
        LocationStoreOpener.Circumstances(freeBytes: free, isProtectedDataAvailable: unlocked, isStoreReadable: readable)
    }

    func testLittleFreeSpaceIsOutOfSpaceWhateverTheError() {
        XCTAssertEqual(Opener.cause(of: someError, circumstances: circumstances(free: 1024)), .outOfSpace)
        XCTAssertEqual(
            Opener.cause(of: someError, circumstances: circumstances(free: Opener.lowSpaceBytes)),
            .other("SwiftData.SwiftDataError 1")
        )
    }

    func testDiskFullErrorsAreOutOfSpaceEvenWhenFreeSpaceIsUnknown() {
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let sqliteKey = NSError(domain: NSCocoaErrorDomain, code: 134_030, userInfo: ["NSSQLiteErrorDomain": 13])
        let nested = NSError(domain: NSCocoaErrorDomain, code: 134_030, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: "NSSQLiteErrorDomain", code: 13),
        ])
        for error in [cocoa, posix, sqliteKey, nested] {
            XCTAssertEqual(Opener.cause(of: error, circumstances: circumstances(free: nil)), .outOfSpace, "\(error)")
        }
        // Another SQLite code is not "full"
        let ioError = NSError(domain: NSCocoaErrorDomain, code: 134_030, userInfo: ["NSSQLiteErrorDomain": 10])
        XCTAssertEqual(
            Opener.cause(of: ioError, circumstances: circumstances(free: plenty)), .other("NSCocoaErrorDomain 134030")
        )
    }

    /// "Locked" needs both signs: the device is locked and the store cannot be read
    func testLockedNeedsBothTheLockAndAnUnreadableStore() {
        XCTAssertEqual(
            Opener.cause(of: someError, circumstances: circumstances(free: plenty, unlocked: false, readable: false)),
            .locked
        )
        // Locked, but the store is readable (unlocked once since the restart): the lock is not the cause
        XCTAssertEqual(
            Opener.cause(of: someError, circumstances: circumstances(free: plenty, unlocked: false, readable: true)),
            .other("SwiftData.SwiftDataError 1")
        )
        XCTAssertEqual(
            Opener.cause(of: someError, circumstances: circumstances(free: plenty, unlocked: true, readable: false)),
            .other("SwiftData.SwiftDataError 1")
        )
    }

    func testEachCauseHasItsOwnText() {
        let causes: [LocationStoreOpener.Cause] = [.outOfSpace, .locked, .other("X 1")]
        let texts = causes.map { Opener.Status.openFailed($0).text } + causes.map { Opener.Status.saveFailed($0).text }
        XCTAssertEqual(Set(texts).count, 6)
        XCTAssertTrue(Opener.Status.saveFailed(.other("X 1")).text.contains("X 1"))
    }
}
