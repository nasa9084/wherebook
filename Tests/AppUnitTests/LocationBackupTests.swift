import XCTest
@testable import AppTestHost

/// 足あとのバックアップの書き出し・読み込み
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
                  lat: 43.08, lon: 141.37, acc: 30, name: "家"),
            .init(arrival: time(100).timeIntervalSince1970, departure: nil, lat: 43.09, lon: 141.38, acc: 40, name: nil),
        ]
    }

    private func backup() -> LocationBackup {
        LocationBackup(exportedAt: time(200), points: samplePoints(), visits: sampleVisits())
    }

    /// 比べやすい形（ミリ秒に丸めた時刻）
    private func summary(_ backup: LocationBackup) -> [String] {
        func ms(_ seconds: Double?) -> String { seconds.map { String(Int64(($0 * 1000).rounded())) } ?? "-" }
        return backup.points.map { "P \(ms($0.t)) \($0.lat) \($0.lon) \($0.acc) \($0.bg)" }
            + backup.visits.map { "V \(ms($0.arrival)) \(ms($0.departure)) \($0.lat) \($0.lon) \($0.acc) \($0.name ?? "-")" }
    }

    func testFileIsGzipAndRoundTrips() throws {
        let data = try backup().fileData()
        XCTAssertEqual(Array(data.prefix(3)), [0x1f, 0x8b, 0x08])
        let read = try LocationBackup(fileData: data)
        XCTAssertEqual(summary(read), summary(backup()))
        XCTAssertEqual(read.version, 1)
    }

    /// gzip の最後の 4 バイトは、伸ばしたあとの大きさ（ほかのツールでも開ける形か）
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
        _ = store.merge(backup())
        let exported = try store.makeBackup().fileData()
        store.deleteAll()
        XCTAssertEqual(store.pointCount, 0)
        let read = try LocationBackup(fileData: exported).sanitized()
        XCTAssertEqual(read.dropped, 0)
        let added = store.merge(read.backup)
        XCTAssertEqual(added.points, 2)
        XCTAssertEqual(added.visits, 2)
        XCTAssertEqual(summary(store.makeBackup()), summary(backup()))
    }

    func testImportingTwiceAddsNothing() throws {
        let data = try backup().fileData()
        let first = store.merge(try LocationBackup(fileData: data).sanitized().backup)
        XCTAssertEqual(first.points, 2)
        XCTAssertEqual(first.visits, 2)
        let second = store.merge(try LocationBackup(fileData: data).sanitized().backup)
        XCTAssertEqual(second.points, 0)
        XCTAssertEqual(second.visits, 0)
        XCTAssertEqual(store.pointCount, 2)
        XCTAssertEqual(store.visitCount, 2)
    }

    func testMergeKeepsExistingRecordsAndAddsOnlyNewOnes() {
        _ = store.merge(LocationBackup(exportedAt: time(0), points: [samplePoints()[0]], visits: []))
        let added = store.merge(backup())
        XCTAssertEqual(added.points, 1)
        XCTAssertEqual(store.pointCount, 2)
    }

    /// バックアップの中で同じ時刻が重なっていても、1 件だけ入れる
    func testDuplicatesInsideBackupAreAddedOnce() {
        let points = samplePoints() + samplePoints()
        let added = store.merge(LocationBackup(exportedAt: time(0), points: points, visits: []))
        XCTAssertEqual(added.points, 2)
    }

    // MARK: - 読めないファイル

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
        // 読めないことは伝わる（落ちない）が、notBackup ではなく Compression の invalidData がそのまま出る。
        // 画面には「読めませんでした: <iOS の英語のエラー文>」と出る
        XCTExpectFailure("途中で切れた gzip は notBackup ではなく invalidData になる（製品の挙動。直すかは別に判断）") {
            assertNotBackup(data.prefix(data.count / 2), "途中まで")
            assertNotBackup(data.dropLast(8), "最後の 8 バイトなし")
        }
    }

    func testGzipWithBrokenBodyIsNotBackup() throws {
        var data = try backup().fileData()
        for index in 10..<min(30, data.count - 8) {
            data[index] = 0xff
        }
        XCTExpectFailure("中身の壊れた gzip は notBackup ではなく invalidData になる（製品の挙動。直すかは別に判断）") {
            assertNotBackup(data, "中身を壊した gzip")
        }
    }

    func testGzipWithExtraHeaderIsNotBackup() throws {
        var data = try backup().fileData()
        data[3] = 0x08 // ファイル名つき（このアプリは書き出さない形）
        assertNotBackup(data, "追加のヘッダつき")
    }

    // MARK: - おかしな値の記録

    func testSanitizeDropsBrokenRecordsAndCountsThem() {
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
            LocationBackup.Visit(arrival: goodVisit.arrival, departure: 1e300, lat: 43, lon: 141, acc: 5, name: nil),
            LocationBackup.Visit(arrival: goodVisit.arrival, departure: goodVisit.arrival - 60, lat: 43, lon: 141, acc: 5, name: nil),
            LocationBackup.Visit(arrival: .infinity, departure: nil, lat: 43, lon: 141, acc: 5, name: nil),
            LocationBackup.Visit(arrival: goodVisit.arrival, departure: nil, lat: -.infinity, lon: 141, acc: 5, name: nil),
        ]
        let (clean, dropped) = LocationBackup(exportedAt: time(0), points: points, visits: visits).sanitized()
        XCTAssertEqual(clean.points.count, 1)
        XCTAssertEqual(clean.visits.count, 2)
        XCTAssertEqual(dropped, 9 + 4)
        // 残ったものは、そのまま保存しても落ちない
        _ = store.merge(clean)
        XCTAssertEqual(store.pointCount, 1)
        XCTAssertEqual(store.visitCount, 2)
    }

    /// 書き換えられたファイル（JSON には NaN は書けないが、とても大きい数は書ける）
    func testFileWithHugeNumbersIsReadAndSanitized() throws {
        let json = """
        {"version":1,"exportedAt":1768003200,
         "points":[{"t":1768003200,"lat":43,"lon":141,"acc":5,"bg":false},
                   {"t":1e300,"lat":43,"lon":141,"acc":5,"bg":false},
                   {"t":1768003300,"lat":1e300,"lon":141,"acc":5,"bg":false}],
         "visits":[{"arrival":1768003200,"departure":1e300,"lat":43,"lon":141,"acc":5},
                   {"arrival":1768003200,"lat":43,"lon":141,"acc":5,"name":"家"}]}
        """
        let (clean, dropped) = try LocationBackup(fileData: Data(json.utf8)).sanitized()
        XCTAssertEqual(dropped, 3)
        XCTAssertEqual(clean.points.count, 1)
        XCTAssertEqual(clean.visits.map(\.name), ["家"])
        let added = store.merge(clean)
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
