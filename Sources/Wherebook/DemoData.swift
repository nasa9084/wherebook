#if DEBUG
import CoreLocation
import Foundation
import MapKit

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

    /// Replace the settings with the demo ones. Call before the recorder would start.
    /// With `-WherebookDemoGenerate` as well, it also rebuilds the records along walking routes from Apple Maps
    /// and then quits the app; the screenshot test launches it once that way and then again without it.
    /// (The recorder does not record in demo mode, so the simulator's own location is never added)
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

        if ProcessInfo.processInfo.arguments.contains(generateArgument) {
            Task {
                await generate()
                exit(0)
            }
        }
    }

    static let generateArgument = "-WherebookDemoGenerate"

    private static func generate() async {
        // The walking path of every leg, looked up once (the same legs repeat over the days)
        var paths: [String: [CLLocationCoordinate2D]] = [:]
        for route in routes {
            for (from, to) in zip(route, route.dropFirst()) {
                let key = "\(from.latitude),\(from.longitude)-\(to.latitude),\(to.longitude)"
                if paths[key] == nil {
                    paths[key] = await walkingPath(from: from.coordinate, to: to.coordinate)
                }
            }
        }

        let store = LocationStore.shared
        store.deleteAll()
        var random = SeededRandom(seed: 9084)
        for daysAgo in 1...14 {
            // A few days without any outing, as in real life
            guard ![3, 8, 12].contains(daysAgo) else { continue }
            let day = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -daysAgo, to: Date())!)
            let route = daysAgo == 1 ? routes[0] : routes[daysAgo % routes.count]
            let legs = zip(route, route.dropFirst()).map { from, to in
                (path: paths["\(from.latitude),\(from.longitude)-\(to.latitude),\(to.longitude)"] ?? [], stop: to)
            }
            let departure = day.addingTimeInterval(TimeInterval(9 * 3600 + 30 * 60 + random.next(upTo: 90) * 60))
            for point in walk(legs, departingAt: departure, random: &random) {
                store.modelContext.insert(point)
            }
        }
        try? store.modelContext.save()
    }

    /// The walking route between two places from Apple Maps; a straight line if it cannot be found
    private static func walkingPath(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async -> [CLLocationCoordinate2D] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        request.transportType = .walking
        guard let route = try? await MKDirections(request: request).calculate().routes.first else {
            return [from, to]
        }
        let polyline = route.polyline
        var coordinates = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: polyline.pointCount)
        polyline.getCoordinates(&coordinates, range: NSRange(location: 0, length: polyline.pointCount))
        return coordinates
    }

    /// A stop on a route: where, and how many minutes the person stays there
    private struct Stop {
        let latitude: Double
        let longitude: Double
        let stayMinutes: Int

        init(_ latitude: Double, _ longitude: Double, stay: Int = 0) {
            self.latitude = latitude
            self.longitude = longitude
            stayMinutes = stay
        }

        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    /// Walks around central Tokyo. The first is the day shown on the by-time screen; most pass through Ueno Park.
    /// Only the places are listed; the paths between them come from Apple Maps' walking directions
    private static let routes: [[Stop]] = [
        [
            Stop(35.6812, 139.7671),  // Tokyo Station
            Stop(35.6870, 139.7580, stay: 50),  // Imperial Palace East Gardens (Otemon)
            Stop(35.6959, 139.7576, stay: 40),  // Jimbocho
            Stop(35.6984, 139.7731, stay: 35),  // Akihabara
            Stop(35.7148, 139.7731, stay: 60),  // Ueno Park
            Stop(35.7148, 139.7967, stay: 45),  // Senso-ji
        ],
        [
            Stop(35.7138, 139.7770),  // Ueno Station
            Stop(35.7148, 139.7731, stay: 30),  // Ueno Park
            Stop(35.7270, 139.7660, stay: 40),  // Yanaka
            Stop(35.7281, 139.7710),  // Nippori
        ],
        [
            Stop(35.6984, 139.7731),  // Akihabara
            Stop(35.7148, 139.7731, stay: 45),  // Ueno Park
            Stop(35.7148, 139.7967, stay: 30),  // Senso-ji
        ],
        [
            Stop(35.6812, 139.7671),  // Tokyo Station
            Stop(35.6717, 139.7650, stay: 50),  // Ginza
            Stop(35.6655, 139.7707, stay: 40),  // Tsukiji
        ],
    ]

    /// Points every ~20 m along the paths at walking speed (as in the "detailed" mode), with a little GPS jitter.
    /// While staying, iOS rests the GPS, so there is only a point now and then
    private static func walk(
        _ legs: [(path: [CLLocationCoordinate2D], stop: Stop)], departingAt departure: Date, random: inout SeededRandom
    ) -> [LocationPoint] {
        let spacing = 20.0
        let speed = 1.25  // m/s
        let jitter = 0.00003
        var time = departure
        var points: [LocationPoint] = []
        func add(_ coordinate: CLLocationCoordinate2D, accuracy: Double, background: Bool) {
            points.append(LocationPoint(
                timestamp: time,
                latitude: coordinate.latitude + (random.unit() - 0.5) * jitter,
                longitude: coordinate.longitude + (random.unit() - 0.5) * jitter,
                accuracy: accuracy, recordedInBackground: background
            ))
        }
        for leg in legs {
            // Walk along the path, dropping a point each time another `spacing` metres have been covered
            var sinceLast = spacing
            for (a, b) in zip(leg.path, leg.path.dropFirst()) {
                let length = CLLocation(latitude: a.latitude, longitude: a.longitude)
                    .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
                guard length > 0 else { continue }
                var along = spacing - sinceLast
                while along <= length {
                    let fraction = along / length
                    time += spacing / speed
                    add(
                        CLLocationCoordinate2D(
                            latitude: a.latitude + (b.latitude - a.latitude) * fraction,
                            longitude: a.longitude + (b.longitude - a.longitude) * fraction
                        ),
                        accuracy: 5 + random.unit() * 10,
                        // Mostly with the app closed, sometimes while looking at it
                        background: random.unit() < 0.85
                    )
                    along += spacing
                }
                sinceLast = length - (along - spacing)
            }
            var stayed = 0
            while stayed < leg.stop.stayMinutes {
                add(leg.stop.coordinate, accuracy: 10 + random.unit() * 20, background: true)
                let pause = 10 + random.next(upTo: 10)
                time += TimeInterval(pause * 60)
                stayed += pause
            }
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
