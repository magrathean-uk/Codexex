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
        }, loadConsent: { false }, persistConsent: { _ in }, loadDeletionPending: { false }, persistDeletionPending: { _ in })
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

    @Test func savedAPIKeyNeverReachesThePrivateBillingEndpoint() async {
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            #expect(request.url?.path == "/v1/models")
            return modelsResponse(request)
        }, load: { .init(key: "sk-test-fixture", kind: .regular) }, persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.isValidated && monitor.error == nil)
        #expect(monitor.balance == nil && monitor.balanceError?.contains("billing sign-in") == true)
    }

    @Test func billingSignInAsksOnlyBeforeReplacingAnotherKindOfKey() {
        func impact(saved: OpenAIAPIKeyKind?) -> String? {
            OpenAIMonitorModel(load: { saved.map { .init(key: "test-fixture", kind: $0) } }, persist: { _ in }, delete: {},
                               loadConsent: { true }, persistConsent: { _ in }).billingSignInImpact
        }
        #expect(impact(saved: .admin)?.contains("Organization Admin key") == true)
        #expect(impact(saved: .regular)?.contains("Standard API key") == true)
        #expect(impact(saved: .billingSession) == nil)
        #expect(impact(saved: nil) == nil)
    }

    @Test func failedCheckKeepsTheLastBalanceUntilTheSessionIsRejected() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let offline = RefreshFailFlag(), rejected = RefreshFailFlag()
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            if offline.value { throw OpenAIAPIError.unavailable }
            return (Data(#"{"total_available":2.37}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: rejected.value ? 401 : 200, httpVersion: nil, headerFields: nil)!)
        }, load: { .init(key: "sess-test-fixture", kind: .billingSession) }, persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        offline.value = true
        now.addTimeInterval(300)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance?.remainingUSD == Decimal(string: "2.37"))
        #expect(monitor.connectionStatus.phase == .retained)
        offline.value = false
        rejected.value = true
        now.addTimeInterval(300)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance == nil)
        #expect(monitor.error == OpenAIAPIError.unauthorized.localizedDescription)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingTheWaitStopsTheRequest() async {
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { _ in
            try await Task.sleep(for: .seconds(3_600))
            throw OpenAIAPIError.unavailable
        }, load: { .init(key: "sk-test-fixture", kind: .regular) }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        monitor.refresh()
        let wait = Task { await monitor.waitForPendingRequest() }
        wait.cancel()
        await wait.value
        #expect(!monitor.isRefreshing)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingTheWaitEndsABillingSignInThatIsBeingVerified() async {
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { _ in
            try await Task.sleep(for: .seconds(3_600))
            throw OpenAIAPIError.unavailable
        }, load: { nil }, persist: { _ in Issue.record("A cancelled billing session was saved") }, delete: {}, loadConsent: { true }, persistConsent: { _ in })
        monitor.saveKey("sess-test-fixture", kind: .billingSession)
        #expect(monitor.billingSignIn == .validating)
        // A background refresh joins the running check instead of starting its own.
        monitor.refresh()
        let wait = Task { await monitor.waitForPendingRequest() }
        wait.cancel()
        await wait.value
        #expect(!monitor.isRefreshing && !monitor.hasKey)
        #expect(monitor.billingSignIn == .cancelled)
    }

    @Test func disconnectDuringAReplacementEndsItsVerifyingState() async {
        let gate = OpenAIMonitorTestGate()
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            _ = await gate.responseData()
            return modelsResponse(request)
        }, load: { .init(key: "sk-test-fixture", kind: .regular) }, persist: { _ in Issue.record("A cancelled replacement was saved") }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-replacement", kind: .regular)
        await gate.waitForRequest()
        #expect(monitor.pendingReplacementKind == .regular)
        monitor.disconnect()
        #expect(monitor.pendingReplacementKind == nil)
        await gate.complete()
        await monitor.waitForPendingRequest()
    }

    @Test func leavingSampleDataChecksAgainAtOnce() async {
        let counter = OpenAIMonitorRequestCounter()
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            await counter.increment()
            return modelsResponse(request)
        }, load: { .init(key: "sk-test-fixture", kind: .regular) }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        monitor.setPreview(true)
        monitor.setPreview(false)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(await counter.count == 2)
        #expect(monitor.isValidated)
    }

    @Test func failedKeyRemovalIsFinishedAtTheNextLaunch() async {
        var pending = false
        var failDeletion = true
        var saved: OpenAIAPICredential? = OpenAIAPICredential(key: "sk-test-fixture", kind: .regular)
        func launch() -> OpenAIMonitorModel {
            OpenAIMonitorModel(client: OpenAIAPIClient { _ in
                Issue.record("A disconnected key reached the network")
                throw OpenAIAPIError.unavailable
            }, load: { saved }, persist: { _ in }, delete: {
                if failDeletion { throw OpenAIAPICredentialStore.CredentialError.unavailable }
                saved = nil
            }, loadConsent: { false }, persistConsent: { _ in }, loadDeletionPending: { pending }, persistDeletionPending: { pending = $0 })
        }
        launch().disconnect()
        let locked = launch()
        locked.refresh()
        await locked.waitForPendingRequest()
        #expect(!locked.hasKey && locked.deletionPending)
        failDeletion = false
        let unlocked = launch()
        #expect(!unlocked.hasKey && !unlocked.deletionPending)
        #expect(saved == nil && !pending)
    }

    @Test func newKeySurvivesTheNextLaunchAfterAFailedRemoval() async {
        var pending = true
        var saved: OpenAIAPICredential?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in modelsResponse(request) },
            load: { saved }, persist: { saved = $0 }, delete: { throw OpenAIAPICredentialStore.CredentialError.unavailable },
            loadConsent: { false }, persistConsent: { _ in }, loadDeletionPending: { pending }, persistDeletionPending: { pending = $0 })
        #expect(monitor.deletionPending)
        monitor.saveKey("sk-test-fixture", kind: .regular)
        await monitor.waitForPendingRequest()
        #expect(saved != nil && !pending && !monitor.deletionPending)
    }
}

private func modelsResponse(_ request: URLRequest) -> (Data, HTTPURLResponse) {
    (Data(#"{"data":[]}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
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
        // A failed replacement keeps the saved connection and says so without marking it as failed; Continue is not offered.
        fail.value = true
        monitor.saveKey("sk-test-replacement", kind: .admin)
        #expect(monitor.pendingReplacementKind == .admin)
        await monitor.waitForPendingRequest()
        #expect(monitor.keyKind == .regular && saved?.kind == .regular)
        #expect(monitor.replacementError?.contains("Standard API key saved earlier is still connected") == true)
        #expect(monitor.error == nil && monitor.connectionStatus.phase == .connected)
        #expect(!monitor.canContinue && monitor.pendingReplacementKind == nil)
    }

    @Test func automaticCheckInsideGuardGivesNoNoticeAndAClockSetBackDoesNotBlock() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in modelsResponse(request) },
            load: { .init(key: "sk-test-fixture", kind: .regular) }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        monitor.refresh(automatic: true)
        #expect(!monitor.isRefreshing && monitor.refreshNotice == nil)
        now.addTimeInterval(-7_200)
        monitor.refresh()
        #expect(monitor.isRefreshing)
        await monitor.waitForPendingRequest()
        #expect(monitor.validatedAt == now)
    }

    @Test func callerIsToldOnlyAboutAKeyThatWasStored() async {
        let fail = RefreshFailFlag(), stored = RefreshFailFlag()
        fail.value = true
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            if fail.value { throw OpenAIAPIError.unavailable }
            return modelsResponse(request)
        }, load: { nil }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        monitor.saveKey("sk-test-fixture", kind: .regular) { stored.value = true }
        await monitor.waitForPendingRequest()
        #expect(!stored.value)
        fail.value = false
        monitor.saveKey("sk-test-fixture", kind: .regular) { stored.value = true }
        await monitor.waitForPendingRequest()
        #expect(stored.value)
    }
}

final class RefreshFailFlag: @unchecked Sendable { nonisolated(unsafe) var value = false }
