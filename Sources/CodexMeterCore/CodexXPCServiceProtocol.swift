#if os(macOS)
import Foundation

/// The calls between the Mac app and its XPC service. Both build their interface from this one.
@objc public protocol CodexXPCServiceProtocol {
    func fetchSnapshot(reply: @escaping @Sendable (Data?, String?) -> Void)
    func beginChatGPTSignIn(reply: @escaping @Sendable (Data?, String?) -> Void)
    func completeChatGPTSignIn(flowID: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func cancelChatGPTSignIn(flowID: String, reply: @escaping @Sendable (String?) -> Void)
    func signOut(reply: @escaping @Sendable (String?) -> Void)
    func cancelPendingOperations(reply: @escaping @Sendable () -> Void)
}
#endif
