import Foundation
import UserNotifications
import CodexMeterCore

/// A local notification request in terms the app owns, so scheduling can be
/// tested without `UNUserNotificationCenter`. A nil `fireDate` means "now".
struct CodexiOSNotificationRequest: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
    let fireDate: Date?
}

@MainActor
protocol CodexiOSNotificationCenter {
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState
    func add(_ request: CodexiOSNotificationRequest) async -> Bool
    func removePending(identifiers: [String])
    func removeDelivered(identifiers: [String])
}

enum CodexiOSQuotaNotificationIdentifier {
    /// One stable identifier per kind: adding a request replaces any pending or
    /// delivered one, so a refresh never stacks duplicates.
    static func identifier(for kind: CodexQuotaNotificationKind) -> String {
        "com.magrathean.CodexexApp.quota.\(kind.rawValue)"
    }

    static let all = CodexQuotaNotificationKind.allCases.map(identifier(for:))
}

struct CodexiOSSystemNotificationCenter: CodexiOSNotificationCenter {
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            guard requestIfNeeded else { return .notDetermined }
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            return granted ? .authorized : .denied
        @unknown default:
            return .unknown
        }
    }

    func add(_ request: CodexiOSNotificationRequest) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        content.sound = .default
        let trigger = request.fireDate.map {
            UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, $0.timeIntervalSinceNow),
                repeats: false
            )
        }
        do {
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: request.identifier, content: content, trigger: trigger)
            )
            return true
        } catch {
            return false
        }
    }

    func removePending(identifiers: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func removeDelivered(identifiers: [String]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

/// iOS shows no notice while the app is open unless a delegate asks for it. Most notices are planned right
/// after a check in the open app and are announced once, so a hidden one would be lost.
final class CodexiOSNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static func presentationOptions(for identifier: String) -> UNNotificationPresentationOptions {
        CodexiOSQuotaNotificationIdentifier.all.contains(identifier) ? [.banner, .list, .sound] : []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.presentationOptions(for: notification.request.identifier))
    }
}

/// Puts the updates of every scheduler that shares one set of preferences, such as those of the open app and of
/// a background check, one after the other. A request can reach the notification centre long after it was handed
/// over, and it replaces any other one of its kind. So the next update starts once the previous one has settled.
@MainActor
final class CodexiOSQuotaNotificationUpdates {
    private struct Shared {
        weak var defaults: UserDefaults?
        let updates: CodexiOSQuotaNotificationUpdates
    }

    private static var shared: [Shared] = []

    static func of(_ defaults: UserDefaults) -> CodexiOSQuotaNotificationUpdates {
        shared.removeAll { $0.defaults == nil }
        if let known = shared.first(where: { $0.defaults === defaults }) { return known.updates }
        let updates = CodexiOSQuotaNotificationUpdates()
        shared.append(Shared(defaults: defaults, updates: updates))
        return updates
    }

    /// Bumped when everything is cleared, so an update that was suspended or waiting cannot add requests
    /// after a sign-out or reset.
    private(set) var epoch = 0
    private var isRunning = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func invalidate() { epoch += 1 }

    func begin() async {
        guard isRunning else {
            isRunning = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func end() {
        if waiting.isEmpty { isRunning = false } else { waiting.removeFirst().resume() }
    }
}

/// Plans quota notifications after a refresh and hands them to the notification
/// centre. All computation is local; nothing leaves the device.
@MainActor
final class CodexiOSQuotaNotificationScheduler {
    private let center: any CodexiOSNotificationCenter
    private let defaults: UserDefaults
    private let updates: CodexiOSQuotaNotificationUpdates

    init(center: any CodexiOSNotificationCenter, defaults: UserDefaults) {
        self.center = center
        self.defaults = defaults
        updates = .of(defaults)
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled) }
        set { defaults.set(newValue, forKey: CodexiOSSettingsKeys.quotaNotificationsEnabled) }
    }

    /// The choices as they are now. They can change while a request is handed over.
    private var preferences: CodexQuotaNotificationPreferences {
        CodexQuotaNotificationPreferences(choicesIn: defaults, discreet: CodexDiscreetPreference.isEnabled(defaults))
    }

    private var receipts: CodexQuotaNotificationReceipts {
        get {
            let raw = defaults.dictionary(forKey: CodexiOSSettingsKeys.quotaNotificationFingerprints)?
                .compactMapValues { $0 as? String } ?? [:]
            return CodexQuotaNotificationReceipts(rawFingerprints: raw)
        }
        set {
            if newValue.deliveredFingerprints.isEmpty {
                defaults.removeObject(forKey: CodexiOSSettingsKeys.quotaNotificationFingerprints)
            } else {
                defaults.set(newValue.rawFingerprints, forKey: CodexiOSSettingsKeys.quotaNotificationFingerprints)
            }
        }
    }

    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        await center.authorizationState(requestIfNeeded: requestIfNeeded)
    }

    /// Re-plans from a fresh reading. Does nothing when the preference is off.
    /// A missing permission, another account or a moved reset removes what is now obsolete.
    /// `now` is read again after each wait: saving the reading, the permission check or another request can outlast
    /// the reset. `isCurrent` ends the update once the reading's sign-in is gone, also when another model removed it.
    func update(
        snapshot: CodexSnapshot, insights: CodexUsageInsights?, now: @autoclosure () -> Date,
        isCurrent: () -> Bool = { true }
    ) async {
        guard isEnabled else { return }
        let startEpoch = updates.epoch
        await updates.begin()
        defer { updates.end() }
        func isWanted() -> Bool { isEnabled && startEpoch == updates.epoch && isCurrent() }
        guard isWanted() else { return }
        let authorization = await center.authorizationState(requestIfNeeded: false)
        guard isWanted() else { return }
        guard authorization == .authorized else {
            // Permission was withdrawn: nothing pending may still fire.
            center.removePending(identifiers: CodexiOSQuotaNotificationIdentifier.all)
            receipts = forgettingUndeliveredReminder(in: receipts, now: now())
            return
        }

        let stored = receipts
        // Receipts from another account (or from before scoping) never suppress this account's reminders.
        let scopedReceipts = stored.scoped(to: snapshot.accountScope)
        if stored.belongsToOtherAccount(than: snapshot.accountScope) {
            // Notices announced for another account must neither fire nor linger.
            center.removePending(identifiers: CodexiOSQuotaNotificationIdentifier.all)
            center.removeDelivered(identifiers: CodexiOSQuotaNotificationIdentifier.all)
            // Their receipts go with them, before anything can end this update.
            receipts = scopedReceipts
        }
        let plannedAt = now()
        let outdated = scopedReceipts.deliveredFingerprints.filter {
            CodexQuotaNotificationPlanner.isOutdated(fingerprint: $0.value, snapshot: snapshot, now: plannedAt)
        }
        if outdated.isEmpty == false {
            center.removeDelivered(identifiers: outdated.keys.map(CodexiOSQuotaNotificationIdentifier.identifier(for:)))
        }
        let planned = preferences
        let plan = CodexQuotaNotificationPlanner.plan(
            snapshot: snapshot,
            insights: insights,
            preferences: planned,
            receipts: scopedReceipts,
            now: plannedAt
        )
        // Read for each step: turning a kind off or the discreet text on removes a receipt at any moment.
        func currentReceipts() -> CodexQuotaNotificationReceipts { receipts.scoped(to: snapshot.accountScope) }
        for notification in plan.notifications {
            guard isWanted() else { return }
            guard notification.isTimely(at: now()) else { continue }
            if await submit(
                notification, fireDate: nil, discreet: planned.discreet, now: now(), isWanted: isWanted
            ) {
                // Saved at once, so that another account finds whose notice this is even if this update ends here.
                receipts = currentReceipts().recording(notification)
            }
            guard isWanted() else { return }
        }
        // Read again: a switch can have changed while the notices above were handed over.
        let latest = preferences
        let scheduledAt = now()
        let scheduled = CodexQuotaNotificationPlanner.scheduledResetSoon(
            snapshot: snapshot,
            preferences: latest,
            now: scheduledAt
        )
        // A reset time that shifts a little just after the reminder arrived must not send it again.
        var updated = currentReceipts()
        let alreadyAnnounced = scheduled.map { updated.hasDelivered($0.notification) } == true
            && CodexQuotaNotificationPlanner.resetReminderWasDue(receipts: updated, now: scheduledAt)
        var isScheduled = false
        if let scheduled, alreadyAnnounced == false {
            isScheduled = await submit(
                scheduled.notification, fireDate: scheduled.fireDate, discreet: latest.discreet, now: now(),
                isWanted: isWanted
            )
            guard isWanted() else { return }
            updated = currentReceipts()
        }
        if let scheduled, isScheduled {
            // Recorded at scheduling time so the in-window plan after delivery
            // does not announce the same reset a second time.
            updated = updated.recording(scheduled.notification)
        } else if CodexQuotaNotificationPlanner.pendingResetReminderIsCurrent(
            snapshot: snapshot, preferences: latest, receipts: updated, now: scheduledAt
        ) == false {
            // Only an obsolete pending reminder is removed, also when its replacement was refused. One scheduled
            // for this very reset stays, even inside the lead interval, so a refresh neither duplicates nor drops it.
            center.removePending(
                identifiers: [CodexiOSQuotaNotificationIdentifier.identifier(for: .fiveHourResetSoon)]
            )
            updated = forgettingUndeliveredReminder(in: updated, now: scheduledAt)
            // The last minutes can begin while the notices above are handed over. The plan was then too early for
            // this reminder and the schedule is too late, so it is sent now.
            let wasPlanned = plan.notifications.contains { $0.kind == .fiveHourResetSoon }
            let late = CodexQuotaNotificationPlanner.plan(
                snapshot: snapshot, insights: nil, preferences: latest, receipts: updated, now: scheduledAt
            ).notifications.first { $0.kind == .fiveHourResetSoon }
            if wasPlanned == false, let late, late.isTimely(at: now()) {
                receipts = updated
                let delivered = await submit(
                    late, fireDate: nil, discreet: latest.discreet, now: now(), isWanted: isWanted
                )
                guard isWanted() else { return }
                updated = currentReceipts()
                if delivered { updated = updated.recording(late) }
            }
        }
        receipts = updated
    }

    /// Hands one request over and takes it back when nobody wants it any more by the time the centre has it:
    /// after a sign-out, for another account, or when its switch or its wording has changed. No newer request of
    /// the same kind can be removed with it, because the next update waits for this one. It had replaced any
    /// pending one, so the receipt of a reminder that was not yet due goes too.
    private func submit(
        _ notification: CodexQuotaNotification, fireDate: Date?, discreet: Bool, now: @autoclosure () -> Date,
        isWanted: () -> Bool
    ) async -> Bool {
        func isStillWanted() -> Bool {
            isWanted() && preferences.isOn(notification.kind) && preferences.discreet == discreet
        }
        guard isStillWanted() else { return false }
        let request = request(for: notification, fireDate: fireDate)
        guard await center.add(request) else { return false }
        if isStillWanted() { return true }
        center.removePending(identifiers: [request.identifier])
        center.removeDelivered(identifiers: [request.identifier])
        if notification.kind == .fiveHourResetSoon {
            receipts = forgettingUndeliveredReminder(in: receipts, now: now())
        }
        return false
    }

    /// A reminder removed before it was due announced nothing, so a later reading may plan it again.
    private func forgettingUndeliveredReminder(
        in receipts: CodexQuotaNotificationReceipts, now: Date
    ) -> CodexQuotaNotificationReceipts {
        CodexQuotaNotificationPlanner.resetReminderWasDue(receipts: receipts, now: now)
            ? receipts : receipts.removing(.fiveHourResetSoon)
    }

    /// The discreet preference changed. Delivered notices keep the detail they were sent with, so
    /// switching to discreet removes them; pending reminders are re-planned in the new wording.
    func discreetPreferenceChanged(
        discreet: Bool,
        snapshot: CodexSnapshot,
        insights: CodexUsageInsights?,
        now: @autoclosure () -> Date,
        isCurrent: () -> Bool = { true }
    ) async {
        guard isEnabled else { return }
        if discreet { removeNoticesWithFigures(now: now()) }
        await update(snapshot: snapshot, insights: insights, now: now(), isCurrent: isCurrent)
    }

    func removeNoticesWithFigures(now: Date) {
        guard isEnabled else { return }
        center.removeDelivered(identifiers: CodexiOSQuotaNotificationIdentifier.all)
        // A reminder already pending was worded with figures; forget it so it is re-planned discreetly.
        // One that was due has announced its reset, so its receipt stays and it is not sent again.
        cancelResetReminder(now: now)
    }

    /// Removes the pending reset reminder: the person turned it off, or its wording has changed.
    func cancelResetReminder(now: Date) {
        center.removePending(identifiers: [CodexiOSQuotaNotificationIdentifier.identifier(for: .fiveHourResetSoon)])
        receipts = forgettingUndeliveredReminder(in: receipts, now: now)
    }

    /// Removes every pending and delivered Codexex quota notification and
    /// forgets what was announced.
    func clear() {
        updates.invalidate()
        center.removePending(identifiers: CodexiOSQuotaNotificationIdentifier.all)
        center.removeDelivered(identifiers: CodexiOSQuotaNotificationIdentifier.all)
        defaults.removeObject(forKey: CodexiOSSettingsKeys.quotaNotificationFingerprints)
    }

    private func request(for notification: CodexQuotaNotification, fireDate: Date?) -> CodexiOSNotificationRequest {
        CodexiOSNotificationRequest(
            identifier: CodexiOSQuotaNotificationIdentifier.identifier(for: notification.kind),
            title: notification.title,
            body: notification.body,
            fireDate: fireDate
        )
    }
}
