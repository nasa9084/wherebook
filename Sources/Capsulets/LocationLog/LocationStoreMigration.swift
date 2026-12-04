import Foundation
import SwiftData

/// Move the location log store from the App Group (the place shared with the keyboard) to an app-only place (Application Support).
///
/// Earlier, the ModelContainer was created without specifying a store, so in this app, which has an App Group,
/// SwiftData placed the records inside the App Group (`Library/Application Support/default.store`).
/// The App Group can also be read from the keyboard (which has Full Access and includes an external conversion engine), so location history is not kept there.
///
/// For how to move it, I chose "copy the files as they are before opening any store".
/// - Only the app itself opens these records (the keyboard has no code like LocationPoint),
///   and the move happens before LocationStore opens the store, so nothing writes while copying.
///   In this state, copying the three files (main, -wal, -shm) gives identical contents
/// - Using Core Data's replacePersistentStore would require rebuilding a Core Data model from the SwiftData types,
///   and without a real device we cannot check that it matches the information SwiftData writes to the store
/// - Either way, we actually open the copy with SwiftData and count the records to verify, so the correctness of the copy shows up there
///
/// So that no records are lost even if it stops midway (when woken in the background, it could be terminated at any time), proceed in this order.
/// 1. Copy the original three files to the new location (do nothing to the originals)
/// 2. Open the copy and count points and stays, and open the original store and count it too. If the copy has fewer, abort
/// 3. Write a "move finished" marker (ready) in the new location. From here on, use only the new location
/// 4. Delete the original files left in the App Group
/// If files exist in the new location without the marker, they are leftovers from an interruption, so delete them and start over from 1.
/// If the marker exists but the original files remain, either it stopped before step 4 or an older version of the app recorded them,
/// so add only the records not in the new location and then delete them. If it did not go well, keep using the original store as it is and retry on the next launch
@MainActor
enum LocationStoreMigration {
    static let schema = Schema([LocationPoint.self, StayVisit.self])

    /// Counts of points and stays
    struct Counts: Equatable {
        var points: Int
        var visits: Int
    }

    /// Whether the original store (inside the App Group) was found
    enum OldStore: Equatable {
        case exists(URL)
        case absent
        /// The App Group location is unknown, so we cannot say whether the original store exists
        case unknown
    }

    enum Plan: Equatable {
        /// Use the new location (the move is finished, or this is the first use)
        case useNew
        /// Move from the original store
        case migrate(URL)
        /// The original store remains after the move finished. Add what is not in the new location, then delete it
        case cleanUpOld(URL)
        /// We do not know where the original store is, so keep using the same location as before
        case useDefault
    }

    /// The reason when the move is not finished (shown on the settings screen). Does not include place or file names
    enum Status: Equatable {
        case copyFailed(String)
        case openCopyFailed(String)
        case openOldFailed(String)
        case countMismatch(old: Counts, new: Counts)
        case markFailed(String)
        case removeOldFailed(String)
        case cleanUpFailed(String)
        case oldNotLocated
        case openFailed(String)

        var text: String {
            let retry = "元の記録はそのまま使っていて、次に起動したときにもう一度試します。"
            switch self {
            case .copyFailed(let code):
                return "アプリの中への移動がまだです。元の記録を写せませんでした（\(code)）。iPhone のロックを解除してアプリを開き直すと、もう一度試します。"
            case .openCopyFailed(let code):
                return "アプリの中への移動がまだです。写した記録を開けませんでした（\(code)）。\(retry)"
            case .openOldFailed(let code):
                return "アプリの中への移動がまだです。元の記録を開けず、件数を確かめられませんでした（\(code)）。次に起動したときにもう一度試します。"
            case .countMismatch(let old, let new):
                return "アプリの中への移動がまだです。写した記録の件数（点 \(new.points)件・滞在 \(new.visits)件）が元（点 \(old.points)件・滞在 \(old.visits)件）より少なかったので、やめました。\(retry)"
            case .markFailed(let code):
                return "アプリの中への移動がまだです。移し終えた印を書けませんでした（\(code)）。\(retry)"
            case .removeOldFailed(let code):
                return "アプリの中へ移しましたが、共有の場所に残った元の記録を消せませんでした（\(code)）。次に起動したときにもう一度消します。"
            case .cleanUpFailed(let code):
                return "共有の場所に元の記録が残っています。アプリの中の記録に合わせられなかったので、まだ消していません（\(code)）。次に起動したときにもう一度試します。"
            case .oldNotLocated:
                return "共有の場所（App Group）が見つからなかったので、記録を移していません。今までどおりの場所を使っています。"
            case .openFailed(let code):
                return "記録を開けませんでした（\(code)）。この起動の間は、メモリの中だけに記録します。"
            }
        }
    }

    struct Opened {
        let container: ModelContainer
        let status: Status?
    }

    // MARK: - Locations

    /// The app-only location. Placed in a dedicated folder, not directly under Application Support
    /// (default.store directly under it is the name SwiftData treats as the records from before the App Group was attached, so do not collide with it)
    static var newDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "LocationLog", directoryHint: .isDirectory)
    }

    static var newStoreURL: URL {
        newDirectory.appending(path: "default.store", directoryHint: .notDirectory)
    }

    /// The marker that shows the move finished (or was created for the first time)
    static var readyMarkerURL: URL {
        newDirectory.appending(path: "ready", directoryHint: .notDirectory)
    }

    /// An SQLite store is a set of three files: main, -wal, -shm. Always handle all three together
    nonisolated static func storeFiles(for url: URL) -> [URL] {
        let directory = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        return [url, directory.appending(path: name + "-wal"), directory.appending(path: name + "-shm")]
    }

    /// Whether url is inside directory. iOS paths appear in two forms, /private/var and /var, so normalize them before comparing
    nonisolated static func isInside(_ url: URL, directory: URL) -> Bool {
        func normalized(_ path: String) -> String {
            var path = path
            if path.hasPrefix("/private/") {
                path.removeFirst("/private".count)
            }
            while path.count > 1, path.hasSuffix("/") {
                path.removeLast()
            }
            return path
        }
        let base = normalized(directory.path)
        return normalized(url.path).hasPrefix(base + "/")
    }

    /// Find the original store.
    /// In a real device log on Apple's developer forums it is `<App Group>/Library/Application Support/default.store`.
    /// Rather than hardcoding that, also look at the location a ModelConfiguration built the same way as before points to
    /// (only candidates inside the App Group are considered)
    nonisolated static func locateOldStore(
        groupURL: URL?, configuredURL: URL, fileExists: (URL) -> Bool
    ) -> OldStore {
        guard let groupURL else { return .unknown }
        let documented = groupURL
            .appending(path: "Library/Application Support", directoryHint: .isDirectory)
            .appending(path: "default.store", directoryHint: .notDirectory)
        var candidates: [URL] = []
        for url in [configuredURL, documented] where isInside(url, directory: groupURL) {
            if !candidates.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
                candidates.append(url)
            }
        }
        if let existing = candidates.first(where: fileExists) {
            return .exists(existing)
        }
        // If the location built the same way as before points inside the App Group and nothing is there, there is no original record (first use)
        return isInside(configuredURL, directory: groupURL) ? .absent : .unknown
    }

    /// Decide what to do from the current state. newReady means "the marker exists and the new store's file exists too"
    nonisolated static func plan(old: OldStore, newReady: Bool) -> Plan {
        switch (old, newReady) {
        case (.exists(let url), true): .cleanUpOld(url)
        case (.exists(let url), false): .migrate(url)
        case (.absent, _): .useNew
        // If the move-finished marker exists, use the new location even if the original location is unknown (never write to the original again)
        case (.unknown, true): .useNew
        case (.unknown, false): .useDefault
        }
    }

    /// Whether the copy can be considered to contain all of the original records
    nonisolated static func isVerified(old: Counts, new: Counts) -> Bool {
        new.points >= old.points && new.visits >= old.visits
    }

    /// Express only the kind of error, briefly (messages can contain file paths, so do not use them)
    nonisolated static func errorCode(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    // MARK: - Opening

    /// Decide the store and open it. LocationStore calls this only once at the start (while nothing else has the store open)
    static func openContainer() -> Opened {
        let fileManager = FileManager.default
        let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        // Built the same way as in earlier versions (no location specified). It creates no files and is used only to learn where it points
        let configuredURL = ModelConfiguration(schema: schema).url
        let old = locateOldStore(groupURL: groupURL, configuredURL: configuredURL) {
            fileManager.fileExists(atPath: $0.path)
        }
        let newReady = fileManager.fileExists(atPath: readyMarkerURL.path)
            && fileManager.fileExists(atPath: newStoreURL.path)

        switch plan(old: old, newReady: newReady) {
        case .useNew:
            do {
                return Opened(container: try openNew(), status: nil)
            } catch {
                return inMemory(.openFailed(errorCode(error)))
            }
        case .migrate(let oldURL):
            return migrate(from: oldURL)
        case .cleanUpOld(let oldURL):
            return cleanUp(oldURL)
        case .useDefault:
            do {
                return Opened(
                    container: try ModelContainer(for: LocationPoint.self, StayVisit.self),
                    status: .oldNotLocated
                )
            } catch {
                return inMemory(.openFailed(errorCode(error)))
            }
        }
    }

    /// Open the app-only location without moving (used by the split-out apps, which have no App Group).
    /// Without an App Group the original store cannot be found, and openContainer() would open the earlier version's location (useDefault), so use this instead
    static func openWithoutMigration() -> Opened {
        do {
            return Opened(container: try openNew(), status: nil)
        } catch {
            return inMemory(.openFailed(errorCode(error)))
        }
    }

    private static func container(at url: URL) throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url))
    }

    private static func counts(in container: ModelContainer) throws -> Counts {
        let context = container.mainContext
        return Counts(
            points: try context.fetchCount(FetchDescriptor<LocationPoint>()),
            visits: try context.fetchCount(FetchDescriptor<StayVisit>())
        )
    }

    /// Open the new location. When used for the first time it is created here
    private static func openNew() throws -> ModelContainer {
        try FileManager.default.createDirectory(at: newDirectory, withIntermediateDirectories: true)
        let container = try container(at: newStoreURL)
        if !FileManager.default.fileExists(atPath: readyMarkerURL.path) {
            // It is fine if it cannot be written (on the next launch, if there is no original record, we come here again)
            try? writeReadyMarker()
        }
        return container
    }

    private static func writeReadyMarker() throws {
        try Data("1".utf8).write(to: readyMarkerURL, options: .atomic)
    }

    private static func inMemory(_ status: Status) -> Opened {
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        // swiftlint:disable:next force_try
        let container = try! ModelContainer(for: schema, configurations: configuration)
        return Opened(container: container, status: status)
    }

    /// If it did not go well, keep using the original store as it is for this launch
    private static func fallBack(to oldURL: URL, _ status: Status) -> Opened {
        // Do not use a partial copy. Even if it cannot be deleted, there is no marker, so it is deleted and redone on the next launch
        try? FileManager.default.removeItem(at: newDirectory)
        do {
            return Opened(container: try container(at: oldURL), status: status)
        } catch {
            return inMemory(.openFailed(errorCode(error)))
        }
    }

    private static func migrate(from oldURL: URL) -> Opened {
        let fileManager = FileManager.default
        // 1. Copy. Anything left from a previous interruption (it has no marker, so it has never been used) is deleted and copied again
        do {
            if fileManager.fileExists(atPath: newDirectory.path) {
                try fileManager.removeItem(at: newDirectory)
            }
            try fileManager.createDirectory(at: newDirectory, withIntermediateDirectories: true)
            for (source, destination) in zip(storeFiles(for: oldURL), storeFiles(for: newStoreURL))
            where fileManager.fileExists(atPath: source.path) {
                try fileManager.copyItem(at: source, to: destination)
                // Write the copied contents fully to disk so that if power is lost, only the marker is not left with missing contents
                let handle = try FileHandle(forUpdating: destination)
                defer { try? handle.close() }
                try handle.synchronize()
            }
        } catch {
            // This also lands here when the device is locked and the original files cannot be read. Do not treat it as "there is no original record"
            return fallBack(to: oldURL, .copyFailed(errorCode(error)))
        }

        // 2. Open the copy and the original, and count each
        let newContainer: ModelContainer
        let newCounts: Counts
        do {
            newContainer = try container(at: newStoreURL)
            newCounts = try counts(in: newContainer)
        } catch {
            return fallBack(to: oldURL, .openCopyFailed(errorCode(error)))
        }
        let oldCounts: Counts
        do {
            // The original store is only counted, not saved
            oldCounts = try autoreleasepool {
                let oldContainer = try container(at: oldURL)
                return try counts(in: oldContainer)
            }
        } catch {
            return fallBack(to: oldURL, .openOldFailed(errorCode(error)))
        }
        guard isVerified(old: oldCounts, new: newCounts) else {
            return fallBack(to: oldURL, .countMismatch(old: oldCounts, new: newCounts))
        }

        // 3. Write the marker. If it cannot be written, do not use the new location (a new location without a marker is deleted when copying again on the next launch,
        //    so records made there would be lost)
        do {
            try writeReadyMarker()
        } catch {
            return fallBack(to: oldURL, .markFailed(errorCode(error)))
        }

        // 4. Delete the original files. Even if they cannot be deleted, they are cleaned up as leftovers on the next launch
        do {
            try removeStoreFiles(at: oldURL)
        } catch {
            return Opened(container: newContainer, status: .removeOldFailed(errorCode(error)))
        }
        return Opened(container: newContainer, status: nil)
    }

    /// Add only the original records left after the move finished that are not in the new location, then delete them.
    /// Normally these are leftovers from stopping before step 4, so there is nothing to add, but even if an older version of the app reinstalled recorded something, it is not lost
    private static func cleanUp(_ oldURL: URL) -> Opened {
        let newContainer: ModelContainer
        do {
            newContainer = try container(at: newStoreURL)
        } catch {
            // After the move finished, never write to the original location (doing so would split the records across two places)
            return inMemory(.openFailed(errorCode(error)))
        }
        do {
            let backup = try autoreleasepool {
                let oldContainer = try container(at: oldURL)
                return try LocationBackup.make(from: oldContainer.mainContext)
            }
            let context = newContainer.mainContext
            _ = try LocationBackup.insertMissing(backup, into: context)
            try context.save()
            try removeStoreFiles(at: oldURL)
            return Opened(container: newContainer, status: nil)
        } catch {
            return Opened(container: newContainer, status: .cleanUpFailed(errorCode(error)))
        }
    }

    /// Delete only the three files of the original store (do not touch anything else in the App Group, such as the keyboard's settings).
    /// Delete -wal and -shm first and the main file last. Even if it stops midway the main file remains, so the next launch can find it as a "leftover" and delete again
    /// (if only the main file were deleted first, the -wal holding records would be left behind with nobody able to find it)
    private static func removeStoreFiles(at url: URL) throws {
        let fileManager = FileManager.default
        for file in storeFiles(for: url).reversed() where fileManager.fileExists(atPath: file.path) {
            try fileManager.removeItem(at: file)
        }
    }
}
