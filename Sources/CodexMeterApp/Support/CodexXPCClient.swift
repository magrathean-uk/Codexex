#if os(macOS)
import Foundation
import CodexMeterCore

protocol CodexServiceClient: Sendable {
    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse
    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart
    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult
    func cancelChatGPTSignIn(flowID: String) async throws
    func signOut() async throws
    func cancelPendingOperations()
}

extension CodexServiceClient {
    func cancelChatGPTSignIn(flowID: String) async throws {
        throw NSError(
            domain: "CodexServiceClient",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Cancelling pending sign-in is unavailable."]
        )
    }

    func cancelPendingOperations() {}
}

/// The part of an XPC connection that the client uses, so that a test can stand in for the service.
protocol CodexXPCConnecting {
    func proxy(_ onError: @escaping @Sendable (any Error) -> Void) -> Any
    func invalidate()
}

private struct CodexLiveXPCConnection: CodexXPCConnecting {
    let connection: NSXPCConnection

    func proxy(_ onError: @escaping @Sendable (any Error) -> Void) -> Any {
        connection.remoteObjectProxyWithErrorHandler { onError($0) }
    }

    func invalidate() { connection.invalidate() }
}

final class CodexXPCClient: CodexServiceClient, @unchecked Sendable {
    /// Opens a connection. The closure it gets reports that the connection is interrupted or invalid.
    typealias Connect = (_ onFailure: @escaping @Sendable () -> Void) -> any CodexXPCConnecting

    /// The service ends each of its requests within 30 seconds, and a check makes at most a few of them.
    /// So only a silent service, or a Keychain question that nobody answers during a sign-in, takes this long.
    static let answerLimit: TimeInterval = 120
    static let silenceMessage = "The sign-in service did not answer. Try again."

    private let queue = DispatchQueue(label: "Codexex.xpc.client")
    private let connect: Connect
    private let answerLimit: TimeInterval
    private var connection: (any CodexXPCConnecting)?
    /// Counts the connections, so that a late failure of an earlier one leaves the current one open.
    private var connectionID: UInt64 = 0

    init(answerLimit: TimeInterval = CodexXPCClient.answerLimit, connect: @escaping Connect = CodexXPCClient.openConnection) {
        self.answerLimit = answerLimit
        self.connect = connect
    }

    deinit {
        connection?.invalidate()
    }

    func fetchSnapshotResponse() async throws -> CodexServiceSnapshotResponse {
        let data = try await dataReply { service, reply in
            service.fetchSnapshot(reply: reply)
        }
        return try Self.decoder.decode(CodexServiceSnapshotResponse.self, from: data)
    }

    func beginChatGPTSignIn() async throws -> CodexDeviceAuthStart {
        let data = try await dataReply { service, reply in
            service.beginChatGPTSignIn(reply: reply)
        }
        return try Self.decoder.decode(CodexDeviceAuthStart.self, from: data)
    }

    func completeChatGPTSignIn(flowID: String) async throws -> CodexDeviceAuthPollResult {
        let data = try await dataReply { service, reply in
            service.completeChatGPTSignIn(flowID: flowID, reply: reply)
        }
        return try Self.decoder.decode(CodexDeviceAuthPollResult.self, from: data)
    }

    func cancelChatGPTSignIn(flowID: String) async throws {
        try await errorOnlyReply { service, reply in
            service.cancelChatGPTSignIn(flowID: flowID, reply: reply)
        }
    }

    func signOut() async throws {
        try await errorOnlyReply { service, reply in
            service.signOut(reply: reply)
        }
    }

    func cancelPendingOperations() {
        queue.async { [weak self] in
            // Without a connection there is nothing to cancel.
            guard let self, let connection = self.connection else { return }
            let connectionID = self.connectionID
            guard let service = connection.proxy({ error in
                CodexLog.helper.error("xpc cancel failed message=\(error.localizedDescription, privacy: .public)")
                self.invalidateConnection(connectionID)
            }) as? CodexXPCServiceProtocol else {
                self.invalidateConnection(connectionID)
                return
            }
            // Keep the XPC connection alive. The service serializes this reset
            // before later sends; invalidating here could tear down a request
            // that was queued immediately after cancellation.
            service.cancelPendingOperations(reply: {})
        }
    }

    private static let decoder = JSONDecoder()

    private func dataReply(
        _ operation: @escaping @Sendable (CodexXPCServiceProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let reply = CodexXPCReplyBox<Data>(continuation)
            queue.async { [weak self] in
                guard let self else {
                    reply.resume(throwing: Self.helperError("XPC client was released."))
                    return
                }

                do {
                    let service = try self.serviceProxyLocked { error in
                        reply.resume(throwing: error)
                    }
                    self.endLocked(reply, afterSilenceOf: self.connectionID)
                    operation(service) { data, message in
                        if let message {
                            reply.resume(throwing: Self.helperError(message))
                            return
                        }
                        guard let data else {
                            reply.resume(throwing: Self.helperError("XPC service returned no data."))
                            return
                        }
                        reply.resume(returning: data)
                    }
                } catch {
                    reply.resume(throwing: error)
                }
            }
        }
    }

    private func errorOnlyReply(
        _ operation: @escaping @Sendable (CodexXPCServiceProtocol, @escaping @Sendable (String?) -> Void) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let reply = CodexXPCReplyBox<Void>(continuation)
            queue.async { [weak self] in
                guard let self else {
                    reply.resume(throwing: Self.helperError("XPC client was released."))
                    return
                }

                do {
                    let service = try self.serviceProxyLocked { error in
                        reply.resume(throwing: error)
                    }
                    self.endLocked(reply, afterSilenceOf: self.connectionID)
                    operation(service) { message in
                        if let message {
                            reply.resume(throwing: Self.helperError(message))
                        } else {
                            reply.resume(returning: ())
                        }
                    }
                } catch {
                    reply.resume(throwing: error)
                }
            }
        }
    }

    /// Gives up on a call without an answer, and on its connection, so that the next call opens a new one.
    /// The service still finishes and saves what it is doing: all its connections share one view of the sign-in.
    private func endLocked<T>(_ reply: CodexXPCReplyBox<T>, afterSilenceOf connectionID: UInt64) {
        queue.asyncAfter(deadline: .now() + answerLimit) { [weak self] in
            guard let caller = reply.take() else { return }
            CodexLog.helper.error("xpc call ended without an answer")
            // Queue this first, so that a retry by the caller does not use the silent connection.
            self?.invalidateConnection(connectionID)
            caller.resume(throwing: Self.helperError(Self.silenceMessage))
        }
    }

    private func serviceProxyLocked(errorHandler: @escaping @Sendable (Error) -> Void) throws -> CodexXPCServiceProtocol {
        let connection = connectionLocked()
        let connectionID = self.connectionID
        guard let service = connection.proxy({ error in
            // Queue this first, so that a retry by the caller does not use the failed connection.
            self.invalidateConnection(connectionID)
            errorHandler(error)
        }) as? CodexXPCServiceProtocol else {
            throw Self.helperError("XPC service proxy is unavailable.")
        }
        return service
    }

    private func connectionLocked() -> any CodexXPCConnecting {
        if let connection {
            return connection
        }

        self.connectionID &+= 1
        let connectionID = self.connectionID
        let connection = connect { [weak self] in
            self?.invalidateConnection(connectionID)
        }
        self.connection = connection
        return connection
    }

    private static func openConnection(onFailure: @escaping @Sendable () -> Void) -> any CodexXPCConnecting {
        let connection = NSXPCConnection(serviceName: "com.magrathean.CodexexApp.CodexexXPCService")
        connection.remoteObjectInterface = NSXPCInterface(with: CodexXPCServiceProtocol.self)
        connection.interruptionHandler = {
            CodexLog.helper.error("xpc connection interrupted")
            onFailure()
        }
        connection.invalidationHandler = onFailure
        connection.resume()
        return CodexLiveXPCConnection(connection: connection)
    }

    private func invalidateConnection(_ failedID: UInt64) {
        queue.async { [weak self] in
            guard let self, self.connectionID == failedID else { return }
            self.connection?.invalidate()
            self.connection = nil
        }
    }

    private static func helperError(_ message: String) -> NSError {
        NSError(
            domain: "CodexXPCClient",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: CodexSensitiveRedactor.redacted(message)]
        )
    }
}

private final class CodexXPCReplyBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        take()?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        take()?.resume(throwing: error)
    }

    /// Nil once the call has had its answer.
    func take() -> CheckedContinuation<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let continuation = self.continuation
        self.continuation = nil
        return continuation
    }
}
#endif
