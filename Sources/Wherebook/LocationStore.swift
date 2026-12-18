import CoreLocation
import Foundation
import SwiftData
import UIKit

/// One recorded point
@Model
final class LocationPoint {
    // Every lookup is by time (a period, the newest point, the oldest, the per-day counts). Without the index each
    // of them read through every point, which grows with the years of history
    #Index<LocationPoint>([\.timestamp])

    var timestamp: Date
    var latitude: Double
    var longitude: Double
    /// Horizontal error (m)
    var accuracy: Double
    /// Whether it was recorded while the app was not open (running in the background, or when iOS woke it)
    var recordedInBackground: Bool = false

    init(timestamp: Date, latitude: Double, longitude: Double, accuracy: Double, recordedInBackground: Bool) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.recordedInBackground = recordedInBackground
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var location: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }
}

/// A stay record written by earlier versions. Stays are no longer recorded, shown or exported.
/// The type is kept in the schema only so the rows left by earlier versions can be deleted (see purgeLegacyVisits).
/// Dropping it from the schema is not done here because it cannot be verified without a real device
@Model
final class StayVisit {
    var arrival: Date
    var departure: Date?
    var latitude: Double
    var longitude: Double
    var accuracy: Double
    var placeName: String?

    init(arrival: Date, departure: Date?, latitude: Double, longitude: Double, accuracy: Double) {
        self.arrival = arrival
        self.departure = departure
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
    }
}

/// Where location records are saved (a place on the device that only this app can read)
@MainActor
final class LocationStore {
    static let shared = LocationStore()

    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    /// Where the record file is (for checking on the settings screen; returns only the kind of location)
    var storeLocationText: String {
        guard let configuration = container.configurations.first else { return String(localized: "不明") }
        if configuration.isStoredInMemoryOnly || configuration.url.path == "/dev/null" {
            return String(localized: "メモリの中だけ")
        }
        return String(localized: "アプリの中")
    }

    /// An explanation when the store could not be opened (shown on the settings screen). nil if there is no problem
    var statusText: String? { (openStatus ?? saveStatus)?.text }
    /// Whether records are saved to the device. false when the store could not be opened and this launch records in memory only
    var isPersistent: Bool { openStatus == nil }
    private let openStatus: LocationStoreOpener.Status?
    /// Set while the last save has not gone through, cleared by the next save that does
    private(set) var saveStatus: LocationStoreOpener.Status?

    /// For use from backup (LocationBackup.swift)
    var modelContext: ModelContext { container.mainContext }
    private var lastPoint: CLLocation?

    private init() {
        // Open the store in the app-only place (LocationStoreOpener.swift).
        // Even if the store cannot be opened, do not bring the whole app down (keep it in memory for this launch only)
        let opened = LocationStoreOpener.open()
        container = opened.container
        openStatus = opened.status
        // Stays are no longer recorded: delete the ones earlier versions left on this device
        _ = try? Self.purgeLegacyVisits(in: context)
    }

    /// Delete every stay record (one-time cleanup, harmless to run again). Returns the number deleted
    @discardableResult
    static func purgeLegacyVisits(in context: ModelContext) throws -> Int {
        let count = try context.fetchCount(FetchDescriptor<StayVisit>())
        guard count > 0 else { return 0 }
        try context.delete(model: StayVisit.self)
        try context.save()
        return count
    }

    // MARK: - Recording

    /// Save, and remember a failure so that the screens can say so. What could not be saved stays in the context,
    /// so the next save writes it too
    private func save() {
        do {
            try context.save()
            saveStatus = nil
        } catch {
            saveStatus = .saveFailed(LocationStoreOpener.cause(of: error))
        }
    }

    /// Whether `location` repeats `last`: within a few seconds of it and no farther from it than the movement threshold
    /// and its own error. iOS can deliver the same place twice in a row (a visit and a large movement, or the last
    /// location again right after a relaunch); points that are close in time but apart in place are a fast move and are kept
    nonisolated static func isDuplicate(_ location: CLLocation, of last: CLLocation?) -> Bool {
        guard let last else { return false }
        guard abs(location.timestamp.timeIntervalSince(last.timestamp)) < 5 else { return false }
        return location.distance(from: last) < max(LocationRecorder.movementThreshold, location.horizontalAccuracy)
    }

    func add(_ location: CLLocation) {
        // Right after the app is relaunched iOS delivers the same location as last time again, so also compare with the last saved point
        if lastPoint == nil, let saved = recentPoints(limit: 1).first {
            lastPoint = CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: saved.latitude, longitude: saved.longitude),
                altitude: 0, horizontalAccuracy: saved.accuracy, verticalAccuracy: -1, timestamp: saved.timestamp
            )
        }
        if Self.isDuplicate(location, of: lastPoint) { return }
        lastPoint = location
        context.insert(LocationPoint(
            timestamp: location.timestamp,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            recordedInBackground: UIApplication.shared.applicationState != .active
        ))
        save()
    }

    // MARK: - Search

    func points(from start: Date, to end: Date) -> [LocationPoint] {
        let descriptor = FetchDescriptor<LocationPoint>(
            predicate: #Predicate<LocationPoint> { $0.timestamp >= start && $0.timestamp <= end },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func points(in box: BoundingBox) -> [LocationPoint] {
        let (minLat, maxLat, minLon, maxLon) = (box.minLatitude, box.maxLatitude, box.minLongitude, box.maxLongitude)
        let descriptor = FetchDescriptor<LocationPoint>(
            predicate: #Predicate<LocationPoint> {
                $0.latitude >= minLat && $0.latitude <= maxLat && $0.longitude >= minLon && $0.longitude <= maxLon
            },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// The newest limit items
    func recentPoints(limit: Int) -> [LocationPoint] {
        var descriptor = FetchDescriptor<LocationPoint>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = limit
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Time and foreground/background of each point since `start` (for the per-day counts; fetches only those two fields)
    func pointSummaries(since start: Date) -> [(timestamp: Date, background: Bool)] {
        var descriptor = FetchDescriptor<LocationPoint>(
            predicate: #Predicate<LocationPoint> { $0.timestamp >= start },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        descriptor.propertiesToFetch = [\.timestamp, \.recordedInBackground]
        let points = (try? context.fetch(descriptor)) ?? []
        return points.map { (timestamp: $0.timestamp, background: $0.recordedInBackground) }
    }

    // MARK: - Counts and deletion

    var pointCount: Int {
        (try? context.fetchCount(FetchDescriptor<LocationPoint>())) ?? 0
    }

    /// Stay records still on the device (0 after the cleanup at launch; for tests)
    var legacyVisitCount: Int {
        (try? context.fetchCount(FetchDescriptor<StayVisit>())) ?? 0
    }

    var oldestDate: Date? {
        var descriptor = FetchDescriptor<LocationPoint>(sortBy: [SortDescriptor(\.timestamp)])
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first?.timestamp
    }

    func deleteAll() {
        try? context.delete(model: LocationPoint.self)
        try? context.delete(model: StayVisit.self)
        save()
    }

    func delete(before date: Date) {
        try? context.delete(model: LocationPoint.self, where: #Predicate<LocationPoint> { $0.timestamp < date })
        save()
    }
}

/// A rectangular range of latitude and longitude (first narrow down with the rectangle, then measure distance exactly)
struct BoundingBox {
    let minLatitude: Double
    let maxLatitude: Double
    let minLongitude: Double
    let maxLongitude: Double

    /// The rectangle that entirely contains the circle of radius (m) from the center
    init(center: CLLocationCoordinate2D, radius: Double) {
        let latitudeDelta = radius / 111_000
        let longitudeDelta = radius / (111_000 * max(cos(center.latitude * .pi / 180), 0.01))
        minLatitude = center.latitude - latitudeDelta
        maxLatitude = center.latitude + latitudeDelta
        minLongitude = center.longitude - longitudeDelta
        maxLongitude = center.longitude + longitudeDelta
    }
}
