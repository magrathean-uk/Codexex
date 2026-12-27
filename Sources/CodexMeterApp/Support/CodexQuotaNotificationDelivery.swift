#if os(macOS)
import CodexMeterCore
import Foundation
import UserNotifications

struct CodexQuotaNotificationDeliveryResult: Sendable, Equatable {
    let notification: CodexQuotaNotification
    let delivered: Bool
}

protocol CodexQuotaNotificationDelivering: Sendable {
    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult]
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState
    /// Takes back one notice that was handed over but is no longer wanted.
    func remove(_ notification: CodexQuotaNotification)
    /// Notices describe one account, so they leave Notification Centre with it.
    func removeAllDelivered()
    /// Removes the notices of windows that are over, so none is left beside the one of the next window.
    func removeOutdated(snapshot: CodexSnapshot, receipts: CodexQuotaNotificationReceipts, now: Date) async
    /// Removes delivered notices and anything still pending, whatever the settings recorded about them.
    func removeAll()
}

extension CodexQuotaNotificationDelivering {
    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        .authorized
    }

    func remove(_ notification: CodexQuotaNotification) {}
    func removeAllDelivered() {}
    func removeOutdated(snapshot: CodexSnapshot, receipts: CodexQuotaNotificationReceipts, now: Date) async {}
    func removeAll() { removeAllDelivered() }
}

final class CodexUserNotificationDelivery: CodexQuotaNotificationDelivering, @unchecked Sendable {
    private let centerProvider: @Sendable () -> UNUserNotificationCenter

    init(centerProvider: @escaping @Sendable () -> UNUserNotificationCenter = { .current() }) {
        self.centerProvider = centerProvider
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        let center = centerProvider()
        guard notifications.isEmpty == false,
              await canDeliver(center: center) else {
            return notifications.map {
                CodexQuotaNotificationDeliveryResult(notification: $0, delivered: false)
            }
        }

        var results: [CodexQuotaNotificationDeliveryResult] = []
        for notification in notifications {
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: notification.id,
                content: content,
                trigger: nil
            )
            let delivered = await add(request, center: center)
            results.append(CodexQuotaNotificationDeliveryResult(notification: notification, delivered: delivered))
        }
        return results
    }

    func authorizationState(requestIfNeeded: Bool) async -> CodexNotificationAuthorizationState {
        let center = centerProvider()
        switch await authorizationStatus(center: center) {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .notDetermined:
            guard requestIfNeeded else { return .notDetermined }
            return await requestAuthorization(center: center) ? .authorized : .denied
        case .denied:
            return .denied
        @unknown default:
            return .unknown
        }
    }

    func remove(_ notification: CodexQuotaNotification) {
        let center = centerProvider()
        center.removePendingNotificationRequests(withIdentifiers: [notification.id])
        center.removeDeliveredNotifications(withIdentifiers: [notification.id])
    }

    func removeAllDelivered() {
        centerProvider().removeAllDeliveredNotifications()
    }

    func removeOutdated(snapshot: CodexSnapshot, receipts: CodexQuotaNotificationReceipts, now: Date) async {
        let center = centerProvider()
        let outdated = await deliveredIdentifiers(center: center).filter { identifier in
            // A notice is named by its fingerprint. The reminder that was handed over ahead of time has one fixed
            // name, so its receipt says which window it describes. Without one the reminder was switched off.
            let fingerprint = identifier.hasSuffix(".\(CodexQuotaNotificationKind.fiveHourResetSoon.rawValue)")
                ? receipts.deliveredFingerprints[.fiveHourResetSoon] : identifier
            return fingerprint.map {
                CodexQuotaNotificationPlanner.isOutdated(fingerprint: $0, snapshot: snapshot, now: now)
            } ?? true
        }
        guard outdated.isEmpty == false else { return }
        center.removeDeliveredNotifications(withIdentifiers: outdated)
    }

    func removeAll() {
        let center = centerProvider()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// Never asks: an unanswered prompt would hold the refresh that waits for this delivery.
    private func canDeliver(center: UNUserNotificationCenter) async -> Bool {
        await authorizationState(requestIfNeeded: false) == .authorized
    }

    private func deliveredIdentifiers(center: UNUserNotificationCenter) async -> [String] {
        await withCheckedContinuation { continuation in
            center.getDeliveredNotifications { notifications in
                continuation.resume(returning: notifications.map(\.request.identifier))
            }
        }
    }

    private func authorizationStatus(center: UNUserNotificationCenter) async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private func requestAuthorization(center: UNUserNotificationCenter) async -> Bool {
        await withCheckedContinuation { continuation in
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    private func add(_ request: UNNotificationRequest, center: UNUserNotificationCenter) async -> Bool {
        await withCheckedContinuation { continuation in
            center.add(request) { error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}
#endif
