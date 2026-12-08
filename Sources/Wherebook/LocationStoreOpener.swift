import Foundation
import SwiftData

/// Opens the location record store.
///
/// The store lives in an app-only place (Application Support/LocationLog/default.store).
/// The path must not change: records already on the device are read from here.
/// If the store cannot be opened, the app keeps running with an in-memory store for this launch
/// and the settings screen shows the reason.
@MainActor
enum LocationStoreOpener {
    static let schema = Schema([LocationPoint.self, StayVisit.self])

    /// The reason when the store could not be opened normally (shown on the settings screen). Does not include place or file names
    enum Status: Equatable {
        case openFailed(String)

        var text: String {
            switch self {
            case .openFailed(let code):
                return String(localized: "記録を開けませんでした（\(code)）。この起動の間は、メモリの中だけに記録します。")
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

    static func open() -> Opened {
        do {
            try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, url: storeURL)
            )
            return Opened(container: container, status: nil)
        } catch {
            return inMemory(.openFailed(errorCode(error)))
        }
    }

    /// A short code for the error (domain and number only, no paths)
    nonisolated static func errorCode(_ error: Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code)"
    }

    private static func inMemory(_ status: Status) -> Opened {
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        // swiftlint:disable:next force_try
        let container = try! ModelContainer(for: schema, configurations: configuration)
        return Opened(container: container, status: status)
    }
}
