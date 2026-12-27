import Foundation
import CodexMeterCore

final class CodexXPCServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        if CodexXPCClientIdentityRequirement.allowsDevelopmentBypass() {
            NSLog("Codexex XPC code-signing requirement disabled for debug development.")
        } else {
            newConnection.setCodeSigningRequirement(CodexXPCClientIdentityRequirement.mainAppRequirement)
        }
        newConnection.exportedInterface = NSXPCInterface(with: CodexXPCServiceProtocol.self)
        newConnection.exportedObject = CodexXPCService()
        newConnection.resume()
        return true
    }
}

/// Runs the calls of one connection one after another, in the order received. An outstanding reply
/// also keeps the process from being ended as idle.
final class CodexXPCService: NSObject, CodexXPCServiceProtocol, @unchecked Sendable {
    private let session: any CodexAccountSession
    private let lock = NSLock()
    /// The last call that was received. Guarded by `lock`, as is `unfinished`.
    private var tail: Task<Void, Never>?
    /// The calls that a cancel can reach, oldest first.
    private var unfinished: [(id: UUID, task: Task<Void, Never>)] = []

    init(session: any CodexAccountSession = CodexMacAccountSession()) {
        self.session = session
    }

    func fetchSnapshot(reply: @escaping @Sendable (Data?, String?) -> Void) {
        enqueueDataOperation(reply: reply) { [session] in
            try JSONEncoder().encode(try await session.fetchSnapshot())
        }
    }

    func beginChatGPTSignIn(reply: @escaping @Sendable (Data?, String?) -> Void) {
        enqueueDataOperation(reply: reply) { [session] in
            try JSONEncoder().encode(try await session.beginSignIn())
        }
    }

    func completeChatGPTSignIn(flowID: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        enqueueDataOperation(reply: reply) { [session] in
            let safeFlowID = try CodexXPCRequestGuards.validatedFlowID(flowID)
            return try JSONEncoder().encode(try await session.pollSignIn(flowID: safeFlowID))
        }
    }

    func cancelChatGPTSignIn(flowID: String, reply: @escaping @Sendable (String?) -> Void) {
        enqueueErrorOnlyOperation(reply: reply) { [session] in
            try await session.cancelSignIn(flowID: try CodexXPCRequestGuards.validatedFlowID(flowID))
        }
    }

    func signOut(reply: @escaping @Sendable (String?) -> Void) {
        enqueueErrorOnlyOperation(reply: reply) { [session] in
            try await session.signOut()
        }
    }

    func cancelPendingOperations(reply: @escaping @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        // Only the running call. The reply waits for it to unwind, and later calls wait for the reply.
        unfinished.first?.task.cancel()
        let previous = tail
        tail = Task {
            await previous?.value
            reply()
        }
    }

    private func enqueueDataOperation(
        reply: @escaping @Sendable (Data?, String?) -> Void,
        operation: @escaping @Sendable () async throws -> Data
    ) {
        enqueue {
            do {
                try Task.checkCancellation()
                let data = try await operation()
                return { reply(data, nil) }
            } catch {
                let message = CodexXPCRequestGuards.redactedError(error)
                return { reply(nil, message) }
            }
        }
    }

    /// A sign-out and a cancel run even when they were cancelled: they only remove.
    private func enqueueErrorOnlyOperation(
        reply: @escaping @Sendable (String?) -> Void,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        enqueue {
            do {
                try await operation()
                return { reply(nil) }
            } catch {
                let message = CodexXPCRequestGuards.redactedError(error)
                return { reply(message) }
            }
        }
    }

    /// `operation` returns its reply. A cancel no longer reaches a call whose reply is on its way.
    private func enqueue(_ operation: @escaping @Sendable () async -> @Sendable () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let previous = tail
        let id = UUID()
        let task = Task { [self] in
            await previous?.value
            let reply = await operation()
            finish(id)
            reply()
        }
        tail = task
        unfinished.append((id: id, task: task))
    }

    private func finish(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        unfinished.removeAll { $0.id == id }
    }
}
