import CoreLocation
import SwiftUI

/// Records location in the background. Call start() when the app launches (including when iOS wakes it in the background)
@MainActor
final class LocationRecorder: NSObject, ObservableObject {
    static let shared = LocationRecorder()

    /// Recording detail. The further down, the finer and the more battery it uses
    enum Mode: String, CaseIterable, Identifiable {
        case off
        case coarse
        case detailed

        var id: String { rawValue }

        var title: String {
            switch self {
            case .off: String(localized: "記録しない")
            case .coarse: String(localized: "移動のあらまし")
            case .detailed: String(localized: "通った道まで")
            }
        }

        var detail: String {
            switch self {
            case .off: String(localized: "位置を記録しません。")
            case .coarse: String(localized: "移動中に、数百 m〜数 km おきに記録します。バッテリー消費はごく小さいです。")
            case .detailed: String(localized: "移動中は約 20 m おきに GPS で記録します。止まっている間の GPS の休止と、動き出したときの再開は iOS に任せます。バッテリー消費は大きめです。")
            }
        }
    }

    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published var mode: Mode {
        didSet {
            storage.set(mode.rawValue, Self.modeKey)
            ModeHistory().record(mode.rawValue)
            if mode != .off {
                requestAuthorizationIfNeeded()
            }
            apply()
        }
    }

    /// Whether to show iOS's "using location" mark (the Dynamic Island / status bar) while recording "down to the path taken"
    /// in the background. Only matters in .detailed
    @Published var showsIndicator: Bool {
        didSet {
            storage.setBool(showsIndicator, Self.showsIndicatorKey)
            apply()
        }
    }

    /// The trial of Wherebook's own Live Activity. Only matters in .detailed, where anything but .off takes the place of showsIndicator
    enum ActivityTrial: String, CaseIterable, Identifiable {
        case off
        /// CLLocationUpdate held by CLBackgroundActivitySession, as with showsIndicator: iOS draws its mark too
        case withMark
        /// CLLocationUpdate held by the Live Activity alone. Falls back to the standard updates while there is none
        case activityOnly
        /// Standard updates, as without showsIndicator: the recording does not depend on the Live Activity
        case standardUpdates

        var id: String { rawValue }

        var title: String {
            switch self {
            case .off: String(localized: "出さない")
            case .withMark: String(localized: "A: iOS の表示と両方出す")
            case .activityOnly: String(localized: "B: Live Activity だけで記録を続ける")
            case .standardUpdates: String(localized: "C: iOS の表示を出さない記録方法と組み合わせる")
            }
        }
    }

    @Published var activityTrial: ActivityTrial {
        didSet {
            storage.set(activityTrial.rawValue, Self.activityTrialKey)
            apply()
        }
    }

    /// When B last had to go on with the standard updates because the Live Activity was gone (to judge the trial)
    @Published private(set) var lastFallback: Date? = SettingsStorage(prefix: "locationLog").date(LocationRecorder.lastFallbackKey)

    private let activity = RecordingActivity()

    private static let activityTrialKey = "activityTrial"
    private static let lastFallbackKey = "activityTrialFallback"
    private static let modeKey = "mode"
    private static let showsIndicatorKey = "showsIndicator"
    private let storage = SettingsStorage(prefix: "locationLog")
    private let manager = CLLocationManager()

    override private init() {
        let saved = SettingsStorage(prefix: "locationLog").string(Self.modeKey) ?? ""
        // The removed "stays only" mode (raw value "visits") maps to the lightest remaining mode so recording keeps going
        mode = Mode(rawValue: saved == "visits" ? Mode.coarse.rawValue : saved) ?? .off
        showsIndicator = SettingsStorage(prefix: "locationLog").bool(Self.showsIndicatorKey) ?? true
        activityTrial = SettingsStorage(prefix: "locationLog").string(Self.activityTrialKey).flatMap(ActivityTrial.init) ?? .off
        super.init()
        activity.onEnd = { [weak self] in self?.activityDidEnd() }
        // Start the history from the current mode (does nothing if it is already the last entry)
        ModeHistory().record(mode.rawValue)
        manager.delegate = self
        authorization = manager.authorizationStatus
    }

    func start() {
        apply()
    }

    /// The app came to the foreground, the only place where a Live Activity can be started
    func appBecameActive() {
        guard wantsActivity else { return }
        activity.startOrRenew()
        if activityTrial == .activityOnly, isStandardUpdating, activity.isRunning {
            apply()
        }
    }

    private var isAuthorized: Bool {
        authorization == .authorizedAlways || authorization == .authorizedWhenInUse
    }

    private var wantsActivity: Bool {
        #if DEBUG
        if DemoData.isActive { return false }
        #endif
        return mode == .detailed && activityTrial != .off && isAuthorized
    }

    private func activityDidEnd() {
        guard wantsActivity, activityTrial == .activityOnly else { return }
        fallBackToStandardUpdates()
    }

    /// Nothing keeps CLLocationUpdate going in the background any more, and a CLBackgroundActivitySession cannot be started there
    private func fallBackToStandardUpdates() {
        guard !isStandardUpdating else { return }
        lastFallback = Date()
        storage.setDate(lastFallback, Self.lastFallbackKey)
        stopLiveUpdates()
        startStandardUpdates()
    }

    /// Restart recording to match the current setting and permission
    private func apply() {
        // Visits are no longer monitored. Stopping is kept so a subscription left by an earlier version is cancelled
        manager.stopMonitoringVisits()
        manager.stopMonitoringSignificantLocationChanges()
        stopStandardUpdates()
        stopLiveUpdates()
        #if DEBUG
        // Screenshots: no location monitoring at all. With it, iOS relaunched the app in the background (without the demo
        // arguments) after the demo-generating run quit, and the screenshot test then found that copy on screen
        if DemoData.isActive { return }
        #endif
        if wantsActivity {
            activity.startOrRenew()
        } else {
            activity.end()
        }
        guard mode != .off, isAuthorized else { return }
        // Delivered when the device moves about as far as a cell tower change. iOS relaunches the app in the background for it
        // even if it has been terminated (needs the "Always" permission). This is what keeps recording alive after a termination
        manager.startMonitoringSignificantLocationChanges()
        if mode == .detailed {
            switch activityTrial {
            case .off where showsIndicator, .withMark:
                startLiveUpdates(holdingSession: true)
            case .activityOnly where activity.isRunning:
                startLiveUpdates(holdingSession: false)
            case .off, .activityOnly, .standardUpdates:
                startStandardUpdates()
            }
        }
    }

    // MARK: - "Down to the path taken" (iOS 17 CLLocationUpdate)

    /// Record when the device moves farther than this distance (m)
    nonisolated static let movementThreshold: CLLocationDistance = 20

    /// A session for continuing to receive location in the background. Active only while it is held
    private var backgroundSession: CLBackgroundActivitySession?
    private var liveTask: Task<Void, Never>?
    /// The last recorded location
    private var anchor: CLLocation?
    /// Whether iOS has judged the device to be stationary and rested the GPS (for display)
    @Published private(set) var isStationary = false {
        didSet {
            if isStationary != oldValue { activity.setStationary(isStationary) }
        }
    }

    /// Start receiving location updates. When stationary, iOS rests the GPS, and it resumes automatically when movement starts.
    /// iOS judges stationarity with the motion sensors, so the app needs no motion permission
    private func startLiveUpdates(holdingSession: Bool) {
        if holdingSession { backgroundSession = CLBackgroundActivitySession() }
        liveTask = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.otherNavigation) {
                    guard let self, !Task.isCancelled else { return }
                    self.handleLiveUpdate(update)
                }
            } catch {
                // Receiving ended. It will start again the next time apply() is called
            }
        }
    }

    private func stopLiveUpdates() {
        liveTask?.cancel()
        liveTask = nil
        backgroundSession?.invalidate()
        backgroundSession = nil
        isStationary = false
    }

    private func handleLiveUpdate(_ update: CLLocationUpdate) {
        if isStationary != update.isStationary {
            isStationary = update.isStationary
        }
        if update.insufficientlyInUse, activityTrial == .activityOnly, UIApplication.shared.applicationState == .background {
            fallBackToStandardUpdates()
            return
        }
        guard let location = update.location else { return }
        recordFine(location)
    }

    /// Whether `location` is a real move away from `anchor` (the last recorded fine point): farther than both
    /// the movement threshold and its own error. Always true without an anchor
    nonisolated static func isMovement(from anchor: CLLocation?, to location: CLLocation) -> Bool {
        guard let anchor else { return true }
        return location.distance(from: anchor) >= max(movementThreshold, location.horizontalAccuracy)
    }

    /// Record a point of "down to the path taken", skipping points within the error of the previous one
    private func recordFine(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 50 else { return }
        // Record only when farther from the previously recorded point than the error
        guard Self.isMovement(from: anchor, to: location) else { return }
        anchor = location
        record(location)
    }

    // MARK: - "Down to the path taken" without the mark (CLLocationManager standard updates)

    /// CLBackgroundActivitySession always shows the mark while the app is in the background, so without the mark the
    /// classic standard location updates are used instead. With the "Always" permission iOS does not show the mark for them
    /// (with "While Using" iOS shows it anyway). iOS pauses them when the device seems to stay put; they are restarted on the
    /// next significant-change delivery, so the first few hundred metres after starting to move can be missed
    private var isStandardUpdating = false

    private func startStandardUpdates() {
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = Self.movementThreshold
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = true
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = false
        manager.startUpdatingLocation()
        isStandardUpdating = true
        isStationary = false
    }

    private func stopStandardUpdates() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        isStandardUpdating = false
        isStationary = false
    }

    /// Ask for permission one level at a time (While Using → Always)
    func requestAuthorizationIfNeeded() {
        switch authorization {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            manager.requestAlwaysAuthorization()
        default:
            break
        }
    }

    private func record(_ location: CLLocation) {
        #if DEBUG
        // Screenshots: keep only the made-up records (the simulator's own location would show up as today's points)
        if DemoData.isActive { return }
        #endif
        // Discard points whose error is too large and points that are too old
        let maxAccuracy: Double = mode == .detailed ? 100 : 3000
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= maxAccuracy,
              abs(location.timestamp.timeIntervalSinceNow) < 24 * 60 * 60
        else { return }
        LocationStore.shared.add(location)
        activity.add(location)
    }
}

extension LocationRecorder: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            let previous = authorization
            authorization = status
            // Once "While Using" is granted, ask for "Always" next
            if status == .authorizedWhenInUse, previous == .notDetermined, mode != .off {
                self.manager.requestAlwaysAuthorization()
            }
            apply()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if isStandardUpdating {
                if isStationary {
                    // Paused by iOS, so this is a significant-change delivery: the device is moving again
                    isStationary = false
                    self.manager.startUpdatingLocation()
                }
                // Standard updates and significant changes arrive here mixed. Precise ones are filtered as fine points.
                // Rough ones are kept only when they are a real move from the last fine point: indoors, a rough fix
                // wanders by tens of metres while the device stays put, and each of those used to be recorded
                for location in locations {
                    if location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 50 {
                        recordFine(location)
                    } else if Self.isMovement(from: anchor, to: location) {
                        record(location)
                    }
                }
            } else {
                // The fine points of "down to the path taken" are received from CLLocationUpdate. What arrives here is the notification of a large movement
                for location in locations {
                    record(location)
                }
            }
            // iOS gives a few seconds of background time here, which is one of the chances to send a due backup
            CloudBackupService.shared.runIfDue()
        }
    }

    nonisolated func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            if isStandardUpdating {
                isStationary = true
            }
        }
    }

    nonisolated func locationManagerDidResumeLocationUpdates(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            isStationary = false
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // This is often just a temporary failure to get location, so do nothing (wait for the next notification)
    }
}
