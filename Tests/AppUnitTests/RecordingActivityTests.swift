import CoreLocation
import XCTest
@testable import AppTestHost

/// The distance and the links of the Live Activity (its look needs a device)
final class RecordingActivityTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// 0.001 degrees of latitude is about 111 m
    private func point(_ step: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: 35 + step * 0.001, longitude: 139)
    }

    func testDistanceAddsUpAlongThePath() {
        var distance = DayDistance(day: time(28, 9), calendar: calendar)
        distance.add(point(0), at: time(28, 9), calendar: calendar)
        XCTAssertEqual(distance.meters, 0)
        distance.add(point(1), at: time(28, 9, 1), calendar: calendar)
        distance.add(point(0), at: time(28, 9, 2), calendar: calendar)
        XCTAssertEqual(distance.meters, 222, accuracy: 2)
        XCTAssertEqual(distance.lastTime, time(28, 9, 2))
    }

    func testNextDayStartsFromZero() {
        var distance = DayDistance(day: time(28, 9), calendar: calendar)
        distance.add(point(0), at: time(28, 23), calendar: calendar)
        distance.add(point(1), at: time(28, 23, 1), calendar: calendar)
        distance.add(point(2), at: time(29, 0, 1), calendar: calendar)
        XCTAssertEqual(distance.day, time(29, 0))
        XCTAssertEqual(distance.meters, 0)
        distance.add(point(3), at: time(29, 0, 2), calendar: calendar)
        XCTAssertEqual(distance.meters, 111, accuracy: 1)
    }

    func testLatePointsAreIgnored() {
        var distance = DayDistance(day: time(28, 9), calendar: calendar)
        distance.add(point(9), at: time(27, 23), calendar: calendar)
        XCTAssertNil(distance.lastTime)
        distance.add(point(0), at: time(28, 9), calendar: calendar)
        distance.add(point(5), at: time(28, 8), calendar: calendar)
        XCTAssertEqual(distance.meters, 0)
        XCTAssertEqual(distance.lastTime, time(28, 9))
    }

    func testLinks() {
        XCTAssertEqual(RecordingActivityLink(RecordingActivityLink.today.url), .today)
        XCTAssertEqual(RecordingActivityLink(RecordingActivityLink.settings.url), .settings)
        XCTAssertNil(RecordingActivityLink(URL(string: "https://today")!))
        XCTAssertNil(RecordingActivityLink(URL(string: "wherebook://other")!))
    }
}
