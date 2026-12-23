import Foundation
import WidgetKit
import CodexMeterCore

@MainActor
protocol CodexiOSWidgetPublishing {
    func publish(_ value: MonitoringWidgetSnapshot)
    /// Merges one refresh into the stored value, touching only the sources it checked.
    func publish(_ update: MonitoringWidgetUpdate)
    func clear()
    func hasInstalledWidgets() async -> Bool
    func currentSnapshot() -> MonitoringWidgetSnapshot?
}

extension CodexiOSWidgetPublishing {
    func currentSnapshot() -> MonitoringWidgetSnapshot? { nil }
    func publish(_ update: MonitoringWidgetUpdate) {
        publish(MonitoringWidgetSnapshot.merged(current: currentSnapshot(), update: update))
    }
}

@MainActor
struct CodexiOSWidgetPublisher: CodexiOSWidgetPublishing {
    private let store = MonitoringWidgetStore()

    func publish(_ value: MonitoringWidgetSnapshot) {
        let current = store.load()
        guard current != value, (try? store.save(value)) == true else { return }
        for kind in MonitoringWidgetSnapshot.changedKinds(from: current, to: value) {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    func publish(_ update: MonitoringWidgetUpdate) {
        // Every publish carries the current discreet preference so widgets never lag behind it.
        var update = update
        if update.discreet == nil { update.discreet = CodexDiscreetPreference.isEnabled() }
        publish(MonitoringWidgetSnapshot.merged(current: store.load(), update: update))
    }

    func clear() { publish(.empty) }
    func currentSnapshot() -> MonitoringWidgetSnapshot? { store.load() }

    func hasInstalledWidgets() async -> Bool {
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                let kinds = [MonitoringWidgetStore.quotaKind, MonitoringWidgetStore.apiKind]
                // Without an answer, assume a widget: a needless check is better than ending the background updates.
                let installed = (try? result.get().contains { kinds.contains($0.kind) }) ?? true
                continuation.resume(returning: installed)
            }
        }
    }
}
