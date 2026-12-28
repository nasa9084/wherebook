import ActivityKit
import CoreLocation
import UIKit

/// How far the device has moved today, added up from the recorded points
struct DayDistance: Equatable {
    private(set) var day: Date
    private(set) var meters: CLLocationDistance = 0
    private(set) var lastTime: Date?
    private var last: CLLocationCoordinate2D?

    init(day: Date, calendar: Calendar = .current) {
        self.day = calendar.startOfDay(for: day)
    }

    /// A point on another day starts that day from zero. Points older than the last one are ignored (iOS can deliver them late)
    mutating func add(_ coordinate: CLLocationCoordinate2D, at time: Date, calendar: Calendar = .current) {
        if let lastTime, time < lastTime { return }
        if !calendar.isDate(time, inSameDayAs: day) {
            guard time > day else { return }
            self = DayDistance(day: time, calendar: calendar)
        }
        if let last {
            meters += CLLocation(latitude: last.latitude, longitude: last.longitude)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
        }
        last = coordinate
        lastTime = time
    }

    static func == (a: DayDistance, b: DayDistance) -> Bool {
        a.day == b.day && a.meters == b.meters && a.lastTime == b.lastTime
    }
}

/// Wherebook's own Live Activity while recording "down to the path taken" (trial).
/// iOS lets an app start one only in the foreground and ends it after 8 hours, so it is started again whenever the app is opened
@MainActor
final class RecordingActivity {
    typealias LiveActivity = Activity<RecordingActivityAttributes>

    /// Called when it ended without the app asking: after 8 hours, or removed by the person
    var onEnd: (() -> Void)?

    /// Opening the app replaces an activity older than this, so that the 8 hours count from about the last time the app was open
    private static let renewalAge: TimeInterval = 60 * 60

    private var activity: LiveActivity?
    private var observer: Task<Void, Never>?
    private var distance = DayDistance(day: Date())
    private var isStationary = false
    private var shownState: RecordingActivityAttributes.ContentState?

    /// Whether it is on screen, including one started before the app was relaunched
    var isRunning: Bool {
        adoptExisting()
        return activity.map(Self.isShown) ?? false
    }

    /// Start it, or replace one that has been there for a while. Does nothing in the background, where iOS refuses to start one
    func startOrRenew() {
        guard UIApplication.shared.applicationState == .active, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if isRunning, let activity, Date().timeIntervalSince(activity.attributes.startedAt) < Self.renewalAge { return }
        reloadDistance()
        let state = currentState
        guard let new = try? LiveActivity.request(attributes: .init(startedAt: Date()), content: content(state)) else { return }
        let old = LiveActivity.activities.filter { $0.id != new.id }
        shownState = state
        observe(new)
        end(old)
    }

    func end() {
        observer?.cancel()
        observer = nil
        activity = nil
        shownState = nil
        end(LiveActivity.activities)
    }

    func add(_ location: CLLocation) {
        guard isRunning else { return }
        distance.add(location.coordinate, at: location.timestamp)
        update()
    }

    func setStationary(_ value: Bool) {
        isStationary = value
        guard isRunning else { return }
        update()
    }

    // MARK: -

    private static func isShown(_ activity: LiveActivity) -> Bool {
        activity.activityState == .active || activity.activityState == .stale
    }

    /// After a relaunch (iOS terminates the app and wakes it for a location), take over the activity that is still on screen
    private func adoptExisting() {
        guard activity == nil, let existing = LiveActivity.activities.first(where: Self.isShown) else { return }
        reloadDistance()
        observe(existing)
    }

    private func observe(_ activity: LiveActivity) {
        observer?.cancel()
        self.activity = activity
        observer = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .ended || state == .dismissed {
                    self?.activity = nil
                    self?.shownState = nil
                    self?.onEnd?()
                    return
                }
            }
        }
    }

    private func end(_ activities: [LiveActivity]) {
        guard !activities.isEmpty else { return }
        Task {
            for activity in activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func reloadDistance() {
        let now = Date()
        distance = DayDistance(day: now)
        for point in LocationStore.shared.points(from: distance.day, to: now) {
            distance.add(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude), at: point.timestamp)
        }
    }

    private var currentState: RecordingActivityAttributes.ContentState {
        .init(distanceText: LocationQueries.distanceText(distance.meters), isStationary: isStationary, lastRecorded: distance.lastTime)
    }

    /// Stale from midnight: the distance is of that day only
    private func content(_ state: RecordingActivityAttributes.ContentState) -> ActivityContent<RecordingActivityAttributes.ContentState> {
        ActivityContent(state: state, staleDate: Calendar.current.date(byAdding: .day, value: 1, to: distance.day))
    }

    /// Only when the distance or the stationary state looks different; points come every second or so in a car
    private func update() {
        guard let activity else { return }
        let state = currentState
        guard state.distanceText != shownState?.distanceText || state.isStationary != shownState?.isStationary else { return }
        shownState = state
        let content = content(state)
        Task { await activity.update(content) }
    }
}
