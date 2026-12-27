import Foundation
import CodexMeterCore

typealias CodexiOSService = CodexSignInService
typealias CodexiOSError = CodexSignInError
typealias CodexiOSRetryMetadata = CodexRetryMetadata
typealias CodexiOSSnapshotOutcome = CodexSnapshotOutcome
typealias CodexiOSDeviceAuthStart = CodexDeviceAuthStart
typealias CodexiOSPollResult = CodexPollResult
typealias CodexiOSTokens = CodexSignInTokens

typealias CodexiOSSecureRandom = CodexSecureRandom
typealias CodexiOSSecureAccessibility = CodexSecureAccessibility
typealias CodexiOSSecureDataStoring = CodexSecureDataStoring
typealias CodexiOSKeychainDataStore = CodexKeychainDataStore
typealias CodexiOSKeychainSaveStateMachine = CodexKeychainSaveStateMachine
typealias CodexiOSSignInExpiryMarker = CodexSignInExpiryMarker
typealias CodexiOSTokenStore = CodexTokenStore
typealias CodexiOSPendingAuthRecord = CodexPendingAuthRecord
typealias CodexiOSApprovedAuthRecord = CodexApprovedAuthRecord
typealias CodexiOSPendingAuthStore = CodexPendingAuthStore
typealias CodexiOSCredentialRefreshResult = CodexCredentialRefreshResult
typealias CodexiOSPendingAuthResumeAction = CodexPendingAuthResumeAction
typealias CodexiOSCredentialCoordinator = CodexCredentialCoordinator

private let codexiOSKeychainService = "com.magrathean.CodexexApp.iOS"

private let codexiOSBackgroundActivity: CodexActivity = { name in
    let assertion = await CodexiOSBackgroundAssertion(name: name)
    return { await assertion.end() }
}

extension CodexSignInExpiryMarker {
    static var key: String { "ios.signInExpired" }

    init(suiteName: String? = nil) {
        self.init(key: Self.key, suiteName: suiteName)
    }
}

extension CodexTokenStore {
    init(backend: any CodexSecureDataStoring = CodexKeychainDataStore()) {
        self.init(backend: backend, service: codexiOSKeychainService)
    }
}

extension CodexPendingAuthStore {
    init(backend: any CodexSecureDataStoring = CodexKeychainDataStore()) {
        self.init(backend: backend, service: codexiOSKeychainService)
    }
}

extension CodexCredentialCoordinator {
    static let shared = CodexCredentialCoordinator(beginActivity: codexiOSBackgroundActivity)
}

extension CodexSignInService {
    init(
        session: URLSession = CodexSignInService.makeSession(),
        keychain: CodexTokenStore = CodexTokenStore(),
        pendingStore: CodexPendingAuthStore = CodexPendingAuthStore(),
        credentialCoordinator: CodexCredentialCoordinator = .shared,
        expiryMarker: CodexSignInExpiryMarker = CodexSignInExpiryMarker()
    ) {
        self.init(
            client: Client(
                userAgent: "codexex-ios",
                executablePath: "Codexex iOS",
                quotaRequestTimeout: CodexSignInService.requestTimeout
            ),
            session: session,
            keychain: keychain,
            pendingStore: pendingStore,
            credentialCoordinator: credentialCoordinator,
            expiryMarker: expiryMarker,
            beginActivity: codexiOSBackgroundActivity
        )
    }
}

extension CodexSignInService: CodexiOSServiceProtocol {}
