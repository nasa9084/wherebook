import Foundation
import UIKit

/// The feedback form (Tally), shared by nasa9084's apps.
/// The link carries the app's name, version, iOS version and device model in the form's hidden fields,
/// so a report says which build it came from without the user typing it
@MainActor
enum FeedbackLink {
    static let formURL = URL(string: "https://tally.so/r/4a2Arr")!

    /// The form's app choice; it must match the form's option exactly
    static let appName = "Wherebook"

    static var url: URL {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"

        guard var components = URLComponents(url: formURL, resolvingAgainstBaseURL: false) else { return formURL }
        components.queryItems = [
            URLQueryItem(name: "app", value: appName),
            URLQueryItem(name: "app_version", value: "\(version) (\(build))"),
            URLQueryItem(name: "os_version", value: "iOS \(UIDevice.current.systemVersion)"),
            URLQueryItem(name: "device", value: machineIdentifier),
        ]
        // URLQueryItem leaves "+" as is, which a form would read as a space
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.url ?? formURL
    }

    /// The model identifier such as "iPhone16,1" ("arm64" and the like on the simulator)
    private static var machineIdentifier: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
