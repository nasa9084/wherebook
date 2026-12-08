import Compression
import XCTest
import zlib
@testable import AppTestHost

/// Reading Pathtraq's track archive and adding it to the records. All data here is made up
final class PathtraqImportTests: LocationStoreTestCase {
    /// 2026/1/10 0:00 UTC in seconds
    private var t0: Int { Int(base.timeIntervalSince1970) }

    /// A line as Pathtraq writes it
    private func line(_ seconds: Int, _ lat: Double, _ lng: Double) -> String {
        "{\"ts\":\(t0 + seconds),\"lat\":\(lat),\"lng\":\(lng)}"
    }

    /// Repeated lines, two points in one second, a broken line, and a blank last line, like the real export
    private var sampleLines: String {
        [
            line(0, 43.0687, 141.3508),
            line(0, 43.0687, 141.3508),
            line(0, 43.0687, 141.3508),
            line(60, 43.0690, 141.3510),
            line(60, 43.0695, 141.3515),
            "{\"ts\":broken",
            "{ \"lng\" : 141.352, \"lat\" : 43.07, \"ts\" : \(t0 + 120) }",
            line(180, 95.0, 141.0),
            line(240, 43.0700, 141.3530),
            "",
        ].joined(separator: "\n")
    }

    private func summary(_ points: [LocationBackup.Point]) -> [String] {
        points.map { "\(Int($0.t) - t0) \($0.lat) \($0.lon) \($0.acc) \($0.bg)" }
    }

    private let expected = [
        "0 43.0687 141.3508 -1.0 true",
        "60 43.069 141.351 -1.0 true",
        "120 43.07 141.352 -1.0 true",
        "240 43.07 141.353 -1.0 true",
    ]

    // MARK: - Reading

    func testPlainJSONLines() throws {
        let result = try PathtraqArchive.read(fileData: Data(sampleLines.utf8))
        XCTAssertEqual(summary(result.points), expected)
        // The broken line and the latitude out of range
        XCTAssertEqual(result.skipped, 2)
    }

    func testDeflatedZip() throws {
        let zip = try Self.zip(["track_archive_test.0.jsonl": Data(sampleLines.utf8)], deflate: true)
        let result = try PathtraqArchive.read(fileData: zip)
        XCTAssertEqual(summary(result.points), expected)
        XCTAssertEqual(result.skipped, 2)
    }

    func testStoredZip() throws {
        let zip = try Self.zip(["track_archive_test.0.jsonl": Data(sampleLines.utf8)], deflate: false)
        XCTAssertEqual(summary(try PathtraqArchive.read(fileData: zip).points), expected)
    }

    /// Larger than one decompression chunk (1 MB), so lines are split across chunks
    func testLargeZipAcrossChunks() throws {
        let count = 40_000
        var text = ""
        for i in 0..<count {
            let lat = 43.0 + Double(i % 1000) / 10_000
            text += line(i * 30, lat, 141.35) + "\n"
            text += line(i * 30, lat, 141.35) + "\n"
        }
        let jsonl = Data(text.utf8)
        XCTAssertGreaterThan(jsonl.count, 2 * 1024 * 1024)
        let result = try PathtraqArchive.read(fileData: try Self.zip(["a/track.jsonl": jsonl], deflate: true))
        XCTAssertEqual(result.points.count, count)
        XCTAssertEqual(result.skipped, 0)
        XCTAssertEqual(Int(result.points.last!.t) - t0, (count - 1) * 30)
    }

    func testZipWithoutJSONLinesIsRejected() throws {
        let zip = try Self.zip(["readme.txt": Data("hello".utf8)], deflate: true)
        XCTAssertThrowsError(try PathtraqArchive.read(fileData: zip)) {
            XCTAssertEqual($0 as? PathtraqArchive.ImportError, .notArchive)
        }
    }

    func testOtherFilesAreRejected() {
        XCTAssertThrowsError(try PathtraqArchive.read(fileData: Data("not a track archive".utf8))) {
            XCTAssertEqual($0 as? PathtraqArchive.ImportError, .notArchive)
        }
        XCTAssertThrowsError(try PathtraqArchive.read(fileData: Data([0x50, 0x4b, 0x03, 0x04, 0, 0]))) {
            XCTAssertEqual($0 as? PathtraqArchive.ImportError, .notArchive)
        }
    }

    // MARK: - Adding to the records

    func testImportAddsOnlyMissingPoints() async throws {
        // A point Wherebook already has at the same time as the first Pathtraq point
        addPoint(at: 0, north: 0)
        try store.modelContext.save()

        let zip = try Self.zip(["track_archive_test.0.jsonl": Data(sampleLines.utf8)], deflate: true)
        let first = try await store.importPathtraq(fileData: zip)
        XCTAssertEqual(first.added, 3)
        XCTAssertEqual(first.skipped, 2)
        XCTAssertEqual(store.pointCount, 4)
        // The existing point is left as it was
        XCTAssertEqual(store.recentPoints(limit: 10).last?.accuracy, 10)

        let second = try await store.importPathtraq(fileData: zip)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(store.pointCount, 4)
    }

    func testImportSavesInBatches() throws {
        let points = (0..<12_345).map {
            LocationBackup.Point(t: base.timeIntervalSince1970 + Double($0), lat: 43, lon: 141, acc: -1, bg: true)
        }
        let added = try LocationStore.importInBackground(points, into: store.modelContext.container, batchSize: 1000)
        XCTAssertEqual(added, points.count)
        XCTAssertEqual(store.pointCount, points.count)
    }

    // MARK: - A minimal zip writer (local headers with sizes, no data descriptor, as Pathtraq's archive is)

    static func deflated(_ data: Data) throws -> Data {
        try (data as NSData).compressed(using: .zlib) as Data
    }

    static func zip(_ files: [String: Data], deflate: Bool) throws -> Data {
        var out = Data()
        var directory = Data()
        func u16(_ v: Int, _ d: inout Data) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        func u32(_ v: Int, _ d: inout Data) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        for (name, content) in files.sorted(by: { $0.key < $1.key }) {
            let body: Data
            if deflate {
                body = try Self.deflated(content)
            } else {
                body = content
            }
            let crc = content.withUnsafeBytes { Int(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
            let nameData = Data(name.utf8)
            let offset = out.count
            u32(0x0403_4b50, &out); u16(20, &out); u16(0, &out); u16(deflate ? 8 : 0, &out)
            u16(0, &out); u16(0, &out); u32(crc, &out); u32(body.count, &out); u32(content.count, &out)
            u16(nameData.count, &out); u16(0, &out)
            out.append(nameData)
            out.append(body)

            u32(0x0201_4b50, &directory); u16(0x0314, &directory); u16(20, &directory); u16(0, &directory)
            u16(deflate ? 8 : 0, &directory); u16(0, &directory); u16(0, &directory); u32(crc, &directory)
            u32(body.count, &directory); u32(content.count, &directory); u16(nameData.count, &directory)
            u16(0, &directory); u16(0, &directory); u16(0, &directory); u16(0, &directory); u32(0, &directory)
            u32(offset, &directory)
            directory.append(nameData)
        }
        let directoryOffset = out.count
        out.append(directory)
        u32(0x0605_4b50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
        u32(directory.count, &out); u32(directoryOffset, &out); u16(0, &out)
        return out
    }
}
