import Foundation

/// アプリ本体と拡張機能（キーボードなど）で共有する保存先（すべての capsulet で1つの App Group を使う）。
/// 分けたアプリ（キーボードのアプリ）では、そのアプリと拡張機能だけの App Group になる。
/// App Group を持たないアプリ（NO_APP_GROUP を付けてビルドするもの）は、アプリの中の UserDefaults を使う
enum AppGroup {
    static let baseBundleID = "com.nasa9084.capsulets"
    /// 拡張機能の Bundle ID の末尾（本体の Bundle ID に戻すために外す）。
    /// ".keyboard"（小文字）は Kanaria の拡張機能。Apple に登録した App ID は大文字小文字まで合わせる必要があり、
    /// 登録したのが小文字だったので、Kanaria の拡張機能は小文字にしている。Capsulets 本体の拡張機能は ".Keyboard"
    static let extensionBundleSuffixes = [".Keyboard", ".keyboard", ".Widgets"]

    /// SideStore は Bundle ID と App Group ID の末尾に Team ID を付けて署名し直す。
    /// （例: com.nasa9084.capsulets.ABCDE12345 / group.com.nasa9084.capsulets.ABCDE12345）
    /// 実行中の Bundle ID から App Group ID を組み立てれば、どちらの環境でも一致する。
    static var id: String {
        groupID(forBundleID: Bundle.main.bundleIdentifier ?? baseBundleID)
    }

    /// Bundle ID から App Group ID を組み立てる（拡張機能の Bundle ID なら、末尾を外して本体のものにする）。
    /// 末尾の比較は大文字小文字を区別する
    static func groupID(forBundleID bundleID: String) -> String {
        var id = bundleID
        for suffix in extensionBundleSuffixes where id.hasSuffix(suffix) {
            id.removeLast(suffix.count)
            break
        }
        return "group." + id
    }

    static var defaults: UserDefaults {
        #if NO_APP_GROUP
        // 共有する拡張機能がないので、App Group は付けていない
        return .standard
        #else
        return UserDefaults(suiteName: id) ?? .standard
        #endif
    }
}

/// capsulet ごとにキーの接頭辞を付けて、同じ UserDefaults の中で名前がぶつからないようにする
struct CapsuletStorage {
    let prefix: String

    var defaults: UserDefaults { AppGroup.defaults }

    func key(_ name: String) -> String { "\(prefix).\(name)" }

    func string(_ name: String) -> String? { defaults.string(forKey: key(name)) }
    func set(_ value: String?, _ name: String) { defaults.set(value, forKey: key(name)) }

    func decode<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = defaults.data(forKey: key(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func encode<T: Encodable>(_ value: T, _ name: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key(name))
        }
    }
}
