import XCTest
@testable import AppTestHost

/// Per-day counts and the mode history (pure logic)
final class DailyCountTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 2026/1/10 0:00 UTC
    private let base = Date(timeIntervalSince1970: 1_768_003_200)

    private func at(day: Int, hour: Double) -> Date {
        base.addingTimeInterval(Double(day) * 86_400 + hour * 3_600)
    }

    @MainActor
    func testCountsPerDayNewestFirstWithEmptyDays() {
        let points: [(timestamp: Date, background: Bool)] = [
            (at(day: 0, hour: 1), false),
            (at(day: 0, hour: 23.9), true),
            (at(day: 2, hour: 0), true),
            (at(day: 2, hour: 12), true),
            (at(day: 2, hour: 13), false),
        ]
        let counts = LocationQueries.dailyCounts(points, days: 4, now: at(day: 2, hour: 15), calendar: utc)
        XCTAssertEqual(counts.map(\.day), [at(day: 2, hour: 0), at(day: 1, hour: 0), at(day: 0, hour: 0), at(day: -1, hour: 0)])
        XCTAssertEqual(counts.map(\.total), [3, 0, 2, 0])
        XCTAssertEqual(counts.map(\.background), [2, 0, 1, 0])
    }

    @MainActor
    func testPointsOutsideTheRangeAreIgnored() {
        let points: [(timestamp: Date, background: Bool)] = [
            (at(day: -5, hour: 1), false),
            (at(day: 3, hour: 1), false),
            (at(day: 1, hour: 1), false),
        ]
        let counts = LocationQueries.dailyCounts(points, days: 2, now: at(day: 1, hour: 5), calendar: utc)
        XCTAssertEqual(counts.map(\.total), [1, 0])
    }

    @MainActor
    func testZeroDaysGivesNothing() {
        XCTAssertEqual(LocationQueries.dailyCounts([], days: 0, now: base, calendar: utc), [])
    }

    func testAppendingSkipsSameModeAndKeepsNewest() {
        typealias Entry = ModeHistory.Entry
        var entries: [Entry] = []
        entries = ModeHistory.appending(Entry(at: 1, mode: "coarse"), to: entries)
        entries = ModeHistory.appending(Entry(at: 2, mode: "coarse"), to: entries)
        XCTAssertEqual(entries, [Entry(at: 1, mode: "coarse")])

        for index in 0..<(ModeHistory.maxEntries + 10) {
            entries = ModeHistory.appending(Entry(at: Double(10 + index), mode: index.isMultiple(of: 2) ? "detailed" : "off"), to: entries)
        }
        XCTAssertEqual(entries.count, ModeHistory.maxEntries)
        XCTAssertEqual(entries.last?.at, Double(10 + ModeHistory.maxEntries + 9))
    }

    func testModesInRange() {
        typealias Entry = ModeHistory.Entry
        let start = at(day: 1, hour: 0)
        let end = at(day: 2, hour: 0)
        let entries = [
            Entry(at: at(day: 0, hour: 9).timeIntervalSince1970, mode: "coarse"),
            Entry(at: at(day: 1, hour: 8).timeIntervalSince1970, mode: "detailed"),
            Entry(at: at(day: 1, hour: 20).timeIntervalSince1970, mode: "coarse"),
            Entry(at: at(day: 2, hour: 1).timeIntervalSince1970, mode: "off"),
        ]
        XCTAssertEqual(ModeHistory.modes(in: entries, from: start, to: end), ["coarse", "detailed", "coarse"])
        // Before anything was recorded, nothing is known
        XCTAssertEqual(ModeHistory.modes(in: entries, from: at(day: -2, hour: 0), to: at(day: -1, hour: 0)), [])
        // A change exactly at the start of the day counts as that day's mode
        XCTAssertEqual(ModeHistory.modes(in: entries, from: at(day: 1, hour: 8), to: at(day: 1, hour: 9)), ["detailed"])
    }
}

/// Fetching per-point summaries from the store
final class PointSummaryTests: LocationStoreTestCase {
    func testSummariesSinceStartInTimeOrder() {
        addPoint(at: 30, north: 0)
        addPoint(at: 10, north: 100)
        addPoint(at: -10, north: 200)
        let summaries = store.pointSummaries(since: time(0))
        XCTAssertEqual(summaries.map(\.timestamp), [time(10), time(30)])
        XCTAssertEqual(summaries.map(\.background), [false, false])
    }
}
