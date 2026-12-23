import BackgroundTasks
import Foundation
import OSLog

enum CodexiOSBackgroundRefreshPolicy {
    static let minimumInterval: TimeInterval = 15 * 60

    static func earliestBeginDate(now: Date = Date(), cadence: TimeInterval) -> Date {
        now.addingTimeInterval(max(minimumInterval, cadence))
    }

    /// Each Live Activity wake asks for a new background check. Keeping a pending one that may start
    /// sooner stops frequent wakes from postponing it for ever.
    static func keepsPending(earliestBeginDate pending: Date?, insteadOf requested: Date) -> Bool {
        pending.map { $0 <= requested } ?? true
    }
}

@MainActor
protocol CodexiOSBackgroundRefreshScheduling {
    func schedule(cadence: TimeInterval)
    func cancel()
}

@MainActor
struct CodexiOSSystemBackgroundRefreshScheduler: CodexiOSBackgroundRefreshScheduling {
    func schedule(cadence: TimeInterval) {
        CodexiOSBackgroundRefresh.schedule(cadence: cadence)
    }

    func cancel() {
        CodexiOSBackgroundRefresh.cancel()
    }
}

@MainActor
enum CodexiOSBackgroundRefresh {
    static let identifier = "com.magrathean.CodexexApp.quota-refresh"
    private static var isRegistered = false
    private static var scheduleVersion = 0
    private static let logger = Logger(
        subsystem: "com.magrathean.CodexexApp",
        category: "background-refresh"
    )

    static func register() {
        guard isRegistered == false else { return }
        isRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: .main
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
    }

    static func schedule(cadence: TimeInterval) {
        let beginDate = CodexiOSBackgroundRefreshPolicy.earliestBeginDate(cadence: cadence)
        scheduleVersion += 1
        let version = scheduleVersion
        // A background wake ends directly after this call, and iOS could then suspend the app before the answer.
        let assertion = CodexiOSBackgroundAssertion(name: "Schedule refresh")
        // iOS answers on its own queue, so the closure must not be isolated to the main actor.
        BGTaskScheduler.shared.getPendingTaskRequests { @Sendable [identifier] requests in
            let keepsPending = requests.contains {
                $0.identifier == identifier && CodexiOSBackgroundRefreshPolicy.keepsPending(
                    earliestBeginDate: $0.earliestBeginDate, insteadOf: beginDate
                )
            }
            Task { @MainActor in
                defer { assertion.end() }
                // A later schedule or cancel has the last word.
                guard keepsPending == false, version == scheduleVersion else { return }
                submit(earliestBeginDate: beginDate)
            }
        }
    }

    private static func submit(earliestBeginDate: Date) {
        // Keep one replaceable request. This also makes the retry path safe when
        // a successful foreground update already submitted a request.
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliestBeginDate
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            logger.error("Background refresh scheduling failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func cancel() {
        scheduleVersion += 1
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        // This run used up the pending request. Ask for the next one first, because iOS may end the app
        // before the check has finished. The model then keeps, replaces or cancels it.
        let cadence = UserDefaults.standard.object(forKey: CodexiOSSettingsKeys.refreshIntervalSeconds) as? Int ?? 300
        submit(earliestBeginDate: CodexiOSBackgroundRefreshPolicy.earliestBeginDate(cadence: TimeInterval(cadence)))
        let completion = Completion(task)
        let refreshOperation = Task { @MainActor in
            completion.finish(success: await CodexiOSModel().refreshLiveActivityInBackground())
        }
        task.expirationHandler = { @Sendable in
            refreshOperation.cancel()
            // A token request does not react to the cancel, and iOS may end an app that keeps an expired task open.
            Task { @MainActor in completion.finish(success: false) }
        }
    }

    /// Completes a task once, at its end or when it expires.
    @MainActor
    private final class Completion {
        private var task: BGAppRefreshTask?

        init(_ task: BGAppRefreshTask) {
            self.task = task
        }

        func finish(success: Bool) {
            task?.setTaskCompleted(success: success)
            task = nil
        }
    }
}
