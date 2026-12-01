import SwiftUI

/// 足あとだけのアプリ（Capsulets から分けたもの）。中身は Capsulets の「足あと」タブと同じ画面
@main
struct LocationLogApp: App {
    init() {
        // 位置の記録を再開する。iOS が位置の通知のために裏で起動したときも、ここを通る
        LocationRecorder.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            LocationLogView()
        }
    }
}
