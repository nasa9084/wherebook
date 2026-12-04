import SwiftUI

/// アプリ本体の画面のテスト用のアプリ（配布はしない）。
/// Capsulets.app と同じ画面を、キーボード拡張機能と位置の記録の開始なしで出す
@main
struct AppTestHostApp: App {
    private let environment = ProcessInfo.processInfo.environment

    init() {
        // 画面を作る前に、前回のテストで保存したデータを消し、UI テストが渡したデータを入れる
        AppTestSetup.apply(ProcessInfo.processInfo.environment)
    }

    var body: some Scene {
        WindowGroup {
            // CAPSULET: 出す capsulet の id（ユニットテストのときは何も出さない）
            if let id = environment["CAPSULET"], let capsulet = CapsuletRegistry.capsulet(id: id) {
                capsulet.makeView()
            } else {
                Text("AppTestHost")
            }
        }
    }
}

/// UI テストから起動時に渡す設定（環境変数）
enum AppTestSetup {
    static func apply(_ environment: [String: String]) {
        // KEEP_DATA=1 のときは、前回の起動で保存したものを残す（保存されたかを確かめるため）
        if environment["KEEP_DATA"] != "1" {
            let defaults = AppGroup.defaults
            for key in defaults.dictionaryRepresentation().keys
            where key.hasPrefix("fortuneMeal.") || key.hasPrefix("keyboard.") {
                defaults.removeObject(forKey: key)
            }
            KeyboardLog.clear()
        }
        // SNIPPETS: 定型文（| 区切り）
        if let snippets = environment["SNIPPETS"] {
            SnippetStore.save(snippets.split(separator: "|").map { Snippet(text: String($0)) })
        }
        // USER_DICTIONARY: ユーザー辞書の単語（「表記=よみ」を | 区切り）
        if let words = environment["USER_DICTIONARY"] {
            UserDictionaryStore.save(words.split(separator: "|").compactMap { pair in
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                return parts.count == 2 ? UserDictionaryEntry(word: parts[0], reading: parts[1]) : nil
            })
        }
        // LOG_LINES: キーボードのログに書いておく行（| 区切り）
        if let lines = environment["LOG_LINES"] {
            for line in lines.split(separator: "|") {
                KeyboardLog.add(String(line))
            }
            KeyboardLog.flush()
        }
    }
}
