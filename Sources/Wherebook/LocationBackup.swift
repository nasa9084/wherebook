import Compression
import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import zlib

/// Write Wherebook's location points out to, and read them from, a single file (JSON compressed with gzip).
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

    var version = 1
    var exportedAt: Double
    var points: [Point]
    // Files written by earlier versions also have a "visits" array. It is not declared here, so decoding ignores it

    enum BackupError: LocalizedError {
        case notBackup
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .notBackup: String(localized: "足あとのバックアップとして読めないファイルです。")
            case .tooLarge: String(localized: "ファイルが大きすぎます。")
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
        var result = self
        result.points = points.filter(Self.isValid)
        return (result, points.count - result.points.count)
    }

    /// Whether a point's values are within sane ranges (also used for imports from other apps)
    static func isValid(_ point: Point) -> Bool {
        // The years 2000 to 2100
        let isTime = point.t.isFinite && point.t > 946_684_800 && point.t < 4_102_444_800
        let isPlace = point.lat.isFinite && point.lon.isFinite
            && (-90...90).contains(point.lat) && (-180...180).contains(point.lon)
        let isAccuracy = point.acc.isFinite && point.acc > -10 && point.acc < 10_000_000
        return isTime && isPlace && isAccuracy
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

    init(exportedAt: Date, points: [Point]) {
        self.exportedAt = exportedAt.timeIntervalSince1970
        self.points = points
    }

    /// Make it ordinary gzip so other tools (such as gunzip) can open it too
    static func gzip(_ data: Data) throws -> Data {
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

    /// Where the compressed data starts in a gzip file: after the 10-byte header and the optional fields
    /// (extra field, file name, comment, header checksum) that tools such as `gzip` add. nil if the header is cut short
    static func gzipBodyOffset(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 10 else { return nil }
        let flags = bytes[3]
        var offset = 10
        if flags & 0x04 != 0 {  // FEXTRA: a 2-byte length, then that many bytes
            guard offset + 2 <= bytes.count else { return nil }
            offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
        }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {  // FNAME, FCOMMENT: text ending with a zero byte
            guard offset <= bytes.count, let end = bytes[offset...].firstIndex(of: 0) else { return nil }
            offset = end + 1
        }
        if flags & 0x02 != 0 {  // FHCRC
            offset += 2
        }
        return offset <= bytes.count ? offset : nil
    }

    /// Decompress gzip: files written by this app, and ones compressed again with another tool
    private static func gunzip(_ data: Data) throws -> Data {
        // The header is short unless it carries a long file name or comment; 64 KiB covers those
        guard data.count > 18, let start = gzipBodyOffset(Array(data.prefix(65_536))), start + 8 <= data.count else {
            throw BackupError.notBackup
        }
        let body = Data(data.dropFirst(start).dropLast(8))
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

    /// Add the contents of a backup to the current records. Points that already exist (with the same time) are not added.
    /// Returns the number added
    func merge(_ backup: LocationBackup) throws -> Int {
        let added = try LocationBackup.insertMissing(backup, into: modelContext)
        try modelContext.save()
        return added
    }
}

extension LocationStore {
    /// All records as a backup file, made off the main thread so a long history does not freeze the screen
    func exportBackupData() async throws -> Data {
        let container = modelContext.container
        return try await Task.detached(priority: .userInitiated) {
            try LocationBackup.fileData(of: container)
        }.value
    }

    /// Read a backup file and add the points that are not in the store yet, off the main thread.
    /// Returns the number added and the number of records left out for abnormal values
    func importBackup(fileData: Data) async throws -> (added: Int, dropped: Int) {
        let container = modelContext.container
        return try await Task.detached(priority: .userInitiated) {
            let (backup, dropped) = try LocationBackup(fileData: fileData).sanitized()
            let added = try LocationStore.importInBackground(backup.points, into: container)
            return (added, dropped)
        }.value
    }
}

extension LocationBackup {
    /// Turn all records in the store into the backup form (also used when moving the store).
    /// If they could not be read, throw instead of treating them as empty
    @MainActor
    static func make(from context: ModelContext) throws -> LocationBackup {
        let points = try context.fetch(FetchDescriptor<LocationPoint>(sortBy: [SortDescriptor(\.timestamp)]))
        return LocationBackup(
            exportedAt: Date(),
            points: points.map {
                LocationBackup.Point(
                    t: $0.timestamp.timeIntervalSince1970, lat: $0.latitude, lon: $0.longitude,
                    acc: $0.accuracy, bg: $0.recordedInBackground
                )
            }
        )
    }

    /// Add only the points not in the store (those with the same time are considered present). Does not save. Returns the number added
    @MainActor
    static func insertMissing(_ backup: LocationBackup, into context: ModelContext) throws -> Int {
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
        return addedPoints
    }

    /// The whole store as a backup file (gzip). Reads with its own context, so it can run off the main thread
    nonisolated static func fileData(of container: ModelContainer) throws -> Data {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let points = try context.fetch(FetchDescriptor<LocationPoint>(sortBy: [SortDescriptor(\.timestamp)]))
        let backup = LocationBackup(
            exportedAt: Date(),
            points: points.map {
                LocationBackup.Point(
                    t: $0.timestamp.timeIntervalSince1970, lat: $0.latitude, lon: $0.longitude,
                    acc: $0.accuracy, bg: $0.recordedInBackground
                )
            }
        )
        return try backup.fileData()
    }

    /// Compare times rounded to milliseconds (saving and exporting can differ very slightly)
    /// Converting a non-numeric or too-large value (a corrupted record) to Int64 crashes, so convert after clamping it into range
    static func timeKey(_ seconds: Double) -> Int64 {
        let milliseconds = (seconds * 1000).rounded()
        guard milliseconds.isFinite else { return 0 }
        return Int64(min(max(milliseconds, -9e15), 9e15))
    }
}
