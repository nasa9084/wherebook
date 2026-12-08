import Foundation
import SwiftData
import SwiftUI

/// When the recording mode was changed. Used to show which mode was in effect on each day
/// (to compare the number of records with battery use in iOS Settings).
struct ModeHistory {
    struct Entry: Codable, Equatable {
        /// Seconds since 1970
        var at: Double
        /// LocationRecorder.Mode raw value
        var mode: String
    }

    /// Keep only the newest entries so the saved value stays small
    static let maxEntries = 200

    private static let key = "modeHistory"
    private let storage = SettingsStorage(prefix: "locationLog")

    var entries: [Entry] {
        guard let text = storage.string(Self.key), let data = text.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    /// Record that the mode became `mode` at `date`. Nothing is added if it is the same as the last entry
    func record(_ mode: String, at date: Date = Date()) {
        let updated = Self.appending(Entry(at: date.timeIntervalSince1970, mode: mode), to: entries)
        guard let data = try? JSONEncoder().encode(updated) else { return }
        storage.set(String(decoding: data, as: UTF8.self), Self.key)
    }

    func clear() {
        storage.set(nil, Self.key)
    }

    static func appending(_ entry: Entry, to entries: [Entry]) -> [Entry] {
        if entries.last?.mode == entry.mode { return entries }
        return Array((entries + [entry]).suffix(maxEntries))
    }

    /// The modes in effect at some point during [start, end), in order. Empty if nothing is known for that range
    static func modes(in entries: [Entry], from start: Date, to end: Date) -> [String] {
        let startSeconds = start.timeIntervalSince1970
        let endSeconds = end.timeIntervalSince1970
        var result: [String] = []
        if let before = entries.last(where: { $0.at <= startSeconds }) {
            result.append(before.mode)
        }
        for entry in entries where entry.at > startSeconds && entry.at < endSeconds && result.last != entry.mode {
            result.append(entry.mode)
        }
        return result
    }
}

/// The number of points recorded on one day
struct DailyCount: Identifiable, Equatable {
    /// The start of the day (local time)
    let day: Date
    var total = 0
    /// Of those, the points recorded while the app was not open
    var background = 0

    var id: Date { day }
}

extension LocationQueries {
    /// Count points per day for the `days` days ending today, newest first. Days without points are included with 0
    nonisolated static func dailyCounts(
        _ points: [(timestamp: Date, background: Bool)],
        days: Int,
        now: Date,
        calendar: Calendar = .current
    ) -> [DailyCount] {
        let today = calendar.startOfDay(for: now)
        let starts = (0..<max(days, 0)).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        var counts = Dictionary(uniqueKeysWithValues: starts.map { ($0, DailyCount(day: $0)) })
        for point in points {
            let day = calendar.startOfDay(for: point.timestamp)
            guard counts[day] != nil else { continue }
            counts[day]?.total += 1
            if point.background {
                counts[day]?.background += 1
            }
        }
        return starts.compactMap { counts[$0] }
    }

    /// Per-day counts from the store
    static func dailyCounts(days: Int, now: Date = Date()) -> [DailyCount] {
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: now)) ?? now
        let points = LocationStore.shared.pointSummaries(since: start)
        return dailyCounts(points, days: days, now: now, calendar: calendar)
    }
}

/// Points recorded per day, with the recording mode of that day (to compare with battery use in iOS Settings)
struct DailyCountListView: View {
    @State private var counts: [DailyCount] = []
    private let history = ModeHistory()
    private static let days = 14

    var body: some View {
        List {
            Section {
                ForEach(counts) { count in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(LocationQueries.dateText(count.day))
                            Spacer()
                            Text("\(count.total)件")
                                .monospacedDigit()
                        }
                        Text(detail(for: count))
                            .font(.lineSeed(.footnote))
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("直近\(Self.days)日の、1日ごとに記録した点の数です。iOS の「設定」→「バッテリー」の、アプリごとの使用量と見比べるのに使えます。記録の細かさは、この画面ができてから変更を記録しています。")
            }
        }
        .navigationTitle("1日ごとの記録数")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            counts = LocationQueries.dailyCounts(days: Self.days)
        }
    }

    private func detail(for count: DailyCount) -> String {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: count.day) ?? count.day
        let modes = ModeHistory.modes(in: history.entries, from: count.day, to: end)
            .map { LocationRecorder.Mode(rawValue: $0)?.title ?? $0 }
        let modeText = modes.isEmpty ? String(localized: "不明") : modes.joined(separator: " → ")
        return String(localized: "閉じている間 \(count.background)件・細かさ: \(modeText)")
    }
}
