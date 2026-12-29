import CodexMeterCore
import CryptoKit
import Foundation
import UIKit
import Observation

enum CodexiOSPushRegistrationState: String {
    case disabled, pending, registered

    var title: String {
        switch self {
        case .disabled: "Disabled"
        case .pending: "Pending"
        case .registered: "Registered"
        }
    }
}

struct CodexiOSPushWakeReceipt: Codable, Equatable {
    let receivedAt: TimeInterval
    let recordedAt: TimeInterval
    let outcome: String
    let snapshotCapturedAt: TimeInterval?
    let appState: String?
    let protectedDataAvailable: Bool?

    /// The receipt outlives launches and Live Activities, so the text names the day and the age.
    func summary(now: Date = .now) -> String {
        let label = switch outcome {
        case "refreshed": "Refreshed"
        case "received": "Received"
        case "coalesced": "Coalesced"
        case "no-active-activity": "Activity ended"
        case "skipped": "Skipped"
        case "timed-out": "Timed out"
        default: "Refresh failed"
        }
        let recorded = Date(timeIntervalSince1970: recordedAt)
        return "\(label) · \(CodexTimeText.dayAndClock(recorded, now: now)) · \(CodexTimeText.relativeDuration(from: now, to: recorded))"
    }
}

@MainActor
protocol CodexiOSPushRegistering {
    func enable() async
    func disable() async
    func didRegister(deviceToken: Data) async
    /// Part of resetting the app, after `disable()`.
    func clearLocalRecords()
}

extension CodexiOSPushRegistering {
    func clearLocalRecords() {}
}

struct CodexiOSPushRegistrationRecord: Codable, Equatable, Sendable {
    let installationID: String
    let installationSecret: String
}

struct CodexiOSPushRegistrationStore: Sendable {
    private let backend: any CodexiOSSecureDataStoring
    private let service = "com.magrathean.CodexexApp.iOS"
    private let account = "apns-wake-registration"

    init(backend: any CodexiOSSecureDataStoring = CodexiOSKeychainDataStore()) {
        self.backend = backend
    }

    func load() throws -> CodexiOSPushRegistrationRecord? {
        guard let data = try backend.load(service: service, account: account) else { return nil }
        return try JSONDecoder().decode(CodexiOSPushRegistrationRecord.self, from: data)
    }

    func save(_ record: CodexiOSPushRegistrationRecord) throws {
        try backend.save(
            JSONEncoder().encode(record),
            service: service,
            account: account,
            accessibility: .afterFirstUnlockThisDeviceOnly
        )
    }

    func clear() throws {
        try backend.remove(service: service, account: account)
    }
}

@MainActor
@Observable
final class CodexiOSPushRegistrationManager: CodexiOSPushRegistering {
    private static let endpoint = URL(string: "https://push.magrathean.uk/v1/codexex/installations/")!
    private static let enabledKey = "ios.liveActivity.pushWakeEnabled"
    private static let requestTimeout: TimeInterval = 10
    private static let registeredAtKey = "ios.liveActivity.pushRegisteredAt"
    private static let registeredTokenHashKey = "ios.liveActivity.pushRegisteredTokenHash"
    /// The relay can drop an installation without telling the app, so an unchanged token is sent again after a day.
    private static let registrationRenewalInterval: TimeInterval = 24 * 60 * 60
    private static let registrationStateKey = "ios.liveActivity.pushRegistrationState"
    private static let wakeReceiptKey = "ios.liveActivity.lastWakeReceipt"
    private static let testWakeCooldownKey = "ios.liveActivity.testWakeCooldownUntil"
    static let wakeReceiptFileURL = URL.cachesDirectory.appending(path: "CodexexAPNsWake.json")

    private(set) var registrationState: CodexiOSPushRegistrationState = .disabled
    private(set) var registeredAt: Date?
    private(set) var lastWake: CodexiOSPushWakeReceipt?
    private(set) var isRequestingTestWake = false
    private(set) var isTestWakeCoolingDown = false
    private var testWakeCooldownTask: Task<Void, Never>?
    private(set) var testWakeStatus: String?
    private var isLiveActivityRunning: Bool?
    private var lastRequestMethod: String?
    private var lastHTTPStatus: Int?
    private var lastRequestAt: Date?
    private var lastTestWakeHTTPStatus: Int?
    #if DEBUG
    private var debugTestPhase: String?
    func recordDebugTestPhase(_ phase: String) {
        debugTestPhase = phase
        writeDiagnostics()
    }
    #endif
    private let diagnosticsFileURL: URL?
    private let wakeReceiptFileURL: URL?

    private let store: CodexiOSPushRegistrationStore
    private let defaults: UserDefaults
    private let session: URLSession
    private let registerForRemoteNotifications: @MainActor @Sendable () -> Void
    private let registrationRetryDelay: Duration
    private var operationTail: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var registrationFailureCount = 0
    /// The relay's Retry-After. Opening the app or a new device token does not register before it.
    private var registrationRetryNotBefore: Date?
    /// Kept in memory only. The keychain record deliberately contains only the
    /// opaque installation credential, never the APNs token.
    private var pendingDeviceToken: String?
    private var desiredStateVersion = 0

    init(
        store: CodexiOSPushRegistrationStore = CodexiOSPushRegistrationStore(),
        defaults: UserDefaults = .standard,
        session: URLSession = .shared,
        diagnosticsFileURL: URL? = URL.cachesDirectory.appending(path: "CodexexAPNsDiagnostics.json"),
        wakeReceiptFileURL: URL? = CodexiOSPushRegistrationManager.wakeReceiptFileURL,
        registrationRetryDelay: Duration = .seconds(30),
        registerForRemoteNotifications: @escaping @MainActor @Sendable () -> Void = {
            UIApplication.shared.registerForRemoteNotifications()
        }
    ) {
        self.store = store
        self.defaults = defaults
        self.session = session
        self.diagnosticsFileURL = diagnosticsFileURL
        self.wakeReceiptFileURL = wakeReceiptFileURL
        self.registrationRetryDelay = registrationRetryDelay
        self.registerForRemoteNotifications = registerForRemoteNotifications
        if let diagnosticsFileURL,
           let data = try? Data(contentsOf: diagnosticsFileURL), data.count <= 4_096,
           let previous = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let method = previous["lastRequestMethod"] as? String, ["PUT", "POST", "DELETE"].contains(method) {
                lastRequestMethod = method
            }
            if let status = previous["lastHTTPStatus"] as? Int, (100...599).contains(status) { lastHTTPStatus = status }
            if let time = previous["lastRequestAt"] as? Double, time.isFinite { lastRequestAt = Date(timeIntervalSince1970: time) }
        }
        registeredAt = defaults.object(forKey: Self.registeredAtKey) as? Date
        if let data = defaults.data(forKey: Self.wakeReceiptKey) {
            lastWake = try? JSONDecoder().decode(CodexiOSPushWakeReceipt.self, from: data)
        }
        if defaults.bool(forKey: Self.enabledKey) {
            registrationState = defaults.string(forKey: Self.registrationStateKey) == CodexiOSPushRegistrationState.registered.rawValue
                && registeredAt.map { Date().timeIntervalSince($0) < 30 * 24 * 60 * 60 } == true
                ? .registered : .pending
        }
        publishDiagnostics()
        if let deadline = defaults.object(forKey: Self.testWakeCooldownKey) as? Date, deadline > Date() {
            startTestWakeCooldown(until: deadline)
        }
    }

    func enable() async {
        // Recovery may run in both the foreground and a background wake. An
        // already-enabled recovery must not invalidate an in-flight retry.
        let wasEnabled = defaults.bool(forKey: Self.enabledKey)
        defaults.set(true, forKey: Self.enabledKey)
        if wasEnabled == false {
            desiredStateVersion &+= 1
            setRegistrationState(.pending)
        }
        registerForRemoteNotifications()
    }

    func disable() async {
        // A repeated removal keeps the version. A new one would make the first removal forget to clear
        // the record, and the relay would receive the same request again.
        let wasEnabled = defaults.bool(forKey: Self.enabledKey)
        if wasEnabled { desiredStateVersion &+= 1 }
        defaults.set(false, forKey: Self.enabledKey)
        defaults.removeObject(forKey: Self.registeredTokenHashKey)
        setRegistrationState(.disabled)
        // The last write until wakes are enabled again, so the file does not keep an old state.
        if wasEnabled { writeDiagnostics() }
        testWakeStatus = nil
        pendingDeviceToken = nil
        endRegistrationRetries()
        let stateVersion = desiredStateVersion
        await enqueueOperation { [weak self] in
            guard let self,
                  self.desiredStateVersion == stateVersion,
                  self.defaults.bool(forKey: Self.enabledKey) == false,
                  let record = try? self.store.load()
            else {
                return
            }

            do {
                try await self.unregister(record)
                guard self.desiredStateVersion == stateVersion,
                      self.defaults.bool(forKey: Self.enabledKey) == false,
                      let currentRecord = try? self.store.load(),
                      currentRecord == record
                else {
                    return
                }
                try self.store.clear()
            } catch {
                // Retain the opaque record so a later stop can retry deletion.
            }
        }
    }

    func didRegister(deviceToken: Data) async {
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        guard deviceToken.isEmpty == false else { return }
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard isAlreadyRegistered(token) == false else { return }
        pendingDeviceToken = token
        let stateVersion = desiredStateVersion

        await registerPendingDeviceToken(token, stateVersion: stateVersion)
    }

    /// iOS hands over the same token at each opening and wake. The relay needs it again only once in a while.
    private func isAlreadyRegistered(_ token: String) -> Bool {
        guard registrationState == .registered, pendingDeviceToken == nil, let registeredAt,
              defaults.string(forKey: Self.registeredTokenHashKey) == Self.tokenHash(token) else { return false }
        return (0..<Self.registrationRenewalInterval).contains(Date().timeIntervalSince(registeredAt))
    }

    private static func tokenHash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func didFailRemoteRegistration() {
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        setRegistrationState(.pending)
    }

    func requestTestWake() async {
        guard !isRequestingTestWake, !isTestWakeCoolingDown, registrationState == .registered,
              defaults.bool(forKey: Self.enabledKey) else { return }
        isRequestingTestWake = true
        testWakeStatus = nil
        let stateVersion = desiredStateVersion
        defer { isRequestingTestWake = false }
        do {
            guard let record = try store.load() else { throw URLError(.userAuthenticationRequired) }
            let request = Self.request("POST", for: record, action: "wake")
            recordRequest(method: "POST", response: nil)
            let (data, response) = try await session.data(for: request)
            recordRequest(method: "POST", response: response)
            if (response as? HTTPURLResponse)?.statusCode == 429 {
                guard stateVersion == desiredStateVersion, defaults.bool(forKey: Self.enabledKey) else { return }
                startTestWakeCooldown(until: Date().addingTimeInterval(60))
                testWakeStatus = "Wait a minute before testing again."
                return
            }
            struct Acknowledgement: Decodable { let requested: Bool; let delaySeconds: Int }
            guard let http = response as? HTTPURLResponse, http.statusCode == 202,
                  let acknowledgement = try? JSONDecoder().decode(Acknowledgement.self, from: data),
                  acknowledgement.requested, (1...60).contains(acknowledgement.delaySeconds)
            else { throw URLError(.badServerResponse) }
            guard stateVersion == desiredStateVersion, defaults.bool(forKey: Self.enabledKey) else { return }
            // The server records delivery after its delay; include that delay
            // and a margin before offering another test.
            startTestWakeCooldown(until: Date().addingTimeInterval(90))
            testWakeStatus = "Requested · return to the Home Screen for \(acknowledgement.delaySeconds) seconds."
        } catch {
            guard stateVersion == desiredStateVersion, defaults.bool(forKey: Self.enabledKey) else { return }
            testWakeStatus = "Test request failed. Try again later."
        }
    }

    private func startTestWakeCooldown(until deadline: Date) {
        isTestWakeCoolingDown = true
        defaults.set(deadline, forKey: Self.testWakeCooldownKey)
        testWakeCooldownTask?.cancel()
        testWakeCooldownTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            guard let self else { return }
            self.isTestWakeCoolingDown = false
            self.testWakeStatus = nil
            self.defaults.removeObject(forKey: Self.testWakeCooldownKey)
            self.publishDiagnostics()
        }
        publishDiagnostics()
    }

    /// Local timestamps and outcome only; no account, token, quota, or installation ID.
    func recordWake(receivedAt: Date, outcome: String, snapshotCapturedAt: Date? = nil,
                    appState: String? = nil, protectedDataAvailable: Bool? = nil) -> Data? {
        let receipt = CodexiOSPushWakeReceipt(receivedAt: receivedAt.timeIntervalSince1970,
            recordedAt: Date().timeIntervalSince1970, outcome: outcome,
            snapshotCapturedAt: snapshotCapturedAt?.timeIntervalSince1970,
            appState: appState, protectedDataAvailable: protectedDataAvailable)
        guard let data = try? JSONEncoder().encode(receipt) else { return nil }
        lastWake = receipt
        defaults.set(data, forKey: Self.wakeReceiptKey)
        publishDiagnostics()
        return data
    }

    func recordLiveActivityState(isRunning: Bool) {
        isLiveActivityRunning = isRunning
        publishDiagnostics()
    }

    func clearLocalRecords() {
        testWakeCooldownTask?.cancel()
        testWakeCooldownTask = nil
        isTestWakeCoolingDown = false
        testWakeStatus = nil
        lastWake = nil
        registeredAt = nil
        isLiveActivityRunning = nil
        lastRequestMethod = nil
        lastHTTPStatus = nil
        lastRequestAt = nil
        lastTestWakeHTTPStatus = nil
        for key in [Self.wakeReceiptKey, Self.registeredAtKey, Self.registeredTokenHashKey, Self.testWakeCooldownKey] {
            defaults.removeObject(forKey: key)
        }
        for url in [diagnosticsFileURL, wakeReceiptFileURL].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func recordRequest(method: String, response: URLResponse?) {
        lastRequestMethod = method
        lastHTTPStatus = (response as? HTTPURLResponse)?.statusCode
        if method == "POST" { lastTestWakeHTTPStatus = lastHTTPStatus }
        lastRequestAt = Date()
        publishDiagnostics()
    }

    /// The file only helps to examine background updates, so nothing is written while they are off.
    private func publishDiagnostics() {
        guard defaults.bool(forKey: Self.enabledKey) else { return }
        writeDiagnostics()
    }

    private func writeDiagnostics() {
        guard let diagnosticsFileURL else { return }
        var value: [String: Any] = [
            "registrationState": registrationState.rawValue,
            "recordedAt": Date().timeIntervalSince1970,
        ]
        let application = UIApplication.shared
        switch application.applicationState {
        case .active: value["currentAppState"] = "active"
        case .inactive: value["currentAppState"] = "inactive"
        case .background: value["currentAppState"] = "background"
        @unknown default: value["currentAppState"] = "unknown"
        }
        switch application.backgroundRefreshStatus {
        case .available: value["backgroundRefreshStatus"] = "available"
        case .denied: value["backgroundRefreshStatus"] = "denied"
        case .restricted: value["backgroundRefreshStatus"] = "restricted"
        @unknown default: value["backgroundRefreshStatus"] = "unknown"
        }
        value["currentProtectedDataAvailable"] = application.isProtectedDataAvailable
        value["lowPowerModeEnabled"] = ProcessInfo.processInfo.isLowPowerModeEnabled
        if let isLiveActivityRunning { value["isLiveActivityRunning"] = isLiveActivityRunning }
        if let registeredAt { value["registeredAt"] = registeredAt.timeIntervalSince1970 }
        if let lastRequestMethod { value["lastRequestMethod"] = lastRequestMethod }
        if let lastHTTPStatus { value["lastHTTPStatus"] = lastHTTPStatus }
        if let lastTestWakeHTTPStatus { value["lastTestWakeHTTPStatus"] = lastTestWakeHTTPStatus }
        if let lastRequestAt { value["lastRequestAt"] = lastRequestAt.timeIntervalSince1970 }
        #if DEBUG
        if let debugTestPhase { value["debugTestPhase"] = debugTestPhase }
        #endif
        if let lastWake {
            value["lastWakeReceivedAt"] = lastWake.receivedAt
            value["lastWakeRecordedAt"] = lastWake.recordedAt
            value["lastWakeOutcome"] = lastWake.outcome
            if let appState = lastWake.appState { value["lastWakeAppState"] = appState }
            if let protectedDataAvailable = lastWake.protectedDataAvailable { value["lastWakeProtectedDataAvailable"] = protectedDataAvailable }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys) else { return }
        try? data.write(to: diagnosticsFileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func setRegistrationState(_ state: CodexiOSPushRegistrationState) {
        registrationState = state
        defaults.set(state.rawValue, forKey: Self.registrationStateKey)
        publishDiagnostics()
    }

    /// Called by the bounded retry task. A token is retried only while the corresponding Live Activity
    /// remains enabled. Opening the app does not come here: `enable()` asks iOS for the token again.
    private func retryPendingRegistration() async {
        guard defaults.bool(forKey: Self.enabledKey), let pendingDeviceToken else { return }
        await registerPendingDeviceToken(
            pendingDeviceToken,
            stateVersion: desiredStateVersion
        )
    }

    private func registerPendingDeviceToken(_ token: String, stateVersion: Int) async {
        await enqueueOperation { [weak self] in
            guard let self,
                  self.desiredStateVersion == stateVersion,
                  self.defaults.bool(forKey: Self.enabledKey),
                  // iOS can hand over a token again, or another one, while a request is running. Only the latest
                  // is still wanted, and nothing is after the relay has accepted it.
                  self.pendingDeviceToken == token,
                  self.registrationRetryNotBefore.map({ $0 <= Date() }) ?? true
            else {
                return
            }

            let record: CodexiOSPushRegistrationRecord
            if let existing = try? self.store.load() {
                record = existing
            } else {
                guard let secret = try? CodexiOSSecureRandom.flowID() else { return }
                record = CodexiOSPushRegistrationRecord(
                    installationID: UUID().uuidString.lowercased(),
                    installationSecret: secret
                )
            }
            do {
                try self.store.save(record)
                try await self.register(record, deviceToken: token)
                guard self.desiredStateVersion == stateVersion,
                      self.defaults.bool(forKey: Self.enabledKey) else {
                    return
                }
                // The relay holds this token now, also when iOS has handed over another one meanwhile.
                self.registeredAt = Date()
                self.defaults.set(self.registeredAt, forKey: Self.registeredAtKey)
                self.defaults.set(Self.tokenHash(token), forKey: Self.registeredTokenHashKey)
                guard self.pendingDeviceToken == token else { return }
                self.pendingDeviceToken = nil
                self.setRegistrationState(.registered)
                self.endRegistrationRetries()
            } catch {
                guard self.desiredStateVersion == stateVersion,
                      self.defaults.bool(forKey: Self.enabledKey) else {
                    return
                }
                let refusal = error as? RegistrationRefusal
                let isLatestToken = self.pendingDeviceToken == token
                // The waiting time of the relay holds for every token, so one that replaced this one waits as well.
                // Any other failure concerns only the replaced token, and the newer one goes out next.
                guard isLatestToken || refusal?.retryAfter != nil else { return }
                self.scheduleRegistrationRetry(after: refusal, isLatestToken: isLatestToken)
                guard self.pendingDeviceToken != nil else { return }
                self.setRegistrationState(.pending)
            }
        }
    }

    /// Waits twice as long after each failure, up to an hour, and at least as long as the relay asks.
    /// After a permanent refusal of the latest token only a foreground entry or a new device token tries again.
    private func scheduleRegistrationRetry(after refusal: RegistrationRefusal?, isLatestToken: Bool) {
        retryTask?.cancel()
        retryTask = nil
        registrationRetryNotBefore = refusal?.retryAfter
        guard refusal?.isPermanent != true || isLatestToken == false else { return }
        let backoff = min(registrationRetryDelay * (1 << registrationFailureCount), Duration.seconds(3_600))
        registrationFailureCount = min(registrationFailureCount + 1, 7)
        let delay = max(backoff, Duration.seconds(refusal?.retryAfter?.timeIntervalSinceNow ?? 0))
        retryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            self?.registrationRetryNotBefore = nil
            await self?.retryPendingRegistration()
        }
    }

    private func endRegistrationRetries() {
        retryTask?.cancel()
        retryTask = nil
        registrationFailureCount = 0
        registrationRetryNotBefore = nil
    }

    private func enqueueOperation(_ operation: @escaping @MainActor () async -> Void) async {
        let precedingOperation = operationTail
        let nextOperation = Task { @MainActor in
            await precedingOperation?.value
            await operation()
        }
        operationTail = nextOperation
        await nextOperation.value
    }

    private func register(_ record: CodexiOSPushRegistrationRecord, deviceToken: String) async throws {
        var request = Self.request("PUT", for: record)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([
            "deviceToken": deviceToken,
            "environment": Self.environment,
        ])
        recordRequest(method: "PUT", response: nil)
        let (_, response) = try await session.data(for: request)
        recordRequest(method: "PUT", response: response)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            throw RegistrationRefusal(status: http.statusCode, retryAfter: CodexiOSService.retryAfter(from: http))
        }
    }

    private struct RegistrationRefusal: Error {
        let status: Int
        let retryAfter: Date?

        /// The same request cannot succeed later, unlike after a time-out or a rate limit.
        var isPermanent: Bool {
            (400..<500).contains(status) && [408, 425, 429].contains(status) == false
        }
    }

    private func unregister(_ record: CodexiOSPushRegistrationRecord) async throws {
        let request = Self.request("DELETE", for: record)
        recordRequest(method: "DELETE", response: nil)
        let (_, response) = try await session.data(for: request)
        recordRequest(method: "DELETE", response: response)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    private static func request(
        _ method: String, for record: CodexiOSPushRegistrationRecord, action: String? = nil
    ) -> URLRequest {
        var url = endpoint.appending(path: record.installationID)
        if let action { url.append(path: action) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = requestTimeout
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(record.installationSecret)", forHTTPHeaderField: "Authorization")
        // URLSession would otherwise add the device's preferred languages.
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        return request
    }

    private static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }
}

@MainActor
let codexiOSSharedPushRegistrationManager = CodexiOSPushRegistrationManager()
