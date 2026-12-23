#if os(macOS)
import Foundation
import CodexMeterCore

@objc protocol CodexXPCServiceProtocol {
    func fetchSnapshot(reply: @escaping @Sendable (Data?, String?) -> Void)
    func beginChatGPTSignIn(reply: @escaping @Sendable (Data?, String?) -> Void)
    func completeChatGPTSignIn(flowID: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func cancelChatGPTSignIn(flowID: String, reply: @escaping @Sendable (String?) -> Void)
    func signOut(reply: @escaping @Sendable (String?) -> Void)
    func cancelPendingOperations(reply: @escaping @Sendable () -> Void)
}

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

final class CodexXPCClient: CodexServiceClient, @unchecked Sendable {
    private let queue = DispatchQueue(label: "Codexex.xpc.client")
    private let serviceName = "com.magrathean.CodexexApp.CodexexXPCService"
    private var connection: NSXPCConnection?
    /// Counts the connections, so that a late failure of an earlier one leaves the current one open.
    private var connectionID: UInt64 = 0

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
            guard let service = connection.remoteObjectProxyWithErrorHandler({ error in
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

    private func serviceProxyLocked(errorHandler: @escaping @Sendable (Error) -> Void) throws -> CodexXPCServiceProtocol {
        let connection = connectionLocked()
        let connectionID = self.connectionID
        guard let service = connection.remoteObjectProxyWithErrorHandler({ error in
            // Queue this first, so that a retry by the caller does not use the failed connection.
            self.invalidateConnection(connectionID)
            errorHandler(error)
        }) as? CodexXPCServiceProtocol else {
            throw Self.helperError("XPC service proxy is unavailable.")
        }
        return service
    }

    private func connectionLocked() -> NSXPCConnection {
        if let connection {
            return connection
        }

        self.connectionID &+= 1
        let connectionID = self.connectionID
        let connection = NSXPCConnection(serviceName: serviceName)
        connection.remoteObjectInterface = NSXPCInterface(with: CodexXPCServiceProtocol.self)
        connection.interruptionHandler = { [weak self] in
            CodexLog.helper.error("xpc connection interrupted")
            self?.invalidateConnection(connectionID)
        }
        connection.invalidationHandler = { [weak self] in
            self?.invalidateConnection(connectionID)
        }
        connection.resume()
        self.connection = connection
        return connection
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

    private func take() -> CheckedContinuation<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let continuation = self.continuation
        self.continuation = nil
        return continuation
    }
}
#endif
