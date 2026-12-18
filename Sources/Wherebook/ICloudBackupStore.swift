import Foundation

/// Saves the monthly backup files to Wherebook's folder in iCloud Drive (shown in "Files" as iCloud Drive › Wherebook).
/// The app only writes the files on the iPhone; iOS uploads them to iCloud by itself, following the user's iCloud
/// settings (for example whether mobile data may be used). So, unlike Google Drive, there is no network code here
struct ICloudBackupStore {
    /// Must match the container in Apps/LocationLogApp/LocationLogApp.entitlements and NSUbiquitousContainers in Info.plist
    nonisolated static let containerIdentifier = "iCloud.tech.web-apps.wherebook"

    enum ICloudError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            switch self {
            case .unavailable:
                String(localized: "iCloud Drive を使えません。iOS の「設定」で iCloud にサインインし、iCloud Drive と、その中の Wherebook をオンにしてください。")
            }
        }
    }

    /// Whether the device is signed in to iCloud with iCloud Drive on. Cheap, and does not touch the container
    static var isAccountAvailable: Bool {
        FileManager.default.ubiquityIdentityToken != nil
    }

    /// The container's Documents folder: what "Files" shows as iCloud Drive › Wherebook
    let folder: URL

    /// Find (and create if needed) the folder. Looking up the container can take a while, so it is done off the main thread
    static func open() async throws -> ICloudBackupStore {
        try await Task.detached(priority: .utility) {
            let files = FileManager.default
            guard let container = files.url(forUbiquityContainerIdentifier: containerIdentifier) else {
                throw ICloudError.unavailable
            }
            let folder = container.appendingPathComponent("Documents", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            return ICloudBackupStore(folder: folder)
        }.value
    }

    /// Whether the folder already has backup files. If the user emptied it, every month is saved again
    func hasBackupFiles() async throws -> Bool {
        let folder = folder
        return try await Task.detached(priority: .utility) {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            return names.contains(where: Self.isBackupFileName)
        }.value
    }

    /// The contents of a file in the folder, or nil if there is none. Coordinated, so a file that iOS moved off
    /// this iPhone to iCloud is downloaded first (and the read fails if it cannot be)
    func read(name: String) async throws -> Data? {
        let folder = folder
        return try await Task.detached(priority: .utility) {
            let url = folder.appendingPathComponent(name, isDirectory: false)
            let placeholder = folder.appendingPathComponent(".\(name).icloud", isDirectory: false)
            let files = FileManager.default
            guard files.fileExists(atPath: url.path) || files.fileExists(atPath: placeholder.path) else { return nil }
            var coordinationError: NSError?
            var result: Result<Data, Error>?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
                result = Result { try Data(contentsOf: source) }
            }
            if let coordinationError {
                throw coordinationError
            }
            return try result?.get()
        }.value
    }

    /// Write one file, replacing any file of the same name. Coordinated, so iCloud sees a whole file and uploads it
    func save(_ data: Data, name: String) async throws {
        let url = folder.appendingPathComponent(name, isDirectory: false)
        try await Task.detached(priority: .utility) {
            var coordinationError: NSError?
            var writeError: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(
                writingItemAt: url, options: .forReplacing, error: &coordinationError
            ) { target in
                do {
                    try data.write(to: target, options: .atomic)
                } catch {
                    writeError = error
                }
            }
            if let error = coordinationError ?? writeError {
                throw error
            }
        }.value
    }

    /// "2026-12.json.gz", or ".2026-12.json.gz.icloud" for a file that is in iCloud but not downloaded to this iPhone
    nonisolated static func isBackupFileName(_ name: String) -> Bool {
        var name = name
        if name.hasPrefix("."), name.hasSuffix(".icloud") {
            name = String(name.dropFirst().dropLast(".icloud".count))
        }
        return name.range(of: #"^\d{4}-\d{2}\.json\.gz$"#, options: .regularExpression) != nil
    }
}
