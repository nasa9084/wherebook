#if DEBUG
import CoreLocation
import Foundation

/// Made-up records for the App Store screenshots. Used only when a Debug build is launched with `-WherebookDemoData`
/// (the screenshot UI test does this); never compiled into a Release build.
/// It replaces every record and a few settings, so it is meant for a simulator only
@MainActor
enum DemoData {
    static let argument = "-WherebookDemoData"

    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains(argument) }

    /// The place the by-map screenshot searches around (Ueno Park). The UI test sets the simulator's location here
    static let searchCenter = CLLocationCoordinate2D(latitude: 35.7148, longitude: 139.7731)

    /// The period the by-time screen opens with: yesterday, 9:00 to 19:00
    static var shownRange: (start: Date, end: Date) {
        let day = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -1, to: Date())!)
        return (day.addingTimeInterval(9 * 3600), day.addingTimeInterval(19 * 3600))
    }

    private static var calendar: Calendar { .current }

    /// Replace the records and settings with the demo set. Call before the recorder would start
    /// (the recorder is not started in demo mode, so the simulator's own location is not added)
    static func install() {
        guard isActive else { return }
        let defaults = UserDefaults.standard
        defaults.set("detailed", forKey: "locationLog.mode")
        defaults.set(true, forKey: "cloudBackup.enabled")
        defaults.set("daily", forKey: "cloudBackup.frequency")
        defaults.set(3, forKey: "cloudBackup.hour")
        defaults.set(0, forKey: "cloudBackup.minute")
        defaults.set("backups/wherebook", forKey: "cloudBackup.folderName")
        defaults.set(true, forKey: "cloudBackup.wifiOnly")

        // "Detailed" since before the first demo record, so the per-day list shows the detail for every day
        let historyStart = calendar.date(byAdding: .day, value: -15, to: Date())!
        ModeHistory().clear()
        ModeHistory().record("detailed", at: historyStart)

        let store = LocationStore.shared
        store.deleteAll()
        var random = SeededRandom(seed: 9084)
        for daysAgo in 1...14 {
            // A few days without any outing, as in real life
            guard ![3, 8, 12].contains(daysAgo) else { continue }
            let day = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -daysAgo, to: Date())!)
            let route = daysAgo == 1 ? routes[0] : routes[daysAgo % routes.count]
            let departure = day.addingTimeInterval(TimeInterval(9 * 3600 + 30 * 60 + random.next(upTo: 90) * 60))
            for point in walk(route, departingAt: departure, random: &random) {
                store.modelContext.insert(point)
            }
        }
        try? store.modelContext.save()
    }

    /// A stop on a route: where, and how many minutes the person stays there (no points while staying, as on a device)
    private struct Stop {
        let latitude: Double
        let longitude: Double
        let stayMinutes: Int

        init(_ latitude: Double, _ longitude: Double, stay: Int = 0) {
            self.latitude = latitude
            self.longitude = longitude
            stayMinutes = stay
        }
    }

    /// Walks around central Tokyo. The first is the day shown on the by-time screen; most pass through Ueno Park
    private static let routes: [[Stop]] = [
        [
            Stop(35.6812, 139.7671),  // Tokyo Station
            Stop(35.6852, 139.7600),
            Stop(35.6870, 139.7545, stay: 50),  // Imperial Palace East Gardens
            Stop(35.6935, 139.7560),
            Stop(35.6959, 139.7576, stay: 40),  // Jimbocho
            Stop(35.6995, 139.7650),  // Ochanomizu
            Stop(35.6984, 139.7731, stay: 35),  // Akihabara
            Stop(35.7065, 139.7740),
            Stop(35.7148, 139.7731, stay: 60),  // Ueno Park
            Stop(35.7125, 139.7850),
            Stop(35.7110, 139.7960),
            Stop(35.7148, 139.7967, stay: 45),  // Senso-ji
        ],
        [
            Stop(35.7138, 139.7770),  // Ueno Station
            Stop(35.7148, 139.7731, stay: 30),  // Ueno Park
            Stop(35.7205, 139.7700),
            Stop(35.7270, 139.7660, stay: 40),  // Yanaka
            Stop(35.7281, 139.7710),  // Nippori
        ],
        [
            Stop(35.6984, 139.7731),  // Akihabara
            Stop(35.7065, 139.7740),
            Stop(35.7148, 139.7731, stay: 45),  // Ueno Park
            Stop(35.7180, 139.7790),
            Stop(35.7148, 139.7967, stay: 30),  // Senso-ji
        ],
        [
            Stop(35.6812, 139.7671),  // Tokyo Station
            Stop(35.6745, 139.7660),
            Stop(35.6717, 139.7650, stay: 50),  // Ginza
            Stop(35.6685, 139.7690),
            Stop(35.6655, 139.7707, stay: 40),  // Tsukiji
        ],
    ]

    /// Points every ~20 m at walking speed between the stops, with a little GPS jitter
    private static func walk(_ route: [Stop], departingAt departure: Date, random: inout SeededRandom) -> [LocationPoint] {
        let spacing = 20.0
        let speed = 1.25  // m/s
        var time = departure
        var points: [LocationPoint] = []
        for (from, to) in zip(route, route.dropFirst()) {
            let start = CLLocation(latitude: from.latitude, longitude: from.longitude)
            let distance = start.distance(from: CLLocation(latitude: to.latitude, longitude: to.longitude))
            let steps = max(1, Int(distance / spacing))
            for step in 0..<steps {
                let fraction = Double(step) / Double(steps)
                let jitter = 0.00003
                points.append(LocationPoint(
                    timestamp: time,
                    latitude: from.latitude + (to.latitude - from.latitude) * fraction + (random.unit() - 0.5) * jitter,
                    longitude: from.longitude + (to.longitude - from.longitude) * fraction + (random.unit() - 0.5) * jitter,
                    accuracy: 5 + random.unit() * 10,
                    // Mostly with the app closed, sometimes while looking at it
                    recordedInBackground: random.unit() < 0.85
                ))
                time += spacing / speed
            }
            // While staying, iOS rests the GPS: only a point now and then
            var stayed = 0
            while stayed < to.stayMinutes {
                points.append(LocationPoint(
                    timestamp: time + TimeInterval(stayed * 60),
                    latitude: to.latitude + (random.unit() - 0.5) * 0.0002,
                    longitude: to.longitude + (random.unit() - 0.5) * 0.0002,
                    accuracy: 10 + random.unit() * 20,
                    recordedInBackground: true
                ))
                stayed += 10 + random.next(upTo: 10)
            }
            time += TimeInterval(to.stayMinutes * 60)
        }
        if let last = route.last {
            points.append(LocationPoint(
                timestamp: time, latitude: last.latitude, longitude: last.longitude, accuracy: 8, recordedInBackground: true
            ))
        }
        return points
    }

    /// The same records on every run (so the screenshots are reproducible)
    private struct SeededRandom {
        var state: UInt64

        init(seed: UInt64) { state = seed }

        mutating func nextRaw() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }

        mutating func unit() -> Double { Double(nextRaw() % 1_000_000) / 1_000_000 }

        mutating func next(upTo limit: Int) -> Int { Int(nextRaw() % UInt64(limit)) }
    }
}
#endif
