import CoreLocation
import XCTest
@testable import AppTestHost

/// テストの土台。足あとの記録を空にしてから始める
@MainActor
class LocationStoreTestCase: XCTestCase {
    var store: LocationStore { LocationStore.shared }
    /// 基準の時刻（2026/1/10 0:00 UTC）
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

    /// 札幌駅あたりから、北へ meters 進んだ点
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
    func addVisit(from arrival: Double, to departure: Double?, north meters: Double = 0, name: String? = nil) -> StayVisit {
        let place = coordinate(north: meters)
        let visit = StayVisit(
            arrival: time(arrival), departure: departure.map(time),
            latitude: place.latitude, longitude: place.longitude, accuracy: 20
        )
        visit.placeName = name
        store.modelContext.insert(visit)
        return visit
    }
}

/// 期間で調べたときの、滞在と移動の行
final class TimelineQueryTests: LocationStoreTestCase {
    private func timeline() -> TimelineResult {
        store.save()
        return LocationQueries.timeline(from: time(-60), to: time(300))
    }

    func testStayMoveStay() {
        addVisit(from: 0, to: 60, name: "家")
        for (index, minute) in [70.0, 80, 90, 100].enumerated() {
            addPoint(at: minute, north: Double(index) * 500)
        }
        addVisit(from: 110, to: 180, north: 1500, name: "会社")
        let rows = timeline().rows
        XCTAssertEqual(rows.map(\.kind), [.stay, .move, .stay])
        XCTAssertEqual(rows.map(\.title), ["家", "移動", "会社"])
        XCTAssertEqual(rows[0].detail, "1時間")
        XCTAssertEqual(rows[1].start, time(70))
        XCTAssertEqual(rows[1].end, time(100))
        XCTAssertTrue(rows[1].detail.contains("1.5 km"), rows[1].detail)
        XCTAssertNil(rows[1].coordinate)
        XCTAssertNotNil(rows[2].coordinate)
    }

    /// iOS がまれに届ける「出発が到着より前」の滞在は飛ばす
    func testVisitDepartingBeforeArrivalIsSkipped() {
        addVisit(from: 0, to: 60, name: "家")
        addVisit(from: 120, to: 90, name: "おかしな滞在")
        let rows = timeline().rows
        XCTAssertEqual(rows.map(\.title), ["家"])
    }

    func testBackToBackStaysAtSamePlaceAreMerged() {
        addVisit(from: 0, to: 60, name: "家")
        addVisit(from: 65, to: 120, name: "家")
        let rows = timeline().rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].start, time(0))
        XCTAssertEqual(rows[0].end, time(120))
        XCTAssertEqual(rows[0].detail, "2時間")
    }

    func testStaysWithLongGapAreNotMerged() {
        addVisit(from: 0, to: 60, name: "家")
        addVisit(from: 80, to: 120, name: "家")
        XCTAssertEqual(timeline().rows.count, 2)
    }

    func testBackToBackStaysAtDifferentPlacesAreNotMerged() {
        addVisit(from: 0, to: 60, name: "家")
        addVisit(from: 62, to: 120, name: "コンビニ")
        XCTAssertEqual(timeline().rows.map(\.title), ["家", "コンビニ"])
    }

    /// 前の版で「滞在中」のまま残った滞在は、次の滞在に着いた時点で終わったことにする
    func testOpenVisitEndsAtNextArrival() {
        addVisit(from: 0, to: nil, name: "家")
        addVisit(from: 90, to: 120, north: 2000, name: "駅")
        let rows = timeline().rows
        XCTAssertEqual(rows.first?.end, time(90))
        XCTAssertEqual(rows.first?.detail, "1時間30分")
    }

    func testLastOpenVisitIsStillStaying() {
        addVisit(from: 0, to: nil, name: "家")
        let rows = timeline().rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].end)
        XCTAssertEqual(rows[0].detail, "滞在中")
    }

    /// ほとんど動いていない（100 m 未満）ものは、誤差の揺れなので移動として出さない
    func testJitterIsNotAMove() {
        addVisit(from: 0, to: 60, name: "家")
        addPoint(at: 70, north: 0)
        addPoint(at: 80, north: 30)
        addPoint(at: 90, north: 60)
        addVisit(from: 100, to: 160, north: 60, name: "となり")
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
        addVisit(from: -300, to: -200, name: "前の日")
        addVisit(from: 0, to: 60, name: "家")
        XCTAssertEqual(timeline().rows.map(\.title), ["家"])
    }

    func testStaysNearPlace() {
        addVisit(from: 0, to: 60, name: "家")
        addVisit(from: 120, to: 180, north: 5000, name: "遠く")
        addPoint(at: 200, north: 10)
        addPoint(at: 210, north: 20)
        store.save()
        let stays = LocationQueries.stays(near: coordinate(north: 0), radius: 200)
        // 新しい順。滞在と、近くの点のまとまり
        XCTAssertEqual(stays.count, 2)
        XCTAssertEqual(stays[0].start, time(200))
        XCTAssertEqual(stays[0].end, time(210))
        XCTAssertEqual(stays[1].start, time(0))
        XCTAssertEqual(stays[1].end, time(60))
    }
}

/// 時間のスライダーで使う「その時刻にいた場所」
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

    /// 記録が 10 分以上あいている間は、あく前の場所にいたことにする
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
            title: "家", detail: "", coordinate: nil
        )
        let open = TimelineRow(
            kind: .stay, start: base.addingTimeInterval(1200), end: nil,
            title: "会社", detail: "", coordinate: nil
        )
        let result = TimelineResult(rows: [stay, open])
        XCTAssertEqual(result.row(at: base.addingTimeInterval(300))?.title, "家")
        XCTAssertNil(result.row(at: base.addingTimeInterval(900)))
        XCTAssertEqual(result.row(at: base.addingTimeInterval(99_999))?.title, "会社")
    }
}

/// 表示用の文字。壊れた記録（とても大きい数・数でない値）でも落ちないこと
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

/// 位置と滞在の保存（重複の取り除き）
final class LocationStoreRecordingTests: LocationStoreTestCase {
    /// テストごとに離れた時刻を使う（直前に保存した点の時刻をストアが覚えているため）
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
        // 「離れた」の通知は、同じ到着時刻（保存のずれ込みで少しずれることもある）で届く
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
        store.save()
        store.delete(before: time(50))
        XCTAssertEqual(store.pointCount, 1)
        XCTAssertEqual(store.visitCount, 0)
    }
}

/// CLVisit は作れないので、値を差し替えた子クラスで iOS からの通知をまねる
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
