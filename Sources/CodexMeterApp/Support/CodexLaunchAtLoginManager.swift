#if os(macOS)
import ServiceManagement

struct CodexLaunchAtLoginChangeResult {
    let isEnabled: Bool
    let errorMessage: String?
    /// macOS keeps the login item off until the person allows it in System Settings.
    var requiresApproval = false
}

/// What macOS says about the login item.
struct CodexLoginItemStatus: Equatable, Sendable {
    let isEnabled: Bool
    let requiresApproval: Bool
}

enum CodexLaunchAtLoginManager {
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> CodexLaunchAtLoginChangeResult {
        var errorMessage: String?

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        let actual = isEnabled
        CodexAppSettingsStore().setLaunchAtLoginEnabled(actual)
        return CodexLaunchAtLoginChangeResult(
            isEnabled: actual, errorMessage: errorMessage,
            requiresApproval: enabled && SMAppService.mainApp.status == .requiresApproval)
    }

    static var status: CodexLoginItemStatus {
        let status = SMAppService.mainApp.status
        return CodexLoginItemStatus(isEnabled: status == .enabled, requiresApproval: status == .requiresApproval)
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// macOS keeps the login item, also while it still waits for approval.
    static var isRegistered: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }
}
#endif
