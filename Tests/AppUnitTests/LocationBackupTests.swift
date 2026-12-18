import XCTest
@testable import AppTestHost

/// Exporting and importing Wherebook backups
final class LocationBackupTests: LocationStoreTestCase {
    private func samplePoints() -> [LocationBackup.Point] {
        [
            .init(t: time(0).timeIntervalSince1970, lat: 43.06, lon: 141.35, acc: 5, bg: false),
            .init(t: time(10).timeIntervalSince1970, lat: 43.07, lon: 141.36, acc: 12.5, bg: true),
        ]
    }

    private func backup() -> LocationBackup {
        LocationBackup(exportedAt: time(200), points: samplePoints())
    }

    /// A form that is easy to compare (times rounded to milliseconds)
    private func summary(_ backup: LocationBackup) -> [String] {
        func ms(_ seconds: Double) -> String { String(Int64((seconds * 1000).rounded())) }
        return backup.points.map { "P \(ms($0.t)) \($0.lat) \($0.lon) \($0.acc) \($0.bg)" }
    }

    func testFileIsGzipAndRoundTrips() throws {
        let data = try backup().fileData()
        XCTAssertEqual(Array(data.prefix(3)), [0x1f, 0x8b, 0x08])
        let read = try LocationBackup(fileData: data)
        XCTAssertEqual(summary(read), summary(backup()))
        XCTAssertEqual(read.version, 1)
    }

    /// The last 4 bytes of gzip are the size after decompression (to check it is a form other tools can open)
    func testGzipTrailerHasOriginalSize() throws {
        let json = try JSONEncoder().encode(backup())
        let data = try backup().fileData()
        let size = data.suffix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        XCTAssertEqual(Int(UInt32(littleEndian: size)), json.count)
    }

    func testPlainJSONIsAccepted() throws {
        let json = try JSONEncoder().encode(backup())
        let read = try LocationBackup(fileData: json)
        XCTAssertEqual(summary(read), summary(backup()))
    }

    func testExportFromStoreThenImportGivesSameRecords() throws {
        _ = try store.merge(backup())
        let exported = try store.makeBackup().fileData()
        store.deleteAll()
        XCTAssertEqual(store.pointCount, 0)
        let read = try LocationBackup(fileData: exported).sanitized()
        XCTAssertEqual(read.dropped, 0)
        let added = try store.merge(read.backup)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(summary(try store.makeBackup()), summary(backup()))
    }

    func testImportingTwiceAddsNothing() throws {
        let data = try backup().fileData()
        let first = try store.merge(try LocationBackup(fileData: data).sanitized().backup)
        XCTAssertEqual(first, 2)
        let second = try store.merge(try LocationBackup(fileData: data).sanitized().backup)
        XCTAssertEqual(second, 0)
        XCTAssertEqual(store.pointCount, 2)
    }

    func testMergeKeepsExistingRecordsAndAddsOnlyNewOnes() throws {
        _ = try store.merge(LocationBackup(exportedAt: time(0), points: [samplePoints()[0]]))
        let added = try store.merge(backup())
        XCTAssertEqual(added, 1)
        XCTAssertEqual(store.pointCount, 2)
    }

    /// Even if the same time appears twice in a backup, only one is added
    func testDuplicatesInsideBackupAreAddedOnce() throws {
        let points = samplePoints() + samplePoints()
        let added = try store.merge(LocationBackup(exportedAt: time(0), points: points))
        XCTAssertEqual(added, 2)
    }

    // MARK: - Unreadable files

    private func assertNotBackup(_ data: Data, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try LocationBackup(fileData: data), message, file: file, line: line) { error in
            guard case LocationBackup.BackupError.notBackup = error else {
                return XCTFail("\(message): notBackup ではないエラー: \(error)", file: file, line: line)
            }
        }
    }

    func testGarbageIsNotBackup() {
        assertNotBackup(Data("hello".utf8), "ただの文字")
        assertNotBackup(Data(), "空")
        assertNotBackup(Data("{\"points\": []}".utf8), "形の違う JSON")
    }

    func testTruncatedGzipIsNotBackup() throws {
        let data = try backup().fileData()
        assertNotBackup(data.prefix(12), "ヘッダだけ")
        // That it cannot be read is conveyed (no crash), but Compression's invalidData comes out as is, not notBackup.
        // The screen shows "Could not read: <iOS's English error message>"
        assertNotBackup(data.prefix(data.count / 2), "途中まで")
        assertNotBackup(data.dropLast(8), "最後の 8 バイトなし")
    }

    /// A file compressed again with another tool carries optional header fields (here a file name and a comment)
    func testGzipWithOptionalHeaderFieldsIsRead() throws {
        let plain = try backup().fileData()
        var data = Data(plain.prefix(10))
        data[3] = 0x08 | 0x10
        data.append(Data("2026-01.json".utf8) + [0])
        data.append(Data("comment".utf8) + [0])
        data.append(plain.dropFirst(10))
        XCTAssertEqual(summary(try LocationBackup(fileData: data)), summary(backup()))

        // An extra field (2-byte length, then the bytes) and a header checksum
        var extra = Data(plain.prefix(10))
        extra[3] = 0x04 | 0x02
        extra.append(contentsOf: [3, 0, 9, 9, 9, 0, 0])
        extra.append(plain.dropFirst(10))
        XCTAssertEqual(summary(try LocationBackup(fileData: extra)), summary(backup()))
    }

    func testGzipHeaderCutShortIsNotBackup() throws {
        let plain = try backup().fileData()
        // A file name that never ends
        var data = Data(plain.prefix(10))
        data[3] = 0x08
        data.append(Data(repeating: 0x41, count: 40))
        assertNotBackup(data, "終わらないファイル名")
    }

    func testBackgroundExportAndImportRoundTrip() async throws {
        _ = try store.merge(backup())
        let data = try await store.exportBackupData()
        XCTAssertEqual(summary(try LocationBackup(fileData: data)), summary(backup()))

        store.deleteAll()
        let first = try await store.importBackup(fileData: data)
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(first.dropped, 0)
        let second = try await store.importBackup(fileData: data)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(store.pointCount, 2)
    }

    func testGzipWithBrokenBodyIsNotBackup() throws {
        var data = try backup().fileData()
        for index in 10..<min(30, data.count - 8) {
            data[index] = 0xff
        }
        assertNotBackup(data, "中身を壊した gzip")
    }

    func testGzipWithExtraHeaderIsNotBackup() throws {
        var data = try backup().fileData()
        data[3] = 0x08 // With a file name (a form this app does not export)
        assertNotBackup(data, "追加のヘッダつき")
    }

    // MARK: - Records with abnormal values

    func testSanitizeDropsBrokenRecordsAndCountsThem() throws {
        let good = samplePoints()[0]
        var points = [good]
        for broken in [
            LocationBackup.Point(t: .nan, lat: 43, lon: 141, acc: 5, bg: false),
            LocationBackup.Point(t: 1e300, lat: 43, lon: 141, acc: 5, bg: false),
            LocationBackup.Point(t: -1e12, lat: 43, lon: 141, acc: 5, bg: false),
            LocationBackup.Point(t: good.t, lat: .nan, lon: 141, acc: 5, bg: false),
            LocationBackup.Point(t: good.t, lat: 43, lon: .infinity, acc: 5, bg: false),
            LocationBackup.Point(t: good.t, lat: 91, lon: 141, acc: 5, bg: false),
            LocationBackup.Point(t: good.t, lat: 43, lon: -181, acc: 5, bg: false),
            LocationBackup.Point(t: good.t, lat: 43, lon: 141, acc: .nan, bg: false),
            LocationBackup.Point(t: good.t, lat: 43, lon: 141, acc: 1e300, bg: false),
        ] {
            points.append(broken)
        }
        let (clean, dropped) = LocationBackup(exportedAt: time(0), points: points).sanitized()
        XCTAssertEqual(clean.points.count, 1)
        XCTAssertEqual(dropped, 9)
        // What remains does not crash even when saved as is
        _ = try store.merge(clean)
        XCTAssertEqual(store.pointCount, 1)
    }

    /// A tampered file (NaN cannot be written in JSON, but a very large number can)
    func testFileWithHugeNumbersIsReadAndSanitized() throws {
        let json = """
        {"version":1,"exportedAt":1768003200,
         "points":[{"t":1768003200,"lat":43,"lon":141,"acc":5,"bg":false},
                   {"t":1e300,"lat":43,"lon":141,"acc":5,"bg":false},
                   {"t":1768003300,"lat":1e300,"lon":141,"acc":5,"bg":false}]}
        """
        let (clean, dropped) = try LocationBackup(fileData: Data(json.utf8)).sanitized()
        XCTAssertEqual(dropped, 2)
        XCTAssertEqual(clean.points.count, 1)
        let added = try store.merge(clean)
        XCTAssertEqual(added, 1)
    }

    // MARK: - Backups written by earlier versions (with stays)

    private let oldBackupJSON = """
    {"version":1,"exportedAt":1768003200,
     "points":[{"t":1768003200,"lat":43.06,"lon":141.35,"acc":5,"bg":false},
               {"t":1768003800,"lat":43.07,"lon":141.36,"acc":12.5,"bg":true}],
     "visits":[{"arrival":1768004000,"departure":1768007600,"lat":43.08,"lon":141.37,"acc":30,"name":"家"},
               {"arrival":1768008000,"lat":43.09,"lon":141.38,"acc":40},
               {"arrival":1e300,"departure":-5,"lat":999,"lon":141,"acc":40}]}
    """

    /// A backup that has stays imports its points and ignores the stays (no error, nothing stored for them)
    func testOldBackupWithVisitsImportsPointsAndIgnoresVisits() throws {
        let (clean, dropped) = try LocationBackup(fileData: Data(oldBackupJSON.utf8)).sanitized()
        XCTAssertEqual(dropped, 0, "停留の部分は数えない")
        XCTAssertEqual(clean.points.count, 2)
        XCTAssertEqual(try store.merge(clean), 2)
        XCTAssertEqual(store.pointCount, 2)
        XCTAssertEqual(store.legacyVisitCount, 0)
    }

    /// The same, as a gzip file
    func testOldGzipBackupWithVisitsIsImported() throws {
        let data = try LocationBackup.gzip(Data(oldBackupJSON.utf8))
        let (clean, _) = try LocationBackup(fileData: data).sanitized()
        XCTAssertEqual(try store.merge(clean), 2)
        XCTAssertEqual(store.legacyVisitCount, 0)
    }

    /// A new export has no stays in it
    func testExportHasNoVisits() throws {
        _ = try store.merge(backup())
        addLegacyVisit(from: 10, to: 20)
        try store.modelContext.save()
        let json = String(decoding: try JSONEncoder().encode(try store.makeBackup()), as: UTF8.self)
        XCTAssertFalse(json.contains("visits"), json)
        XCTAssertFalse(json.contains("arrival"), json)
    }

    func testSanitizeKeepsGoodBackupUnchanged() {
        let (clean, dropped) = backup().sanitized()
        XCTAssertEqual(dropped, 0)
        XCTAssertEqual(summary(clean), summary(backup()))
    }

    func testSizeLimits() {
        XCTAssertGreaterThanOrEqual(LocationBackup.maxExpandedSize, LocationBackup.maxFileSize)
    }
}
