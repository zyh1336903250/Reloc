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
        var wasListed: Bool
    }
    private static let lifetime: TimeInterval = 8 * 3600
    private static let interval = lifetime - 60
    private var activity: Live?
    private var startDate = Date()
    private var reservation: Reservation?
    private var observers: [String: Task<Void, Never>] = [:]
    private var latestStatus: ContentState.Status?
    private var sessionEnd: Date?
    private var startedAt: ContinuousClock.Instant?
    private var queuedState: ContentState?
    private var pendingOperation: Task<Void, Never>?
    private var failureDismissal: Task<Void, Never>?
    private var failureBackgroundTask: ActivityBackgroundTask?
    private var expiryTask: Task<Void, Never>?
    private var restoreRetry: Task<Void, Never>?
    private var reservationCheck: Task<Void, Never>?
    private var lastAutoRestore: ContinuousClock.Instant?
    var onEvent: ((ProtocolEvent) -> Void)?

    private func log(_ action: String, _ detail: String, failed: Bool = false) {
        let name = "live_activity_\(action)"
        onEvent?(ProtocolEvent(name: name, detail: "\(name) \(detail)", isError: failed))
    }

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
        guard let activity, activity.activityState == .active || activity.activityState == .stale,
              reservation == nil, failureDismissal == nil else { return }
        // A missed reservation may be detected inside the final minute.
        let date = max(startDate.addingTimeInterval(Self.interval), Date().addingTimeInterval(2))
        guard date < startDate.addingTimeInterval(Self.lifetime),
              date < (sessionEnd ?? .distantFuture) else { return }
        // The next activity must not claim a GPS fix before the session updates it.
        let text = L10n.tr("map.live.checking")
        let placeholder = ContentState(status: .acquiring, statusText: text)
        let alert = AlertConfiguration(title: "Reloc", body: "\(text)", sound: .default)
        do {
            let live = try Live.request(attributes: LocationActivityAttributes(),
                content: ActivityContent(state: placeholder, staleDate: nil), pushType: nil,
                style: .standard, alertConfiguration: alert, start: date)
            reservation = Reservation(live: live, date: date,
                                      wasListed: Live.activities.contains { $0.id == live.id })
            observe(live)
            log("scheduled", "start=\(date)")
        } catch {
            // Background requests can be denied. Retry on foreground entry, never on every packet.
            log("schedule_failed", String(describing: error), failed: true)
        }
    }

    private func observe(_ live: Live) {
        observers[live.id] = Task { [weak self] in
            for await phase in live.activityStateUpdates {
                guard !Task.isCancelled, let self else { return }
                if #available(iOS 26.0, *), phase == .pending { continue }
                guard self.reservation?.live.id == live.id
                        || self.activity?.id == live.id else { return }
                self.log("state", "\(self.activity?.id == live.id ? "current" : "next")=\(phase)")
                if let status = self.latestStatus { self.show(status) }
                if phase == .ended || phase == .dismissed { return }
            }
        }
    }

    // Also handle a missed state notification while the app stays in the foreground.
    private func watchExpiry(of live: Live) {
        expiryTask?.cancel()
        guard let startedAt else { return }
        let deadline = startedAt.advanced(by: .seconds(Self.lifetime))
        expiryTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            guard !Task.isCancelled, let self, self.activity?.id == live.id,
                  let status = self.latestStatus else { return }
            self.show(status)
        }
    }

    // Some OS versions may omit pending activities. Never discard a reservation
    // solely because it has not yet appeared, or because of one transient miss.
    @available(iOS 26.0, *)
    private func checkMissingReservation(_ next: Reservation, currentID: String) {
        guard reservationCheck == nil, next.wasListed || next.date <= Date() else { return }
        reservationCheck = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.reservationCheck = nil
            guard self.reservation?.live.id == next.live.id,
                  self.activity?.id == currentID, self.failureDismissal == nil,
                  UIApplication.shared.applicationState == .active,
                  next.live.activityState == .pending else { return }
            let listed = Live.activities.first { $0.id == next.live.id }
            let overdue = next.date <= Date()
            if let listed, !overdue || listed.activityState != .pending { return }
            self.log(overdue ? "schedule_overdue" : "schedule_missing", "start=\(next.date)")
            self.cancelReservation()
            await self.waitForPendingUpdates()
            guard self.activity?.id == currentID,
                  UIApplication.shared.applicationState == .active else { return }
            self.reserveNextActivity()
        }
    }

    private func retire(_ live: Live) {
        observers.removeValue(forKey: live.id)?.cancel()
        enqueue { await live.end(nil, dismissalPolicy: .immediate) }
    }

    private func cancelReservation() {
        reservationCheck?.cancel()
        reservationCheck = nil
        guard let next = reservation else { return }
        reservation = nil
        retire(next.live)
    }

    private func reconcile(inForeground: Bool) {
        guard let current = activity else { return }
        // On resume, the retained Activity can still report .active after iOS has
        // removed it. Only consider IDs belonging to this session.
        let system = inForeground ? Live.activities : []
        let registered = system.first { $0.id == current.id }
        let phase = registered?.activityState ?? current.activityState
        let elapsed = startedAt?.duration(to: .now) ?? .zero

        if let next = reservation {
            let listed = system.first { $0.id == next.live.id }
            let successor = listed ?? next.live
            let nextPhase = successor.activityState
            // The old activity can disappear just before the scheduled start.
            // Always adopt a running successor before interpreting the old state.
            if nextPhase == .active || nextPhase == .stale {
                reservationCheck?.cancel()
                reservationCheck = nil
                reservation = nil
                activity = successor
                startDate = next.date
                startedAt = .now.advanced(by: .seconds(min(0, next.date.timeIntervalSinceNow)))
                watchExpiry(of: successor)
                queuedState = nil
                retire(current)
                log("handover", "previous=\(phase) next=\(nextPhase)")
                if !inForeground, #available(iOS 26.0, *) { reserveNextActivity() }
                return
            }
            if nextPhase == .ended || nextPhase == .dismissed {
                cancelReservation()
            } else if phase == .dismissed && next.date.timeIntervalSinceNow > 120 {
                // Respect an early dismissal in the background. A later explicit
                // return to the app can restore the indicator for a running session.
                cancelReservation()
            } else if inForeground, #available(iOS 26.0, *), nextPhase == .pending {
                if listed != nil, next.date > Date() {
                    reservation?.wasListed = true
                    reservationCheck?.cancel()
                    reservationCheck = nil
                } else {
                    checkMissingReservation(next, currentID: current.id)
                }
            }
        }

        if phase == .dismissed {
            expiryTask?.cancel()
            expiryTask = nil
        }
        guard inForeground else { return }
        let expired = elapsed >= .seconds(Self.lifetime)
        if registered == nil || phase == .ended || phase == .dismissed || expired {
            log("restore", "state=\(phase) registered=\(registered != nil) expired=\(expired)")
            expiryTask?.cancel()
            expiryTask = nil
            cancelReservation()
            retire(current)
            activity = nil
            startedAt = nil
            queuedState = nil
        } else if let registered {
            activity = registered
        }
    }

    func show(_ status: ContentState.Status, allowStart: Bool = false, endDate: Date? = nil) {
        if allowStart { sessionEnd = endDate }
        let foreground = UIApplication.shared.applicationState == .active
        let expired = startedAt.map { $0.duration(to: .now) >= .seconds(Self.lifetime) } ?? false
        // A user dismissal is respected until an explicit foreground return.
        // Limit automatic restarts if the system immediately ends a new activity.
        let autoRestore = !allowStart && foreground && latestStatus != nil && failureDismissal == nil
            && (activity?.activityState == .ended || (expired && expiryTask != nil))
            && (lastAutoRestore.map { $0.duration(to: .now) >= .seconds(30) } ?? true)
        let canStart = (allowStart || autoRestore) && failureDismissal == nil
            && (sessionEnd ?? .distantFuture) > Date()
        let restore = canStart && foreground
        latestStatus = status
        reconcile(inForeground: restore)
        if restore, #available(iOS 26.0, *), activity != nil {
            reserveNextActivity()
        }
        guard activity != nil || canStart else { return }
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
            guard canStart, UIApplication.shared.applicationState != .background else { return }
            if autoRestore { lastAutoRestore = .now }
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                log("disabled", "Live Activities disabled by iOS", failed: true)
                return
            }
            let newActivity: Live
            do {
                newActivity = try Live.request(attributes: LocationActivityAttributes(),
                                               content: content, pushType: nil)
            } catch {
                log("start_failed", String(describing: error), failed: true)
                if autoRestore {
                    // Let ActivityKit finish removing the previous card before one retry.
                    restoreRetry?.cancel()
                    restoreRetry = Task { [weak self] in
                        do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                        guard let self, !Task.isCancelled, self.activity == nil,
                              UIApplication.shared.applicationState == .active,
                              let status = self.latestStatus else { return }
                        self.show(status, allowStart: true, endDate: self.sessionEnd)
                    }
                }
                return
            }
            restoreRetry?.cancel()
            restoreRetry = nil
            log("started", "status=\(status.rawValue)")
            activity = newActivity
            startedAt = .now
            startDate = Date()
            watchExpiry(of: newActivity)
            observe(newActivity)
            if #available(iOS 26.0, *) { reserveNextActivity() }
        }
    }

    func finish(failed: Bool = false) {
        expiryTask?.cancel()
        expiryTask = nil
        lastAutoRestore = nil
        restoreRetry?.cancel()
        restoreRetry = nil
        cancelReservation()
        for observer in observers.values { observer.cancel() }
        observers.removeAll()
        latestStatus = nil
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
