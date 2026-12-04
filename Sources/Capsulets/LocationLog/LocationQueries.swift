import CoreLocation
import Foundation

/// One row within a period (a stay or a movement)
struct TimelineRow: Identifiable {
    enum Kind {
        case stay
        case move
    }

    let id = UUID()
    let kind: Kind
    let start: Date
    /// nil while the stay is ongoing
    let end: Date?
    let title: String
    let detail: String
    /// The place stayed at (nil for a movement)
    let coordinate: CLLocationCoordinate2D?
}

/// The result of looking up a period
struct TimelineResult {
    /// One point of the line drawn on the map (when and where the person was)
    struct Sample {
        let time: Date
        let coordinate: CLLocationCoordinate2D
    }

    /// Points in time order (thinned out when there are many)
    var samples: [Sample] = []
    var rows: [TimelineRow] = []
    var pointCount = 0

    var path: [CLLocationCoordinate2D] {
        samples.map(\.coordinate)
    }

    /// The place the person was at that time. If the records are 10 minutes or more apart, the person is assumed to have stayed where they were before the gap
    func coordinate(at time: Date) -> CLLocationCoordinate2D? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if time <= first.time { return first.coordinate }
        if time >= last.time { return last.coordinate }
        // Find the first point after time with a binary search
        var low = 0
        var high = samples.count - 1
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        let after = samples[low]
        let before = samples[low - 1]
        let gap = after.time.timeIntervalSince(before.time)
        guard gap > 0, gap < 10 * 60 else { return before.coordinate }
        let ratio = time.timeIntervalSince(before.time) / gap
        return CLLocationCoordinate2D(
            latitude: before.coordinate.latitude + (after.coordinate.latitude - before.coordinate.latitude) * ratio,
            longitude: before.coordinate.longitude + (after.coordinate.longitude - before.coordinate.longitude) * ratio
        )
    }

    /// The stay or movement at that time
    func row(at time: Date) -> TimelineRow? {
        rows.last { $0.start <= time && time <= ($0.end ?? .distantFuture) }
    }
}

@MainActor
enum LocationQueries {
    // MARK: - By period

    static func timeline(from start: Date, to end: Date) -> TimelineResult {
        let store = LocationStore.shared
        let points = store.points(from: start, to: end)
        let visits = store.visits(from: start, to: end)

        var result = TimelineResult()
        result.pointCount = points.count
        // When there are many points, thin out the line drawn on the map
        let step = max(1, points.count / 3000)
        result.samples = stride(from: 0, to: points.count, by: step).map {
            TimelineResult.Sample(time: points[$0].timestamp, coordinate: points[$0].coordinate)
        }
        if let last = points.last, step > 1 {
            result.samples.append(TimelineResult.Sample(time: last.timestamp, coordinate: last.coordinate))
        }

        var cursor = start
        for (index, visit) in visits.enumerated() {
            // A stay still marked "ongoing" while a later stay exists (recorded earlier) is treated as ended when the next one arrived
            let nextArrival = visits.dropFirst(index + 1).first?.arrival
            let departure = visit.departure ?? nextArrival
            // iOS rarely delivers a stay whose departure is before its arrival. Skip it together with those contained in the previous stay
            if let departure, departure < visit.arrival { continue }
            if let departure, departure <= cursor, visit.arrival < cursor { continue }
            // If stays at the same place continue after a short gap, merge them into one
            if let last = result.rows.last, let lastEnd = last.end,
               shouldMergeStay(last, arrival: visit.arrival, coordinate: visit.coordinate) {
                let newEnd = departure.map { max($0, lastEnd) }
                result.rows[result.rows.count - 1] = TimelineRow(
                    kind: .stay,
                    start: last.start,
                    end: newEnd,
                    title: last.title,
                    detail: newEnd.map { durationText(from: last.start, to: $0) } ?? "滞在中",
                    coordinate: last.coordinate
                )
                cursor = max(cursor, newEnd ?? end)
                continue
            }
            if let move = moveRow(points, from: cursor, to: visit.arrival) {
                result.rows.append(move)
            }
            result.rows.append(TimelineRow(
                kind: .stay,
                start: visit.arrival,
                end: departure,
                title: stayTitle,
                detail: departure.map { durationText(from: visit.arrival, to: $0) } ?? "滞在中",
                coordinate: visit.coordinate
            ))
            cursor = max(cursor, departure ?? end)
        }
        if let move = moveRow(points, from: cursor, to: end) {
            result.rows.append(move)
        }
        return result
    }

    /// The heading of a stay row. No place name is attached (the map shows where the person was)
    nonisolated static let stayTitle = "滞在"

    /// The distance (m) treated as the same place. Matches moveRow treating movements under 100 m as error jitter and not showing them
    nonisolated static let samePlaceRadius: CLLocationDistance = 100

    /// Whether two stays are at the same place
    nonisolated static func isSamePlace(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) <= samePlaceRadius
    }

    /// If the previous row is a stay at the same place and the next stay begins less than 10 minutes after it ended, merge them into one
    nonisolated static func shouldMergeStay(
        _ last: TimelineRow, arrival: Date, coordinate: CLLocationCoordinate2D
    ) -> Bool {
        guard last.kind == .stay, let lastEnd = last.end, let lastCoordinate = last.coordinate else { return false }
        return isSamePlace(lastCoordinate, coordinate) && arrival.timeIntervalSince(lastEnd) < 10 * 60
    }

    private static func moveRow(_ points: [LocationPoint], from start: Date, to end: Date) -> TimelineRow? {
        guard start < end else { return nil }
        let segment = points.filter { $0.timestamp >= start && $0.timestamp <= end }
        guard segment.count >= 2, let first = segment.first, let last = segment.last else { return nil }
        var distance: CLLocationDistance = 0
        for (previous, next) in zip(segment, segment.dropFirst()) {
            distance += next.location.distance(from: previous.location)
        }
        // Things that barely moved are error jitter, so do not show them
        guard distance >= 100 else { return nil }
        return TimelineRow(
            kind: .move,
            start: first.timestamp,
            end: last.timestamp,
            title: "移動",
            detail: "約\(distanceText(distance))・\(durationText(from: first.timestamp, to: last.timestamp))",
            coordinate: nil
        )
    }

    // MARK: - By place

    /// The periods when the person was within radius (m) of the center. Newest first
    static func stays(near center: CLLocationCoordinate2D, radius: Double) -> [DateInterval] {
        let store = LocationStore.shared
        let centerLocation = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let box = BoundingBox(center: center, radius: radius)
        var intervals: [DateInterval] = []

        for visit in store.visits(in: box) where visit.location.distance(from: centerLocation) <= radius {
            intervals.append(DateInterval(start: visit.arrival, end: max(visit.arrival, visit.departure ?? Date())))
        }

        // Group points within the range that are close in time
        let maxGap: TimeInterval = 20 * 60
        var current: DateInterval?
        for point in store.points(in: box) where point.location.distance(from: centerLocation) <= radius {
            if let interval = current, point.timestamp.timeIntervalSince(interval.end) <= maxGap {
                current = DateInterval(start: interval.start, end: max(interval.end, point.timestamp))
            } else {
                if let interval = current {
                    intervals.append(interval)
                }
                current = DateInterval(start: point.timestamp, duration: 0)
            }
        }
        if let interval = current {
            intervals.append(interval)
        }

        // Merge those that overlap or follow right after one another
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, interval.start.timeIntervalSince(last.end) <= 10 * 60 {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged.reversed()
    }

    // MARK: - Display strings

    static func durationText(from start: Date, to end: Date) -> String {
        let minutes = safeInt(end.timeIntervalSince(start) / 60)
        if minutes < 60 {
            return "\(minutes)分"
        }
        return minutes % 60 == 0 ? "\(minutes / 60)時間" : "\(minutes / 60)時間\(minutes % 60)分"
    }

    static func distanceText(_ meters: CLLocationDistance) -> String {
        meters < 1000 ? "\(safeInt(meters / 10) * 10) m" : String(format: "%.1f km", meters / 1000)
    }

    /// Make it a non-negative integer. Converting a too-large or non-numeric value (a corrupted record) to Int crashes, so convert after clamping it into range
    static func safeInt(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value, 0), 1_000_000_000))
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "H:mm"
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d(E) H:mm"
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "yyyy/M/d(E)"
        return formatter
    }()

    private static let preciseFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M/d(E) H:mm:ss"
        return formatter
    }()

    static func preciseText(_ date: Date) -> String { preciseFormatter.string(from: date) }
    static func timeText(_ date: Date) -> String { timeFormatter.string(from: date) }
    static func dateTimeText(_ date: Date) -> String { dateTimeFormatter.string(from: date) }
    static func dateText(_ date: Date) -> String { dateFormatter.string(from: date) }

    /// "9:12〜12:40". When it crosses a date, the end also gets a date
    static func rangeText(from start: Date, to end: Date?, showsDate: Bool) -> String {
        let startText = showsDate ? dateTimeText(start) : timeText(start)
        guard let end else { return "\(startText)〜" }
        let isSameDay = Calendar.current.isDate(start, inSameDayAs: end)
        return "\(startText)〜\(isSameDay ? timeText(end) : dateTimeText(end))"
    }
}
