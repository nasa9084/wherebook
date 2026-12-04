import XCTest
@testable import AppTestHost

/// Exporting and importing Ashiato backups
final class LocationBackupTests: LocationStoreTestCase {
    private func samplePoints() -> [LocationBackup.Point] {
        [
            .init(t: time(0).timeIntervalSince1970, lat: 43.06, lon: 141.35, acc: 5, bg: false),
            .init(t: time(10).timeIntervalSince1970, lat: 43.07, lon: 141.36, acc: 12.5, bg: true),
        ]
    }

    private func sampleVisits() -> [LocationBackup.Visit] {
        [
            .init(arrival: time(20).timeIntervalSince1970, departure: time(80).timeIntervalSince1970,
                  lat: 43.08, lon: 141.37, acc: 30),
            .init(arrival: time(100).timeIntervalSince1970, departure: nil, lat: 43.09, lon: 141.38, acc: 40),
        ]
    }

    private func backup() -> LocationBackup {
        LocationBackup(exportedAt: time(200), points: samplePoints(), visits: sampleVisits())
    }

    /// A form that is easy to compare (times rounded to milliseconds)
    private func summary(_ backup: LocationBackup) -> [String] {
        func ms(_ seconds: Double?) -> String { seconds.map { String(Int64(($0 * 1000).rounded())) } ?? "-" }
        return backup.points.map { "P \(ms($0.t)) \($0.lat) \($0.lon) \($0.acc) \($0.bg)" }
            + backup.visits.map { "V \(ms($0.arrival)) \(ms($0.departure)) \($0.lat) \($0.lon) \($0.acc)" }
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
        XCTAssertEqual(added.points, 2)
        XCTAssertEqual(added.visits, 2)
        XCTAssertEqual(summary(try store.makeBackup()), summary(backup()))
    }

    func testImportingTwiceAddsNothing() throws {
        let data = try backup().fileData()
        let first = try store.merge(try LocationBackup(fileData: data).sanitized().backup)
        XCTAssertEqual(first.points, 2)
        XCTAssertEqual(first.visits, 2)
        let second = try store.merge(try LocationBackup(fileData: data).sanitized().backup)
        XCTAssertEqual(second.points, 0)
        XCTAssertEqual(second.visits, 0)
        XCTAssertEqual(store.pointCount, 2)
        XCTAssertEqual(store.visitCount, 2)
    }

    func testMergeKeepsExistingRecordsAndAddsOnlyNewOnes() throws {
        _ = try store.merge(LocationBackup(exportedAt: time(0), points: [samplePoints()[0]], visits: []))
        let added = try store.merge(backup())
        XCTAssertEqual(added.points, 1)
        XCTAssertEqual(store.pointCount, 2)
    }

    /// Even if the same time appears twice in a backup, only one is added
    func testDuplicatesInsideBackupAreAddedOnce() throws {
        let points = samplePoints() + samplePoints()
        let added = try store.merge(LocationBackup(exportedAt: time(0), points: points, visits: []))
        XCTAssertEqual(added.points, 2)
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
        let goodVisit = sampleVisits()[0]
        let visits = [
            goodVisit,
            sampleVisits()[1],
            LocationBackup.Visit(arrival: goodVisit.arrival, departure: 1e300, lat: 43, lon: 141, acc: 5),
            LocationBackup.Visit(arrival: goodVisit.arrival, departure: goodVisit.arrival - 60, lat: 43, lon: 141, acc: 5),
            LocationBackup.Visit(arrival: .infinity, departure: nil, lat: 43, lon: 141, acc: 5),
            LocationBackup.Visit(arrival: goodVisit.arrival, departure: nil, lat: -.infinity, lon: 141, acc: 5),
        ]
        let (clean, dropped) = LocationBackup(exportedAt: time(0), points: points, visits: visits).sanitized()
        XCTAssertEqual(clean.points.count, 1)
        XCTAssertEqual(clean.visits.count, 2)
        XCTAssertEqual(dropped, 9 + 4)
        // What remains does not crash even when saved as is
        _ = try store.merge(clean)
        XCTAssertEqual(store.pointCount, 1)
        XCTAssertEqual(store.visitCount, 2)
    }

    /// A tampered file (NaN cannot be written in JSON, but a very large number can)
    func testFileWithHugeNumbersIsReadAndSanitized() throws {
        let json = """
        {"version":1,"exportedAt":1768003200,
         "points":[{"t":1768003200,"lat":43,"lon":141,"acc":5,"bg":false},
                   {"t":1e300,"lat":43,"lon":141,"acc":5,"bg":false},
                   {"t":1768003300,"lat":1e300,"lon":141,"acc":5,"bg":false}],
         "visits":[{"arrival":1768003200,"departure":1e300,"lat":43,"lon":141,"acc":5},
                   {"arrival":1768003300,"lat":43,"lon":141,"acc":7}]}
        """
        let (clean, dropped) = try LocationBackup(fileData: Data(json.utf8)).sanitized()
        XCTAssertEqual(dropped, 3)
        XCTAssertEqual(clean.points.count, 1)
        XCTAssertEqual(clean.visits.map(\.acc), [7])
        let added = try store.merge(clean)
        XCTAssertEqual(added.points, 1)
        XCTAssertEqual(added.visits, 1)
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
