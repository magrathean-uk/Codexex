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
    /// The kinds of the installed widgets (`MonitoringWidgetStore.quotaKind` and `apiKind`).
    func installedWidgetKinds() async -> Set<String>
    func currentSnapshot() -> MonitoringWidgetSnapshot?
}

extension CodexiOSWidgetPublishing {
    func currentSnapshot() -> MonitoringWidgetSnapshot? { nil }
    func installedWidgetKinds() async -> Set<String> {
        await hasInstalledWidgets() ? [MonitoringWidgetStore.quotaKind, MonitoringWidgetStore.apiKind] : []
    }
    func publish(_ update: MonitoringWidgetUpdate) {
        publish(MonitoringWidgetSnapshot.merged(current: currentSnapshot(), update: update))
    }
}

@MainActor
struct CodexiOSWidgetPublisher: CodexiOSWidgetPublishing {
    private let store = MonitoringWidgetStore()

    func publish(_ value: MonitoringWidgetSnapshot) {
        publish(value, replacing: store.load())
    }

    private func publish(_ value: MonitoringWidgetSnapshot, replacing current: MonitoringWidgetSnapshot?) {
        guard current != value, (try? store.save(value)) == true else { return }
        for kind in MonitoringWidgetSnapshot.changedKinds(from: current, to: value) {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    func publish(_ update: MonitoringWidgetUpdate) {
        // Every publish carries the current discreet preference so widgets never lag behind it.
        var update = update
        if update.discreet == nil { update.discreet = CodexDiscreetPreference.isEnabled() }
        let current = store.load()
        let value = MonitoringWidgetSnapshot.merged(current: current, update: update)
        // Keep the second chance to read if the file was unavailable during the merge.
        publish(value, replacing: current ?? store.load())
    }

    func clear() { publish(.empty) }
    func currentSnapshot() -> MonitoringWidgetSnapshot? { store.load() }

    func hasInstalledWidgets() async -> Bool { await installedWidgetKinds().isEmpty == false }

    func installedWidgetKinds() async -> Set<String> {
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                let kinds: Set<String> = [MonitoringWidgetStore.quotaKind, MonitoringWidgetStore.apiKind]
                // Without an answer, assume both widgets: a needless check is better than ending the background updates.
                let installed = (try? result.get()).map { widgets in kinds.intersection(widgets.map(\.kind)) }
                continuation.resume(returning: installed ?? kinds)
            }
        }
    }
}
