import Foundation
import SwiftData
import UIKit

/// Opens the location record store.
///
/// The store lives in an app-only place (Application Support/LocationLog/default.store).
/// The path must not change: records already on the device are read from here.
/// If the store cannot be opened, the app keeps running with an in-memory store for this launch
/// and the settings screen shows the reason.
@MainActor
enum LocationStoreOpener {
    static let schema = Schema([LocationPoint.self, StayVisit.self])

    /// Why the store could not be opened or written, as far as the app can tell
    enum Cause: Equatable {
        /// The device has (almost) no free space
        case outOfSpace
        /// The device has not been unlocked since it was restarted, so iOS does not let the app touch its files yet
        case locked
        /// Anything else, with a short code (domain and number only, no paths)
        case other(String)
    }

    /// A problem with the store (shown on the record and settings screens). Does not include place or file names
    enum Status: Equatable {
        /// The store could not be opened: this launch records in memory only
        case openFailed(Cause)
        /// The store is open but the last save did not go through. The unsaved points stay in memory and are written
        /// with the next save that succeeds
        case saveFailed(Cause)

        var text: String {
            switch self {
            case .openFailed(.outOfSpace):
                return String(localized: "iPhoneの空き容量が足りず、記録を開けませんでした。この起動の間は、メモリの中だけに記録します。")
            case .openFailed(.locked):
                return String(localized: "再起動のあと、まだロックが解除されていないため記録を開けませんでした。この起動の間は、メモリの中だけに記録します。")
            case .openFailed(.other(let code)):
                return String(localized: "記録を開けませんでした（\(code)）。この起動の間は、メモリの中だけに記録します。")
            case .saveFailed(.outOfSpace):
                return String(localized: "記録を保存できていません。iPhoneの空き容量が足りません。空きを作ると、保存を再開します。")
            case .saveFailed(.locked):
                return String(localized: "再起動のあと、まだロックが解除されていないため記録を保存できませんでした。ロックを解除すると保存を再開します。")
            case .saveFailed(.other(let code)):
                return String(localized: "記録を保存できていません（\(code)）。続くときは、設定の「バックアップを書き出す」で記録を退避してください。")
            }
        }
    }

    struct Opened {
        let container: ModelContainer
        let status: Status?
    }

    // MARK: - Locations

    /// The app-only location. Placed in a dedicated folder, not directly under Application Support
    /// (default.store directly under it is the name SwiftData uses when no store is specified, so do not collide with it)
    static var storeDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "LocationLog", directoryHint: .isDirectory)
    }

    static var storeURL: URL {
        storeDirectory.appending(path: "default.store", directoryHint: .notDirectory)
    }

    // MARK: - Opening

    // cloudKitDatabase must stay .none. The default (.automatic) turns on CloudKit sync whenever the app has an iCloud
    // container in its entitlements (added for the iCloud Drive backup), and this schema does not meet CloudKit's rules,
    // so even the in-memory store failed to open and the app crashed at launch. Records are never synced through iCloud

    static func open() -> Opened {
        do {
            try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
            )
            return Opened(container: container, status: nil)
        } catch {
            return inMemory(.openFailed(cause(of: error)))
        }
    }

    /// A short code for the error (domain and number only, no paths)
    nonisolated static func errorCode(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code)"
    }

    // MARK: - Telling the cause

    /// Below this much free space a failure is put down to the lack of space
    nonisolated static let lowSpaceBytes: Int64 = 10 * 1024 * 1024

    /// What the app could find out about the device when an open or a save failed
    struct Circumstances: Equatable {
        /// Free space on the volume of the store, nil when iOS did not say
        var freeBytes: Int64?
        /// false while the device is locked (UIApplication.isProtectedDataAvailable)
        var isProtectedDataAvailable: Bool
        /// Whether the store file could be read just now (true when there is no file yet)
        var isStoreReadable: Bool
    }

    /// Tell the cause from the error and from the state of the device.
    ///
    /// What SwiftData throws is not documented and can change between iOS versions, so the error alone is not trusted:
    /// the free space and the lock are looked at directly. "Locked" needs both signs. The store is readable while the
    /// device is locked once it has been unlocked after a restart, so a locked device alone does not explain a failure
    nonisolated static func cause(of error: Error, circumstances: Circumstances) -> Cause {
        if !circumstances.isProtectedDataAvailable, !circumstances.isStoreReadable { return .locked }
        if isOutOfSpace(error) { return .outOfSpace }
        if let freeBytes = circumstances.freeBytes, freeBytes < lowSpaceBytes { return .outOfSpace }
        return .other(errorCode(error))
    }

    static func cause(of error: Error) -> Cause {
        cause(of: error, circumstances: currentCircumstances())
    }

    static func currentCircumstances() -> Circumstances {
        let values = try? storeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        var isStoreReadable = true
        if FileManager.default.fileExists(atPath: storeURL.path) {
            do {
                let handle = try FileHandle(forReadingFrom: storeURL)
                defer { try? handle.close() }
                _ = try handle.read(upToCount: 1)
            } catch {
                isStoreReadable = false
            }
        }
        return Circumstances(
            freeBytes: values?.volumeAvailableCapacityForImportantUsage,
            isProtectedDataAvailable: UIApplication.shared.isProtectedDataAvailable,
            isStoreReadable: isStoreReadable
        )
    }

    /// Whether the error, or any error under it, says the disk is full (Cocoa, POSIX or SQLite wording)
    nonisolated static func isOutOfSpace(_ error: Error) -> Bool {
        var pending = [error as NSError]
        var seen = 0
        while let current = pending.popLast(), seen < 16 {
            seen += 1
            if current.domain == NSCocoaErrorDomain, current.code == NSFileWriteOutOfSpaceError { return true }
            if current.domain == NSPOSIXErrorDomain, current.code == Int(ENOSPC) { return true }
            if current.domain == sqliteErrorDomain, current.code == sqliteFull { return true }
            if (current.userInfo[sqliteErrorDomain] as? NSNumber)?.intValue == sqliteFull { return true }
            if let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError { pending.append(underlying) }
            if let detailed = current.userInfo["NSDetailedErrors"] as? [NSError] { pending.append(contentsOf: detailed) }
        }
        return false
    }

    /// Core Data puts the SQLite result code under this name (as the domain of an underlying error or as a userInfo key)
    private nonisolated static let sqliteErrorDomain = "NSSQLiteErrorDomain"
    /// SQLITE_FULL
    private nonisolated static let sqliteFull = 13

    private static func inMemory(_ status: Status) -> Opened {
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        // swiftlint:disable:next force_try
        let container = try! ModelContainer(for: schema, configurations: configuration)
        return Opened(container: container, status: status)
    }
}
