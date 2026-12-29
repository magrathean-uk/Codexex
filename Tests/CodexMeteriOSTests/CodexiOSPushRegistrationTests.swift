import XCTest
import UIKit
import CodexMeterCore
@testable import Codexex

@MainActor
final class CodexiOSPushRegistrationTests: XCTestCase {
    /// Counts the callbacks of `handOver` that have started.
    private var handedOver = 0

    override func tearDown() {
        CodexiOSPushURLProtocolStub.reset()
        super.tearDown()
    }

    func testVariableLengthDeviceTokenRegistersWithoutPersistingToken() async throws {
        let backend = InMemorySecureDataStore()
        let store = CodexiOSPushRegistrationStore(backend: backend)
        let defaults = makeDefaults()
        let session = makeSession()
        var didRequestRemoteRegistration = false
        var capturedRequest: URLRequest?
        var capturedBody: Data?
        CodexiOSPushURLProtocolStub.handler = { request in
            capturedRequest = request
            capturedBody = Self.bodyData(from: request)
            return Self.response(for: request, status: 201)
        }
        let manager = CodexiOSPushRegistrationManager(
            store: store,
            defaults: defaults,
            session: session, diagnosticsFileURL: nil,
            registerForRemoteNotifications: { didRequestRemoteRegistration = true }
        )

        await manager.enable()
        await manager.didRegister(deviceToken: Data((0..<33).map(UInt8.init)))

        XCTAssertTrue(didRequestRemoteRegistration)
        let request = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.host, "push.magrathean.uk")
        XCTAssertTrue(request.url?.path.hasPrefix("/v1/codexex/installations/") == true)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "*", "No preferred languages leave the device.")
        let body = try XCTUnwrap(capturedBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(Set(object.keys), ["deviceToken", "environment"])
        XCTAssertEqual(object["deviceToken"], Data((0..<33).map(UInt8.init)).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(object["environment"], "sandbox")

        XCTAssertTrue(Self.isExactRegistrationRecord(try Self.storedRegistration(in: backend)))
    }

    func testStoredRegistrationCheckReadsFieldsAndNotText() throws {
        let installationID = "0f8a1c2e-0102-4034-8a5b-0123456789ab"
        // Random text may contain any word, or the digits of a device token.
        let secret = "quota-openai-devicetoken-010203".padding(toLength: 43, withPad: "x", startingAt: 0)
        let valid = ["installationID": installationID, "installationSecret": secret]
        XCTAssertTrue(Self.isExactRegistrationRecord(try JSONEncoder().encode(valid)))

        let extraField = valid.merging(["synthetic": "value"]) { current, _ in current }
        let missingField = ["installationID": installationID]
        let otherFormat = ["installationID": installationID, "installationSecret": "010203"]
        for record in [extraField, missingField, otherFormat] {
            XCTAssertFalse(Self.isExactRegistrationRecord(try JSONEncoder().encode(record)), "\(record.keys.sorted())")
        }
        // Decoding ignores the added field, so a check of the decoded record would miss it.
        XCTAssertNoThrow(try JSONDecoder().decode(
            CodexiOSPushRegistrationRecord.self, from: JSONEncoder().encode(extraField)))
    }

    func testUnchangedTokenIsSentAgainOnlyAfterADayOrAfterDisabling() async {
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        let defaults = makeDefaults()
        var requestMethods: [String] = []
        CodexiOSPushURLProtocolStub.handler = { request in
            requestMethods.append(request.httpMethod ?? "")
            return Self.response(for: request, status: 201)
        }
        func makeManager() -> CodexiOSPushRegistrationManager {
            CodexiOSPushRegistrationManager(store: store, defaults: defaults, session: makeSession(),
                diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        }
        let token = Data([1, 2, 3])
        let manager = makeManager()
        await manager.enable()
        await manager.didRegister(deviceToken: token)
        await manager.didRegister(deviceToken: token)
        let relaunched = makeManager()
        await relaunched.enable()
        await relaunched.didRegister(deviceToken: token)
        XCTAssertEqual(requestMethods, ["PUT"])

        await relaunched.didRegister(deviceToken: Data([4, 5, 6]))
        XCTAssertEqual(requestMethods, ["PUT", "PUT"], "A new token")

        defaults.set(Date().addingTimeInterval(-25 * 60 * 60), forKey: "ios.liveActivity.pushRegisteredAt")
        let nextDay = makeManager()
        await nextDay.didRegister(deviceToken: Data([4, 5, 6]))
        XCTAssertEqual(requestMethods, ["PUT", "PUT", "PUT"], "The last registration is more than a day old")

        await nextDay.disable()
        await nextDay.enable()
        await nextDay.didRegister(deviceToken: Data([4, 5, 6]))
        XCTAssertEqual(requestMethods, ["PUT", "PUT", "PUT", "DELETE", "PUT"], "The relay deleted the registration")
    }

    func testCallbacksDuringARunningRegistrationSendOneRequest() async throws {
        let relay = HeldRelay()
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        let defaults = makeDefaults()
        for expected in 1...2 {
            let manager = makeManager(store: store, defaults: defaults)
            await manager.enable()
            let callbacks = try await handOver([[1], [1], [1]], to: manager)
            // A second request would be answered as well, and counted.
            try await relay.answerNext(status: 201, thenAtOnce: [201, 201])
            for callback in callbacks { await callback.value }

            XCTAssertEqual(relay.tokens, Array(repeating: "01", count: expected))
            XCTAssertEqual(manager.registrationState, .registered)
            relay.answerAtOnce([])
            // A day later the relay needs the token again, and again only once.
            defaults.set(Date().addingTimeInterval(-25 * 60 * 60), forKey: "ios.liveActivity.pushRegisteredAt")
        }
    }

    func testOnlyTheLatestTokenIsSentAfterARunningRegistration() async throws {
        let relay = HeldRelay()
        let manager = makeManager(defaults: makeDefaults())
        await manager.enable()

        let callbacks = try await handOver([[1], [2], [3]], to: manager)
        try await relay.answerNext(status: 201, thenAtOnce: [201, 201])
        for callback in callbacks { await callback.value }

        XCTAssertEqual(relay.tokens, ["01", "03"])
        XCTAssertEqual(manager.registrationState, .registered)
    }

    func testATokenThatComesBackLeavesTheRelayWithIt() async throws {
        let relay = HeldRelay()
        let manager = makeManager(defaults: makeDefaults())
        await manager.enable()

        // The relay accepts the first request and would refuse a third one.
        let callbacks = try await handOver([[1], [2], [1]], to: manager)
        try await relay.answerNext(status: 201, thenAtOnce: [201, 500])
        for callback in callbacks { await callback.value }

        XCTAssertEqual(relay.acceptedTokens.last, "01")
        XCTAssertEqual(relay.tokens, ["01"])
        XCTAssertEqual(manager.registrationState, .registered)
    }

    func testARelaunchSendsTheTokenThatTheRelayDoesNotHold() async throws {
        let relay = HeldRelay()
        let defaults = makeDefaults()
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        let manager = makeManager(store: store, defaults: defaults)
        await manager.enable()
        let first = try await handOver([[1]], to: manager)
        try await relay.answerNext(status: 201)
        await first[0].value

        // The relay takes the second token while iOS already hands over the first one again.
        let later = try await handOver([[2], [1]], to: manager)
        try await relay.answerNext(status: 201)
        try await relay.waitForRequest()
        XCTAssertEqual(relay.tokens, ["01", "02", "01"])

        // The app ends before the last answer arrives.
        relay.answerAtOnce([201])
        let relaunched = makeManager(store: store, defaults: defaults)
        await relaunched.didRegister(deviceToken: Data([1]))
        XCTAssertEqual(relay.tokens, ["01", "02", "01", "01"])
        XCTAssertEqual(relay.acceptedTokens.last, "01")

        try await relay.answerNext(status: 201)
        for callback in later { await callback.value }
    }

    func testAFailedRegistrationIsTriedAgainAfterOverlappingCallbacks() async throws {
        let relay = HeldRelay()
        let manager = makeManager(defaults: makeDefaults())
        await manager.enable()

        let callbacks = try await handOver([[2], [1]], to: manager)
        try await relay.answerNext(status: 201)
        try await relay.answerNext(status: 500, thenAtOnce: [201])
        for callback in callbacks { await callback.value }
        let deadline = Date().addingTimeInterval(3)
        while manager.registrationState != .registered, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }

        XCTAssertEqual(relay.tokens, ["02", "01", "01"])
        XCTAssertEqual(relay.acceptedTokens.last, "01")
        XCTAssertEqual(manager.registrationState, .registered)
    }

    func testDisabledRegistrationIgnoresLateAPNsCallback() async {
        let backend = InMemorySecureDataStore()
        let store = CodexiOSPushRegistrationStore(backend: backend)
        let manager = CodexiOSPushRegistrationManager(
            store: store,
            defaults: makeDefaults(),
            session: makeSession(), diagnosticsFileURL: nil,
            registerForRemoteNotifications: {}
        )

        await manager.didRegister(deviceToken: Data([1, 2, 3]))

        XCTAssertNil(try? store.load())
    }

    func testDisableWaitsForInFlightRegistrationBeforeDeleting() async {
        let backend = InMemorySecureDataStore()
        let store = CodexiOSPushRegistrationStore(backend: backend)
        let putStarted = expectation(description: "PUT started")
        let earlyDelete = expectation(description: "DELETE does not start before PUT completes")
        earlyDelete.isInverted = true
        var observesEarlyDelete = true
        var requestMethods: [String] = []
        CodexiOSPushURLProtocolStub.handler = { request in
            let method = request.httpMethod ?? ""
            requestMethods.append(method)
            if method == "PUT" { return nil }
            if observesEarlyDelete {
                earlyDelete.fulfill()
            }
            return Self.response(for: request, status: 204)
        }
        CodexiOSPushURLProtocolStub.onPending = { putStarted.fulfill() }
        let manager = CodexiOSPushRegistrationManager(
            store: store,
            defaults: makeDefaults(),
            session: makeSession(), diagnosticsFileURL: nil,
            registerForRemoteNotifications: {}
        )

        await manager.enable()
        let registration = Task { await manager.didRegister(deviceToken: Data([1, 2, 3])) }
        await fulfillment(of: [putStarted], timeout: 1)
        let stop = Task { await manager.disable() }
        await fulfillment(of: [earlyDelete], timeout: 0.1)
        observesEarlyDelete = false

        CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: 201)
        await registration.value
        await stop.value

        XCTAssertEqual(requestMethods, ["PUT", "DELETE"])
        XCTAssertNil(try? store.load())
    }

    func testReenablingDuringDeletionPreservesRegistrationCredential() async throws {
        let backend = InMemorySecureDataStore()
        let store = CodexiOSPushRegistrationStore(backend: backend)
        let record = CodexiOSPushRegistrationRecord(
            installationID: "installation",
            installationSecret: "secret"
        )
        try store.save(record)
        let deletionStarted = expectation(description: "DELETE started")
        let earlyRegistration = expectation(description: "PUT does not start before DELETE completes")
        earlyRegistration.isInverted = true
        var observesEarlyRegistration = true
        var requestMethods: [String] = []
        CodexiOSPushURLProtocolStub.handler = { request in
            let method = request.httpMethod ?? ""
            requestMethods.append(method)
            if method == "DELETE" { return nil }
            if observesEarlyRegistration {
                earlyRegistration.fulfill()
            }
            return Self.response(for: request, status: 201)
        }
        CodexiOSPushURLProtocolStub.onPending = { deletionStarted.fulfill() }
        let manager = CodexiOSPushRegistrationManager(
            store: store,
            defaults: makeDefaults(),
            session: makeSession(), diagnosticsFileURL: nil,
            registerForRemoteNotifications: {}
        )

        await manager.enable()
        let stop = Task { await manager.disable() }
        await fulfillment(of: [deletionStarted], timeout: 1)
        await manager.enable()
        let registration = Task { await manager.didRegister(deviceToken: Data([1, 2, 3])) }
        await fulfillment(of: [earlyRegistration], timeout: 0.1)
        observesEarlyRegistration = false

        CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: 204)
        await stop.value
        await registration.value

        XCTAssertEqual(requestMethods, ["DELETE", "PUT"])
        XCTAssertEqual(try store.load(), record)
    }

    func testFailedDeletionRetainsCredentialForTheNextStopRetry() async throws {
        let backend = InMemorySecureDataStore()
        let store = CodexiOSPushRegistrationStore(backend: backend)
        let record = CodexiOSPushRegistrationRecord(
            installationID: "installation",
            installationSecret: "secret"
        )
        try store.save(record)
        var requestMethods: [String] = []
        CodexiOSPushURLProtocolStub.handler = { request in
            requestMethods.append(request.httpMethod ?? "")
            return Self.response(for: request, status: 500)
        }
        let manager = CodexiOSPushRegistrationManager(
            store: store,
            defaults: makeDefaults(),
            session: makeSession(), diagnosticsFileURL: nil,
            registerForRemoteNotifications: {}
        )

        await manager.disable()
        XCTAssertEqual(try store.load(), record)

        CodexiOSPushURLProtocolStub.handler = { request in
            requestMethods.append(request.httpMethod ?? "")
            return Self.response(for: request, status: 204)
        }
        await manager.disable()

        XCTAssertEqual(requestMethods, ["DELETE", "DELETE"])
        XCTAssertNil(try store.load())
    }

    func testOverlappingRemovalsSendOneRequest() async throws {
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        try store.save(CodexiOSPushRegistrationRecord(installationID: "installation", installationSecret: "secret"))
        let deletionStarted = expectation(description: "DELETE started")
        var requestMethods: [String] = []
        CodexiOSPushURLProtocolStub.handler = { request in
            requestMethods.append(request.httpMethod ?? "")
            guard requestMethods.count == 1 else { return Self.response(for: request, status: 204) }
            return nil
        }
        CodexiOSPushURLProtocolStub.onPending = { deletionStarted.fulfill() }
        let manager = CodexiOSPushRegistrationManager(
            store: store, defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil,
            registerForRemoteNotifications: {}
        )
        await manager.enable()

        let first = Task { await manager.disable() }
        await fulfillment(of: [deletionStarted], timeout: 1)
        let second = Task { await manager.disable() }
        try await Task.sleep(for: .milliseconds(50))
        CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: 204)
        await first.value
        await second.value

        XCTAssertEqual(requestMethods, ["DELETE"])
        XCTAssertNil(try store.load())
    }

    func testPermanentRefusalAndRetryAfterStopAutomaticRegistration() async throws {
        let replies: [(status: Int, headers: [String: String]?)] = [(400, nil), (429, ["Retry-After": "600"])]
        for (status, headers) in replies {
            var requestCount = 0
            CodexiOSPushURLProtocolStub.handler = { request in
                requestCount += 1
                return Self.response(for: request, status: status, headers: headers)
            }
            let manager = CodexiOSPushRegistrationManager(
                store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
                defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil,
                registrationRetryDelay: .milliseconds(1), registerForRemoteNotifications: {}
            )

            await manager.enable()
            await manager.didRegister(deviceToken: Data([1, 2, 3]))
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(requestCount, 1, "Status \(status)")

            // Opening the app asks iOS for the token again, and honours the time that the relay asked for.
            await manager.enable()
            await manager.didRegister(deviceToken: Data([1, 2, 3]))
            XCTAssertEqual(requestCount, headers == nil ? 2 : 1, "Status \(status)")
            XCTAssertEqual(manager.registrationState, .pending)
        }
    }

    func testANewerTokenHonoursTheWaitingTimeOfTheRefusedOne() async throws {
        // The second status is a permanent refusal. It concerns the first token only, so the newer one still goes out.
        for status in [429, 403] {
            let held = expectation(description: "first registration held, status \(status)")
            let recovered = expectation(description: "newer token sent, status \(status)")
            var requests: [(token: String?, receivedAt: Date)] = []
            CodexiOSPushURLProtocolStub.handler = { request in
                let body = try JSONDecoder().decode([String: String].self, from: Self.bodyData(from: request) ?? Data())
                requests.append((body["deviceToken"], Date()))
                if requests.count == 1 { return nil }
                recovered.fulfill()
                return Self.response(for: request, status: 201)
            }
            CodexiOSPushURLProtocolStub.onPending = { held.fulfill() }
            let manager = CodexiOSPushRegistrationManager(
                store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
                defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil,
                registrationRetryDelay: .milliseconds(1), registerForRemoteNotifications: {}
            )
            await manager.enable()
            let first = Task { await manager.didRegister(deviceToken: Data([1])) }
            await fulfillment(of: [held], timeout: 5)
            // Runs up to its place in the queue before the next line.
            let newer = Task.immediate { await manager.didRegister(deviceToken: Data([2])) }

            let refusedAt = Date()
            CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: status, headers: ["Retry-After": "1"])
            await first.value
            await newer.value
            XCTAssertEqual(requests.map(\.token), ["01"], "Status \(status)")
            XCTAssertEqual(manager.registrationState, .pending)

            await fulfillment(of: [recovered], timeout: 5)
            XCTAssertEqual(requests.map(\.token), ["01", "02"], "Status \(status)")
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(requests.last).receivedAt.timeIntervalSince(refusedAt), 0.95)
            let deadline = Date().addingTimeInterval(3)
            while manager.registrationState != .registered, Date() < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(manager.registrationState, .registered)
        }
    }

    func testANewerTokenIsSentAtOnceWhenTheRelayNamesNoWaitingTime() async {
        let held = expectation(description: "first registration held")
        var requestCount = 0
        CodexiOSPushURLProtocolStub.handler = { request in
            requestCount += 1
            return requestCount == 1 ? nil : Self.response(for: request, status: 201)
        }
        CodexiOSPushURLProtocolStub.onPending = { held.fulfill() }
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil,
            registrationRetryDelay: .seconds(600), registerForRemoteNotifications: {}
        )
        await manager.enable()
        let first = Task { await manager.didRegister(deviceToken: Data([1])) }
        await fulfillment(of: [held], timeout: 5)
        let newer = Task.immediate { await manager.didRegister(deviceToken: Data([2])) }
        CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: 500)
        await first.value
        await newer.value

        XCTAssertEqual(requestCount, 2)
        XCTAssertEqual(manager.registrationState, .registered)
    }

    func testARefusedRepeatLeavesAnAcceptedTokenRegistered() async {
        let held = expectation(description: "first registration held")
        var requestCount = 0
        CodexiOSPushURLProtocolStub.handler = { request in
            requestCount += 1
            return requestCount == 1 ? nil : Self.response(for: request, status: 429, headers: ["Retry-After": "600"])
        }
        CodexiOSPushURLProtocolStub.onPending = { held.fulfill() }
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil,
            registerForRemoteNotifications: {}
        )
        await manager.enable()
        let first = Task { await manager.didRegister(deviceToken: Data([1])) }
        await fulfillment(of: [held], timeout: 5)
        let repeated = Task.immediate { await manager.didRegister(deviceToken: Data([1])) }
        CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: 201)
        await first.value
        await repeated.value

        XCTAssertEqual(manager.registrationState, .registered, "The relay already holds this token.")
    }

    func testAHeldRequestCanBeAnsweredAsSoonAsItIsReported() async {
        CodexiOSPushURLProtocolStub.handler = { _ in nil }
        var pendingCounts: [Int] = []
        CodexiOSPushURLProtocolStub.onPending = {
            pendingCounts.append(CodexiOSPushURLProtocolStub.pendingRequestCount)
            CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: 201)
        }
        let session = makeSession()
        let url = URL(string: "https://push.magrathean.uk/")!
        for _ in 0..<100 {
            let answered = expectation(description: "request answered")
            session.dataTask(with: url) { _, response, _ in
                if (response as? HTTPURLResponse)?.statusCode == 201 { answered.fulfill() }
            }.resume()
            await fulfillment(of: [answered], timeout: 5)
            guard CodexiOSPushURLProtocolStub.pendingRequestCount == 0 else { return XCTFail("A request is left.") }
        }
        XCTAssertEqual(pendingCounts, Array(repeating: 1, count: 100))
    }

    func testTransientRegistrationFailureRetriesWithInMemoryTokenOnly() async throws {
        let backend = InMemorySecureDataStore()
        let store = CodexiOSPushRegistrationStore(backend: backend)
        let retried = expectation(description: "transient failure retried")
        var requests: [URLRequest] = []
        CodexiOSPushURLProtocolStub.handler = { request in
            requests.append(request)
            if requests.count == 2 { retried.fulfill() }
            return Self.response(for: request, status: requests.count == 1 ? 500 : 201)
        }
        let manager = CodexiOSPushRegistrationManager(
            store: store,
            defaults: makeDefaults(),
            session: makeSession(), diagnosticsFileURL: nil,
            registrationRetryDelay: .milliseconds(1),
            registerForRemoteNotifications: {}
        )

        await manager.enable()
        await manager.didRegister(deviceToken: Data([0x01, 0x02, 0x03]))
        await fulfillment(of: [retried], timeout: 10)

        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "PUT"])
        XCTAssertTrue(Self.isExactRegistrationRecord(try Self.storedRegistration(in: backend)))
    }

    func testDisablingCancelsPendingRegistrationRetry() async throws {
        let backend = InMemorySecureDataStore()
        let store = CodexiOSPushRegistrationStore(backend: backend)
        var requestCount = 0
        CodexiOSPushURLProtocolStub.handler = { request in
            requestCount += 1
            return Self.response(for: request, status: 500)
        }
        let manager = CodexiOSPushRegistrationManager(
            store: store,
            defaults: makeDefaults(),
            session: makeSession(), diagnosticsFileURL: nil,
            registrationRetryDelay: .milliseconds(500),
            registerForRemoteNotifications: {}
        )

        await manager.enable()
        await manager.didRegister(deviceToken: Data([0x01, 0x02, 0x03]))
        await manager.disable()
        try await Task.sleep(for: .milliseconds(700))

        XCTAssertEqual(requestCount, 2, "Only the failed PUT and deletion may run after disable.")
    }

    func testRepeatedRecoveryDoesNotOrphanInFlightRegistrationRetry() async {
        let started = expectation(description: "first registration started")
        let retried = expectation(description: "transient failure retried after recovery")
        var count = 0
        CodexiOSPushURLProtocolStub.handler = { request in
            count += 1
            if count == 1 { return nil }
            retried.fulfill()
            return Self.response(for: request, status: 201)
        }
        CodexiOSPushURLProtocolStub.onPending = { started.fulfill() }
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil,
            registrationRetryDelay: .milliseconds(1), registerForRemoteNotifications: {}
        )
        await manager.enable()
        let registration = Task { await manager.didRegister(deviceToken: Data([1, 2, 3])) }
        await fulfillment(of: [started], timeout: 1)
        await manager.enable() // A second model recovered the same activity.
        CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: 500)
        await registration.value
        await fulfillment(of: [retried], timeout: 1)
        XCTAssertEqual(count, 2)
    }

    func testReadinessRequiresRelayAcceptanceAndRestoresWithoutProviderData() async throws {
        let defaults = makeDefaults()
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        let manager = CodexiOSPushRegistrationManager(store: store, defaults: defaults,
            session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        XCTAssertEqual(manager.registrationState, .disabled)
        await manager.enable()
        XCTAssertEqual(manager.registrationState, .pending)
        CodexiOSPushURLProtocolStub.handler = { Self.response(for: $0, status: 201) }
        await manager.didRegister(deviceToken: Data([1, 2, 3]))
        XCTAssertEqual(manager.registrationState, .registered)
        XCTAssertNotNil(manager.registeredAt)
        let restored = CodexiOSPushRegistrationManager(store: store, defaults: defaults,
            session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        XCTAssertEqual(restored.registrationState, .registered)
        await manager.disable()
        XCTAssertEqual(manager.registrationState, .disabled)
    }

    func testForegroundRetriesAPNsFailureBeforeADeviceTokenExists() async {
        var sdkRegistrationCalls = 0
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil,
            registerForRemoteNotifications: { sdkRegistrationCalls += 1 })
        await manager.enable()
        manager.didFailRemoteRegistration()
        await manager.enable()
        XCTAssertEqual(sdkRegistrationCalls, 2)
        XCTAssertEqual(manager.registrationState, .pending)
    }

    func testLocalWakeReceiptContainsOnlyOutcomeAndTimestamps() throws {
        let defaults = makeDefaults()
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: defaults, session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        let received = Date(timeIntervalSince1970: 1_000)
        let captured = received.addingTimeInterval(2)
        let data = try XCTUnwrap(manager.recordWake(receivedAt: received,
            outcome: "refreshed", snapshotCapturedAt: captured, appState: "background", protectedDataAvailable: false))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["receivedAt", "recordedAt", "outcome", "snapshotCapturedAt",
            "appState", "protectedDataAvailable"])
        XCTAssertEqual(object["appState"] as? String, "background")
        XCTAssertEqual(object["protectedDataAvailable"] as? Bool, false)
        XCTAssertEqual(object["outcome"] as? String, "refreshed")
        XCTAssertGreaterThan(try XCTUnwrap(object["snapshotCapturedAt"] as? Double),
                             try XCTUnwrap(object["receivedAt"] as? Double))
        let restored = CodexiOSPushRegistrationManager(defaults: defaults,
            session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        XCTAssertEqual(restored.lastWake, manager.lastWake)
    }

    func testLastWakeNamesTheDayAndTheAge() {
        let recorded = Date(timeIntervalSince1970: 1_800_000_000)
        let now = recorded.addingTimeInterval(3 * 24 * 60 * 60)
        let receipt = CodexiOSPushWakeReceipt(
            receivedAt: recorded.timeIntervalSince1970, recordedAt: recorded.timeIntervalSince1970,
            outcome: "refreshed", snapshotCapturedAt: nil, appState: nil, protectedDataAvailable: nil
        )

        XCTAssertEqual(
            receipt.summary(now: now), "Refreshed · \(CodexTimeText.dayAndClock(recorded, now: now)) · 3 d ago"
        )
    }

    func testBackgroundTestPostsOnlyToOwnInstallationWithEmptyBody() async throws {
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        let manager = CodexiOSPushRegistrationManager(store: store, defaults: makeDefaults(),
            session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        var testRequest: URLRequest?
        var testBody: Data?
        CodexiOSPushURLProtocolStub.handler = { request in
            if request.httpMethod == "PUT" { return Self.response(for: request, status: 201) }
            testRequest = request
            testBody = Self.bodyData(from: request)
            return (Self.response(for: request, status: 202).0,
                    Data(#"{"requested":true,"delaySeconds":15}"#.utf8))
        }
        await manager.enable()
        await manager.didRegister(deviceToken: Data([1, 2, 3]))
        let ownRecord = try XCTUnwrap(store.load())
        await manager.requestTestWake()
        let request = try XCTUnwrap(testRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.host, "push.magrathean.uk")
        XCTAssertEqual(request.url?.path, "/v1/codexex/installations/\(ownRecord.installationID)/wake")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(ownRecord.installationSecret)")
        XCTAssertNil(testBody)
        XCTAssertEqual(manager.registrationState, .registered)
        XCTAssertTrue(manager.testWakeStatus?.contains("15 seconds") == true)
        XCTAssertTrue(manager.isTestWakeCoolingDown)
    }

    func testBackgroundTestFailureDoesNotDisableNormalRegistration() async {
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        CodexiOSPushURLProtocolStub.handler = { Self.response(for: $0, status: 201) }
        await manager.enable()
        await manager.didRegister(deviceToken: Data([1, 2, 3]))
        CodexiOSPushURLProtocolStub.handler = { Self.response(for: $0, status: 429) }
        await manager.requestTestWake()
        XCTAssertEqual(manager.registrationState, .registered)
        XCTAssertEqual(manager.testWakeStatus, "Wait a minute before testing again.")
        XCTAssertTrue(manager.isTestWakeCoolingDown)
        XCTAssertFalse(manager.isRequestingTestWake)
    }

    func testAcceptedTestCooldownSurvivesRelaunchAndBlocksDuplicatePOST() async {
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        let defaults = makeDefaults()
        var postCount = 0
        CodexiOSPushURLProtocolStub.handler = { request in
            if request.httpMethod == "PUT" { return Self.response(for: request, status: 201) }
            postCount += 1
            return (Self.response(for: request, status: 202).0,
                    Data(#"{"requested":true,"delaySeconds":15}"#.utf8))
        }
        let manager = CodexiOSPushRegistrationManager(store: store, defaults: defaults,
            session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        await manager.enable()
        await manager.didRegister(deviceToken: Data([1, 2, 3]))
        await manager.requestTestWake()
        await manager.requestTestWake()
        let restored = CodexiOSPushRegistrationManager(store: store, defaults: defaults,
            session: makeSession(), diagnosticsFileURL: nil, registerForRemoteNotifications: {})
        XCTAssertTrue(restored.isTestWakeCoolingDown)
        await restored.requestTestWake()
        XCTAssertEqual(postCount, 1)
    }

    func testDiagnosticExportHasReadinessActivityAndHTTPStatusWithoutIdentifiers() async throws {
        let url = URL.temporaryDirectory.appendingPathComponent("wake-diagnostics-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: url,
            registerForRemoteNotifications: {})
        CodexiOSPushURLProtocolStub.handler = { Self.response(for: $0, status: 201) }
        await manager.enable()
        await manager.didRegister(deviceToken: Data([1, 2, 3]))
        manager.recordLiveActivityState(isRunning: true)
        let data = try Data(contentsOf: url)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["registrationState", "recordedAt", "isLiveActivityRunning",
            "registeredAt", "lastRequestMethod", "lastHTTPStatus", "lastRequestAt",
            "currentAppState", "backgroundRefreshStatus", "currentProtectedDataAvailable", "lowPowerModeEnabled"])
        XCTAssertNotNil(object["currentProtectedDataAvailable"] as? Bool)
        XCTAssertNotNil(object["lowPowerModeEnabled"] as? Bool)
        XCTAssertTrue(["active", "inactive", "background", "unknown"].contains(object["currentAppState"] as? String ?? ""))
        XCTAssertTrue(["available", "denied", "restricted", "unknown"].contains(object["backgroundRefreshStatus"] as? String ?? ""))
        XCTAssertEqual(object["registrationState"] as? String, "registered")
        XCTAssertEqual(object["isLiveActivityRunning"] as? Bool, true)
        XCTAssertEqual(object["lastRequestMethod"] as? String, "PUT")
        XCTAssertEqual(object["lastHTTPStatus"] as? Int, 201)
    }

    func testDiagnosticsAreWrittenOnlyWhileWakesAreOnAndOnceWhenTheyAreTurnedOff() async throws {
        let url = URL.temporaryDirectory.appendingPathComponent("wake-diagnostics-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let manager = CodexiOSPushRegistrationManager(
            store: CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
            defaults: makeDefaults(), session: makeSession(), diagnosticsFileURL: url,
            registerForRemoteNotifications: {})
        manager.recordLiveActivityState(isRunning: false)
        await manager.disable()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        await manager.enable()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        await manager.disable()
        let last = try Data(contentsOf: url)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: last) as? [String: Any])
        XCTAssertEqual(object["registrationState"] as? String, "disabled")
        manager.recordLiveActivityState(isRunning: false)
        XCTAssertEqual(try Data(contentsOf: url), last)
    }

    func testClearingLocalRecordsRemovesTheLastWakeAndBothFiles() async throws {
        let diagnostics = URL.temporaryDirectory.appendingPathComponent("wake-diagnostics-\(UUID().uuidString).json")
        let wake = URL.temporaryDirectory.appendingPathComponent("wake-receipt-\(UUID().uuidString).json")
        defer { for url in [diagnostics, wake] { try? FileManager.default.removeItem(at: url) } }
        let store = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore())
        let defaults = makeDefaults()
        let manager = CodexiOSPushRegistrationManager(
            store: store, defaults: defaults, session: makeSession(), diagnosticsFileURL: diagnostics,
            wakeReceiptFileURL: wake, registerForRemoteNotifications: {})
        CodexiOSPushURLProtocolStub.handler = { Self.response(for: $0, status: 201) }
        await manager.enable()
        await manager.didRegister(deviceToken: Data([1, 2, 3]))
        try XCTUnwrap(manager.recordWake(receivedAt: .now, outcome: "refreshed")).write(to: wake)
        await manager.disable()

        manager.clearLocalRecords()

        XCTAssertNil(manager.lastWake)
        XCTAssertNil(manager.registeredAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: diagnostics.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: wake.path))
        let relaunched = CodexiOSPushRegistrationManager(
            store: store, defaults: defaults, session: makeSession(), diagnosticsFileURL: diagnostics,
            wakeReceiptFileURL: wake, registerForRemoteNotifications: {})
        XCTAssertNil(relaunched.lastWake)
        XCTAssertNil(relaunched.registeredAt)
    }

    func testSilentPushDeadlineCompletesExactlyOnce() async throws {
        let completed = expectation(description: "silent-push completion")
        var results: [UIBackgroundFetchResult] = []

        CodexiOSSilentPushWakeRunner.run(timeout: .milliseconds(10)) {
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                // Simulate URLSession respecting the deadline cancellation.
            }
            return .newData
        } completion: { result in
            results.append(result)
            completed.fulfill()
        }

        await fulfillment(of: [completed], timeout: 1)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(results, [.failed])
    }

    /// The instants count elapsed time, so there is no wall clock here that a correction could move.
    func testSilentPushThrottleCoalescesConcurrentAndRecentWakes() {
        let throttle = CodexiOSSilentPushWakeThrottle()
        let start = ContinuousClock.now

        XCTAssertTrue(throttle.begin(now: start))
        XCTAssertFalse(throttle.begin(now: start.advanced(by: .seconds(60))))

        throttle.finish()
        XCTAssertFalse(throttle.begin(now: start.advanced(by: .seconds(59))))
        XCTAssertTrue(throttle.begin(now: start.advanced(by: .seconds(60))))
    }

    private func makeManager(
        store: CodexiOSPushRegistrationStore = CodexiOSPushRegistrationStore(backend: InMemorySecureDataStore()),
        defaults: UserDefaults
    ) -> CodexiOSPushRegistrationManager {
        CodexiOSPushRegistrationManager(
            store: store, defaults: defaults,
            session: makeSession(), diagnosticsFileURL: nil, registrationRetryDelay: .milliseconds(1),
            registerForRemoteNotifications: {})
    }

    /// Hands over the tokens in this order and returns while the first request still waits for its answer.
    private func handOver(
        _ tokens: [[UInt8]], to manager: CodexiOSPushRegistrationManager
    ) async throws -> [Task<Void, Never>] {
        var callbacks: [Task<Void, Never>] = []
        let deadline = Date().addingTimeInterval(3)
        for token in tokens {
            let earlier = handedOver
            callbacks.append(Task {
                handedOver += 1
                await manager.didRegister(deviceToken: Data(token))
            })
            // Both sides stay on the main actor, so a counted callback has also recorded its token.
            while handedOver == earlier {
                guard Date() < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        return callbacks
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "CodexiOSPushRegistrationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CodexiOSPushURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    private static func response(
        for request: URLRequest, status: Int, headers: [String: String]? = nil
    ) -> (HTTPURLResponse, Data) {
        (
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!,
            Data()
        )
    }

    /// The bytes as they were saved. A decoded record no longer shows an added field.
    private static func storedRegistration(in backend: InMemorySecureDataStore) throws -> Data {
        try XCTUnwrap(backend.load(service: "com.magrathean.CodexexApp.iOS", account: "apns-wake-registration"))
    }

    /// Only the two random values, in the formats that the relay accepts. It refuses every other format with 401.
    private static func isExactRegistrationRecord(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              Set(object.keys) == ["installationID", "installationSecret"],
              let installationID = object["installationID"], let secret = object["installationSecret"]
        else { return false }
        return installationID.range(
            of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression) != nil
            && secret.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil
    }

    /// Also used by the service tests.
    nonisolated static func bodyData(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

/// A relay that holds each registration until the test answers it, or answers at once with the listed codes.
/// Requests arrive on a thread of URLSession, so its records are behind a lock.
private final class HeldRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [String] = []
    private var accepted: [String] = []
    private var held: [String] = []
    private var immediateAnswers: [Int] = []

    init() {
        CodexiOSPushURLProtocolStub.handler = { [self] request in
            let body = CodexiOSPushRegistrationTests.bodyData(from: request) ?? Data()
            let token = try JSONDecoder().decode([String: String].self, from: body)["deviceToken"] ?? ""
            let status: Int? = lock.withLock {
                received.append(token)
                guard immediateAnswers.isEmpty == false else {
                    held.append(token)
                    return nil
                }
                let status = immediateAnswers.removeFirst()
                if status == 201 { accepted.append(token) }
                return status
            }
            guard let status else { return nil }
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data())
        }
    }

    /// The tokens of all requests, in the order in which they arrived.
    var tokens: [String] { lock.withLock { received } }
    /// The last one is what the relay holds.
    var acceptedTokens: [String] { lock.withLock { accepted } }

    /// Without codes, later requests are held again.
    func answerAtOnce(_ statuses: [Int]) { lock.withLock { immediateAnswers = statuses } }

    func waitForRequest() async throws {
        let deadline = Date().addingTimeInterval(3)
        while CodexiOSPushURLProtocolStub.pendingRequestCount == 0 {
            guard Date() < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Answers the held request, and any later one at once with the listed codes.
    func answerNext(status: Int, thenAtOnce later: [Int] = []) async throws {
        try await waitForRequest()
        lock.withLock {
            immediateAnswers = later
            let token = held.removeFirst()
            if status == 201 { accepted.append(token) }
        }
        CodexiOSPushURLProtocolStub.completeNextPendingRequest(status: status)
    }
}

final class CodexiOSPushURLProtocolStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data)?)?
    /// Called once a request without a reply from `handler` is in the queue, so that a test can answer it at once.
    nonisolated(unsafe) static var onPending: (() -> Void)?
    /// Requests are added on a thread of URLSession and answered by the test.
    private static let pendingLock = NSLock()
    nonisolated(unsafe) private static var pendingProtocols: [CodexiOSPushURLProtocolStub] = []

    nonisolated static var pendingRequestCount: Int { pendingLock.withLock { pendingProtocols.count } }

    nonisolated static func completeNextPendingRequest(status: Int, headers: [String: String]? = nil) {
        let next = pendingLock.withLock { pendingProtocols.isEmpty ? nil : pendingProtocols.removeFirst() }
        guard let protocolStub = next else {
            XCTFail("No request is waiting for an answer.")
            return
        }
        let response = HTTPURLResponse(
            url: protocolStub.request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        protocolStub.client?.urlProtocol(protocolStub, didReceive: response, cacheStoragePolicy: .notAllowed)
        protocolStub.client?.urlProtocolDidFinishLoading(protocolStub)
    }

    nonisolated static func reset() {
        handler = nil
        onPending = nil
        pendingLock.withLock { pendingProtocols.removeAll() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.unsupportedURL) }
            guard let (response, data) = try handler(request) else {
                Self.pendingLock.withLock { Self.pendingProtocols.append(self) }
                Self.onPending?()
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
