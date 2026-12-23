import Foundation
import MagratheanTelemetry

/// Codexex's crash reports and usage statistics (magrathean-telemetry). Always on and anonymous; the only gate is
/// Magrathean's remote kill switch (G, 17 December 2026). There is no in-app setting.
enum CodexexTelemetry {
    /// GlitchTip project `codexex` on crash.magrathean.uk. A DSN is a public client key: it only lets the app submit.
    static let crashDSN = "https://46cb48c92cab4dd49440a0566e910c4e@crash.magrathean.uk/3"

    /// The Umami website for `codexex` on data.magrathean.uk.
    static let websiteID = "5a786220-9acd-42b9-bd87-f6f49b400319"

    /// Whether this process hosts unit tests, on the Mac or iOS. A test run reports nothing.
    static var isHostingTests: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }

    @MainActor
    static func start() {
        guard isHostingTests == false else { return }
        Telemetry.start(.init(
            app: "codexex", crashDSN: crashDSN,
            usage: .init(app: "codexex", appName: "Codexex", websiteID: websiteID)))
    }

    /// Call each time the app comes to the foreground, the first time after launch included: counts the day's `active`
    /// and sends a due batch. `start` does neither.
    @MainActor
    static func sceneBecameActive() {
        Telemetry.shared?.sceneBecameActive()
    }

    /// Reads Magrathean's remote switch again without counting a day of use.
    @MainActor
    static func refreshSwitch() async {
        await Telemetry.shared?.refresh()
    }

    // MARK: Usage events (catalogue: stats-collector/catalogue.yaml)

    /// How the app is set up, once a day. Never accounts, usage numbers or balances. No refresh interval means that
    /// automatic refresh is off.
    @MainActor
    static func recordSetup(signedIn: Bool, apiKey: Bool, liveActivity: Bool?, refreshSeconds: Int?) {
        guard let data = setupData(signedIn: signedIn, apiKey: apiKey, liveActivity: liveActivity,
                                   refreshSeconds: refreshSeconds) else { return }
        Telemetry.daily("setup", data)
    }

    /// The values of the `setup` event. The package drops a text value that is not one short token of letters, digits
    /// and `<>+_-`, so each new value also goes into the test of this function.
    static func setupData(signedIn: Bool, apiKey: Bool, liveActivity: Bool?,
                          refreshSeconds: Int?) -> [String: UsageValue]? {
        let mode: String
        switch (signedIn, apiKey) {
        case (true, true): mode = "both"
        case (false, true): mode = "api"
        case (true, false): mode = "subscription"
        case (false, false): return nil
        }
        var data: [String: UsageValue] = ["mode": .string(mode)]
        #if os(macOS)
        data["platform"] = "macos"
        #else
        data["platform"] = "ios"
        #endif
        if let liveActivity { data["live_activity"] = .bool(liveActivity) }
        data["refresh"] = .string(refreshLabel(refreshSeconds))
        return data
    }

    static let refreshLabels = [60: "1m", 300: "5m", 600: "10m", 900: "15m", 1800: "30m", 3600: "60m"]

    static func refreshLabel(_ seconds: Int?) -> String {
        seconds.flatMap { refreshLabels[$0] } ?? "manual"
    }
}
