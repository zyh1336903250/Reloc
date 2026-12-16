import ActivityKit
import UIKit

@available(iOS 16.2, *)
@MainActor
final class LocationLiveActivity {
    static let shared = LocationLiveActivity()

    typealias ContentState = LocationActivityAttributes.ContentState

    @MainActor
    private final class ActivityBackgroundTask {
        var identifier: UIBackgroundTaskIdentifier = .invalid

        func end() {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }

    private typealias Live = Activity<LocationActivityAttributes>
    private struct Reservation {
        let live: Live
        let date: Date
    }
    private static let interval: TimeInterval = 8 * 3600 - 60
    private var activity: Live?
    private var startDate = Date()
    private var reservation: Reservation?
    private var observers: [String: Task<Void, Never>] = [:]
    private var latestStatus: ContentState.Status?
    private var sessionEnd: Date?
    private var dismissed = false
    private var startedAt: ContinuousClock.Instant?
    private var queuedState: ContentState?
    private var pendingOperation: Task<Void, Never>?
    private var failureDismissal: Task<Void, Never>?
    private var failureBackgroundTask: ActivityBackgroundTask?

    private init() {
        // Activities from a previous process can't represent a session in this process.
        let previousActivities = Activity<LocationActivityAttributes>.activities
        enqueue {
            for activity in previousActivities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    @available(iOS 26.0, *)
    private func reserveNextActivity() {
        guard activity != nil, reservation == nil, !dismissed, failureDismissal == nil else { return }
        let date = startDate.addingTimeInterval(Self.interval)
        guard date > Date(), date < (sessionEnd ?? .distantFuture) else { return }
        // The next activity must not claim a GPS fix before the session updates it.
        let text = L10n.tr("map.live.checking")
        let placeholder = ContentState(status: .acquiring, statusText: text)
        let alert = AlertConfiguration(title: "Reloc", body: "\(text)", sound: .default)
        do {
            let live = try Live.request(attributes: LocationActivityAttributes(),
                content: ActivityContent(state: placeholder, staleDate: nil), pushType: nil,
                style: .standard, alertConfiguration: alert, start: date)
            reservation = Reservation(live: live, date: date)
            observe(live)
        } catch {
            // Background requests can be denied. Retry on foreground entry, never on every packet.
            NSLog("Reloc: Live Activity scheduling failed (%ld)", (error as NSError).code)
        }
    }

    private func observe(_ live: Live) {
        guard #available(iOS 26.0, *) else { return }
        observers[live.id] = Task { [weak self] in
            for await phase in live.activityStateUpdates {
                guard !Task.isCancelled, let self else { return }
                if phase == .pending { continue }
                guard self.reservation?.live.id == live.id
                        || self.activity?.id == live.id else { return }
                if let status = self.latestStatus { self.show(status) }
                if phase == .ended || phase == .dismissed { return }
            }
        }
    }

    private func retire(_ live: Live) {
        observers.removeValue(forKey: live.id)?.cancel()
        enqueue { await live.end(nil, dismissalPolicy: .immediate) }
    }

    private func cancelReservation() {
        guard let next = reservation else { return }
        reservation = nil
        retire(next.live)
    }

    private func reconcile() {
        guard let current = activity else { return }
        if current.activityState == .dismissed,
           let startedAt, startedAt.duration(to: .now) < .seconds(8 * 3600) {
            dismissed = true
            cancelReservation()
            return
        }
        guard let next = reservation else { return }
        let phase = next.live.activityState
        if phase == .ended || phase == .dismissed {
            cancelReservation()
            return
        }
        guard phase == .active || phase == .stale else { return }
        reservation = nil
        activity = next.live
        startDate = next.date
        startedAt = .now.advanced(by: .seconds(min(0, next.date.timeIntervalSinceNow)))
        queuedState = nil
        retire(current)
        // Roll forward only after the system has actually activated the successor.
        if #available(iOS 26.0, *) { reserveNextActivity() }
    }

    func show(_ status: ContentState.Status, allowStart: Bool = false, endDate: Date? = nil) {
        if allowStart { sessionEnd = endDate }
        reconcile()
        guard !dismissed else { return }
        if let current = activity, current.activityState == .ended || current.activityState == .dismissed {
            guard allowStart, UIApplication.shared.applicationState == .active,
                  failureDismissal == nil else { return }
            cancelReservation()
            retire(current)
            activity = nil
            queuedState = nil
        }
        latestStatus = status
        if allowStart, #available(iOS 26.0, *), activity != nil {
            reserveNextActivity()
        }
        guard activity != nil || allowStart else { return }
        let statusText: String
        switch status {
        case .acquiring: statusText = L10n.tr("map.status.connecting")
        case .active: statusText = L10n.tr("map.live.confirmed.title")
        case .unavailable: statusText = L10n.tr("map.status.unavailable")
        }
        let state = ContentState(status: status, statusText: statusText)
        // Background updates can be sparse even when the device still uses the simulated location.
        let content = ActivityContent(state: state, staleDate: nil)

        if let activity {
            guard activity.activityState != .dismissed, activity.activityState != .ended,
                  state != (queuedState ?? activity.content.state) else { return }
            queuedState = state
            // Keep the process runnable between a location callback and the async write.
            let lease = ActivityBackgroundTask()
            lease.identifier = UIApplication.shared.beginBackgroundTask(withName: "Reloc.ActivityUpdate") { [weak lease] in
                MainActor.assumeIsolated { lease?.end() }
            }
            enqueue { [weak self] in
                defer { lease.end() }
                // A newer status or a different session may have superseded this write.
                guard let self, self.activity?.id == activity.id, self.queuedState == state else { return }
                if activity.content.state != state {
                    await activity.update(content)
                }
                if self.activity?.id == activity.id, self.queuedState == state {
                    self.queuedState = nil
                }
            }
        } else {
            guard allowStart, UIApplication.shared.applicationState != .background,
                  ActivityAuthorizationInfo().areActivitiesEnabled,
                  let newActivity = try? Activity.request(
                    attributes: LocationActivityAttributes(), content: content, pushType: nil
                  ) else { return }
            activity = newActivity
            startedAt = .now
            startDate = Date()
            observe(newActivity)
            if #available(iOS 26.0, *) { reserveNextActivity() }
        }
    }

    func finish(failed: Bool = false) {
        cancelReservation()
        for observer in observers.values { observer.cancel() }
        observers.removeAll()
        latestStatus = nil
        dismissed = false
        sessionEnd = nil
        if failed, let activity, activity.activityState != .dismissed, activity.activityState != .ended {
            guard failureDismissal == nil else { return }
            show(.unavailable)
            // Keep the warning visible briefly after a terminal error stops background location.
            let backgroundTask = ActivityBackgroundTask()
            backgroundTask.identifier = UIApplication.shared.beginBackgroundTask(withName: "Reloc.LocationWarning") { [weak self, weak backgroundTask] in
                MainActor.assumeIsolated {
                    guard let backgroundTask else { return }
                    backgroundTask.end()
                    if self?.failureBackgroundTask === backgroundTask { self?.finish() }
                }
            }
            failureBackgroundTask = backgroundTask
            failureDismissal = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard !Task.isCancelled else { return }
                self?.finish()
            }
            return
        }

        failureDismissal?.cancel()
        failureDismissal = nil
        let finishedActivity = activity
        let backgroundTask = failureBackgroundTask
        activity = nil
        startedAt = nil
        queuedState = nil
        failureBackgroundTask = nil
        guard finishedActivity != nil || backgroundTask != nil else { return }
        enqueue {
            await finishedActivity?.end(nil, dismissalPolicy: .immediate)
            backgroundTask?.end()
        }
    }

    func waitForPendingUpdates() async {
        await pendingOperation?.value
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previousOperation = pendingOperation
        pendingOperation = Task {
            await previousOperation?.value
            await operation()
        }
    }
}
