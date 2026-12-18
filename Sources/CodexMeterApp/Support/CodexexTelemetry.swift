import Foundation
import MagratheanTelemetry

/// Codexex's crash reports and usage statistics (magrathean-telemetry). Always on and anonymous; the only gate is
/// Magrathean's remote kill switch (G, 17 December 2026). There is no in-app setting.
enum CodexexTelemetry {
    /// GlitchTip project `codexex` on crash.magrathean.uk. A DSN is a public client key: it only lets the app submit.
    static let crashDSN = "https://46cb48c92cab4dd49440a0566e910c4e@crash.magrathean.uk/3"

    /// The Umami website for `codexex` on data.magrathean.uk.
    static let websiteID = "5a786220-9acd-42b9-bd87-f6f49b400319"

    @MainActor
    static func start() {
        removeRetiredCrashStore()
        Telemetry.start(.init(
            app: "codexex", crashDSN: crashDSN,
            usage: .init(app: "codexex", appName: "Codexex", websiteID: websiteID)))
    }

    /// Call when the app comes to the foreground: counts the day's `active` and sends a due batch.
    @MainActor
    static func sceneBecameActive() {
        Telemetry.shared?.sceneBecameActive()
    }

    // MARK: Usage events (catalogue: stats-collector/catalogue.yaml)

    /// How the app is set up, once a day. Never accounts, usage numbers or balances.
    @MainActor
    static func recordSetup(signedIn: Bool, apiKey: Bool, liveActivity: Bool?, refreshSeconds: Int?) {
        let mode: String
        switch (signedIn, apiKey) {
        case (true, true): mode = "both"
        case (false, true): mode = "api"
        case (true, false): mode = "subscription"
        case (false, false): return
        }
        var data: [String: UsageValue] = ["mode": .string(mode)]
        #if os(macOS)
        data["platform"] = "macos"
        #else
        data["platform"] = "ios"
        #endif
        if let liveActivity { data["live_activity"] = .bool(liveActivity) }
        if let refreshSeconds {
            let refresh = [60: "1m", 300: "5m", 900: "15m", 1800: "30m", 3600: "60m"][refreshSeconds] ?? "manual"
            data["refresh"] = .string(refresh)
        }
        Telemetry.daily("setup", data)
    }

    /// Before the crash backend, development builds kept MetricKit payloads in Application Support. Nothing reads
    /// them any more, so they are deleted once.
    private static func removeRetiredCrashStore() {
        let flag = "magrathean.telemetry.retiredCrashStoreRemoved"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("CrashDiagnostics", isDirectory: true))
        }
    }
}
