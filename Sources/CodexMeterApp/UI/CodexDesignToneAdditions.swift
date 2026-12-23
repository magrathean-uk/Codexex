#if os(macOS)
import SwiftUI

extension CodexMenuBarModel {
    var designStateBadgeKind: CodexStateBadgeKind {
        if previewModeEnabled { return .preview }
        if lastError == nil,
           isSignedIn == false,
           hasResolvedAuthState,
           authDeviceCode == nil,
           isSigningIn == false {
            return .signedOut
        }
        if lastError != nil { return snapshot == nil ? .error : .stale }
        if authDeviceCode != nil || isSigningIn { return .waiting }
        if isDataStale { return .stale }
        // Live is a confirmed connection with a reading; anything unresolved is still waiting.
        guard isSignedIn, hasResolvedAuthState, snapshot != nil else { return .waiting }
        return .live
    }
}
#endif
