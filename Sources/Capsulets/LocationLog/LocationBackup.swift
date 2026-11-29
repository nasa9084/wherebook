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
        var name: String?
    }

    var version = 1
    var exportedAt: Double
    var points: [Point]
    var visits: [Visit]

    enum BackupError: LocalizedError {
        case notBackup

        var errorDescription: String? {
            "足あとのバックアップとして読めないファイルです。"
        }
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
        let body = data.dropFirst(10).dropLast(8)
        return try (Data(body) as NSData).decompressed(using: .zlib) as Data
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
    func makeBackup() -> LocationBackup {
        let points = (try? modelContext.fetch(FetchDescriptor<LocationPoint>(sortBy: [SortDescriptor(\.timestamp)]))) ?? []
        let visits = (try? modelContext.fetch(FetchDescriptor<StayVisit>(sortBy: [SortDescriptor(\.arrival)]))) ?? []
        return LocationBackup(
            exportedAt: Date(),
            points: points.map {
                LocationBackup.Point(
                    t: $0.timestamp.timeIntervalSince1970, lat: $0.latitude, lon: $0.longitude,
                    acc: $0.accuracy, bg: $0.recordedInBackground
                )
            },
            visits: visits.map {
                LocationBackup.Visit(
                    arrival: $0.arrival.timeIntervalSince1970, departure: $0.departure?.timeIntervalSince1970,
                    lat: $0.latitude, lon: $0.longitude, acc: $0.accuracy, name: $0.placeName
                )
            }
        )
    }

    /// バックアップの中身を、いまの記録に足す。すでにある点・滞在（時刻が同じもの）は足さない。
    /// 足した件数を返す
    func merge(_ backup: LocationBackup) -> (points: Int, visits: Int) {
        // 時刻はミリ秒に丸めて比べる（保存と書き出しでごくわずかにずれることがあるため）
        func key(_ seconds: Double) -> Int64 { Int64((seconds * 1000).rounded()) }

        let existingPoints = (try? modelContext.fetch(FetchDescriptor<LocationPoint>())) ?? []
        var pointKeys = Set(existingPoints.map { key($0.timestamp.timeIntervalSince1970) })
        var addedPoints = 0
        for point in backup.points where pointKeys.insert(key(point.t)).inserted {
            modelContext.insert(LocationPoint(
                timestamp: Date(timeIntervalSince1970: point.t), latitude: point.lat, longitude: point.lon,
                accuracy: point.acc, recordedInBackground: point.bg
            ))
            addedPoints += 1
        }

        let existingVisits = (try? modelContext.fetch(FetchDescriptor<StayVisit>())) ?? []
        var visitKeys = Set(existingVisits.map { key($0.arrival.timeIntervalSince1970) })
        var addedVisits = 0
        for visit in backup.visits where visitKeys.insert(key(visit.arrival)).inserted {
            let stay = StayVisit(
                arrival: Date(timeIntervalSince1970: visit.arrival),
                departure: visit.departure.map { Date(timeIntervalSince1970: $0) },
                latitude: visit.lat, longitude: visit.lon, accuracy: visit.acc
            )
            stay.placeName = visit.name
            modelContext.insert(stay)
            addedVisits += 1
        }
        try? modelContext.save()
        return (addedPoints, addedVisits)
    }
}
