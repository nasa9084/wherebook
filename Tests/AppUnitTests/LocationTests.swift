import CoreLocation
import XCTest
@testable import AppTestHost

/// The test base. Start with Ashiato's records emptied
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

    @discardableResult
    func addVisit(from arrival: Double, to departure: Double?, north meters: Double = 0) -> StayVisit {
        let place = coordinate(north: meters)
        let visit = StayVisit(
            arrival: time(arrival), departure: departure.map(time),
            latitude: place.latitude, longitude: place.longitude, accuracy: 20
        )
        store.modelContext.insert(visit)
        return visit
    }
}

/// The stay and movement rows when looked up by period.
/// The processing that merges consecutive stays at the same place is planned to change to compare by distance, not place name, so it is not checked yet
final class TimelineQueryTests: LocationStoreTestCase {
    private func timeline() -> TimelineResult {
        try? store.modelContext.save()
        return LocationQueries.timeline(from: time(-60), to: time(300))
    }

    func testStayMoveStay() {
        addVisit(from: 0, to: 60)
        for (index, minute) in [70.0, 80, 90, 100].enumerated() {
            addPoint(at: minute, north: Double(index) * 500)
        }
        addVisit(from: 110, to: 180, north: 1500)
        let rows = timeline().rows
        XCTAssertEqual(rows.map(\.kind), [.stay, .move, .stay])
        XCTAssertEqual(rows[0].start, time(0))
        XCTAssertEqual(rows[0].end, time(60))
        XCTAssertEqual(rows[0].detail, "1時間")
        XCTAssertEqual(rows[1].start, time(70))
        XCTAssertEqual(rows[1].end, time(100))
        XCTAssertTrue(rows[1].detail.contains("1.5 km"), rows[1].detail)
        XCTAssertNil(rows[1].coordinate)
        XCTAssertNotNil(rows[2].coordinate)
        XCTAssertEqual(rows[2].start, time(110))
    }

    /// A stay iOS rarely delivers whose departure is before its arrival is skipped
    func testVisitDepartingBeforeArrivalIsSkipped() {
        addVisit(from: 0, to: 60)
        addVisit(from: 120, to: 90, north: 5000)
        let rows = timeline().rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.start, time(0))
    }

    /// A stay left "ongoing" by an earlier version is treated as ended when the next stay arrives
    func testOpenVisitEndsAtNextArrival() {
        addVisit(from: 0, to: nil)
        addVisit(from: 90, to: 120, north: 2000)
        let rows = timeline().rows
        XCTAssertEqual(rows.first?.end, time(90))
        XCTAssertEqual(rows.first?.detail, "1時間30分")
    }

    func testLastOpenVisitIsStillStaying() {
        addVisit(from: 0, to: nil)
        let rows = timeline().rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].end)
        XCTAssertEqual(rows[0].detail, "滞在中")
    }

    /// Things that barely moved (under 100 m) are error jitter, so they are not shown as movement
    func testJitterIsNotAMove() {
        addVisit(from: 0, to: 60)
        addPoint(at: 70, north: 0)
        addPoint(at: 80, north: 30)
        addPoint(at: 90, north: 60)
        addVisit(from: 120, to: 160, north: 3000)
        XCTAssertEqual(timeline().rows.map(\.kind), [.stay, .stay])
    }

    func testOnlyPointsGivesOneMove() {
        addPoint(at: 10, north: 0)
        addPoint(at: 20, north: 1000)
        let result = timeline()
        XCTAssertEqual(result.rows.map(\.kind), [.move])
        XCTAssertEqual(result.pointCount, 2)
        XCTAssertEqual(result.samples.count, 2)
    }

    func testVisitsOutsidePeriodAreIgnored() {
        addVisit(from: -300, to: -200, north: 5000)
        addVisit(from: 0, to: 60)
        let rows = timeline().rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.start, time(0))
    }

    func testStaysNearPlace() {
        addVisit(from: 0, to: 60)
        addVisit(from: 120, to: 180, north: 5000)
        addPoint(at: 200, north: 10)
        addPoint(at: 210, north: 20)
        try? store.modelContext.save()
        let stays = LocationQueries.stays(near: coordinate(north: 0), radius: 200)
        // Newest first. Stays and groups of nearby points
        XCTAssertEqual(stays.count, 2)
        XCTAssertEqual(stays[0].start, time(200))
        XCTAssertEqual(stays[0].end, time(210))
        XCTAssertEqual(stays[1].start, time(0))
        XCTAssertEqual(stays[1].end, time(60))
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

    func testRowAtTime() {
        let stay = TimelineRow(
            kind: .stay, start: base, end: base.addingTimeInterval(600),
            title: LocationQueries.stayTitle, detail: "", coordinate: nil
        )
        let open = TimelineRow(
            kind: .stay, start: base.addingTimeInterval(1200), end: nil,
            title: LocationQueries.stayTitle, detail: "", coordinate: nil
        )
        let result = TimelineResult(rows: [stay, open])
        XCTAssertEqual(result.row(at: base.addingTimeInterval(300))?.start, base)
        XCTAssertNil(result.row(at: base.addingTimeInterval(900)))
        XCTAssertEqual(result.row(at: base.addingTimeInterval(99_999))?.start, base.addingTimeInterval(1200))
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

/// Saving locations and stays (removing duplicates)
final class LocationStoreRecordingTests: LocationStoreTestCase {
    /// Use well-separated times for each test (the store remembers the time of the last saved point)
    private static var day = 0

    private func location(at date: Date) -> CLLocation {
        CLLocation(
            coordinate: coordinate(north: 0), altitude: 0, horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: date
        )
    }

    private func uniqueBase() -> Date {
        Self.day += 1
        return Date(timeIntervalSince1970: 1_800_000_000 + Double(Self.day) * 86_400)
    }

    func testPointsWithinFiveSecondsAreDropped() {
        let start = uniqueBase()
        store.add(location(at: start))
        store.add(location(at: start.addingTimeInterval(3)))
        XCTAssertEqual(store.pointCount, 1)
        store.add(location(at: start.addingTimeInterval(10)))
        XCTAssertEqual(store.pointCount, 2)
    }

    func testDepartureUpdatesTheSameVisit() {
        let start = uniqueBase()
        store.add(FakeVisit(arrival: start, departure: .distantFuture, coordinate: coordinate(north: 0)))
        XCTAssertEqual(store.visitCount, 1)
        // The "departed" notification arrives with the same arrival time (it may differ slightly because of save drift)
        store.add(FakeVisit(arrival: start.addingTimeInterval(20), departure: start.addingTimeInterval(3600), coordinate: coordinate(north: 0)))
        XCTAssertEqual(store.visitCount, 1)
        let visits = store.visits(from: start.addingTimeInterval(-60), to: start.addingTimeInterval(7200))
        XCTAssertEqual(visits.first?.departure, start.addingTimeInterval(3600))
    }

    func testNewVisitClosesOpenPreviousVisit() {
        let start = uniqueBase()
        store.add(FakeVisit(arrival: start, departure: .distantFuture, coordinate: coordinate(north: 0)))
        store.add(FakeVisit(arrival: start.addingTimeInterval(7200), departure: .distantFuture, coordinate: coordinate(north: 3000)))
        XCTAssertEqual(store.visitCount, 2)
        let visits = store.visits(from: start.addingTimeInterval(-60), to: start.addingTimeInterval(9000))
        XCTAssertEqual(visits.first?.departure, start.addingTimeInterval(7200))
        XCTAssertNil(visits.last?.departure)
    }

    func testDeleteBefore() {
        addPoint(at: 0, north: 0)
        addPoint(at: 100, north: 0)
        addVisit(from: 10, to: 20)
        try? store.modelContext.save()
        store.delete(before: time(50))
        XCTAssertEqual(store.pointCount, 1)
        XCTAssertEqual(store.visitCount, 0)
    }
}

/// A CLVisit cannot be created, so imitate iOS notifications with a subclass that overrides the values
final class FakeVisit: CLVisit {
    private let arrival: Date
    private let departure: Date
    private let place: CLLocationCoordinate2D

    init(arrival: Date, departure: Date, coordinate: CLLocationCoordinate2D) {
        self.arrival = arrival
        self.departure = departure
        place = coordinate
        super.init()
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var arrivalDate: Date { arrival }
    override var departureDate: Date { departure }
    override var coordinate: CLLocationCoordinate2D { place }
    override var horizontalAccuracy: CLLocationAccuracy { 20 }
}
