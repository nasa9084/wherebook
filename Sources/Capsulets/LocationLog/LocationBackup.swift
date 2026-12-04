import Compression
import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import zlib

/// Write Ashiato's records out to, and read them from, a single file (JSON compressed with gzip).
/// The destination is chosen in iOS "Files", so it can go anywhere that appears in Files, such as Google Drive or iCloud Drive
struct LocationBackup: Codable {
    struct Point: Codable {
        /// Seconds since 1970
        var t: Double
        var lat: Double
        var lon: Double
        var acc: Double
        var bg: Bool
    }

    struct Visit: Codable {
        var arrival: Double
        var departure: Double?
        var lat: Double
        var lon: Double
        var acc: Double
        /// The name of the place that earlier versions attached. Kept so previously exported files can be read, but no longer exported or imported
        var name: String?
    }

    var version = 1
    var exportedAt: Double
    var points: [Point]
    var visits: [Visit]

    enum BackupError: LocalizedError {
        case notBackup
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .notBackup: "足あとのバックアップとして読めないファイルです。"
            case .tooLarge: "ファイルが大きすぎます。"
            }
        }
    }

    /// Maximum size of a file to import (compressed)
    static let maxFileSize = 200 * 1024 * 1024
    /// Maximum size after decompression. Stops here even if a small file was crafted to expand hugely
    static let maxExpandedSize = 1024 * 1024 * 1024

    /// Returns the records without those with abnormal values, and the number removed.
    /// Files are kept outside (in the cloud, for example), so even if one is corrupted or tampered with,
    /// the app must not keep crashing from saved abnormal values
    func sanitized() -> (backup: LocationBackup, dropped: Int) {
        // The years 2000 to 2100
        func isTime(_ seconds: Double) -> Bool { seconds.isFinite && seconds > 946_684_800 && seconds < 4_102_444_800 }
        func isPlace(_ latitude: Double, _ longitude: Double) -> Bool {
            latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
        }
        func isAccuracy(_ accuracy: Double) -> Bool { accuracy.isFinite && accuracy > -10 && accuracy < 10_000_000 }

        var result = self
        result.points = points.filter { isTime($0.t) && isPlace($0.lat, $0.lon) && isAccuracy($0.acc) }
        result.visits = visits.filter { visit in
            guard isTime(visit.arrival), isPlace(visit.lat, visit.lon), isAccuracy(visit.acc) else { return false }
            guard let departure = visit.departure else { return true }
            return isTime(departure) && departure >= visit.arrival
        }
        return (result, points.count - result.points.count + visits.count - result.visits.count)
    }

    // MARK: - File format

    func fileData() throws -> Data {
        try Self.gzip(JSONEncoder().encode(self))
    }

    init(fileData: Data) throws {
        // If it is gzip (starts with 1f 8b), decompress it. Otherwise, read it as plain JSON
        let json = fileData.starts(with: [0x1f, 0x8b]) ? try Self.gunzip(fileData) : fileData
        guard let backup = try? JSONDecoder().decode(LocationBackup.self, from: json) else {
            throw BackupError.notBackup
        }
        self = backup
    }

    init(exportedAt: Date, points: [Point], visits: [Visit]) {
        self.exportedAt = exportedAt.timeIntervalSince1970
        self.points = points
        self.visits = visits
    }

    /// Make it ordinary gzip so other tools (such as gunzip) can open it too
    private static func gzip(_ data: Data) throws -> Data {
        let deflated = try (data as NSData).compressed(using: .zlib) as Data
        var result = Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0x03])
        result.append(deflated)
        let checksum = data.withUnsafeBytes { buffer in
            UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
        }
        withUnsafeBytes(of: checksum.littleEndian) { result.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: data.count).littleEndian) { result.append(contentsOf: $0) }
        return result
    }

    /// Decompress gzip written by this app (without extra headers)
    private static func gunzip(_ data: Data) throws -> Data {
        guard data.count > 18, data[data.startIndex + 3] == 0 else { throw BackupError.notBackup }
        let body = Data(data.dropFirst(10).dropLast(8))
        // Decompress bit by bit, and stop when the limit is exceeded
        var offset = 0
        let filter = try InputFilter(.decompress, using: .zlib) { (length: Int) -> Data? in
            guard offset < body.count else { return nil }
            let end = min(offset + length, body.count)
            defer { offset = end }
            return body.subdata(in: offset..<end)
        }
        var result = Data()
        do {
            while let chunk = try filter.readData(ofLength: 1024 * 1024), !chunk.isEmpty {
                result.append(chunk)
                guard result.count <= maxExpandedSize else { throw BackupError.tooLarge }
            }
        } catch let error as BackupError {
            throw error
        } catch {
            // Corrupted or truncated. Tell the user in this app's words rather than iOS's English error message
            throw BackupError.notBackup
        }
        return result
    }
}

/// A container for exporting to "Files"
struct LocationBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.gzip, .json]

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension LocationStore {
    /// Turn all records into the backup form
    func makeBackup() throws -> LocationBackup {
        try LocationBackup.make(from: modelContext)
    }

    /// Add the contents of a backup to the current records. Points and stays that already exist (with the same time) are not added.
    /// Returns the number added
    func merge(_ backup: LocationBackup) throws -> (points: Int, visits: Int) {
        let added = try LocationBackup.insertMissing(backup, into: modelContext)
        try modelContext.save()
        return added
    }
}

extension LocationBackup {
    /// Turn all records in the store into the backup form (also used when moving the store).
    /// If they could not be read, throw instead of treating them as empty
    @MainActor
    static func make(from context: ModelContext) throws -> LocationBackup {
        let points = try context.fetch(FetchDescriptor<LocationPoint>(sortBy: [SortDescriptor(\.timestamp)]))
        let visits = try context.fetch(FetchDescriptor<StayVisit>(sortBy: [SortDescriptor(\.arrival)]))
        return LocationBackup(
            exportedAt: Date(),
            points: points.map {
                LocationBackup.Point(
                    t: $0.timestamp.timeIntervalSince1970, lat: $0.latitude, lon: $0.longitude,
                    acc: $0.accuracy, bg: $0.recordedInBackground
                )
            },
            // The place name is no longer used, so it is not exported (name is kept to read previously exported files)
            visits: visits.map {
                LocationBackup.Visit(
                    arrival: $0.arrival.timeIntervalSince1970, departure: $0.departure?.timeIntervalSince1970,
                    lat: $0.latitude, lon: $0.longitude, acc: $0.accuracy, name: nil
                )
            }
        )
    }

    /// Add only the points and stays not in the store (those with the same time are considered present). Does not save. Returns the number added
    @MainActor
    static func insertMissing(_ backup: LocationBackup, into context: ModelContext) throws -> (points: Int, visits: Int) {
        let existingPoints = try context.fetch(FetchDescriptor<LocationPoint>())
        var pointKeys = Set(existingPoints.map { timeKey($0.timestamp.timeIntervalSince1970) })
        var addedPoints = 0
        for point in backup.points where pointKeys.insert(timeKey(point.t)).inserted {
            context.insert(LocationPoint(
                timestamp: Date(timeIntervalSince1970: point.t), latitude: point.lat, longitude: point.lon,
                accuracy: point.acc, recordedInBackground: point.bg
            ))
            addedPoints += 1
        }

        let existingVisits = try context.fetch(FetchDescriptor<StayVisit>())
        var visitKeys = Set(existingVisits.map { timeKey($0.arrival.timeIntervalSince1970) })
        var addedVisits = 0
        // The place name (name) in a previously exported file is not used, so it is not imported
        for visit in backup.visits where visitKeys.insert(timeKey(visit.arrival)).inserted {
            context.insert(StayVisit(
                arrival: Date(timeIntervalSince1970: visit.arrival),
                departure: visit.departure.map { Date(timeIntervalSince1970: $0) },
                latitude: visit.lat, longitude: visit.lon, accuracy: visit.acc
            ))
            addedVisits += 1
        }
        return (addedPoints, addedVisits)
    }

    /// Compare times rounded to milliseconds (saving and exporting can differ very slightly)
    /// Converting a non-numeric or too-large value (a corrupted record) to Int64 crashes, so convert after clamping it into range
    static func timeKey(_ seconds: Double) -> Int64 {
        let milliseconds = (seconds * 1000).rounded()
        guard milliseconds.isFinite else { return 0 }
        return Int64(min(max(milliseconds, -9e15), 9e15))
    }
}
