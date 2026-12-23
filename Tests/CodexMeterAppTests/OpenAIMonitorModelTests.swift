import Foundation
import Testing
@testable import CodexMeterApp
import CodexMeterCore

@MainActor
struct OpenAIMonitorModelTests {
    @Test func previewCannotSaveRefreshOrDisconnectCredentials() {
        let client = OpenAIAPIClient { _ in
            Issue.record("Preview made an API request")
            throw OpenAIAPIError.unavailable
        }
        let monitor = OpenAIMonitorModel(client: client, store: OpenAIAPICredentialStore(service: "preview-test-unused"), preview: true, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .admin)
        monitor.refresh()
        monitor.disconnect()
        monitor.setUnofficialBalanceEnabled(true)
        #expect(!monitor.hasKey)
        #expect(!monitor.isValidated)
        #expect(!monitor.isRefreshing)
        #expect(monitor.report == nil)
        #expect(monitor.error == nil)
        #expect(!monitor.unofficialBalanceEnabled)
    }
}

@MainActor
struct OpenAIMonitorLifecycleTests {
    @Test func savedCredentialBecomesUsableAfterUnlock() async {
        var locked = true
        let credential = OpenAIAPICredential(key: "sk-test-fixture", kind: .regular)
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/models")
            return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: {
            if locked { throw OpenAIAPICredentialStore.CredentialError.unavailable }
            return credential
        }, persist: { _ in Issue.record("Unlock retry rewrote the credential") }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        #expect(!monitor.hasKey)
        monitor.refresh()
        #expect(!monitor.isValidated)
        locked = false
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.hasKey && monitor.isValidated)
        #expect(monitor.balance == nil)
    }

    @Test func standardKeyIsPersistedOnlyAfterSuccessfulReadOnlyValidation() async {
        let gate = OpenAIMonitorTestGate()
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/models")
            let data = await gate.responseData()
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .regular)
        await gate.waitForRequest()
        #expect(saved == nil)
        #expect(!monitor.hasKey)
        await gate.complete()
        await monitor.waitForPendingRequest()
        #expect(saved?.key == "sk-test-fixture")
        #expect(saved?.kind == .regular)
        #expect(monitor.hasKey)
        #expect(monitor.isValidated)
    }

    @Test func standardKeyUsesOnlyDocumentedModelsAndDoesNotInventBalance() async {
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/models")
            return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .regular)
        await monitor.waitForPendingRequest()
        #expect(monitor.hasKey && monitor.isValidated)
        #expect(monitor.balance == nil)
        #expect(monitor.balanceError?.contains("documented public APIs") == true)
        #expect(monitor.error == nil)
    }

    @Test func storedBillingSessionIsNeverSentAndCanBeDisconnected() async {
        var saved: OpenAIAPICredential? = OpenAIAPICredential(key: "sess-test-fixture", kind: .billingSession, organizationID: "org-selected")
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { _ in
            Issue.record("An obsolete billing session reached the network")
            throw OpenAIAPIError.unavailable
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(saved?.kind == .billingSession)
        #expect(monitor.balance == nil)
        #expect(monitor.report == nil)
        #expect(!monitor.isValidated)
        #expect(monitor.error?.contains("is disabled") == true)
        monitor.setPreview(true)
        monitor.setPreview(false)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(!monitor.isValidated)
        monitor.disconnect()
        #expect(monitor.balance == nil && saved == nil)
    }

    @Test func newBillingSessionIsRejectedBeforeNetworkingOrPersistence() async {
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { _ in
            Issue.record("A new billing session reached the network")
            throw OpenAIAPIError.unavailable
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sess-test-fixture", kind: .billingSession)
        await monitor.waitForPendingRequest()
        #expect(saved == nil && monitor.balance == nil)
        #expect(!monitor.hasKey && !monitor.isValidated)
    }

    @Test func deniedAdminCapabilityDoesNotPersistCredential() async {
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/organization/usage/completions")
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .admin)
        await monitor.waitForPendingRequest()
        #expect(saved == nil)
        #expect(!monitor.hasKey)
        #expect(!monitor.isValidated)
        #expect(monitor.error == OpenAIAPIError.permissionDenied.localizedDescription)
    }

    @Test func enteringPreviewWhileValidationWaitsPreventsPersistence() async {
        let gate = OpenAIMonitorTestGate()
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            let data = await gate.responseData()
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .regular)
        await gate.waitForRequest()
        monitor.setPreview(true)
        await gate.complete()
        await monitor.waitForPendingRequest()
        #expect(saved == nil)
        #expect(!monitor.hasKey)
        #expect(!monitor.isValidated)
    }

    @Test func disconnectWhileValidationWaitsPreventsPersistence() async {
        let gate = OpenAIMonitorTestGate()
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            let data = await gate.responseData()
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .regular)
        await gate.waitForRequest()
        monitor.disconnect()
        await gate.complete()
        await monitor.waitForPendingRequest()
        #expect(saved == nil)
        #expect(!monitor.hasKey)
        #expect(!monitor.isValidated)
    }

    @Test func failedKeyDeletionStopsMonitoringAndCanBeRetried() async {
        let counter = OpenAIMonitorRequestCounter()
        var failDeletion = true
        var saved: OpenAIAPICredential? = OpenAIAPICredential(key: "sk-test-fixture", kind: .regular)
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            await counter.increment()
            return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: {
            if failDeletion { throw OpenAIAPICredentialStore.CredentialError.unavailable }
            saved = nil
        }, loadConsent: { false }, persistConsent: { _ in })
        monitor.disconnect()
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(!monitor.hasKey)
        #expect(monitor.deletionPending)
        #expect(await counter.count == 0)
        failDeletion = false
        monitor.disconnect()
        #expect(!monitor.deletionPending)
        #expect(saved == nil)
    }

    @Test func cooldownPreventsRepeatedRefreshAfterSavingValidatedKey() async {
        let counter = OpenAIMonitorRequestCounter()
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            await counter.increment()
            return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .regular)
        await monitor.waitForPendingRequest()
        monitor.refresh()
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(await counter.count == 1)
    }

    @Test func explicitConsentPersistsBeforeSessionBalanceAndCanBeRevoked() async {
        var consent = false
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/dashboard/billing/credit_grants")
            #expect(request.value(forHTTPHeaderField: "OpenAI-Organization") == "org-selected")
            return (Data(#"{"total_available":2.37}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { consent }, persistConsent: { consent = $0 })
        #expect(!monitor.unofficialBalanceEnabled)
        monitor.setUnofficialBalanceEnabled(true)
        #expect(consent && monitor.unofficialBalanceEnabled)
        monitor.saveKey("sess-test-fixture", kind: .billingSession, organizationID: "org-selected")
        await monitor.waitForPendingRequest()
        #expect(saved?.kind == .billingSession)
        #expect(monitor.balance?.remainingUSD == Decimal(string: "2.37"))
        monitor.setUnofficialBalanceEnabled(false)
        #expect(!consent && !monitor.unofficialBalanceEnabled)
        #expect(monitor.balance == nil && !monitor.isValidated)
        #expect(saved != nil) // Revocation does not delete an owner's credential.
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance == nil)
    }

    @Test func withdrawalWhileBalanceWaitsCannotPublishOrPersistItsResult() async {
        let gate = OpenAIMonitorTestGate()
        var consent = false
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/dashboard/billing/credit_grants")
            let data = await gate.responseData()
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { consent }, persistConsent: { consent = $0 })
        monitor.setUnofficialBalanceEnabled(true)
        monitor.saveKey("sess-test-fixture", kind: .billingSession)
        await gate.waitForRequest()
        monitor.setUnofficialBalanceEnabled(false)
        await gate.complete(data: Data(#"{"total_available":2.37}"#.utf8))
        await monitor.waitForPendingRequest()
        #expect(saved == nil && monitor.balance == nil)
        #expect(!monitor.hasKey && !monitor.unofficialBalanceEnabled)
    }

    @Test func withdrawalDuringPublicValidationPreventsLaterPrivateRequest() async {
        let gate = OpenAIMonitorTestGate()
        var consent = false
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/models")
            let data = await gate.responseData()
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { consent }, persistConsent: { consent = $0 })
        monitor.setUnofficialBalanceEnabled(true)
        monitor.saveKey("sk-test-fixture", kind: .regular)
        await gate.waitForRequest()
        monitor.setUnofficialBalanceEnabled(false)
        await gate.complete()
        await monitor.waitForPendingRequest()
        #expect(saved == nil && monitor.balance == nil)
        #expect(!monitor.unofficialBalanceEnabled)
    }

    @Test func failedConsentPersistenceCannotEnableAccess() async {
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { _ in
            Issue.record("Failed consent persistence allowed a request")
            throw OpenAIAPIError.unavailable
        }, load: { nil }, persist: { _ in Issue.record("A credential was persisted") }, delete: {}, loadConsent: { false }, persistConsent: { _ in throw OpenAIAPIError.unavailable })
        monitor.setUnofficialBalanceEnabled(true)
        monitor.saveKey("sess-test-fixture", kind: .billingSession)
        await monitor.waitForPendingRequest()
        #expect(!monitor.unofficialBalanceEnabled && !monitor.hasKey)
    }

    @Test func failedRevocationWriteStillBlocksAccessAfterPreviewExit() async {
        let saved = OpenAIAPICredential(key: "sess-test-fixture", kind: .billingSession)
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { _ in
            Issue.record("Revocation failure re-enabled network access")
            throw OpenAIAPIError.unavailable
        }, load: { saved }, persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in throw OpenAIAPIError.unavailable })
        monitor.setUnofficialBalanceEnabled(false)
        monitor.setPreview(true)
        monitor.setPreview(false)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(!monitor.unofficialBalanceEnabled)
        #expect(monitor.balance == nil && !monitor.isValidated)
    }
}

private actor OpenAIMonitorRequestCounter {
    var count = 0
    func increment() { count += 1 }
}

private actor OpenAIMonitorTestGate {
    private var continuation: CheckedContinuation<Data, Never>?
    func responseData() async -> Data {
        await withCheckedContinuation { continuation = $0 }
    }
    func waitForRequest() async {
        while continuation == nil { await Task.yield() }
    }
    func complete(data: Data = Data(#"{"data":[]}"#.utf8)) {
        continuation?.resume(returning: data)
        continuation = nil
    }
}

@MainActor
struct OpenAIMonitorRefreshGuardTests {
    @Test func refreshInsideGuardGivesNextCheckTimeAndFailedReplacementNamesRetainedConnection() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let fail = RefreshFailFlag()
        var saved: OpenAIAPICredential? = OpenAIAPICredential(key: "sk-test-fixture", kind: .regular)
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            if fail.value { return (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!) }
            return (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: { saved }, persist: { saved = $0 }, delete: { saved = nil }, loadConsent: { false }, persistConsent: { _ in }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.canContinue)
        #expect(monitor.connectionStatus.capabilities == [.standardAccess, .balanceOff])
        now.addTimeInterval(10)
        monitor.refresh()
        #expect(monitor.nextCheckAt == Date(timeIntervalSince1970: 1_800_000_060))
        #expect(monitor.refreshNotice?.contains("Next check") == true)
        // A failed replacement keeps the saved connection and says so; Continue is not offered.
        fail.value = true
        monitor.saveKey("sk-test-replacement", kind: .admin)
        #expect(monitor.pendingReplacementKind == .admin)
        await monitor.waitForPendingRequest()
        #expect(monitor.keyKind == .regular && saved?.kind == .regular)
        #expect(monitor.error?.contains("Standard API key saved earlier is still connected") == true)
        #expect(!monitor.canContinue && monitor.pendingReplacementKind == nil)
    }
}

final class RefreshFailFlag: @unchecked Sendable { nonisolated(unsafe) var value = false }

/// The HTTP status the synthetic transport answers with; nil means the network is down.
private final class SyntheticStatus: @unchecked Sendable { nonisolated(unsafe) var code: Int? = 200 }

@MainActor
struct OpenAIMonitorBalanceRetentionTests {
    @Test func networkFailureKeepsLastBalanceAndRefusedSignInClearsIt() async {
        let checkedAt = Date(timeIntervalSince1970: 1_800_000_000)
        var now = checkedAt
        let status = SyntheticStatus()
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            guard let code = status.code else { throw URLError(.notConnectedToInternet) }
            return (Data(#"{"total_available":2.37}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }, load: { OpenAIAPICredential(key: "sess-test-fixture", kind: .billingSession) }, persist: { _ in }, delete: {},
           loadConsent: { true }, persistConsent: { _ in }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance?.remainingUSD == Decimal(string: "2.37"))

        for code in [nil, 429, 503] as [Int?] {
            status.code = code
            now.addTimeInterval(120)
            monitor.refresh()
            await monitor.waitForPendingRequest()
            // The old figure stays, dated by its own check, and the failure is still reported.
            #expect(monitor.balance?.remainingUSD == Decimal(string: "2.37"))
            #expect(monitor.balance?.fetchedAt == checkedAt)
            #expect(monitor.error != nil && !monitor.isValidated)
            #expect(monitor.connectionStatus.phase == .retained)
        }

        status.code = 401
        now.addTimeInterval(120)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance == nil)
        #expect(monitor.error == OpenAIAPIError.unauthorized.localizedDescription)
    }

    @Test func failedBalanceReadBehindAWorkingKeyKeepsLastBalanceUntilAccessIsRefused() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let status = SyntheticStatus()
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            let isBalance = request.url?.path == "/v1/dashboard/billing/credit_grants"
            let body = isBalance ? #"{"total_available":2.37}"# : #"{"data":[]}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: isBalance ? status.code ?? 503 : 200, httpVersion: nil, headerFields: nil)!)
        }, load: { OpenAIAPICredential(key: "sk-test-fixture", kind: .regular) }, persist: { _ in }, delete: {},
           loadConsent: { true }, persistConsent: { _ in }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance?.remainingUSD == Decimal(string: "2.37"))

        status.code = 503
        now.addTimeInterval(120)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.isValidated && monitor.balanceError != nil)
        #expect(monitor.balance?.remainingUSD == Decimal(string: "2.37"))

        status.code = 403
        now.addTimeInterval(120)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.isValidated && monitor.balanceError != nil)
        #expect(monitor.balance == nil)
    }
}

@MainActor
struct ResetReminderSchedulingTests {
    private let reset = SyntheticSnapshots.now.addingTimeInterval(3 * 3600)

    @Test func reminderIsScheduledAheadAndNotRepeatedInsideTheLastMinutes() async throws {
        let (model, service, delivery, settings) = try makeModel()
        await model.refreshNow(manual: true)

        // A single check hours before the reset is enough.
        let pending = try #require(delivery.pending)
        #expect(pending.fireDate == reset.addingTimeInterval(-15 * 60))
        #expect(!pending.notification.body.contains("%"))
        #expect(delivery.delivered.isEmpty)
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == pending.notification.fingerprint)

        // A check inside the last 15 minutes neither repeats the reminder nor removes it.
        await service.set(snapshot(at: reset.addingTimeInterval(-10 * 60)))
        await model.refreshNow(manual: true)
        #expect(delivery.delivered.isEmpty)
        #expect(delivery.pending == pending)
    }

    @Test func signingOutRemovesThePendingReminder() async throws {
        let (model, _, delivery, settings) = try makeModel()
        await model.refreshNow(manual: true)
        #expect(delivery.pending != nil)

        model.signOut()
        await waitUntil { !model.isSigningOut }
        #expect(delivery.pending == nil)
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == nil)
    }

    @Test func turningNotificationsOffRemovesTheReminderAndOnSchedulesItWithoutACheck() async throws {
        let (model, _, delivery, _) = try makeModel()
        await model.refreshNow(manual: true)
        model.setQuotaNotificationsEnabled(false)
        #expect(delivery.pending == nil)

        model.setQuotaNotificationsEnabled(true)
        await waitUntil { delivery.pending != nil }
        #expect(delivery.pending?.fireDate == reset.addingTimeInterval(-15 * 60))
    }

    @Test func usageBelowTheThresholdRemovesAnObsoleteReminder() async throws {
        let (model, service, delivery, _) = try makeModel()
        await model.refreshNow(manual: true)
        #expect(delivery.pending != nil)

        await service.set(SyntheticSnapshots.snapshot(fiveHourUsed: 5, fiveHourReset: reset.addingTimeInterval(5 * 3600)))
        await model.refreshNow(manual: true)
        #expect(delivery.pending == nil)
        #expect(delivery.delivered.isEmpty)
    }

    @Test func rejectedReplacementRemovesOnlyAReminderForAMovedReset() async throws {
        let (model, service, delivery, settings) = try makeModel()
        await model.refreshNow(manual: true)
        let first = try #require(delivery.pending)

        // The same reset: the earlier request is still right, so a rejected repeat leaves it.
        delivery.acceptsRequests = false
        await model.refreshNow(manual: true)
        #expect(delivery.pending == first)
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == first.notification.fingerprint)

        // The reset moved: the earlier request would fire at the wrong time.
        let movedReset = reset.addingTimeInterval(3600)
        await service.set(SyntheticSnapshots.snapshot(fiveHourUsed: 80, fiveHourReset: movedReset))
        await model.refreshNow(manual: true)
        #expect(delivery.pending == nil)
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == nil)

        delivery.acceptsRequests = true
        await model.refreshNow(manual: true)
        #expect(delivery.pending?.fireDate == movedReset.addingTimeInterval(-15 * 60))
    }

    @Test func optingOutAfterAQuitDuringTheRequestRemovesTheReminder() async throws {
        let (model, _, delivery, settings) = try makeModel()
        delivery.holdsNextAnswer = true
        let interrupted = Task { await model.refreshNow(manual: true) }
        await waitUntil { delivery.isHoldingAnswer }
        #expect(delivery.pending != nil)

        // The system has the request but the app never heard back; a relaunch has only the settings.
        let (relaunched, _, _, _) = try makeModel(settings: settings, delivery: delivery)
        relaunched.setQuotaNotificationsEnabled(false)
        #expect(delivery.pending == nil)
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == nil)

        delivery.releaseHeldAnswer()
        await interrupted.value
    }

    @Test func callLeftFromBeforeSignOutKeepsTheNewSessionsReminder() async throws {
        let (model, service, delivery, settings) = try makeModel()
        await model.refreshNow(manual: true)
        delivery.holdsNextAnswer = true
        model.setQuotaNotificationsEnabled(true)
        await waitUntil { delivery.isHoldingAnswer }
        #expect(delivery.isHoldingAnswer)

        model.signOut()
        await waitUntil { !model.isSigningOut }
        #expect(delivery.pending == nil)

        let newReset = reset.addingTimeInterval(3600)
        await service.set(SyntheticSnapshots.snapshot(fiveHourUsed: 80, fiveHourReset: newReset))
        let newSession = Task { await model.refreshNow(manual: true) }
        await waitUntil { model.snapshot != nil }
        #expect(model.snapshot != nil)

        // The old call hears back only now, and gets time to finish before the result is read.
        delivery.releaseHeldAnswer()
        await newSession.value
        try await Task.sleep(for: .milliseconds(50))
        let pending = try #require(delivery.pending)
        #expect(pending.fireDate == newReset.addingTimeInterval(-15 * 60))
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == pending.notification.fingerprint)
    }

    /// Passing the settings and delivery of an earlier model stands in for a relaunch.
    private func makeModel(
        settings existingSettings: CodexAppSettingsStore? = nil,
        delivery existingDelivery: ReminderSchedulingDelivery? = nil
    ) throws -> (CodexMenuBarModel, ReminderSnapshotService, ReminderSchedulingDelivery, CodexAppSettingsStore) {
        let suite = "ResetReminderTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = existingSettings ?? CodexAppSettingsStore(defaults: defaults)
        settings.setQuotaNotificationsEnabled(true)
        let service = ReminderSnapshotService(snapshot: snapshot(at: SyntheticSnapshots.now))
        let delivery = existingDelivery ?? ReminderSchedulingDelivery()
        let history = FileManager.default.temporaryDirectory.appendingPathComponent("reminder-history-\(UUID().uuidString).json")
        let model = CodexMenuBarModel(
            service: service,
            localUsageProvider: ReminderLocalUsageProvider(),
            settingsStore: settings,
            historyRepository: CodexHistoryRepository(store: CodexUsageHistoryStore(fileURL: history)),
            notificationDelivery: delivery,
            clock: CodexMenuBarClock(now: { SyntheticSnapshots.now }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }),
            openURL: { _ in true })
        return (model, service, delivery, settings)
    }

    private func snapshot(at date: Date) -> CodexSnapshot {
        let base = SyntheticSnapshots.snapshot(fiveHourUsed: 80, fiveHourReset: reset)
        return CodexSnapshot(capturedAt: date, executablePath: base.executablePath, account: base.account, limits: base.limits)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

@MainActor
private final class ReminderSchedulingDelivery: CodexQuotaNotificationDelivering, CodexQuotaResetReminderScheduling {
    private(set) var delivered: [CodexQuotaNotification] = []
    private(set) var pending: CodexQuotaScheduledNotification?
    /// False rejects a request and, like the system, leaves any earlier one in place.
    var acceptsRequests = true
    /// Accepts the next request but withholds the answer until `releaseHeldAnswer()`.
    var holdsNextAnswer = false
    private var heldAnswer: CheckedContinuation<Void, Never>?
    var isHoldingAnswer: Bool { heldAnswer != nil }

    func releaseHeldAnswer() {
        heldAnswer?.resume()
        heldAnswer = nil
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        delivered += notifications
        return notifications.map { CodexQuotaNotificationDeliveryResult(notification: $0, delivered: true) }
    }
    func scheduleResetReminder(_ reminder: CodexQuotaScheduledNotification) async -> Bool {
        guard acceptsRequests else { return false }
        pending = reminder
        if holdsNextAnswer {
            holdsNextAnswer = false
            await withCheckedContinuation { heldAnswer = $0 }
        }
        return true
    }
    func cancelResetReminder() { pending = nil }
}

private struct ReminderLocalUsageProvider: CodexLocalUsageProviding {
    func fetchLocalUsageSummary() async -> CodexLocalUsageFetchResult { .unavailable("Synthetic.") }
}

private actor ReminderSnapshotService: CodexServiceClient {
    private var snapshot: CodexSnapshot
    init(snapshot: CodexSnapshot) { self.snapshot = snapshot }
    func set(_ snapshot: CodexSnapshot) { self.snapshot = snapshot }
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        CodexServiceSnapshotResponse(authMode: .chatGPT, snapshot: snapshot, errorMessage: nil)
    }
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart { throw SyntheticFailure() }
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult { throw SyntheticFailure() }
    func signOut() async throws {}
}
