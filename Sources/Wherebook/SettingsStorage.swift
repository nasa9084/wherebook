import Foundation

/// Settings saved in the app's UserDefaults, with keys prefixed per feature.
/// The saved key strings (for example "locationLog.mode") must not change, or existing settings are lost
struct SettingsStorage {
    let prefix: String

    var defaults: UserDefaults { .standard }

    func key(_ name: String) -> String { "\(prefix).\(name)" }

    func string(_ name: String) -> String? { defaults.string(forKey: key(name)) }
    func set(_ value: String?, _ name: String) { defaults.set(value, forKey: key(name)) }
}
