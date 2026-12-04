import CoreLocation
import Foundation
import SwiftData
import UIKit

/// One recorded point
@Model
final class LocationPoint {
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

/// A stay detected by iOS (from arriving at a place until leaving it)
@Model
final class StayVisit {
    var arrival: Date
    /// nil while the stay is ongoing
    var departure: Date?
    var latitude: Double
    var longitude: Double
    var accuracy: Double
    /// The place name that earlier versions attached from the address. No longer written or shown.
    /// Changing the saved format (schema) would add another step to moving the store, so only the field is kept.
    /// Values attached by earlier versions are left as they are, not deleted
    var placeName: String?

    init(arrival: Date, departure: Date?, latitude: Double, longitude: Double, accuracy: Double) {
        self.arrival = arrival
        self.departure = departure
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var location: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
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
        guard let configuration = container.configurations.first else { return "不明" }
        if configuration.isStoredInMemoryOnly || configuration.url.path == "/dev/null" {
            return "メモリの中だけ"
        }
        let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        if configuration.url.path.contains("/AppGroup/")
            || groupURL.map({ LocationStoreMigration.isInside(configuration.url, directory: $0) }) == true {
            return "共有の場所（App Group）"
        }
        return "アプリの中"
    }

    /// An explanation for cases such as when moving the store is not finished (shown on the settings screen). nil if there is no problem
    var migrationStatusText: String? { migrationStatus?.text }
    private let migrationStatus: LocationStoreMigration.Status?

    /// For use from backup (LocationBackup.swift)
    var modelContext: ModelContext { container.mainContext }
    private var lastPointDate: Date?

    private init() {
        // Open after moving the store from the App Group into the app (LocationStoreMigration.swift).
        // It is opened here before anything else, so nothing writes records while moving.
        // Even if the store cannot be opened, do not bring the whole app down (keep it in memory for this launch only)
        #if NO_APP_GROUP
        // The split-out app (the Ashiato-only app) has no App Group and no records from earlier versions, so there is nothing to move
        let opened = LocationStoreMigration.openWithoutMigration()
        #else
        let opened = LocationStoreMigration.openContainer()
        #endif
        container = opened.container
        migrationStatus = opened.status
        closeStaleVisits()
    }

    /// A stay left "ongoing" by an earlier version is treated as ended when the next stay arrives
    private func closeStaleVisits() {
        let descriptor = FetchDescriptor<StayVisit>(sortBy: [SortDescriptor(\.arrival)])
        let visits = (try? context.fetch(descriptor)) ?? []
        for (visit, next) in zip(visits, visits.dropFirst()) where visit.departure == nil {
            visit.departure = next.arrival
        }
        try? context.save()
    }

    // MARK: - Recording

    func add(_ location: CLLocation) {
        // Notifications for the same place can arrive in succession, so discard those within a few seconds.
        // Right after the app is relaunched iOS delivers the same location as last time again, so also compare with the last saved point
        if lastPointDate == nil {
            lastPointDate = recentPoints(limit: 1).first?.timestamp
        }
        if let lastPointDate, abs(location.timestamp.timeIntervalSince(lastPointDate)) < 5 {
            return
        }
        lastPointDate = location.timestamp
        context.insert(LocationPoint(
            timestamp: location.timestamp,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            recordedInBackground: UIApplication.shared.applicationState != .active
        ))
        try? context.save()
    }

    /// A stay is delivered twice, on arrival and on departure. The second updates the record from the first
    func add(_ visit: CLVisit) {
        let arrival = visit.arrivalDate == .distantPast ? Date() : visit.arrivalDate
        let departure: Date? = visit.departureDate == .distantFuture ? nil : visit.departureDate
        // The "departed" notification arrives with the same arrival time as the "arrived" one. Allowing for save drift, treat it as the same stay if within 1 minute
        let (from, to) = (arrival.addingTimeInterval(-60), arrival.addingTimeInterval(60))
        var descriptor = FetchDescriptor<StayVisit>(predicate: #Predicate<StayVisit> { $0.arrival >= from && $0.arrival <= to })
        descriptor.fetchLimit = 1
        if let existing = try? context.fetch(descriptor).first {
            existing.departure = departure
        } else {
            // A previous stay still left "ongoing" when a new place is reached is treated as ended at the time of arrival here
            // (the "departed" notification may never arrive, for example because the app was not woken)
            let open = FetchDescriptor<StayVisit>(predicate: #Predicate<StayVisit> { $0.departure == nil && $0.arrival < arrival })
            for visit in (try? context.fetch(open)) ?? [] {
                visit.departure = arrival
            }
            context.insert(StayVisit(
                arrival: arrival,
                departure: departure,
                latitude: visit.coordinate.latitude,
                longitude: visit.coordinate.longitude,
                accuracy: visit.horizontalAccuracy
            ))
        }
        try? context.save()
    }

    // MARK: - Search

    func points(from start: Date, to end: Date) -> [LocationPoint] {
        let descriptor = FetchDescriptor<LocationPoint>(
            predicate: #Predicate<LocationPoint> { $0.timestamp >= start && $0.timestamp <= end },
            sortBy: [SortDescriptor(\.timestamp)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Stays that overlap the period even a little
    func visits(from start: Date, to end: Date) -> [StayVisit] {
        let descriptor = FetchDescriptor<StayVisit>(
            predicate: #Predicate<StayVisit> { $0.arrival <= end },
            sortBy: [SortDescriptor(\.arrival)]
        )
        let visits = (try? context.fetch(descriptor)) ?? []
        return visits.filter { ($0.departure ?? .distantFuture) >= start }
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

    func visits(in box: BoundingBox) -> [StayVisit] {
        let (minLat, maxLat, minLon, maxLon) = (box.minLatitude, box.maxLatitude, box.minLongitude, box.maxLongitude)
        let descriptor = FetchDescriptor<StayVisit>(
            predicate: #Predicate<StayVisit> {
                $0.latitude >= minLat && $0.latitude <= maxLat && $0.longitude >= minLon && $0.longitude <= maxLon
            },
            sortBy: [SortDescriptor(\.arrival)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// The newest limit items
    func recentPoints(limit: Int) -> [LocationPoint] {
        var descriptor = FetchDescriptor<LocationPoint>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = limit
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Counts and deletion

    var pointCount: Int {
        (try? context.fetchCount(FetchDescriptor<LocationPoint>())) ?? 0
    }

    var visitCount: Int {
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
        try? context.save()
    }

    func delete(before date: Date) {
        try? context.delete(model: LocationPoint.self, where: #Predicate<LocationPoint> { $0.timestamp < date })
        try? context.delete(model: StayVisit.self, where: #Predicate<StayVisit> { $0.arrival < date })
        try? context.save()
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
