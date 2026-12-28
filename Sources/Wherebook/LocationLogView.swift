import MapKit
import SwiftUI

/// Look up location records by time and by map
struct LocationLogView: View {
    enum Tab: CaseIterable {
        case time
        case place

        var title: LocalizedStringKey {
            switch self {
            case .time: "時間から"
            case .place: "地図から"
            }
        }
    }

    @State private var tab: Tab = .time
    @State private var start = Self.initialRange.start
    @State private var end = Self.initialRange.end
    @State private var showsSettings = false

    /// Today so far; for the screenshots, the demo day
    private static var initialRange: (start: Date, end: Date) {
        #if DEBUG
        if DemoData.isActive { return DemoData.shownRange }
        #endif
        return (Calendar.current.startOfDay(for: Date()), Date())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // The store could not be opened or the last save failed: records can be lost, so say it up front
                if let status = LocationStore.shared.statusText {
                    Label(status, systemImage: "exclamationmark.triangle.fill")
                        .font(.lineSeed(.footnote))
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.top, 8)
                }
                Picker("調べ方", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                switch tab {
                case .time:
                    TimelineSearchView(start: $start, end: $end)
                case .place:
                    PlaceSearchView { interval in
                        // Open the by-time screen with 30 minutes before and after that time range
                        start = interval.start.addingTimeInterval(-30 * 60)
                        end = interval.end.addingTimeInterval(30 * 60)
                        tab = .time
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("設定", systemImage: "gearshape") {
                        showsSettings = true
                    }
                }
            }
            // Pushed rather than presented, so it gets the system back button wherever the device puts it
            .navigationDestination(isPresented: $showsSettings) {
                LocationLogSettingsView()
            }
        }
        // A tap on the Live Activity
        .onOpenURL { url in
            switch RecordingActivityLink(url) {
            case .today:
                (start, end) = Self.initialRange
                tab = .time
                showsSettings = false
            case .settings:
                showsSettings = true
            case nil:
                break
            }
        }
    }
}

// MARK: - By time

/// Pick a period to show the movement during it on the map
struct TimelineSearchView: View {
    @Binding var start: Date
    @Binding var end: Date

    @State private var result = TimelineResult()
    @State private var position: MapCameraPosition = .automatic
    /// The time chosen with the slider (nil until touched, and no marker is shown on the map)
    @State private var scrubTime: Date?

    private var spansMultipleDays: Bool {
        !Calendar.current.isDate(start, inSameDayAs: end)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                DatePicker("開始", selection: $start)
                DatePicker("終了", selection: $end)
                HStack {
                    Menu("期間を選ぶ") {
                        Button("今日") { setDay(offset: 0) }
                        Button("昨日") { setDay(offset: -1) }
                        Button("過去7日間") {
                            end = Date()
                            start = Calendar.current.startOfDay(for: end.addingTimeInterval(-6 * 24 * 60 * 60))
                        }
                    }
                    Spacer()
                    Text("\(result.pointCount)点")
                        .foregroundStyle(.secondary)
                }
                .font(.lineSeed(.footnote))
                scrubber
            }
            .padding(.horizontal)
            .padding(.bottom, 8)

            Map(position: $position) {
                if result.path.count >= 2 {
                    MapPolyline(coordinates: result.path)
                        .stroke(.blue, lineWidth: 3)
                }
                UserAnnotation()
                if let scrubTime, let coordinate = result.coordinate(at: scrubTime) {
                    Annotation("", coordinate: coordinate) {
                        Circle()
                            .fill(Color.orange)
                            .stroke(Color.white, lineWidth: 3)
                            .frame(width: 20, height: 20)
                            .shadow(radius: 2)
                    }
                }
            }
            .mapControls {
                // The standard "show my location" button, as in other map apps
                MapUserLocationButton()
                MapCompass()
            }
            .overlay(alignment: .top) {
                if result.pointCount == 0 {
                    Text("この期間の記録はありません")
                        .font(.lineSeed(.footnote))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: start) { _, _ in reload() }
        .onChange(of: end) { _, _ in reload() }
    }

    /// A slider that moves the time and shows on the map where the person was at that time
    @ViewBuilder
    private var scrubber: some View {
        if let first = result.samples.first?.time, let last = result.samples.last?.time, first < last {
            let span = last.timeIntervalSince(first)
            let time = scrubTime ?? last
            VStack(spacing: 0) {
                Slider(
                    value: Binding(
                        get: { time.timeIntervalSince(first) / span },
                        set: { scrubTime = first.addingTimeInterval($0 * span) }
                    ),
                    in: 0...1
                )
                HStack {
                    if scrubTime == nil {
                        Text("スライダーを動かすと、その時刻にいた場所を地図に出します")
                    } else {
                        Text(spansMultipleDays ? LocationQueries.dateTimeText(time) : LocationQueries.timeText(time))
                            .monospacedDigit()
                            .foregroundStyle(Color.primary)
                    }
                    Spacer()
                }
                .font(.lineSeed(.footnote))
                .foregroundStyle(.secondary)
            }
        }
    }

    private func setDay(offset: Int) {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: Date())) ?? Date()
        start = day
        end = offset == 0 ? Date() : (calendar.date(byAdding: .day, value: 1, to: day) ?? Date()).addingTimeInterval(-1)
    }

    private func reload() {
        result = LocationQueries.timeline(from: start, to: end)
        scrubTime = nil
        position = .automatic
    }
}

// MARK: - By map

/// Find the periods when the person was near the center of the map
struct PlaceSearchView: View {
    let onSelect: (DateInterval) -> Void

    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var center: CLLocationCoordinate2D?
    @State private var radius: Double = 200
    /// nil means not searched yet
    @State private var results: [DateInterval]?

    /// How many meters one vertical point of the map is (used to decide the size of the range circle)
    @State private var metersPerPoint: Double?

    private static let radiusChoices: [Double] = [100, 200, 500, 1000]
    private static let mapHeight: CGFloat = 300

    var body: some View {
        VStack(spacing: 0) {
            // The search-range circle is drawn overlaid on top, not as map content.
            // If it were map content, it would loop "the circle moves → the map moves to fit the circle → the center changes → the circle moves"
            // and freeze
            Map(position: $position) {
                UserAnnotation()
            }
            .mapControls {
                // The standard "show my location" button, as in other map apps
                MapUserLocationButton()
                MapCompass()
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                center = context.region.center
                metersPerPoint = context.region.span.latitudeDelta * 111_000 / Self.mapHeight
            }
            .overlay {
                ZStack {
                    if let metersPerPoint, metersPerPoint > 0 {
                        let diameter = min(radius * 2 / metersPerPoint, 4000)
                        Circle()
                            .fill(.blue.opacity(0.15))
                            .overlay(Circle().stroke(.blue, lineWidth: 1))
                            .frame(width: diameter, height: diameter)
                    }
                    // The map's center (searches are based on this)
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.blue)
                }
                .allowsHitTesting(false)
            }
            .frame(height: Self.mapHeight)
            .clipped()

            VStack(spacing: 8) {
                Picker("範囲", selection: $radius) {
                    ForEach(Self.radiusChoices, id: \.self) { radius in
                        Text(LocationQueries.distanceText(radius)).tag(radius)
                    }
                }
                .pickerStyle(.segmented)
                Button("この場所にいた日時を探す", systemImage: "magnifyingglass") {
                    if let center {
                        results = LocationQueries.periods(near: center, radius: radius)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(center == nil)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)

            List {
                if let results {
                    if results.isEmpty {
                        Text("この場所の記録はありません")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(results, id: \.self) { interval in
                        Button {
                            onSelect(interval)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocationQueries.dateText(interval.start))
                                    .foregroundStyle(Color.primary)
                                Text(detail(interval))
                                    .font(.lineSeed(.footnote))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Text("地図を動かして、調べたい場所を中心の＋に合わせてください")
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
        }
    }

    private func detail(_ interval: DateInterval) -> String {
        // With only one point, the person was just passing by
        if interval.duration < 60 {
            return String(localized: "\(LocationQueries.timeText(interval.start)) ごろ通過")
        }
        let range = LocationQueries.rangeText(from: interval.start, to: interval.end, showsDate: false)
        return String(localized: "\(range)　\(LocationQueries.durationText(from: interval.start, to: interval.end))")
    }
}

#Preview {
    LocationLogView()
}
