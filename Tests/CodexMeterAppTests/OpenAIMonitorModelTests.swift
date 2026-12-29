import Foundation
import os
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
            if locked { throw OpenAIAPICredentialStore.CredentialError.locked }
            return credential
        }, persist: { _ in Issue.record("Unlock retry rewrote the credential") }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        #expect(!monitor.hasKey)
        monitor.refresh()
        #expect(!monitor.isValidated)
        #expect(monitor.keyIsLocked && monitor.lastTriedAt == nil)
        locked = false
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(!monitor.keyIsLocked && monitor.lastTriedAt != nil)
        #expect(monitor.hasKey && monitor.isValidated)
        #expect(monitor.balance == nil)
    }

    @Test func lockedKeyKeepsTheBalanceAndTheTimeOfTheLastTry() async {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var now = start
        var loadError: OpenAIAPICredentialStore.CredentialError?
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            (Data(#"{"total_available":2.37}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, load: {
            if let loadError { throw loadError }
            return .init(key: "sess-test-fixture", kind: .billingSession)
        }, persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.lastTriedAt == start)
        now.addTimeInterval(300)
        loadError = .locked
        monitor.refresh()
        #expect(monitor.keyIsLocked && monitor.canCheckBalance)
        #expect(monitor.balance?.fetchedAt == start && monitor.lastTriedAt == start)
        // Unlocking does not repair a damaged entry, so this counts as a try.
        loadError = .damaged
        monitor.refresh()
        #expect(!monitor.keyIsLocked && monitor.lastTriedAt == now)
    }

    @Test func failedOrDisabledCheckRecordsWhenTheSourceWasTried() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func makeMonitor(consent: Bool) -> OpenAIMonitorModel {
            OpenAIMonitorModel(client: OpenAIAPIClient { _ in throw OpenAIAPIError.unavailable },
                               load: { .init(key: "sess-test-fixture", kind: .billingSession) }, persist: { _ in }, delete: {},
                               loadConsent: { consent }, persistConsent: { _ in }, clock: { now })
        }
        for consent in [true, false] {
            let monitor = makeMonitor(consent: consent)
            #expect(monitor.lastTriedAt == nil)
            monitor.refresh()
            await monitor.waitForPendingRequest()
            #expect(monitor.error != nil && monitor.validatedAt == nil)
            #expect(monitor.lastTriedAt == now)
            #expect(monitor.canCheckBalance == consent)
        }
    }

    @Test func onlyABillingSessionCanCheckTheBalance() {
        func canCheck(_ kind: OpenAIAPIKeyKind?, consent: Bool = true) -> Bool {
            OpenAIMonitorModel(load: { kind.map { .init(key: "test-fixture", kind: $0) } }, persist: { _ in }, delete: {},
                               loadConsent: { consent }, persistConsent: { _ in }).canCheckBalance
        }
        #expect(canCheck(.billingSession))
        #expect(!canCheck(.billingSession, consent: false))
        #expect(!canCheck(.admin) && !canCheck(.regular) && !canCheck(nil))
    }

    @Test func standardKeyIsPersistedOnlyAfterSuccessfulReadOnlyValidation() async {
        let gate = OpenAIMonitorTestGate()
        defer { await gate.close() }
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
        defer { await gate.close() }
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
        defer { await gate.close() }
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
        defer { await gate.close() }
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
        defer { await gate.close() }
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
        // The menu bar asks to reconnect only after a refusal, not before the first check or without a network.
        #expect(!monitor.needsReconnect)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        offline.value = true
        now.addTimeInterval(300)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance?.remainingUSD == Decimal(string: "2.37"))
        #expect(monitor.connectionStatus.phase == .retained)
        #expect(!monitor.needsReconnect)
        offline.value = false
        rejected.value = true
        now.addTimeInterval(300)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.balance == nil)
        #expect(monitor.error == OpenAIAPIError.unauthorized.localizedDescription)
        #expect(monitor.needsReconnect)
        rejected.value = false
        now.addTimeInterval(300)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(!monitor.needsReconnect)
        monitor.setUnofficialBalanceEnabled(false)
        #expect(monitor.needsReconnect)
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
        // A check that was cut off says nothing, so the source stays due.
        #expect(monitor.lastTriedAt == nil)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingTheWaitEndsABillingSignInThatIsBeingVerified() async {
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { _ in
            try await Task.sleep(for: .seconds(3_600))
            throw OpenAIAPIError.unavailable
        }, load: { nil }, persist: { _ in Issue.record("A cancelled billing session was saved") }, delete: {}, loadConsent: { true }, persistConsent: { _ in })
        monitor.saveKey("sess-test-fixture", kind: .billingSession)
        #expect(monitor.billingSignIn == .validating)
        // A second check never starts beside the running one.
        #expect(monitor.refresh() == false)
        let wait = Task { await monitor.waitForPendingRequest() }
        wait.cancel()
        await wait.value
        #expect(!monitor.isRefreshing && !monitor.hasKey)
        #expect(monitor.billingSignIn == .cancelled)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingAWaitForSomebodyElsesRequestLeavesItRunning() async {
        let gate = OpenAIMonitorTestGate()
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { request in
            _ = await gate.responseData()
            return modelsResponse(request)
        }, load: { .init(key: "sk-test-fixture", kind: .regular) }, persist: { _ in }, delete: {}, loadConsent: { false }, persistConsent: { _ in })
        #expect(monitor.refresh())
        await gate.waitForRequest()
        let wait = Task { await monitor.waitForPendingRequest(ownsRequest: monitor.refresh()) }
        wait.cancel()
        await wait.value
        #expect(monitor.isRefreshing && monitor.lastTriedAt != nil)
        await gate.complete()
        await monitor.waitForPendingRequest()
        #expect(monitor.isValidated && !monitor.isRefreshing)
    }

    @Test func disconnectDuringAReplacementEndsItsVerifyingState() async {
        let gate = OpenAIMonitorTestGate()
        defer { await gate.close() }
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

/// Holds the one request of a test until the test answers it. A missing or second request is a failure of the test,
/// never a hang: `waitForRequest()` gives up, and from then on every request is answered at once with nothing.
private actor OpenAIMonitorTestGate {
    static let missing = "No request arrived in time."
    static let duplicate = "A second request arrived."
    private var held: CheckedContinuation<Data, Never>?
    private var hasRequest = false
    private var isClosed = false

    /// A cancelled request stays held as well, because a real answer can still arrive after the cancel.
    func responseData() async -> Data {
        guard isClosed == false else { return Data() }
        guard hasRequest == false else {
            Issue.record(Comment(rawValue: Self.duplicate))
            return Data()
        }
        hasRequest = true
        return await withCheckedContinuation { held = $0 }
    }

    /// False when no request came before the timeout or before the caller was cancelled.
    @discardableResult
    func waitForRequest(timeout: Duration = .seconds(10)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while hasRequest == false {
            guard Task.isCancelled == false, ContinuousClock.now < deadline else {
                close()
                if Task.isCancelled == false { Issue.record(Comment(rawValue: Self.missing)) }
                return false
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return true
    }

    func complete(data: Data = Data(#"{"data":[]}"#.utf8)) {
        held?.resume(returning: data)
        held = nil
    }

    /// Lets go of what is still held, so that nothing outlives the test.
    func close() {
        isClosed = true
        complete(data: Data())
    }
}

@Suite(.timeLimit(.minutes(1)))
struct OpenAIMonitorTestGateTests {
    private let gate = OpenAIMonitorTestGate()
    private let answer = Data("answer".utf8)

    @Test func aMissingRequestFailsTheTestAndALateOneIsNotHeld() async {
        await withKnownIssue {
            #expect(await gate.waitForRequest(timeout: .milliseconds(20)) == false)
        } matching: { $0.comments.contains(Comment(rawValue: OpenAIMonitorTestGate.missing)) }
        #expect(await gate.responseData().isEmpty)
    }

    @Test func oneRequestIsHeldUntilItsAnswer() async {
        let request = Task { await gate.responseData() }
        #expect(await gate.waitForRequest())
        await gate.complete(data: answer)
        #expect(await request.value == answer)
    }

    @Test func aSecondRequestFailsTheTestAndLeavesTheFirstOneHeld() async {
        let first = Task { await gate.responseData() }
        #expect(await gate.waitForRequest())
        await withKnownIssue {
            #expect(await gate.responseData().isEmpty)
        } matching: { $0.comments.contains(Comment(rawValue: OpenAIMonitorTestGate.duplicate)) }
        await gate.complete(data: answer)
        #expect(await first.value == answer)
    }

    @Test func aCancelledWaitEndsWithoutARequest() async {
        let wait = Task { await gate.waitForRequest(timeout: .seconds(3_600)) }
        wait.cancel()
        #expect(await wait.value == false)
        #expect(await gate.responseData().isEmpty)
    }

    @Test func aRequestCancelledAfterItsArrivalStillGetsItsAnswer() async {
        let request = Task { await gate.responseData() }
        #expect(await gate.waitForRequest())
        request.cancel()
        await gate.complete(data: answer)
        #expect(await request.value == answer)
    }

    @Test func closingTheGateEndsAHeldRequest() async {
        let request = Task { await gate.responseData() }
        #expect(await gate.waitForRequest())
        await gate.close()
        #expect(await request.value.isEmpty)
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

@MainActor
struct OpenAIMonitorSavedCredentialTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let billing = OpenAIAPICredential(key: "sess-test-fixture", kind: .billingSession, organizationID: "org-first")

    @Test func missingCredentialLeavesNothingOfItsConnection() async {
        var now = start
        var saved: OpenAIAPICredential? = billing
        let monitor = makeMonitor(load: { saved }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.canContinue && monitor.balance != nil)
        saved = nil
        now.addTimeInterval(61)
        monitor.refresh()
        #expect(!monitor.hasKey && !monitor.isValidated && !monitor.canContinue && !monitor.isRefreshing)
        #expect(monitor.balance == nil && monitor.balanceError == nil && monitor.report == nil && monitor.error == nil)
        #expect(monitor.validatedAt == nil && monitor.organizationID == nil)
        #expect(monitor.connectionStatus.phase == .notConnected)
        // Later automatic checks look for it again, but not before the chosen interval.
        #expect(monitor.credentialWentMissing && monitor.canCheckBalance && monitor.lastTriedAt == now)
        monitor.disconnect()
        #expect(!monitor.credentialWentMissing && !monitor.canCheckBalance)
    }

    @Test func lockedCredentialKeepsTheReadingAndARestoredOneIsCheckedAgain() async {
        var now = start
        var saved: OpenAIAPICredential? = billing
        var failure: OpenAIAPICredentialStore.CredentialError?
        let monitor = makeMonitor(load: { if let failure { throw failure }; return saved }, clock: { now })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        for expected in [OpenAIAPICredentialStore.CredentialError.locked, .unavailable] {
            failure = expected
            now.addTimeInterval(61)
            monitor.refresh()
            #expect(monitor.hasKey && monitor.balance?.fetchedAt == start && monitor.validatedAt == start)
            #expect(monitor.error == expected.localizedDescription && !monitor.canContinue)
        }
        failure = nil
        saved = nil
        monitor.refresh()
        #expect(!monitor.hasKey && monitor.balance == nil && monitor.error == nil)
        // A read that fails now does not know whether the credential came back.
        failure = .locked
        monitor.refresh()
        #expect(!monitor.hasKey && monitor.keyIsLocked)
        failure = nil
        saved = OpenAIAPICredential(key: "sk-test-other-account", kind: .regular)
        monitor.refresh(automatic: true)
        #expect(monitor.hasKey && !monitor.isValidated && monitor.balance == nil && monitor.organizationID == nil)
        await monitor.waitForPendingRequest()
        #expect(monitor.canContinue && monitor.keyKind == .regular && monitor.validatedAt == now)
        #expect(monitor.balance == nil)
    }

    @Test func credentialThatWasLockedAtLaunchAndIsGoneIsNoLongerCalledLocked() {
        var failure: OpenAIAPICredentialStore.CredentialError? = .locked
        let monitor = makeMonitor(load: { if let failure { throw failure }; return nil }, clock: { start })
        #expect(monitor.keyIsLocked)
        // The text follows the latest read, and a confirmed absence ends it.
        failure = .damaged
        monitor.refresh()
        #expect(monitor.error == OpenAIAPICredentialStore.CredentialError.damaged.localizedDescription)
        failure = nil
        monitor.refresh()
        #expect(monitor.error == nil && !monitor.hasKey && !monitor.keyIsLocked)
    }

    @Test func refusedFirstKeyStaysReportedWhenNoCredentialIsSaved() async {
        let monitor = makeMonitor(load: { nil }, clock: { start }, status: { _ in 401 })
        monitor.saveKey("sk-test-first", kind: .regular)
        await monitor.waitForPendingRequest()
        monitor.refresh(automatic: true)
        #expect(monitor.error == OpenAIAPIError.unauthorized.localizedDescription)
        #expect(!monitor.canContinue && monitor.replacementError == nil && !monitor.credentialWentMissing)
        // Leaving sample data finds nothing either, and nothing was ever saved, so no later check has to look.
        monitor.setPreview(true)
        monitor.setPreview(false)
        #expect(!monitor.credentialWentMissing)
    }

    @Test func explicitDisconnectNeverPicksACredentialUpAgain() async {
        let monitor = makeMonitor(load: { billing }, clock: { start })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        monitor.disconnect()
        monitor.refresh()
        #expect(!monitor.hasKey && !monitor.isRefreshing)
    }

    @Test func refusedReplacementStaysReportedThroughChecksOfTheSavedKey() async {
        var now = start
        let offline = RefreshFailFlag()
        let monitor = makeMonitor(load: { .init(key: "sk-test-saved", kind: .regular) }, clock: { now }) { request in
            if offline.value { throw OpenAIAPIError.unavailable }
            return request.value(forHTTPHeaderField: "Authorization")?.contains("sk-test-refused") == true ? 401 : 200
        }
        let refused = OpenAIAPIError.unauthorized.localizedDescription
        let retained = refused + " " + OpenAIReplacementImpact.retainedNotice(current: .regular)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        monitor.saveKey("sk-test-refused", kind: .regular) { Issue.record("A refused key was reported as saved") }
        await monitor.waitForPendingRequest()
        #expect(monitor.replacementError == retained)

        now.addTimeInterval(61)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.validatedAt == now && monitor.isValidated && monitor.error == nil)
        #expect(monitor.replacementError == retained && !monitor.canContinue)

        // The saved key fails too: both are reported, and it is no longer called connected.
        offline.value = true
        now.addTimeInterval(61)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.error == OpenAIAPIError.unavailable.localizedDescription)
        #expect(monitor.replacementError == refused)

        offline.value = false
        now.addTimeInterval(61)
        monitor.refresh()
        await monitor.waitForPendingRequest()
        #expect(monitor.replacementError == retained)
        monitor.dismissReplacementError()
        #expect(monitor.replacementError == nil && monitor.canContinue)
    }

    @Test(.timeLimit(.minutes(1))) func refusedReplacementOutlivesACancelledCheckAndAMissingCredential() async {
        var now = start
        var saved: OpenAIAPICredential? = .init(key: "sk-test-saved", kind: .regular)
        let monitor = makeMonitor(load: { saved }, clock: { now }) { request in
            if request.value(forHTTPHeaderField: "Authorization")?.contains("sk-test-refused") == true { return 401 }
            try await Task.sleep(for: .seconds(3_600))
            return 200
        }
        monitor.saveKey("sk-test-refused", kind: .regular)
        await monitor.waitForPendingRequest()
        monitor.refresh()
        let wait = Task { await monitor.waitForPendingRequest() }
        wait.cancel()
        await wait.value
        #expect(!monitor.isRefreshing && monitor.replacementError != nil)
        saved = nil
        now.addTimeInterval(61)
        monitor.refresh()
        #expect(!monitor.hasKey && monitor.error == nil)
        #expect(monitor.replacementError == OpenAIAPIError.unauthorized.localizedDescription)
        monitor.disconnect()
        #expect(monitor.replacementError == nil)
    }

    /// Billing requests answer with a balance, all others with an empty model list.
    private func makeMonitor(
        load: @escaping () throws -> OpenAIAPICredential?, clock: @escaping () -> Date,
        status: @escaping @Sendable (URLRequest) async throws -> Int = { _ in 200 }
    ) -> OpenAIMonitorModel {
        OpenAIMonitorModel(client: OpenAIAPIClient { request in
            let body = request.url?.path == "/v1/models" ? #"{"data":[]}"# : #"{"total_available":2.37}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: try await status(request), httpVersion: nil, headerFields: nil)!)
        }, load: load, persist: { _ in }, delete: {}, loadConsent: { true }, persistConsent: { _ in }, clock: clock)
    }
}

/// Holds each wait of the cooldown notice until the test wakes it. A cancelled wait ends at once.
@MainActor
private final class NoticeSleeper {
    private(set) var waits: [Duration] = []
    private var held: [Int: CheckedContinuation<Void, Never>] = [:]
    var pending: Int { held.count }

    func sleep(_ duration: Duration) async throws {
        let index = waits.count
        waits.append(duration)
        await withTaskCancellationHandler {
            await withCheckedContinuation {
                if Task.isCancelled { $0.resume() } else { held[index] = $0 }
            }
        } onCancel: {
            Task { @MainActor in self.held.removeValue(forKey: index)?.resume() }
        }
        try Task.checkCancellation()
    }
    func wakeAll() {
        let waiting = held.values
        held = [:]
        for continuation in waiting { continuation.resume() }
    }
}

@MainActor
struct OpenAIMonitorCooldownNoticeTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var deadline: Date { start.addingTimeInterval(60) }

    @Test func fivePressesShareOneTaskThatEndsTheNotice() async {
        var now = start
        let sleeper = NoticeSleeper()
        let monitor = await makeCheckedMonitor(sleeper: sleeper) { now }
        now.addTimeInterval(10)
        for _ in 0..<5 { monitor.refresh() }
        await settle()
        #expect(sleeper.waits == [.seconds(50)] && sleeper.pending == 1)
        #expect(monitor.nextCheckAt == deadline && monitor.refreshNotice != nil)
        now = deadline
        sleeper.wakeAll()
        await settle()
        #expect(monitor.nextCheckAt == nil && monitor.refreshNotice == nil)
        #expect(sleeper.waits.count == 1)
    }

    @Test func replacementDisconnectPreviewAndAPermittedCheckEndTheTask() async {
        let endings: [(OpenAIMonitorModel) -> Void] = [
            { $0.saveKey("sk-test-replacement", kind: .regular) }, { $0.disconnect() }, { $0.setPreview(true) }
        ]
        for end in endings {
            let sleeper = NoticeSleeper()
            let monitor = await makeCheckedMonitor(sleeper: sleeper) { start }
            monitor.refresh()
            await settle()
            #expect(sleeper.pending == 1)
            end(monitor)
            await settle()
            #expect(sleeper.pending == 0 && monitor.nextCheckAt == nil && monitor.refreshNotice == nil)
            await monitor.waitForPendingRequest()
        }
        var now = start
        let sleeper = NoticeSleeper()
        let monitor = await makeCheckedMonitor(sleeper: sleeper) { now }
        monitor.refresh()
        await settle()
        now = deadline
        monitor.refresh()
        await monitor.waitForPendingRequest()
        await settle()
        #expect(sleeper.pending == 0 && monitor.refreshNotice == nil && monitor.validatedAt == deadline)
        // The next cooldown has a task and a deadline of its own.
        monitor.refresh()
        await settle()
        #expect(sleeper.pending == 1 && monitor.nextCheckAt == deadline.addingTimeInterval(60))
    }

    @Test func correctedClockMovesTheEndOfTheNotice() async {
        var now = start.addingTimeInterval(10)
        let sleeper = NoticeSleeper()
        let monitor = await makeCheckedMonitor(sleeper: sleeper, checkedAt: start) { now }
        monitor.refresh()
        await settle()
        // Set ahead inside the cooldown: a press replaces the task, because the old one would wake too late.
        now = start.addingTimeInterval(40)
        monitor.refresh()
        await settle()
        #expect(sleeper.waits == [.seconds(50), .seconds(20)] && sleeper.pending == 1)
        // Set back without a press: the task wakes early and waits for the rest.
        now = start.addingTimeInterval(30)
        sleeper.wakeAll()
        await settle()
        #expect(sleeper.waits.last == .seconds(30) && sleeper.pending == 1 && monitor.nextCheckAt == deadline)
        // Set back before the last check: a new check is allowed, so the notice has nothing left to say.
        now = start.addingTimeInterval(-3_600)
        sleeper.wakeAll()
        await settle()
        #expect(sleeper.pending == 0 && monitor.nextCheckAt == nil && monitor.refreshNotice == nil)
    }

    /// A monitor whose saved key was checked successfully at `start`.
    private func makeCheckedMonitor(
        sleeper: NoticeSleeper, checkedAt: Date? = nil, clock: @escaping () -> Date
    ) async -> OpenAIMonitorModel {
        var firstCheck = checkedAt
        let monitor = OpenAIMonitorModel(client: OpenAIAPIClient { modelsResponse($0) },
            load: { .init(key: "sk-test-fixture", kind: .regular) }, persist: { _ in }, delete: {},
            loadConsent: { false }, persistConsent: { _ in }, clock: { firstCheck ?? clock() },
            sleep: { try await sleeper.sleep($0) })
        monitor.refresh()
        await monitor.waitForPendingRequest()
        firstCheck = nil
        return monitor
    }

    /// Lets every task that is ready run, including the one that a cancellation starts.
    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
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
}

/// The storage of the test that is running. Swift Testing has no teardown blocks, so the trait below removes it.
private enum IsolatedStorageScope {
    @TaskLocal static var current: OSAllocatedUnfairLock<[IsolatedModelStorage]>?
}

/// Removes what the models of each test stored, also when the test fails or throws.
private struct RemovesIsolatedStorage: SuiteTrait, TestTrait, TestScoping {
    let isRecursive = true

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        let storages = OSAllocatedUnfairLock<[IsolatedModelStorage]>(initialState: [])
        let result: Result<Void, any Error>
        do {
            try await IsolatedStorageScope.$current.withValue(storages) { try await function() }
            result = .success(())
        } catch {
            result = .failure(error)
        }
        for storage in storages.withLock({ $0 }) { await storage.remove() }
        try result.get()
    }
}

@MainActor @Suite(RemovesIsolatedStorage())
struct ResetReminderSchedulingTests: IsolatedStorageOwner {
    private let reset = SyntheticSnapshots.now.addingTimeInterval(3 * 3600)

    @Test func reminderIsScheduledAheadAndNotRepeatedInsideTheLastMinutes() async throws {
        let clock = ReminderClock()
        let (model, service, delivery, settings) = try makeModel(clock: clock)
        await model.refreshNow(manual: true)

        // A single check hours before the reset is enough.
        let pending = try #require(delivery.pending)
        #expect(pending.fireDate == reset.addingTimeInterval(-15 * 60))
        #expect(!pending.notification.body.contains("%"))
        #expect(delivery.delivered.isEmpty)
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == pending.notification.fingerprint)

        // A check inside the last 15 minutes neither repeats the reminder nor removes it.
        clock.date = reset.addingTimeInterval(-10 * 60)
        await service.set(snapshot(at: clock.date))
        await model.refreshNow(manual: true)
        #expect(delivery.delivered.isEmpty)
        #expect(delivery.pending == pending)
    }

    @Test func resetThatShiftsJustAfterTheReminderDoesNotSendItAgain() async throws {
        let clock = ReminderClock()
        let (model, service, delivery, _) = try makeModel(clock: clock)
        await model.refreshNow(manual: true)
        #expect(delivery.pending != nil)
        delivery.deliverPending()

        clock.date = reset.addingTimeInterval(-14 * 60)
        let shifted = SyntheticSnapshots.snapshot(fiveHourUsed: 85, fiveHourReset: reset.addingTimeInterval(120))
        await service.set(CodexSnapshot(
            capturedAt: clock.date, executablePath: shifted.executablePath,
            account: shifted.account, limits: shifted.limits))
        await model.refreshNow(manual: true)
        #expect(delivery.pending == nil)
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

    @Test func anotherAccountTakesThePendingReminderAndItsReceiptAway() async throws {
        let (model, service, delivery, settings) = try makeModel()
        await model.refreshNow(manual: true)
        #expect(delivery.pending != nil)

        // The other account has used little, so nothing replaces the reminder of the first one.
        let base = SyntheticSnapshots.snapshot(fiveHourUsed: 5, fiveHourReset: reset)
        let other = CodexSnapshot(
            capturedAt: base.capturedAt, executablePath: base.executablePath,
            account: CodexAccount(authType: "chatGPT", email: "other@synthetic.invalid", planType: "PLUS"), limits: base.limits)
        await service.set(other)
        await model.refreshNow(manual: true)
        #expect(delivery.pending == nil)
        #expect(delivery.removals == 1)
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints.isEmpty)
        #expect(settings.quotaNotificationReceipts.accountScope == other.accountScope?.rawValue)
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
        let suite = UUID().uuidString
        let (model, _, delivery, settings) = try makeModel(suite: suite)
        delivery.holdsNextAnswer = true
        let interrupted = Task { await model.refreshNow(manual: true) }
        defer { delivery.releaseHeldAnswer() }
        await waitUntil { delivery.isHoldingAnswer }
        try #require(delivery.isHoldingAnswer)
        let pending = try #require(delivery.pending)
        let fingerprint = pending.notification.fingerprint
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == fingerprint)

        // The system has the request but the app never heard back. A relaunch has what was saved until then and
        // finds that request; the process that quit cannot reach either one any more.
        let (relaunched, _, laterDelivery, laterSettings) = try makeModel(
            relaunchOf: suite, delivery: ReminderSchedulingDelivery(pending: pending))
        try #require(
            laterSettings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == fingerprint)
        relaunched.setQuotaNotificationsEnabled(false)
        #expect(laterDelivery.pending == nil)
        #expect(laterSettings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == nil)

        // The old model hears back after all, and records it in its own settings only.
        delivery.releaseHeldAnswer()
        await interrupted.value
        #expect(settings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == fingerprint)
        #expect(laterDelivery.pending == nil)
        #expect(laterSettings.quotaNotificationReceipts.deliveredFingerprints[.fiveHourResetSoon] == nil)
        #expect(laterSettings.snapshot().quotaNotificationsEnabled == false)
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

    // MARK: Moments that pass during a check

    @Test(arguments: [(-1.0, 1), (0, 0), (1, 0)])
    func resetThatPassesWhileTheReadingIsSavedIsNotAnnounced(secondsAfterReset: Double, notices: Int) async throws {
        let clock = ReminderClock(reset.addingTimeInterval(-2))
        let (model, service, delivery, _) = try makeModel(clock: clock, savingEndsAt: reset + secondsAfterReset)
        await service.set(snapshot(at: clock.date))
        await model.refreshNow(manual: true)

        #expect(clock.date == reset + secondsAfterReset)
        #expect(delivery.delivered.map(\.kind) == Array(repeating: .fiveHourResetSoon, count: notices))
        #expect(delivery.pending == nil)
        // The figure keeps the time of its own check.
        let checked = CodexTimeText.clock(reset.addingTimeInterval(-2))
        #expect(delivery.delivered.allSatisfy { $0.body.contains("80% used at last check (\(checked))") })
    }

    @Test(arguments: [(-1.0, false), (0, true), (1, true)])
    func resetThatPassesWhileTheReadingIsSavedEndsTheInsightsAtOnce(secondsAfterReset: Double, isOver: Bool) async throws {
        let clock = ReminderClock(reset.addingTimeInterval(-2))
        let (model, service, _, _) = try makeModel(clock: clock, savingEndsAt: reset + secondsAfterReset)
        let base = SyntheticSnapshots.snapshot(
            fiveHourUsed: 80, fiveHourReset: reset, weeklyUsed: 100, weeklyReset: reset)
        await service.set(CodexSnapshot(
            capturedAt: clock.date, executablePath: base.executablePath, account: base.account, limits: base.limits))
        await model.refreshNow(manual: true)

        let insights = try #require(model.usageInsights)
        #expect((insights.weeklyPace.message == "Reset passed · check again") == isOver)
        #expect((insights.weeklyPace.evidence == .noCurrentCycle) == isOver)
        #expect(model.isDataStale == isOver)
        #expect(model.lastUpdatedAt == reset.addingTimeInterval(-2))
    }

    @Test(arguments: [false, true])
    func leadTimeThatBeginsWhileTheReadingIsSavedAnnouncesTheResetAtOnce(discreet: Bool) async throws {
        for (minutesLeft, isAhead) in [(15.5, true), (15, false), (14, false)] {
            let clock = ReminderClock(reset.addingTimeInterval(-16 * 60))
            let (model, service, delivery, _) = try makeModel(
                clock: clock, savingEndsAt: reset.addingTimeInterval(-minutesLeft * 60), discreet: discreet)
            await service.set(snapshot(at: clock.date))
            await model.refreshNow(manual: true)
            #expect((delivery.pending != nil) == isAhead)
            #expect(delivery.delivered.map(\.kind) == (isAhead ? [] : [.fiveHourResetSoon]))
            #expect(delivery.delivered.allSatisfy { $0.body.contains("%") != discreet })

            // The next check repeats nothing.
            await model.refreshNow(manual: true)
            #expect(delivery.delivered.count == (isAhead ? 0 : 1))
        }
    }

    @Test func leadTimeThatBeginsWhileMacOSHandlesTheReminderNeitherRepeatsNorDropsIt() async throws {
        for isAccepted in [true, false] {
            let clock = ReminderClock(reset.addingTimeInterval(-16 * 60))
            let (model, service, delivery, _) = try makeModel(clock: clock)
            await service.set(snapshot(at: clock.date))
            delivery.acceptsRequests = isAccepted
            delivery.onRequest = { clock.date = reset.addingTimeInterval(-14 * 60) }
            await model.refreshNow(manual: true)
            #expect((delivery.pending != nil) == isAccepted)
            #expect(delivery.delivered.map(\.kind) == (isAccepted ? [] : [.fiveHourResetSoon]))
        }
    }

    @Test(arguments: [(30.5, 1), (30, 0), (29, 0)])
    func pressureNoticeIsLeftOutOnceTheResetIsNear(minutesLeft: Double, notices: Int) async throws {
        let decision = reset.addingTimeInterval(-minutesLeft * 60)
        for isSaving in [true, false] {
            let clock = ReminderClock(reset.addingTimeInterval(-31 * 60))
            let (model, service, delivery, _) = try makeModel(clock: clock, savingEndsAt: isSaving ? decision : nil)
            if isSaving == false { delivery.onRequest = { clock.date = decision } }
            await service.set(snapshot(at: clock.date, used: 92))
            await model.refreshNow(manual: true)
            #expect(delivery.delivered.map(\.kind) == Array(repeating: .fiveHourPressure, count: notices))
            #expect(delivery.pending?.fireDate == reset.addingTimeInterval(-15 * 60))
        }
    }

    @Test func reminderThatIsAlreadyPlannedStaysUntilItsReset() async throws {
        for (secondsAfterReset, isKept) in [(-14.0 * 60, true), (-1, true), (0, false), (1, false)] {
            let clock = ReminderClock()
            let (model, _, delivery, settings) = try makeModel(clock: clock)
            await model.refreshNow(manual: true)
            let planned = try #require(delivery.pending)

            clock.date = reset.addingTimeInterval(-16 * 60)
            let (later, service, _, _) = try makeModel(
                settings: settings, delivery: delivery, clock: clock, savingEndsAt: reset + secondsAfterReset)
            await service.set(snapshot(at: clock.date))
            await later.refreshNow(manual: true)
            #expect(delivery.pending == (isKept ? planned : nil))
            #expect(delivery.delivered.isEmpty)
        }
    }

    func removeAfterTest(_ storage: IsolatedModelStorage) {
        guard let storages = IsolatedStorageScope.current else {
            Issue.record("Nothing removes what this model stores.")
            return
        }
        storages.withLock { $0.append(storage) }
    }

    /// Passing the settings and delivery of an earlier model stands in for a relaunch. With `savingEndsAt` the
    /// clock shows that time once a reading is being saved, as when the disk is slow.
    private func makeModel(
        suite: String = UUID().uuidString,
        relaunchOf earlierSuite: String? = nil,
        settings existingSettings: CodexAppSettingsStore? = nil,
        delivery existingDelivery: ReminderSchedulingDelivery? = nil,
        clock: ReminderClock = ReminderClock(),
        savingEndsAt: Date? = nil,
        discreet: Bool = false
    ) throws -> (CodexMenuBarModel, ReminderSnapshotService, ReminderSchedulingDelivery, CodexAppSettingsStore) {
        let storage = IsolatedModelStorage(suite: suite)
        removeAfterTest(storage)
        let settings = existingSettings ?? storage.makeSettingsStore(copying: earlierSuite)
        let defaults = try #require(UserDefaults(suiteName: IsolatedModelStorage.defaultsName(suite: suite)))
        CodexDiscreetPreference.set(discreet, in: defaults)
        settings.setQuotaNotificationsEnabled(true)
        let service = ReminderSnapshotService(snapshot: snapshot(at: SyntheticSnapshots.now))
        let delivery = existingDelivery ?? ReminderSchedulingDelivery()
        let historyStore = CodexUsageHistoryStore(
            fileManager: SlowHistoryFiles { if let savingEndsAt { clock.date = savingEndsAt } },
            fileURL: IsolatedModelStorage.historyURL(suite: suite))
        let model = makeIsolatedModel(
            service: service,
            provider: ReminderLocalUsageProvider(),
            suite: suite,
            settingsStore: settings,
            historyRepository: CodexHistoryRepository(store: historyStore),
            notificationDelivery: delivery,
            clock: CodexMenuBarClock(now: { clock.date }, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }))
        return (model, service, delivery, settings)
    }

    private func snapshot(at date: Date, used: Double = 80) -> CodexSnapshot {
        let base = SyntheticSnapshots.snapshot(fiveHourUsed: used, fiveHourReset: reset)
        return CodexSnapshot(capturedAt: date, executablePath: base.executablePath, account: base.account, limits: base.limits)
    }

    private func waitUntil(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), "Timed out.", sourceLocation: sourceLocation)
    }
}

/// A clock that the history store can move as well, from its own actor.
private final class ReminderClock: Sendable {
    private let value: OSAllocatedUnfairLock<Date>
    var date: Date {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
    init(_ date: Date = SyntheticSnapshots.now) { value = OSAllocatedUnfairLock(initialState: date) }
}

/// Says when the store opens its folder, which it does once for each reading it saves.
private final class SlowHistoryFiles: FileManager, @unchecked Sendable {
    private let onSave: @Sendable () -> Void

    init(onSave: @escaping @Sendable () -> Void) {
        self.onSave = onSave
        super.init()
    }

    override func createDirectory(
        at url: URL, withIntermediateDirectories createIntermediates: Bool, attributes: [FileAttributeKey: Any]? = nil
    ) throws {
        onSave()
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }
}

@MainActor
private final class ReminderSchedulingDelivery: CodexQuotaNotificationDelivering, CodexQuotaResetReminderScheduling {
    private(set) var delivered: [CodexQuotaNotification] = []
    private(set) var pending: CodexQuotaScheduledNotification?
    /// False rejects a request and, like the system, leaves any earlier one in place.
    var acceptsRequests = true
    /// Runs while a request is handled.
    var onRequest: () -> Void = {}
    /// Accepts the next request but withholds the answer until `releaseHeldAnswer()`.
    var holdsNextAnswer = false
    private var heldAnswer: CheckedContinuation<Void, Never>?
    private let removalCounter = OSAllocatedUnfairLock(initialState: 0)
    var removals: Int { removalCounter.withLock { $0 } }
    nonisolated func removeAllDelivered() { removalCounter.withLock { $0 += 1 } }
    var isHoldingAnswer: Bool { heldAnswer != nil }

    /// `pending` is a request that the system took before this launch.
    init(pending: CodexQuotaScheduledNotification? = nil) { self.pending = pending }

    func releaseHeldAnswer() {
        heldAnswer?.resume()
        heldAnswer = nil
    }

    func deliver(_ notifications: [CodexQuotaNotification]) async -> [CodexQuotaNotificationDeliveryResult] {
        delivered += notifications
        return notifications.map { CodexQuotaNotificationDeliveryResult(notification: $0, delivered: true) }
    }
    func scheduleResetReminder(_ reminder: CodexQuotaScheduledNotification) async -> Bool {
        onRequest()
        guard acceptsRequests else { return false }
        pending = reminder
        if holdsNextAnswer {
            holdsNextAnswer = false
            await withCheckedContinuation { heldAnswer = $0 }
        }
        return true
    }
    func cancelResetReminder() { pending = nil }
    func heldResetReminderFingerprints() async -> [String] { pending.map { [$0.notification.fingerprint] } ?? [] }
    /// The system shows the pending reminder; nothing is left to cancel.
    func deliverPending() { pending = nil }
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
