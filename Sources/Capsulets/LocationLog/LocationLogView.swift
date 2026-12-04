import MapKit
import SwiftUI

/// Look up location records by time and by map
struct LocationLogView: View {
    enum Tab: String, CaseIterable {
        case time = "時間から"
        case place = "地図から"
    }

    @State private var tab: Tab = .time
    @State private var start = Calendar.current.startOfDay(for: Date())
    @State private var end = Date()
    @State private var showsSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("調べ方", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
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
            .navigationTitle("足あと")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("設定", systemImage: "gearshape") {
                        showsSettings = true
                    }
                }
            }
            .sheet(isPresented: $showsSettings) {
                LocationLogSettingsView()
            }
        }
    }
}

// MARK: - By time

/// Pick a period to show the movement during it on the map, and the stays and movements in a list
struct TimelineSearchView: View {
    @Binding var start: Date
    @Binding var end: Date

    @State private var result = TimelineResult()
    @State private var position: MapCameraPosition = .automatic
    /// The time chosen with the slider (nil until touched, and no marker is shown on the map)
    @State private var scrubTime: Date?
    /// The stage of the list drawer
    @State private var sheet: SheetDetent = .half
    /// The change in height while the handle is being dragged (positive when pulled up)
    @State private var dragOffset: CGFloat = 0

    enum SheetDetent: CaseIterable {
        /// Handle only (to see the map large)
        case collapsed
        case half
        case expanded
    }

    private static let handleHeight: CGFloat = 28

    private func sheetHeight(in available: CGFloat, for detent: SheetDetent? = nil) -> CGFloat {
        switch detent ?? sheet {
        case .collapsed: Self.handleHeight
        case .half: available * 0.5
        case .expanded: available * 0.85
        }
    }

    /// The handle above the list. Switch stages by dragging up or down, or by tapping
    private func sheetHandle(available: CGFloat) -> some View {
        Capsule()
            .fill(Color.secondary.opacity(0.5))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: Self.handleHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let current = sheetHeight(in: available)
                        let proposed = current - value.translation.height
                        let clamped = min(max(proposed, Self.handleHeight), available * 0.85)
                        dragOffset = clamped - current
                    }
                    .onEnded { value in
                        // Snap to the stage closest to the height where the finger lifted (adding some momentum)
                        let target = sheetHeight(in: available) - value.predictedEndTranslation.height
                        let nearest = SheetDetent.allCases.min {
                            abs(sheetHeight(in: available, for: $0) - target)
                                < abs(sheetHeight(in: available, for: $1) - target)
                        } ?? .half
                        withAnimation(.snappy(duration: 0.25)) {
                            sheet = nearest
                            dragOffset = 0
                        }
                    }
            )
            .onTapGesture {
                withAnimation(.snappy(duration: 0.25)) {
                    sheet = sheet == .collapsed ? .half : .collapsed
                }
            }
    }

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
                .font(.footnote)
                scrubber
            }
            .padding(.horizontal)
            .padding(.bottom, 8)

            // Overlay the list on the map like a drawer. Pulling the handle above the list down makes the map larger
            GeometryReader { geometry in
                let height = sheetHeight(in: geometry.size.height)
                ZStack(alignment: .bottom) {
                    Map(position: $position) {
                        if result.path.count >= 2 {
                            MapPolyline(coordinates: result.path)
                                .stroke(.blue, lineWidth: 3)
                        }
                        ForEach(result.rows) { row in
                            if let coordinate = row.coordinate {
                                // The marker shows from when to when the person was there
                                Marker(
                                    LocationQueries.rangeText(from: row.start, to: row.end, showsDate: spansMultipleDays),
                                    coordinate: coordinate
                                )
                            }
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
                    // Shift the map's content up by the amount hidden by the list
                    .safeAreaPadding(.bottom, height)

                    VStack(spacing: 0) {
                        sheetHandle(available: geometry.size.height)
                    List {
                        if result.rows.isEmpty {
                            Text("この期間の記録はありません")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(result.rows) { row in
                            Button {
                                if let coordinate = row.coordinate {
                                    position = .region(MKCoordinateRegion(
                                        center: coordinate, latitudinalMeters: 600, longitudinalMeters: 600
                                    ))
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: row.kind == .stay ? "mappin.circle.fill" : "figure.walk")
                                        .foregroundStyle(row.kind == .stay ? Color.red : Color.blue)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.title)
                                            .foregroundStyle(Color.primary)
                                        Text("\(LocationQueries.rangeText(from: row.start, to: row.end, showsDate: spansMultipleDays))　\(row.detail)")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    }
                    .frame(height: height + dragOffset, alignment: .top)
                    // The map is drawn down to the bottom of the screen (behind the tab bar), so extend the drawer's background to the bottom to hide it
                    .background(
                        UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14)
                            .fill(Color(uiColor: .systemBackground))
                            .shadow(color: .black.opacity(0.15), radius: 6, y: -1)
                            // On iOS 27 the map is drawn under the right side (the tab column) too, so extend it sideways to hide it
                            .ignoresSafeArea(edges: [.bottom, .horizontal])
                    )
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
                        Text(LocationQueries.rangeText(from: time, to: nil, showsDate: spansMultipleDays)
                            .replacingOccurrences(of: "〜", with: ""))
                            .monospacedDigit()
                            .foregroundStyle(Color.primary)
                        Text(scrubTitle(at: time))
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func scrubTitle(at time: Date) -> String {
        guard let row = result.row(at: time) else { return "" }
        return row.kind == .stay ? "滞在中" : "移動中"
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
                        results = LocationQueries.stays(near: center, radius: radius)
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
                                    .font(.footnote)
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
            return "\(LocationQueries.timeText(interval.start)) ごろ通過"
        }
        let range = LocationQueries.rangeText(from: interval.start, to: interval.end, showsDate: false)
        return "\(range)　\(LocationQueries.durationText(from: interval.start, to: interval.end))"
    }
}

#Preview {
    LocationLogView()
}
