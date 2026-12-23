#if os(macOS)
import AppKit
import Observation
import SwiftUI

struct PopupStatusCardView: View {
    @Bindable var model: CodexMenuBarModel

    var body: some View {
        if let code = model.authDeviceCode {
            PopupPlainSection {
                CodexDeviceCodeCallout(
                    code: code,
                    message: model.lastError ?? model.authStatusMessage,
                    isChecking: model.isSigningIn,
                    isCancelling: model.isCancellingPendingSignIn,
                    canOpenBrowser: model.authVerificationURL != nil,
                    canCheck: model.canCheckPendingChatGPTSignIn || model.isSigningIn,
                    openBrowser: { model.openAuthVerificationPage() },
                    copyCode: { model.copyAuthCode() },
                    checkStatus: { model.checkPendingChatGPTSignIn() },
                    cancel: { model.cancelPendingChatGPTSignIn() }
                )
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Text(model.statusCardTitle)
                        .font(.headline)
                        .foregroundStyle(statusTint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    Spacer(minLength: 8)

                    CodexStateBadge(
                        kind: model.designStateBadgeKind,
                        monochrome: usesMonochromeRecoveryPresentation
                    )
                }

                Text(model.statusCardMessage)
                    .font(.callout)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                if model.isRefreshing {
                    PopupLoadingBar(monochrome: usesMonochromeRecoveryPresentation)
                        .padding(.top, 1)
                        .accessibilityLabel("Loading quota")
                }

                if shouldShowActionRow {
                    actionRow
                        .padding(.top, 1)
                }
            }
        }
    }

    private var statusTint: Color {
        usesMonochromeRecoveryPresentation ? .primary : model.designStateBadgeKind.tint
    }

    private var usesMonochromeRecoveryPresentation: Bool {
        guard model.snapshot == nil else { return false }
        return model.lastError != nil || (
            model.hasResolvedAuthState && model.isSignedIn == false
        )
    }

    private var shouldShowActionRow: Bool {
        model.previewModeEnabled || (
            model.isSignedIn == false
                && model.hasResolvedAuthState
                && model.authDeviceCode == nil
                && model.isAuthBusy == false
        )
    }

    @ViewBuilder
    private var actionRow: some View {
        if model.previewModeEnabled {
            HStack(spacing: 8) {
                PopupActionButton(title: "Leave Preview", tone: .primary) {
                    model.disablePreviewMode()
                }
                .keyboardShortcut(.defaultAction)

                PopupActionButton(title: "Refresh", tone: .secondary) {
                    Task { await model.refreshNow(manual: true) }
                }
                .disabled(model.isRefreshing)
            }
        } else if model.isSignedIn == false {
            HStack(spacing: 8) {
                PopupActionButton(title: "Sign In", tone: .secondary, isDefaultAction: true) {
                    model.startChatGPTSignIn(opensBrowser: false)
                }
                .disabled(model.canStartChatGPTSignIn == false)

                PopupActionButton(title: "Sample Data", tone: .secondary) {
                    model.enablePreviewMode()
                }
            }
        }
    }
}

private struct PopupActionButton: View {
    enum Tone {
        case primary
        case secondary
    }

    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let tone: Tone
    var isDefaultAction = false
    let action: () -> Void

    var body: some View {
        PopupAppKitButton(
            title: title,
            systemImage: nil,
            tone: tone == .primary ? .primary : .secondary,
            minimumWidth: 92,
            accessibilityIdentifier: nil,
            isEnabled: isEnabled,
            isDefaultAction: isDefaultAction,
            action: action
        )
        .frame(maxWidth: .infinity, minHeight: GlassTokens.pillHeight)
    }
}
#endif
