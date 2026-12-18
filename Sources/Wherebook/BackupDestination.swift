import Foundation

/// A monthly backup file found at a destination
struct BackupFile: Equatable {
    /// "2026-12.json.gz"
    let name: String
    /// What the destination needs to read or replace the file: the Drive file ID, or the file name in iCloud Drive
    let id: String
    /// SHA-256 of the contents, in hex, when the destination gives one without reading the file
    let checksum: String?

    /// "2026-12.json.gz", or ".2026-12.json.gz.icloud" for a file that is in iCloud but not downloaded to this iPhone
    nonisolated static func isBackupFileName(_ name: String) -> Bool {
        var name = name
        if name.hasPrefix("."), name.hasSuffix(".icloud") {
            name = String(name.dropFirst().dropLast(".icloud".count))
        }
        return name.range(of: #"^\d{4}-\d{2}\.json\.gz$"#, options: .regularExpression) != nil
    }
}

/// Where the monthly backup files are kept (Google Drive or iCloud Drive). The sending, `CloudBackupService.send`,
/// does everything else the same way for each: it only lists, reads and writes files through this
@MainActor
protocol BackupDestination {
    /// Which folder this is, saved in the settings: when it is not the one every month was last sent to, every month
    /// is sent again
    var place: String { get }
    /// Whether `BackupFile.checksum` is given. Only then is a file that is still what this iPhone last sent left unread
    var givesChecksums: Bool { get }
    /// The monthly backup files there, by name
    func backupFiles() async throws -> [String: BackupFile]
    /// The contents of a file, or nil if it is gone
    func read(_ file: BackupFile) async throws -> Data?
    /// Write a file, replacing `existing` (found by `backupFiles`) if there was one
    func write(_ data: Data, name: String, replacing existing: BackupFile?) async throws
}

/// A folder in Google Drive
struct GoogleDriveDestination: BackupDestination {
    let drive: GoogleDriveClient
    let folder: String

    var place: String { folder }
    var givesChecksums: Bool { true }

    func backupFiles() async throws -> [String: BackupFile] {
        var files: [String: BackupFile] = [:]
        for file in try await drive.files(in: folder) {
            guard let name = file.name, BackupFile.isBackupFileName(name), files[name] == nil else { continue }
            files[name] = BackupFile(name: name, id: file.id, checksum: file.sha256Checksum)
        }
        return files
    }

    func read(_ file: BackupFile) async throws -> Data? {
        try await drive.download(id: file.id, maxSize: LocationBackup.maxFileSize)
    }

    func write(_ data: Data, name: String, replacing existing: BackupFile?) async throws {
        try await drive.upload(data, name: name, mimeType: "application/gzip", folder: folder, replacing: existing?.id)
    }
}

/// Wherebook's folder in iCloud Drive. Gives no checksums: the files are on this iPhone, so reading one costs little
struct ICloudDriveDestination: BackupDestination {
    let store: ICloudBackupStore

    var place: String { CloudBackupService.iCloudCompleteMarker }
    var givesChecksums: Bool { false }

    func backupFiles() async throws -> [String: BackupFile] {
        var files: [String: BackupFile] = [:]
        for name in try await store.fileNames() where BackupFile.isBackupFileName(name) {
            // A file not downloaded to this iPhone is listed as ".2026-12.json.gz.icloud"
            var name = name
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
            }
            files[name] = BackupFile(name: name, id: name, checksum: nil)
        }
        return files
    }

    func read(_ file: BackupFile) async throws -> Data? {
        try await store.read(name: file.id)
    }

    func write(_ data: Data, name: String, replacing existing: BackupFile?) async throws {
        try await store.save(data, name: name)
    }
}
