import Compression
import Foundation
import SwiftData

/// Reads the track archive that Pathtraq exports, so its history can be moved into Wherebook.
///
/// The archive is a zip holding one JSON Lines file (`track_archive_….jsonl`). Each line is one point:
/// `{"ts":1698845190,"lat":35.80047,"lng":139.60513}` (seconds since 1970, degrees).
/// Pathtraq writes the same point many times in a row, and occasionally several points within one second,
/// so only the first point of each second is kept (Wherebook tells points apart by their time).
/// Pathtraq has no accuracy or foreground/background, so imported points get an unknown accuracy and count as background.
enum PathtraqArchive {
    enum ImportError: LocalizedError, Equatable {
        case notArchive
        case unsupportedZip
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .notArchive: String(localized: "Pathtraq から書き出したファイルとして読めません。")
            case .unsupportedZip: String(localized: "この zip ファイルの形式には対応していません。")
            case .tooLarge: String(localized: "ファイルが大きすぎます。")
            }
        }
    }

    /// The accuracy given to imported points (Pathtraq does not record one). Negative means unknown, as in Core Location
    static let unknownAccuracy = -1.0
    /// Maximum size of a file to import (as chosen, before unzipping)
    static let maxFileSize = 500 * 1024 * 1024
    /// Maximum number of distinct points (about 30 years of one point a minute). Stops runaway memory use on a crafted file
    static let maxPoints = 16_000_000

    struct Result {
        /// One point per second, in the order they appear in the file
        var points: [LocationBackup.Point]
        /// Lines that were not a point (broken, or values out of range)
        var skipped: Int
    }

    /// Read a file chosen by the user: a Pathtraq zip, or the .jsonl taken out of it
    static func read(fileData data: Data) throws -> Result {
        var reader = LineReader()
        if data.starts(with: [0x50, 0x4b, 0x03, 0x04]) || data.starts(with: [0x50, 0x4b, 0x05, 0x06]) {
            let entries = try ZipFile.entries(in: data).filter(\.isTrackArchive)
            guard !entries.isEmpty else { throw ImportError.notArchive }
            for entry in entries {
                try ZipFile.inflate(entry, in: data) { try reader.consume($0) }
            }
        } else {
            try reader.consume(data)
        }
        try reader.finish()
        guard !reader.points.isEmpty else { throw ImportError.notArchive }
        return Result(points: reader.points, skipped: reader.skipped)
    }

    // MARK: - JSON Lines

    /// Splits the stream into lines and turns each into a point
    struct LineReader {
        private(set) var points: [LocationBackup.Point] = []
        private(set) var skipped = 0
        private var pending = Data()
        private var previousLine = Data()
        private var seconds = Set<Int64>()

        mutating func consume(_ chunk: Data) throws {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0a) {
                try line(pending[start..<newline])
                start = pending.index(after: newline)
            }
            pending = Data(pending[start...])
        }

        mutating func finish() throws {
            try line(pending[...])
            pending = Data()
        }

        private mutating func line(_ bytes: Data) throws {
            // Most lines repeat the one before exactly: skip those without parsing
            if bytes == previousLine { return }
            previousLine = Data(bytes)
            guard bytes.contains(where: { $0 > 0x20 }) else { return }
            guard let point = PathtraqArchive.point(fromLine: bytes) else {
                skipped += 1
                return
            }
            guard seconds.insert(LocationBackup.timeKey(point.t)).inserted else { return }
            guard points.count < PathtraqArchive.maxPoints else { throw ImportError.tooLarge }
            points.append(point)
        }
    }

    /// One line, a flat JSON object. Keys may come in any order. nil if it is not a valid point
    static func point(fromLine line: Data) -> LocationBackup.Point? {
        guard let ts = number(after: "ts", in: line),
              let lat = number(after: "lat", in: line),
              let lng = number(after: "lng", in: line) else { return nil }
        let point = LocationBackup.Point(t: ts, lat: lat, lon: lng, acc: unknownAccuracy, bg: true)
        // The same checks as the backup import (time between 2000 and 2100, a place on Earth)
        return LocationBackup.isValid(point) ? point : nil
    }

    /// The number that follows `"key":` in the line
    private static func number(after key: String, in line: Data) -> Double? {
        let quoted = Data("\"\(key)\"".utf8)
        guard let keyRange = line.range(of: quoted) else { return nil }
        var index = keyRange.upperBound
        func skipSpaces() {
            while index < line.endIndex, line[index] == 0x20 || line[index] == 0x09 { index += 1 }
        }
        skipSpaces()
        guard index < line.endIndex, line[index] == 0x3a else { return nil }  // ":"
        index += 1
        skipSpaces()
        let start = index
        // Digits, sign, decimal point, exponent
        while index < line.endIndex, line[index] == 0x2b || line[index] == 0x2d || line[index] == 0x2e
            || line[index] == 0x45 || line[index] == 0x65 || (0x30...0x39).contains(line[index]) {
            index += 1
        }
        guard index > start, index - start <= 40,
              let text = String(data: line[start..<index], encoding: .ascii),
              let value = Double(text), value.isFinite else { return nil }
        return value
    }

    // MARK: - Zip

    /// Just enough of the zip format to read Pathtraq's archive: stored or deflated entries, without zip64 or encryption
    enum ZipFile {
        struct Entry {
            let name: String
            let method: UInt16
            let compressedSize: Int
            let localHeaderOffset: Int

            var isTrackArchive: Bool {
                let fileName = name.split(separator: "/").last.map(String.init) ?? name
                return !name.hasPrefix("__MACOSX/") && !fileName.hasPrefix(".") && fileName.lowercased().hasSuffix(".jsonl")
            }
        }

        static func entries(in data: Data) throws -> [Entry] {
            // The end of central directory record is at the end, before a comment of up to 65535 bytes
            let signature: [UInt8] = [0x50, 0x4b, 0x05, 0x06]
            let searchStart = max(data.startIndex, data.endIndex - 22 - 0xffff)
            guard data.count >= 22,
                  let end = data.range(of: Data(signature), options: .backwards, in: searchStart..<data.endIndex)?.lowerBound,
                  end + 22 <= data.endIndex else { throw ImportError.notArchive }
            let count = try Int(data.uint16(at: end + 10))
            let directoryOffset = try data.uint32(at: end + 16)
            guard directoryOffset != 0xffff_ffff, count != 0xffff else { throw ImportError.unsupportedZip }

            var entries: [Entry] = []
            var offset = data.startIndex + Int(directoryOffset)
            for _ in 0..<count {
                guard try data.uint32(at: offset) == 0x0201_4b50 else { throw ImportError.notArchive }
                let flags = try data.uint16(at: offset + 8)
                let method = try data.uint16(at: offset + 10)
                let compressedSize = try data.uint32(at: offset + 20)
                let nameLength = try Int(data.uint16(at: offset + 28))
                let extraLength = try Int(data.uint16(at: offset + 30))
                let commentLength = try Int(data.uint16(at: offset + 32))
                let localOffset = try data.uint32(at: offset + 42)
                guard offset + 46 + nameLength <= data.endIndex else { throw ImportError.notArchive }
                let name = String(decoding: data[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
                offset += 46 + nameLength + extraLength + commentLength
                let entry = Entry(
                    name: name, method: method, compressedSize: Int(compressedSize), localHeaderOffset: Int(localOffset)
                )
                guard entry.isTrackArchive else { continue }
                // Encrypted, zip64, or a method other than stored / deflate
                guard flags & 1 == 0, compressedSize != 0xffff_ffff, localOffset != 0xffff_ffff,
                      method == 0 || method == 8 else { throw ImportError.unsupportedZip }
                entries.append(entry)
            }
            return entries
        }

        /// Hand the entry's contents to `body` a piece at a time (the whole file can be far larger than the zip)
        static func inflate(_ entry: Entry, in data: Data, _ body: (Data) throws -> Void) throws {
            let header = data.startIndex + entry.localHeaderOffset
            guard try data.uint32(at: header) == 0x0403_4b50 else { throw ImportError.notArchive }
            let nameLength = try Int(data.uint16(at: header + 26))
            let extraLength = try Int(data.uint16(at: header + 28))
            let start = header + 30 + nameLength + extraLength
            guard start + entry.compressedSize <= data.endIndex else { throw ImportError.notArchive }
            let compressed = data[start..<(start + entry.compressedSize)]

            if entry.method == 0 {
                try body(Data(compressed))
                return
            }
            // Compression's zlib is raw deflate, which is what zip stores
            var offset = compressed.startIndex
            let filter = try InputFilter(.decompress, using: .zlib) { (length: Int) -> Data? in
                guard offset < compressed.endIndex else { return nil }
                let end = min(offset + length, compressed.endIndex)
                defer { offset = end }
                return Data(compressed[offset..<end])
            }
            do {
                while let chunk = try filter.readData(ofLength: 1024 * 1024), !chunk.isEmpty {
                    try body(chunk)
                }
            } catch let error as ImportError {
                throw error
            } catch {
                throw ImportError.notArchive
            }
        }
    }
}

private extension Data {
    func uint16(at offset: Int) throws -> UInt16 {
        guard offset >= startIndex, offset + 2 <= endIndex else { throw PathtraqArchive.ImportError.notArchive }
        return UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func uint32(at offset: Int) throws -> UInt32 {
        guard offset >= startIndex, offset + 4 <= endIndex else { throw PathtraqArchive.ImportError.notArchive }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[offset + $1]) << (8 * UInt32($1)) }
    }
}

extension LocationStore {
    /// Add the points that are not in the store yet, saving every `batchSize` points.
    /// Runs on its own context off the main thread, so a large history does not freeze the screen. Returns the number added
    nonisolated static func importInBackground(
        _ points: [LocationBackup.Point],
        into container: ModelContainer,
        batchSize: Int = 5000
    ) throws -> Int {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var descriptor = FetchDescriptor<LocationPoint>()
        descriptor.propertiesToFetch = [\.timestamp]
        var keys = Set(try context.fetch(descriptor).map { LocationBackup.timeKey($0.timestamp.timeIntervalSince1970) })

        var added = 0
        var batch = ModelContext(container)
        batch.autosaveEnabled = false
        for point in points where keys.insert(LocationBackup.timeKey(point.t)).inserted {
            batch.insert(LocationPoint(
                timestamp: Date(timeIntervalSince1970: point.t), latitude: point.lat, longitude: point.lon,
                accuracy: point.acc, recordedInBackground: point.bg
            ))
            added += 1
            if added % batchSize == 0 {
                try batch.save()
                // A fresh context so the saved objects can be released
                batch = ModelContext(container)
                batch.autosaveEnabled = false
            }
        }
        try batch.save()
        return added
    }

    /// Read a Pathtraq archive and add its points. The reading and saving happen off the main thread
    func importPathtraq(fileData: Data) async throws -> (added: Int, skipped: Int) {
        let container = modelContext.container
        return try await Task.detached(priority: .userInitiated) {
            let result = try PathtraqArchive.read(fileData: fileData)
            let added = try LocationStore.importInBackground(result.points, into: container)
            return (added, result.skipped)
        }.value
    }
}
