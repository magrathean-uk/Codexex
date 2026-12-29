import Foundation

public enum CodexRateLimitPayloadMapper {
    public static func snapshot(
        from data: Data,
        capturedAt: Date = Date(),
        executablePath: String = "iOS",
        account: CodexAccount
    ) throws -> CodexSnapshot {
        let payload = try JSONDecoder().decode(WhamUsagePayload.self, from: data)
        return snapshot(
            from: payload,
            capturedAt: capturedAt,
            executablePath: executablePath,
            account: account
        )
    }

    private static func snapshot(
        from payload: WhamUsagePayload,
        capturedAt: Date,
        executablePath: String,
        account: CodexAccount
    ) -> CodexSnapshot {
        let limits: [CodexRawQuotaLimit] = [
            makeLimit(
                id: "codex",
                name: nil,
                details: payload.rateLimit,
                credits: payload.credits,
                usageBlock: payload.usageBlock,
                capturedAt: capturedAt
            )
        ]

        return CodexQuotaSnapshotBuilder.snapshot(
            capturedAt: capturedAt,
            executablePath: executablePath,
            account: CodexAccount(
                authType: account.authType,
                email: account.email,
                planType: payload.knownPlanType?.uppercased() ?? account.planType,
                workspaceHash: account.workspaceHash
            ),
            rawLimits: limits
        )
    }

    private static func makeLimit(
        id: String,
        name: String?,
        details: RateLimitDetails?,
        credits: CreditsPayload?,
        usageBlock: CodexUsageBlock?,
        capturedAt: Date
    ) -> CodexRawQuotaLimit {
        let primary = window(from: details?.primaryWindow, capturedAt: capturedAt)
        let secondary = window(from: details?.secondaryWindow, capturedAt: capturedAt)
        let rejectedWindows = [
            primary == nil ? details?.primaryWindow : nil,
            secondary == nil ? details?.secondaryWindow : nil
        ].compactMap { $0 }
        let fallback: CodexUntaggedQuotaWindowFallback?
        if rejectedWindows.contains(where: { ($0.limitWindowSeconds ?? 0) > 0 }) {
            fallback = .disabled
        } else if !rejectedWindows.isEmpty,
                  let primaryPayload = details?.primaryWindow,
                  let secondaryPayload = details?.secondaryWindow,
                  (primaryPayload.limitWindowSeconds ?? 0) <= 0,
                  (secondaryPayload.limitWindowSeconds ?? 0) <= 0 {
            fallback = .positional
        } else if !rejectedWindows.isEmpty || details?.hasUnreadableWindow == true {
            // Places nothing differently, but records that the reading lacks a window that the reply had.
            fallback = .disabled
        } else {
            fallback = nil
        }

        return CodexRawQuotaLimit(
            id: id,
            rawLimitName: name,
            primary: primary,
            secondary: secondary,
            credits: credits.map {
                CodexCredits(
                    hasCredits: $0.hasCredits,
                    unlimited: $0.unlimited,
                    balance: $0.balance
                )
            },
            untaggedWindowFallback: fallback,
            usageBlock: usageBlock
        )
    }

    private static func window(
        from payload: WindowPayload?,
        capturedAt: Date
    ) -> CodexRawQuotaWindow? {
        guard let payload, let usedPercent = payload.usedPercent, usedPercent.isFinite, usedPercent >= 0 else { return nil }
        // Zero or less stands for "not known", not for a reset that has already passed.
        let resetAt = payload.resetAt.flatMap { $0 > 0 ? displayableDate(Date(timeIntervalSince1970: $0)) : nil }
            ?? payload.resetAfterSeconds.flatMap {
                $0 > 0 ? displayableDate(capturedAt.addingTimeInterval(TimeInterval($0))) : nil
            }
        let durationMinutes = payload.limitWindowSeconds.flatMap { seconds -> Int? in
            guard seconds > 0 else { return nil }
            return Int(ceil(Double(seconds) / 60.0))
        }

        return CodexRawQuotaWindow(
            usedPercent: usedPercent,
            windowDurationMinutes: durationMinutes,
            resetsAt: resetAt
        )
    }

    /// Beyond the year 9999 the value is no date, and the text that shows it could not be built.
    private static func displayableDate(_ date: Date) -> Date? {
        (0 ... 253_402_300_799).contains(date.timeIntervalSince1970) ? date : nil
    }
}

private struct WhamUsagePayload: Decodable {
    let planType: String?
    let rateLimit: RateLimitDetails?
    let credits: CreditsPayload?
    let reachedType: ReachedTypePayload?
    let spendControl: SpendControlPayload?

    enum CodingKeys: String, CodingKey {
        case planType = "plan_type"
        case rateLimit = "rate_limit"
        case credits
        case reachedType = "rate_limit_reached_type"
        case spendControl = "spend_control"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        planType = container.decodeIfReadable(String.self, forKey: .planType)
        rateLimit = try container.decodeIfPresent(RateLimitDetails.self, forKey: .rateLimit)
        credits = container.decodeIfReadable(CreditsPayload.self, forKey: .credits)
        reachedType = container.decodeIfReadable(ReachedTypePayload.self, forKey: .reachedType)
        spendControl = container.decodeIfReadable(SpendControlPayload.self, forKey: .spendControl)
    }

    var knownPlanType: String? {
        guard let planType, planType.isEmpty == false, planType != "unknown" else { return nil }
        return planType
    }

    /// The reached type names the cause more closely than the spending flag, so it comes first.
    var usageBlock: CodexUsageBlock? {
        switch reachedType?.type {
        case "rate_limit_reached": return .rateLimit
        case "workspace_owner_credits_depleted", "workspace_member_credits_depleted": return .workspaceCredits
        case "workspace_owner_usage_limit_reached", "workspace_member_usage_limit_reached": return .workspaceLimit
        default: return spendControl?.reached == true ? .spendLimit : nil
        }
    }
}

private struct ReachedTypePayload: Decodable {
    let type: String
}

private struct SpendControlPayload: Decodable {
    let reached: Bool
}

private struct RateLimitDetails: Decodable {
    let primaryWindow: WindowPayload?
    let secondaryWindow: WindowPayload?
    /// The reply had a window here, but not in a form that can be read. One that is null or absent does not count.
    let hasUnreadableWindow: Bool

    enum CodingKeys: String, CodingKey {
        case primaryWindow = "primary_window"
        case secondaryWindow = "secondary_window"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        primaryWindow = container.decodeIfReadable(WindowPayload.self, forKey: .primaryWindow)
        secondaryWindow = container.decodeIfReadable(WindowPayload.self, forKey: .secondaryWindow)
        func isUnreadable(_ window: WindowPayload?, _ key: CodingKeys) -> Bool {
            window == nil && container.contains(key) && (try? container.decodeNil(forKey: key)) != true
        }
        hasUnreadableWindow = isUnreadable(primaryWindow, .primaryWindow) || isUnreadable(secondaryWindow, .secondaryWindow)
    }
}

private struct WindowPayload: Decodable {
    let usedPercent: Double?
    let limitWindowSeconds: Int?
    let resetAfterSeconds: Int?
    let resetAt: TimeInterval?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case limitWindowSeconds = "limit_window_seconds"
        case resetAfterSeconds = "reset_after_seconds"
        case resetAt = "reset_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        usedPercent = try container.decodeLossyDouble(forKey: .usedPercent)
        limitWindowSeconds = try container.decodeLossyInt(forKey: .limitWindowSeconds)
        resetAfterSeconds = try container.decodeLossyInt(forKey: .resetAfterSeconds)
        resetAt = try container.decodeLossyDouble(forKey: .resetAt)
    }
}

private struct CreditsPayload: Decodable {
    let hasCredits: Bool
    let unlimited: Bool
    let balance: String?

    enum CodingKeys: String, CodingKey {
        case hasCredits = "has_credits"
        case unlimited
        case balance
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasCredits = (try? container.decode(Bool.self, forKey: .hasCredits)) ?? false
        unlimited = (try? container.decode(Bool.self, forKey: .unlimited)) ?? false
        balance = try container.decodeLossyString(forKey: .balance)
    }
}

private extension KeyedDecodingContainer {
    /// A part with an unexpected type counts as missing, so that it cannot discard the rest of the reply.
    func decodeIfReadable<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        try? decode(type, forKey: key)
    }

    func decodeLossyDouble(forKey key: Key) throws -> Double? {
        if let value = try? decode(Double.self, forKey: key) {
            return value
        }
        if let value = try? decode(Int.self, forKey: key) {
            return Double(value)
        }
        if let value = try? decode(String.self, forKey: key) {
            return Double(value)
        }
        return nil
    }

    func decodeLossyInt(forKey key: Key) throws -> Int? {
        if let value = try? decode(Int.self, forKey: key) {
            return value
        }
        if let value = try? decode(Double.self, forKey: key) {
            return Int(exactly: value.rounded(.towardZero))
        }
        if let value = try? decode(String.self, forKey: key) {
            return Int(value)
        }
        return nil
    }

    func decodeLossyString(forKey key: Key) throws -> String? {
        if let value = try? decode(String.self, forKey: key) {
            return value
        }
        if let value = try? decode(Double.self, forKey: key) {
            return "\(value)"
        }
        if let value = try? decode(Int.self, forKey: key) {
            return "\(value)"
        }
        return nil
    }
}
