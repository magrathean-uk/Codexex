#if os(macOS)
import Foundation

/// Decides when the popup host is fitted. Model observation only ever marks the popup stale
/// while it is closed; the fit runs when it opens or, while visible, when what it shows changes
/// size. The state is read lazily so a closed popup does no work for background updates.
@MainActor
final class CodexPopupFitCoordinator<State: Equatable> {
    private let isShown: () -> Bool
    private let currentState: () -> State
    private let performFit: (_ forPresentation: Bool) -> Void

    private var lastFitState: State?
    private var isStale = true

    /// Number of times the host was actually fitted.
    private(set) var fitCount = 0
    /// Number of observation events that were deferred because the popup was closed.
    private(set) var deferredCount = 0

    init(
        isShown: @escaping () -> Bool,
        currentState: @escaping () -> State,
        performFit: @escaping (_ forPresentation: Bool) -> Void
    ) {
        self.isShown = isShown
        self.currentState = currentState
        self.performFit = performFit
    }

    /// A model input that can change the popup changed.
    func modelChanged() {
        guard isShown() else {
            isStale = true
            deferredCount += 1
            return
        }
        fitIfNeeded(forPresentation: false, force: false)
    }

    /// The visible content reported a different real height (disclosure, wrapped error).
    func contentSizeChanged() {
        guard isShown() else {
            isStale = true
            deferredCount += 1
            return
        }
        fitIfNeeded(forPresentation: false, force: true)
    }

    /// Called just before the popup is shown.
    func willPresent() {
        fitIfNeeded(forPresentation: true, force: false)
    }

    private func fitIfNeeded(forPresentation: Bool, force: Bool) {
        let state = currentState()
        if force == false, isStale == false, state == lastFitState { return }
        lastFitState = state
        isStale = false
        fitCount += 1
        performFit(forPresentation)
    }
}
#endif
