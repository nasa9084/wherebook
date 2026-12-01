import Foundation
import SwiftData

/// 足あとの記録の保存先を、App Group（キーボードと共有する場所）からアプリだけの場所（Application Support）へ移す。
///
/// 以前は保存先を指定せずに ModelContainer を作っていたので、App Group を持つこのアプリでは
/// SwiftData が App Group の中（`Library/Application Support/default.store`）に記録を置いていた。
/// App Group はキーボード（フルアクセスあり・外部の変換エンジン入り）からも読めるので、位置の履歴はそこに置かない。
///
/// 移し方は「どの保存先も開く前に、ファイルをそのまま写す」を選んだ。
/// - この記録を開くのはアプリ本体だけ（キーボードには LocationPoint などのコードが入っていない）で、
///   移すのは LocationStore が保存先を開く前なので、写している間に書き込むものがない。
///   この状態なら、本体・-wal・-shm の 3 つを写せば、そのまま同じ中身になる
/// - Core Data の replacePersistentStore を使うには、SwiftData の型から Core Data のモデルを作り直す必要があり、
///   SwiftData が保存先に書く情報と食い違わないかを実機なしで確かめられない
/// - どちらの方法でも、写したものを SwiftData で実際に開いて件数を数えて確かめるので、写し方の正しさはそこで分かる
///
/// 途中で止まっても（裏で起こされたときは、いつ終了されてもおかしくない）記録を失わないよう、次の順に進める。
/// 1. 新しい場所に、元の 3 つのファイルを写す（元のファイルには何もしない）
/// 2. 写したものを開いて点と滞在を数え、元の保存先も開いて数える。写した方が少なければやめる
/// 3. 新しい場所に「移し終えた」印（ready）を書く。ここから先は新しい場所だけを使う
/// 4. App Group に残った元のファイルを消す
/// 印がないまま新しい場所にファイルがあるときは、途中で止まったものなので消して 1 からやり直す。
/// 印があるのに元のファイルが残っているときは、4 の前に止まったか、古い版のアプリで記録したものなので、
/// 新しい場所にない記録だけを足してから消す。うまくいかなかったときは、元の保存先をそのまま使い、次の起動でやり直す。
@MainActor
enum LocationStoreMigration {
    static let schema = Schema([LocationPoint.self, StayVisit.self])

    /// 点と滞在の件数
    struct Counts: Equatable {
        var points: Int
        var visits: Int
    }

    /// 元の保存先（App Group の中）が見つかったか
    enum OldStore: Equatable {
        case exists(URL)
        case absent
        /// App Group の場所が分からず、元の保存先があるかないか言い切れない
        case unknown
    }

    enum Plan: Equatable {
        /// 新しい場所を使う（移し終えている、または初めて使う）
        case useNew
        /// 元の保存先から移す
        case migrate(URL)
        /// 移し終えたあとに元の保存先が残っている。新しい場所にない分を足してから消す
        case cleanUpOld(URL)
        /// 元の保存先がどこか分からないので、今までどおりの場所を使う
        case useDefault
    }

    /// 移し終えていないときの理由（設定の画面に出す）。場所やファイルの名前は入れない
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

    // MARK: - 場所

    /// アプリだけの場所。Application Support の直下ではなく専用のフォルダに置く
    /// （直下の default.store は、App Group を付ける前の版の記録として SwiftData が扱う名前なので、ぶつけない）
    static var newDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "LocationLog", directoryHint: .isDirectory)
    }

    static var newStoreURL: URL {
        newDirectory.appending(path: "default.store", directoryHint: .notDirectory)
    }

    /// 移し終えた（または初めて作った）ことを示す印
    static var readyMarkerURL: URL {
        newDirectory.appending(path: "ready", directoryHint: .notDirectory)
    }

    /// SQLite の保存先は、本体・-wal・-shm の 3 つで 1 組。いつも 3 つを一緒に扱う
    nonisolated static func storeFiles(for url: URL) -> [URL] {
        let directory = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        return [url, directory.appending(path: name + "-wal"), directory.appending(path: name + "-shm")]
    }

    /// url が directory の中にあるか。iOS のパスは /private/var と /var の 2 通りで出てくるので、そろえて比べる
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

    /// 元の保存先を探す。
    /// Apple の開発者フォーラムにある実機のログでは `<App Group>/Library/Application Support/default.store`。
    /// それを決め打ちにせず、以前と同じ作り方の ModelConfiguration が指す場所もあわせて見る
    /// （どちらも App Group の中にあるものだけを候補にする）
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
        // 以前と同じ作り方の場所が App Group の中を指していて、そこに無いなら、元の記録は無い（初めて使う）
        return isInside(configuredURL, directory: groupURL) ? .absent : .unknown
    }

    /// 今の状態からやることを決める。newReady は「印があり、新しい保存先のファイルもある」
    nonisolated static func plan(old: OldStore, newReady: Bool) -> Plan {
        switch (old, newReady) {
        case (.exists(let url), true): .cleanUpOld(url)
        case (.exists(let url), false): .migrate(url)
        case (.absent, _): .useNew
        // 移し終えた印があれば、元の場所が分からなくても新しい場所を使う（元の場所へはもう書かない）
        case (.unknown, true): .useNew
        case (.unknown, false): .useDefault
        }
    }

    /// 写したものに、元の記録が全部入っているとみなせるか
    nonisolated static func isVerified(old: Counts, new: Counts) -> Bool {
        new.points >= old.points && new.visits >= old.visits
    }

    /// エラーの種類だけを短く表す（メッセージにはファイルのパスが入ることがあるので使わない）
    nonisolated static func errorCode(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    // MARK: - 開く

    /// 保存先を決めて開く。LocationStore が最初に 1 回だけ呼ぶ（ほかに保存先を開いているものがない状態で）
    static func openContainer() -> Opened {
        let fileManager = FileManager.default
        let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
        // 以前の版と同じ作り方（場所を指定しない）。ファイルは作らず、指す場所を知るためだけに使う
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

    /// 移し替えをせずに、アプリだけの場所を開く（App Group を持たない、分けたアプリで使う）。
    /// App Group が無いと元の保存先を探せず、openContainer() では前の版の場所（useDefault）を開いてしまうので、こちらを使う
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

    /// 新しい場所を開く。初めて使うときはここで作られる
    private static func openNew() throws -> ModelContainer {
        try FileManager.default.createDirectory(at: newDirectory, withIntermediateDirectories: true)
        let container = try container(at: newStoreURL)
        if !FileManager.default.fileExists(atPath: readyMarkerURL.path) {
            // 書けなくても困らない（次の起動で、元の記録が無ければまたここに来る）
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

    /// うまくいかなかったときは、元の保存先をこの起動の間そのまま使う
    private static func fallBack(to oldURL: URL, _ status: Status) -> Opened {
        // 途中まで写したものは使わない。消せなくても、印が無いので次の起動で消してやり直す
        try? FileManager.default.removeItem(at: newDirectory)
        do {
            return Opened(container: try container(at: oldURL), status: status)
        } catch {
            return inMemory(.openFailed(errorCode(error)))
        }
    }

    private static func migrate(from oldURL: URL) -> Opened {
        let fileManager = FileManager.default
        // 1. 写す。前回途中で止まった分（印が無いので、まだ一度も使っていない）は消してから写し直す
        do {
            if fileManager.fileExists(atPath: newDirectory.path) {
                try fileManager.removeItem(at: newDirectory)
            }
            try fileManager.createDirectory(at: newDirectory, withIntermediateDirectories: true)
            for (source, destination) in zip(storeFiles(for: oldURL), storeFiles(for: newStoreURL))
            where fileManager.fileExists(atPath: source.path) {
                try fileManager.copyItem(at: source, to: destination)
                // 電源が落ちても、印だけが残って中身が欠けることがないよう、写した中身をディスクに書き切る
                let handle = try FileHandle(forUpdating: destination)
                defer { try? handle.close() }
                try handle.synchronize()
            }
        } catch {
            // ロック中で元のファイルを読めないときもここに来る。「元の記録が無い」とは扱わない
            return fallBack(to: oldURL, .copyFailed(errorCode(error)))
        }

        // 2. 写したものと元を、それぞれ開いて数える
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
            // 元の保存先は数えるだけで、保存はしない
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

        // 3. 印を書く。書けなかったら新しい場所は使わない（印の無い新しい場所は、次の起動で写し直すときに消えるので、
        //    そこに記録すると失われる）
        do {
            try writeReadyMarker()
        } catch {
            return fallBack(to: oldURL, .markFailed(errorCode(error)))
        }

        // 4. 元のファイルを消す。消せなくても、次の起動で残りとして片付ける
        do {
            try removeStoreFiles(at: oldURL)
        } catch {
            return Opened(container: newContainer, status: .removeOldFailed(errorCode(error)))
        }
        return Opened(container: newContainer, status: nil)
    }

    /// 移し終えたあとに残っていた元の記録を、新しい場所にない分だけ足してから消す。
    /// ふつうは 4 の前に止まった残りなので足すものは無いが、古い版のアプリを入れ直して記録した分があっても失わない
    private static func cleanUp(_ oldURL: URL) -> Opened {
        let newContainer: ModelContainer
        do {
            newContainer = try container(at: newStoreURL)
        } catch {
            // 移し終えたあとは、元の場所へは書かない（書くと記録が 2 か所に分かれる）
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

    /// 元の保存先の 3 つのファイルだけを消す（App Group にあるほかのもの、キーボードの設定などには触らない）。
    /// -wal・-shm を先に、本体を最後に消す。途中で止まっても本体が残るので、次の起動で「残り」として見つけて消し直せる
    /// （本体だけ先に消えると、記録の入った -wal が誰にも見つけられないまま残る）
    private static func removeStoreFiles(at url: URL) throws {
        let fileManager = FileManager.default
        for file in storeFiles(for: url).reversed() where fileManager.fileExists(atPath: file.path) {
            try fileManager.removeItem(at: file)
        }
    }
}
