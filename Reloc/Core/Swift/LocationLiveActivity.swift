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

    private var activity: Activity<LocationActivityAttributes>?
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

    func show(_ status: ContentState.Status, allowStart: Bool = false) {
        // iOS ends an activity after eight hours and may subsequently remove
        // it from the Lock Screen before the app returns to the foreground.
        if let current = activity {
            let phase = current.activityState
            let expired = startedAt.map { $0.duration(to: .now) >= .seconds(8 * 3600) } ?? false
            if phase == .ended || (phase == .dismissed && expired) {
                guard allowStart, UIApplication.shared.applicationState == .active,
                      failureDismissal == nil else { return }
                finish()
            } else if phase == .dismissed {
                // Respect an early dismissal for the rest of this session.
                startedAt = nil
                return
            }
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
        }
    }

    func finish(failed: Bool = false) {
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
