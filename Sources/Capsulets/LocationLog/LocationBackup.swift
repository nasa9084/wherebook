import Compression
import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import zlib

/// 足あとの記録を 1 つのファイル（gzip で縮めた JSON）に書き出す・読み込む。
/// 書き出し先は iOS の「ファイル」で選ぶので、Google Drive や iCloud Drive など、ファイルに出てくる場所ならどこでも置ける
struct LocationBackup: Codable {
    struct Point: Codable {
        /// 1970 年からの秒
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
        /// 以前の版が付けていた場所の名前。前に書き出したファイルを読めるよう残しているが、もう書き出さず、読み込みもしない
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

    /// 読み込むファイルの大きさの上限（縮めた状態）
    static let maxFileSize = 200 * 1024 * 1024
    /// 伸ばしたあとの大きさの上限。小さなファイルが巨大に伸びるように細工されていても、ここで止める
    static let maxExpandedSize = 1024 * 1024 * 1024

    /// 値がおかしい記録を除いたものと、除いた件数を返す。
    /// ファイルは外（クラウドなど）に置かれるので、壊れたり書き換えられたりしていても、
    /// おかしな値を保存してアプリが落ち続けることがないようにする
    func sanitized() -> (backup: LocationBackup, dropped: Int) {
        // 2000 年〜2100 年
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

    // MARK: - ファイルの形

    func fileData() throws -> Data {
        try Self.gzip(JSONEncoder().encode(self))
    }

    init(fileData: Data) throws {
        // gzip（先頭が 1f 8b）なら伸ばす。そうでなければ、そのままの JSON として読む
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

    /// ほかのツール（gunzip など）でも開けるよう、ふつうの gzip の形にする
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

    /// このアプリが書き出した gzip（追加のヘッダなし）を伸ばす
    private static func gunzip(_ data: Data) throws -> Data {
        guard data.count > 18, data[data.startIndex + 3] == 0 else { throw BackupError.notBackup }
        let body = Data(data.dropFirst(10).dropLast(8))
        // 少しずつ伸ばして、上限を超えたらやめる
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
            // 壊れている・途中で切れている。iOS の英語のエラー文ではなく、このアプリの言葉で伝える
            throw BackupError.notBackup
        }
        return result
    }
}

/// 「ファイル」に書き出すための入れ物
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
    /// すべての記録をバックアップの形にする
    func makeBackup() throws -> LocationBackup {
        try LocationBackup.make(from: modelContext)
    }

    /// バックアップの中身を、いまの記録に足す。すでにある点・滞在（時刻が同じもの）は足さない。
    /// 足した件数を返す
    func merge(_ backup: LocationBackup) throws -> (points: Int, visits: Int) {
        let added = try LocationBackup.insertMissing(backup, into: modelContext)
        try modelContext.save()
        return added
    }
}

extension LocationBackup {
    /// 保存先の記録をすべてバックアップの形にする（保存先を移すときにも使う）。
    /// 読めなかったときは空として扱わず、throw する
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
            // 場所の名前は使わなくなったので書き出さない（name は前に書き出したファイルを読むために残している）
            visits: visits.map {
                LocationBackup.Visit(
                    arrival: $0.arrival.timeIntervalSince1970, departure: $0.departure?.timeIntervalSince1970,
                    lat: $0.latitude, lon: $0.longitude, acc: $0.accuracy, name: nil
                )
            }
        )
    }

    /// 保存先にない点・滞在（時刻が同じものはあるとみなす）だけを足す。保存はしない。足した件数を返す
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
        // 前に書き出したファイルに入っている場所の名前（name）は、使わないので読み込まない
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

    /// 時刻はミリ秒に丸めて比べる（保存と書き出しでごくわずかにずれることがあるため）
    /// 数でない値や大きすぎる値（壊れた記録）を Int64 にすると落ちるので、範囲に収めてから変える
    static func timeKey(_ seconds: Double) -> Int64 {
        let milliseconds = (seconds * 1000).rounded()
        guard milliseconds.isFinite else { return 0 }
        return Int64(min(max(milliseconds, -9e15), 9e15))
    }
}
