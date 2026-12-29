import Foundation

public enum CodexLocalUsageTranscriptParser {
    public static func entries(from data: Data, sourcePath: String) throws -> [CodexLocalUsageEntry] {
        guard let text = String(data: data, encoding: .utf8) else {
            return []
        }

        var state = CodexLocalUsageParserState()
        var entries: [CodexLocalUsageEntry] = []
        text.enumerateLines { line, _ in
            if let entry = consume(
                lineData: Data(line.utf8),
                sourcePath: sourcePath,
                state: &state
            ) {
                entries.append(entry)
            }
        }
        return entries
    }

    static func consume(
        lineData: Data,
        sourcePath: String,
        state: inout CodexLocalUsageParserState
    ) -> CodexLocalUsageEntry? {
        state.parsedLineCount += 1
        return state.consume(
            lineData: lineData,
            sourcePath: sourcePath,
            lineNumber: state.parsedLineCount
        )
    }
}

private extension CodexLocalUsageParserState {
    static let decoder = JSONDecoder()
    static let fractionalISO8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    static let plainISO8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    mutating func consume(
        lineData: Data,
        sourcePath: String,
        lineNumber: Int
    ) -> CodexLocalUsageEntry? {
        guard let raw = try? Self.decoder.decode(RawLine.self, from: lineData) else {
            return nil
        }

        if raw.type == "session_meta" {
            // A forked session starts with its own header; the history it copies repeats the parent's.
            guard sessionID == nil else { return nil }
            sessionID = raw.payload.id?.value?.boundedNonEmpty(maxCharacters: 512)
            forkedFromID = raw.payload.forkedFromID?.value?.boundedNonEmpty(maxCharacters: 512)
            projectPath = raw.payload.cwd?.value?.boundedNonEmpty(maxCharacters: 1_024) ?? projectPath
            return nil
        }

        if raw.type == "turn_context" {
            let nextTurnID = raw.payload.turnID?.value?.boundedNonEmpty(maxCharacters: 512) ?? turnID
            if nextTurnID != turnID {
                currentTurnCommandCount = 0
            }
            turnID = nextTurnID
            projectPath = raw.payload.cwd?.value?.boundedNonEmpty(maxCharacters: 1_024) ?? projectPath
            model = raw.payload.model?.value?.boundedNonEmpty(maxCharacters: 256) ?? model
            return nil
        }

        if raw.payload.type?.value == "exec_command_end",
           let currentTurn = raw.payload.turnID?.value?.boundedNonEmpty(maxCharacters: 512) ?? turnID {
            if currentTurn != turnID {
                turnID = currentTurn
                currentTurnCommandCount = 0
            }
            currentTurnCommandCount = codexSaturatingNonnegativeAdd(currentTurnCommandCount, 1)
            return nil
        }

        guard raw.payload.type?.value == "token_count",
              let timestamp = parseDate(raw.timestamp),
              let usage = raw.payload.info?.lastTokenUsage,
              usage.hasAnyTokens else {
            return nil
        }

        let tokens = usage.tokens
        let rowTotal = raw.payload.info?.totalTokenUsage?.cumulativeTotal
        let isRepeated = rowTotal != nil && rowTotal == cumulativeTotalTokens
        cumulativeTotalTokens = rowTotal
        // Codex writes the row again when only the limits have changed. The row after a compaction has
        // the same total as well, but it counts no tokens and tells how full the context is now.
        if isRepeated, tokens.totalTokens > 0 {
            return nil
        }

        let entryTurnID = raw.payload.turnID?.value?.boundedNonEmpty(maxCharacters: 512) ?? turnID
        let entrySessionID = raw.payload.sessionID?.value?.boundedNonEmpty(maxCharacters: 512)
            ?? sessionID
            ?? sessionIDFromSourcePath(sourcePath)
            ?? "\(sourcePath)#\(lineNumber)"
        let entryProjectPath = raw.payload.cwd?.value?.boundedNonEmpty(maxCharacters: 1_024) ?? projectPath
        let entryModel = raw.payload.model?.value?.boundedNonEmpty(maxCharacters: 256) ?? model ?? "unknown"
        var commandCount = 0
        if entryTurnID == turnID {
            // The summaries add up all rows, so a command belongs to one row only.
            commandCount = currentTurnCommandCount
            currentTurnCommandCount = 0
        }
        let contextWindowPercent = raw.payload.info?.modelContextWindow?.value.flatMap { window -> Double? in
            guard window > 0 else { return nil }
            return min(100, (Double(usage.contextTokens) / Double(window)) * 100)
        }

        let rawRateLimits = raw.payload.rateLimits?.value ?? raw.rateLimits?.value
        let rateLimits = rawRateLimits?.summary(contextWindowPercent: contextWindowPercent)
            ?? contextWindowPercent.map {
                CodexLocalRateLimits(primary: nil, secondary: nil, planType: nil, contextWindowPercent: $0)
            }

        return CodexLocalUsageEntry(
            id: "\(sourcePath)#\(lineNumber)",
            timestamp: timestamp,
            sessionID: entrySessionID,
            turnID: entryTurnID,
            projectPath: entryProjectPath,
            model: entryModel,
            tokens: tokens,
            sourcePath: sourcePath,
            commandCount: commandCount,
            rateLimits: rateLimits,
            cumulativeTotalTokens: rowTotal
        )
    }

    private func sessionIDFromSourcePath(_ sourcePath: String) -> String? {
        let last = URL(fileURLWithPath: sourcePath).lastPathComponent
        guard last.hasSuffix(".jsonl") else { return nil }
        return String(last.dropLast(".jsonl".count)).boundedNonEmpty(maxCharacters: 512)
    }

    private func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        guard let date = (try? Self.fractionalISO8601.parse(value)) ?? (try? Self.plainISO8601.parse(value)) else {
            return nil
        }
        // The date as the saved index gives it back, so that rows of one moment stay equal after a relaunch.
        return Date(timeIntervalSince1970: date.timeIntervalSince1970)
    }

}

/// An optional value that must not make the whole line, and the usage on it, unreadable.
/// Nil when it has another type.
private struct Readable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private struct RawLine: Decodable {
    let timestamp: String?
    let type: String?
    let payload: RawPayload
    let rateLimits: Readable<RawRateLimits>?

    enum CodingKeys: String, CodingKey {
        case timestamp
        case type
        case payload
        case rateLimits = "rate_limits"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try container.decodeIfPresent(String.self, forKey: .timestamp)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        payload = try container.decodeIfPresent(RawPayload.self, forKey: .payload) ?? RawPayload()
        rateLimits = try container.decodeIfPresent(Readable<RawRateLimits>.self, forKey: .rateLimits)
    }
}

private struct RawPayload: Decodable {
    let id: Readable<String>?
    let type: Readable<String>?
    let sessionID: Readable<String>?
    let forkedFromID: Readable<String>?
    let turnID: Readable<String>?
    let cwd: Readable<String>?
    let model: Readable<String>?
    let info: RawInfo?
    let rateLimits: Readable<RawRateLimits>?

    init(
        id: Readable<String>? = nil,
        type: Readable<String>? = nil,
        sessionID: Readable<String>? = nil,
        forkedFromID: Readable<String>? = nil,
        turnID: Readable<String>? = nil,
        cwd: Readable<String>? = nil,
        model: Readable<String>? = nil,
        info: RawInfo? = nil,
        rateLimits: Readable<RawRateLimits>? = nil
    ) {
        self.id = id
        self.type = type
        self.sessionID = sessionID
        self.forkedFromID = forkedFromID
        self.turnID = turnID
        self.cwd = cwd
        self.model = model
        self.info = info
        self.rateLimits = rateLimits
    }

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case sessionID = "session_id"
        case forkedFromID = "forked_from_id"
        case turnID = "turn_id"
        case cwd
        case model
        case info
        case rateLimits = "rate_limits"
    }
}

private struct RawInfo: Decodable {
    let lastTokenUsage: RawTokenUsage?
    let totalTokenUsage: RawTokenUsage?
    let modelContextWindow: Readable<Int>?

    enum CodingKeys: String, CodingKey {
        case lastTokenUsage = "last_token_usage"
        case totalTokenUsage = "total_token_usage"
        case modelContextWindow = "model_context_window"
    }
}

private struct RawTokenUsage: Decodable {
    let inputTokens: Int?
    let cachedInputTokens: Int?
    let outputTokens: Int?
    let reasoningOutputTokens: Int?
    let totalTokens: Int?

    var hasAnyTokens: Bool {
        contextTokens > 0
    }

    var contextTokens: Int {
        max(0, totalTokens ?? codexSaturatingNonnegativeAdd(inputTokens ?? 0, outputTokens ?? 0))
    }

    /// What the session has used in total, or nil when the row does not say. A request has just used
    /// tokens, so zero is not a real total, and half of a sum can stay equal while the other half grows.
    var cumulativeTotal: Int? {
        guard totalTokens != nil || (inputTokens != nil && outputTokens != nil),
              contextTokens > 0 else { return nil }
        return contextTokens
    }

    var tokens: CodexLocalTokenUsage {
        let output = outputTokens ?? 0
        let input = inputTokens ?? 0
        // After a compaction the total only estimates the remaining context, with no input and no output.
        let total = inputTokens == 0 && outputTokens == 0 ? 0 : contextTokens
        return CodexLocalTokenUsage(
            inputTokens: input,
            cachedInputTokens: cachedInputTokens ?? 0,
            outputTokens: output,
            reasoningOutputTokens: reasoningOutputTokens ?? 0,
            totalTokens: total
        )
    }

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens"
        case totalTokens = "total_tokens"
    }
}

private struct RawRateLimits: Decodable {
    let primary: Readable<RawRateLimitWindow>?
    let secondary: Readable<RawRateLimitWindow>?
    let planType: Readable<String>?

    func summary(contextWindowPercent: Double?) -> CodexLocalRateLimits {
        CodexLocalRateLimits(
            primary: primary?.value?.summary,
            secondary: secondary?.value?.summary,
            planType: planType?.value?.boundedNonEmpty(maxCharacters: 128),
            contextWindowPercent: contextWindowPercent
        )
    }

    enum CodingKeys: String, CodingKey {
        case primary
        case secondary
        case planType = "plan_type"
    }
}

private struct RawRateLimitWindow: Decodable {
    /// A window whose percentage cannot be read is unavailable as a whole, and not at zero.
    let usedPercent: Double?
    let windowMinutes: Readable<Int>?
    let resetsAt: Readable<Double>?

    var summary: CodexLocalRateLimitWindow {
        CodexLocalRateLimitWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes?.value,
            resetsAt: resetsAt?.value.map(Date.init(timeIntervalSince1970:))
        )
    }

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case windowMinutes = "window_minutes"
        case resetsAt = "resets_at"
    }
}

private extension String {
    func boundedNonEmpty(maxCharacters: Int) -> String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        // One character can carry any number of combining marks, so the bytes are limited as well.
        guard trimmed.isEmpty == false,
              trimmed.utf8.count <= maxCharacters * 4,
              trimmed.count <= maxCharacters else { return nil }
        return trimmed
    }
}
