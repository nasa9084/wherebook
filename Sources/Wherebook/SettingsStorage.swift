import Foundation

/// Settings saved in the app's UserDefaults, with keys prefixed per feature.
/// The saved key strings (for example "locationLog.mode") must not change, or existing settings are lost
struct SettingsStorage {
    let prefix: String

    var defaults: UserDefaults { .standard }

    func key(_ name: String) -> String { "\(prefix).\(name)" }

    func string(_ name: String) -> String? { defaults.string(forKey: key(name)) }
    func set(_ value: String?, _ name: String) { defaults.set(value, forKey: key(name)) }

    /// nil when the value has never been saved
    func bool(_ name: String) -> Bool? {
        defaults.object(forKey: key(name)) == nil ? nil : defaults.bool(forKey: key(name))
    }
    func setBool(_ value: Bool, _ name: String) { defaults.set(value, forKey: key(name)) }

    /// nil when the value has never been saved
    func int(_ name: String) -> Int? {
        defaults.object(forKey: key(name)) == nil ? nil : defaults.integer(forKey: key(name))
    }
    func setInt(_ value: Int, _ name: String) { defaults.set(value, forKey: key(name)) }

    /// Saved as seconds since 1970
    func date(_ name: String) -> Date? {
        defaults.object(forKey: key(name)) == nil ? nil : Date(timeIntervalSince1970: defaults.double(forKey: key(name)))
    }
    func setDate(_ value: Date?, _ name: String) {
        defaults.set(value?.timeIntervalSince1970, forKey: key(name))
    }
}
