import Foundation

/// Parses Antigravity CLI (`agy`) documented `statusLine` JSON payloads into
/// standard `QuotaSnapshot` values for Gemini 5-hour and weekly quota windows.
///
/// The parser accepts either a raw `statusLine` JSON object or a bridge envelope:
/// `{ "version": 1, "receivedAt": <unix seconds>, "payload": { ... } }`.
/// It never reads credentials or invents reset timestamps that are absent.
public enum GeminiUsageParser {
    private static let fiveHourDuration: TimeInterval = 5 * 3_600
    private static let weeklyDuration: TimeInterval = 7 * 86_400
    private static let maxReasonableResetInterval: TimeInterval = 30 * 86_400

    private struct CandidateWindow {
        let key: String
        let usedPercent: Double
        let resetsAt: Date?
        let windowDuration: TimeInterval
        let isGeminiSpecific: Bool
    }

    /// Parses official Antigravity CLI (`agy usage --json`) output into a standard
    /// `QuotaSnapshot` containing Gemini 5-hour and weekly quota windows.
    ///
    /// Third-party model pools (such as "Claude and GPT models" / `3p-*` buckets)
    /// are strictly excluded so only Gemini quota windows are reported.
    public static func cliUsageSnapshot(
        from data: Data,
        observedAt: Date = Date()
    ) -> QuotaSnapshot? {
        guard let root = decodeJSONObject(from: data) else {
            return nil
        }

        if let status = root["status"] as? String,
           status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() != "SUCCESS"
        {
            return nil
        }

        let commandData = ((root["command"] as? [String: Any])?["data"] as? [String: Any])
            ?? (root["data"] as? [String: Any])
            ?? root

        let planName = normalizePlan(
            (root["plan_tier"] as? String)
                ?? (root["planTier"] as? String)
                ?? (commandData["plan_tier"] as? String)
                ?? (commandData["planTier"] as? String)
                ?? (commandData["plan"] as? String)
        )

        var candidates: [CandidateWindow] = []
        if let groups = commandData["groups"] as? [[String: Any]] {
            for group in groups {
                let groupName = [
                    group["name"] as? String ?? "",
                    group["id"] as? String ?? "",
                    group["description"] as? String ?? ""
                ].joined(separator: " ").lowercased()

                if !groupName.contains("gemini"), isForeignProviderBucket(groupName) {
                    continue
                }

                let groupIsGemini = groupName.contains("gemini") || groupName.contains("antigravity")
                guard let buckets = group["buckets"] as? [[String: Any]] else { continue }
                for bucket in buckets {
                    if let candidate = parseBucket(
                        key: (bucket["id"] as? String) ?? (bucket["name"] as? String) ?? "",
                        object: bucket,
                        observedAt: observedAt,
                        groupName: group["name"] as? String,
                        forceGeminiSpecific: groupIsGemini
                    ) {
                        candidates.append(candidate)
                    }
                }
            }
        }

        if candidates.isEmpty, let quotaObject = (commandData["quota"] as? [String: Any]) ?? (root["quota"] as? [String: Any]) {
            candidates = extractCandidates(from: quotaObject, observedAt: observedAt)
        }

        guard !candidates.isEmpty else { return nil }

        let fiveHour = selectTightestWindow(in: candidates, kind: .fiveHour)
        let weekly = selectTightestWindow(in: candidates, kind: .weekly)
        guard let primary = fiveHour ?? weekly else { return nil }

        return QuotaSnapshot(
            remainingPercent: Int(min(max((100 - primary.usedPercent).rounded(), 0), 100)),
            observedAt: observedAt,
            resetsAt: primary.resetsAt,
            windowDuration: primary.windowDuration,
            planName: planName,
            planBadgeName: planName,
            secondaryWindow: fiveHour == nil ? nil : weekly,
            poolID: primary.poolID
        )
    }

    private static func decodeJSONObject(from data: Data) -> [String: Any]? {
        if let direct = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return direct
        }
        // Tolerate optional terminal spinner preamble before the JSON payload.
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let end = data.lastIndex(of: UInt8(ascii: "}")),
              start < end
        else {
            return nil
        }
        let slice = data[start...end]
        return try? JSONSerialization.jsonObject(with: slice) as? [String: Any]
    }

    public static func statusLineSnapshot(
        from data: Data,
        fallbackObservedAt: Date = Date()
    ) -> QuotaSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let observedAt = timestamp(root["receivedAt"])
            ?? timestamp(root["received_at"])
            ?? timestamp(root["observedAt"])
            ?? timestamp(root["observed_at"])
            ?? fallbackObservedAt

        let payload: [String: Any]
        if let wrapped = root["payload"] as? [String: Any] {
            payload = wrapped
        } else if let wrapped = root["statusLine"] as? [String: Any] {
            payload = wrapped
        } else {
            payload = root
        }

        guard let quotaObject = payload["quota"] as? [String: Any] else {
            return nil
        }

        let planName = normalizePlan(
            (payload["plan_tier"] as? String)
                ?? (payload["planTier"] as? String)
                ?? (quotaObject["plan"] as? String)
                ?? (quotaObject["plan_tier"] as? String)
                ?? (payload["plan"] as? String)
        )

        let candidates = extractCandidates(from: quotaObject, observedAt: observedAt)
        guard !candidates.isEmpty else { return nil }

        let fiveHour = selectTightestWindow(in: candidates, kind: .fiveHour)
        let weekly = selectTightestWindow(in: candidates, kind: .weekly)
        guard let primary = fiveHour ?? weekly else { return nil }

        return QuotaSnapshot(
            remainingPercent: Int(min(max((100 - primary.usedPercent).rounded(), 0), 100)),
            observedAt: observedAt,
            resetsAt: primary.resetsAt,
            windowDuration: primary.windowDuration,
            planName: planName,
            planBadgeName: planName,
            secondaryWindow: fiveHour == nil ? nil : weekly,
            poolID: primary.poolID
        )
    }

    private static func extractCandidates(
        from quotaObject: [String: Any],
        observedAt: Date
    ) -> [CandidateWindow] {
        var result: [CandidateWindow] = []

        if let array = (quotaObject["usage_windows"] as? [[String: Any]])
            ?? (quotaObject["windows"] as? [[String: Any]])
            ?? (quotaObject["buckets"] as? [[String: Any]])
        {
            for item in array {
                let key = (item["id"] as? String)
                    ?? (item["bucket"] as? String)
                    ?? (item["name"] as? String)
                    ?? (item["type"] as? String)
                    ?? (item["window"] as? String)
                    ?? ""
                if let candidate = parseBucket(key: key, object: item, observedAt: observedAt) {
                    result.append(candidate)
                }
            }
        }

        for (key, value) in quotaObject {
            guard let bucket = value as? [String: Any] else { continue }
            if let candidate = parseBucket(key: key, object: bucket, observedAt: observedAt, mapKey: key) {
                result.append(candidate)
            }
        }

        return result
    }

    private static func parseBucket(
        key: String,
        object: [String: Any],
        observedAt: Date,
        mapKey: String? = nil,
        groupName: String? = nil,
        forceGeminiSpecific: Bool = false
    ) -> CandidateWindow? {
        if let disabled = object["disabled"] as? Bool, disabled {
            return nil
        }

        let loweredKey = [
            key,
            object["id"] as? String ?? "",
            object["type"] as? String ?? "",
            object["name"] as? String ?? "",
            object["model"] as? String ?? "",
            object["model_group"] as? String ?? "",
            object["window"] as? String ?? ""
        ]
        .joined(separator: " ")
        .lowercased()

        if isForeignProviderBucket(loweredKey) {
            return nil
        }

        guard let usedPercent = extractUsedPercent(from: object) else {
            return nil
        }

        let resetInSeconds = positiveInterval(
            object["reset_in_seconds"] ?? object["resetInSeconds"]
        )
        let resetsAt = timestamp(
            object["reset_time"]
                ?? object["resetTime"]
                ?? object["resets_at"]
                ?? object["resetsAt"]
        ) ?? resetInSeconds.flatMap { seconds in
            seconds <= maxReasonableResetInterval
                ? observedAt.addingTimeInterval(seconds)
                : nil
        }

        let explicitDuration = positiveInterval(
            object["window_seconds"]
                ?? object["windowSeconds"]
                ?? object["window_duration"]
                ?? object["windowDuration"]
        ) ?? positiveInterval(
            object["window_duration_mins"] ?? object["windowDurationMins"]
        ).map { $0 * 60 }

        guard let duration = classifyWindowDuration(
            label: loweredKey + " " + (groupName?.lowercased() ?? ""),
            explicitDuration: explicitDuration,
            resetInSeconds: resetInSeconds ?? resetsAt.map { $0.timeIntervalSince(observedAt) }
        ) else {
            return nil
        }

        let isGemini = forceGeminiSpecific || loweredKey.contains("gemini") || loweredKey.contains("antigravity")
        // A map key such as "5h" describes a period, not the pool that
        // supplied it. Only a specific id can be shared across both sources.
        let ids = [mapKey, object["id"] as? String, object["bucket"] as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && !isWindowLabel($0) }
        let poolID: String
        if !ids.isEmpty {
            // Conflicting identifiers must not inherit either pool's baseline.
            poolID = Set(ids).sorted().joined(separator: "|")
        } else if let model = (object["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !model.isEmpty {
            // A generic period plus a model identifies the same pool with or
            // without the CLI-only group label. Duration is tracked separately.
            poolID = model
        } else {
            poolID = [groupName, key, object["model_group"] as? String]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .joined(separator: "|")
        }
        return CandidateWindow(
            key: poolID,
            usedPercent: usedPercent,
            resetsAt: resetsAt,
            windowDuration: duration,
            isGeminiSpecific: isGemini
        )
    }

    private static func isWindowLabel(_ id: String) -> Bool {
        let label = id.filter { $0.isLetter || $0.isNumber }
        switch label {
        case "5h", "5hour", "5hours", "fivehour", "fivehours", "rolling", "session",
             "weekly", "week", "7d", "7day", "7days", "sevenday", "sevendays":
            return true
        default:
            return false
        }
    }

    // Earlier snapshots appended optional group and model metadata to the id.
    // Strip it only if every part is consistent with that specific pool.
    static func legacyPoolID(_ id: String) -> String {
        let parts = id.components(separatedBy: "|")
        guard (2...3).contains(parts.count), let base = parts.first, !base.isEmpty, !isWindowLabel(base),
              parts.dropFirst().allSatisfy({ !$0.isEmpty && (base == $0 || base.hasPrefix($0 + "-")) })
        else { return id }
        return base
    }

    private static func isForeignProviderBucket(_ label: String) -> Bool {
        let foreignMarkers = ["claude", "anthropic", "gpt", "openai", "codex", "sonnet", "opus", "haiku", "o1", "o3", "o4", "3p"]
        return foreignMarkers.contains { marker in
            label.range(of: #"(^|[^a-z0-9])"# + marker + #"($|[^a-z0-9])"#, options: .regularExpression) != nil
        }
    }

    private static func extractUsedPercent(from object: [String: Any]) -> Double? {
        if let fraction = finiteNumber(
            object["remaining_fraction"]
                ?? object["remainingFraction"]
                ?? object["remaining_ratio"]
                ?? object["remainingRatio"]
        ), (0...1).contains(fraction) {
            return (1 - fraction) * 100
        }

        if let remaining = finiteNumber(
            object["remaining_percent"]
                ?? object["remainingPercent"]
                ?? object["remaining_percentage"]
                ?? object["remainingPercentage"]
        ), (0...100).contains(remaining) {
            return 100 - remaining
        }

        if let used = finiteNumber(
            object["used_percent"]
                ?? object["usedPercent"]
                ?? object["used_percentage"]
                ?? object["usedPercentage"]
        ), (0...100).contains(used) {
            return used
        }

        if let usedFraction = finiteNumber(
            object["used_fraction"] ?? object["usedFraction"]
        ), (0...1).contains(usedFraction) {
            return usedFraction * 100
        }

        if let remaining = finiteNumber(object["remaining_amount"] ?? object["remainingAmount"]),
           let limit = finiteNumber(object["limit_amount"] ?? object["limitAmount"] ?? object["total_amount"] ?? object["totalAmount"]),
           limit > 0, (0...limit).contains(remaining)
        {
            return (1 - remaining / limit) * 100
        }

        return nil
    }

    private static func classifyWindowDuration(
        label: String,
        explicitDuration: TimeInterval?,
        resetInSeconds: TimeInterval?
    ) -> TimeInterval? {
        if let explicitDuration {
            let kind = StatusPanelQuotaWindowKind(windowDuration: explicitDuration)
            switch kind {
            case .fiveHour: return fiveHourDuration
            case .weekly: return weeklyDuration
            case .generic: return nil
            }
        }

        let weeklyMarkers = ["weekly", "week", "7d", "7_day", "7-day", "seven_day", "seven-day", "sevenday"]
        if weeklyMarkers.contains(where: { label.contains($0) }) {
            return weeklyDuration
        }

        let fiveHourMarkers = ["5h", "5_h", "5-h", "5_hour", "5-hour", "5hour", "five_hour", "five-hour", "fivehour", "session", "rolling"]
        if fiveHourMarkers.contains(where: { label.contains($0) }) {
            return fiveHourDuration
        }

        if let resetInSeconds, resetInSeconds > 0 {
            if resetInSeconds <= 6 * 3_600 {
                return fiveHourDuration
            }
            if resetInSeconds > 24 * 3_600 && resetInSeconds <= 8 * 86_400 {
                return weeklyDuration
            }
        }

        return nil
    }

    private static func selectTightestWindow(
        in candidates: [CandidateWindow],
        kind: StatusPanelQuotaWindowKind
    ) -> QuotaWindow? {
        let matching = candidates.filter {
            StatusPanelQuotaWindowKind(windowDuration: $0.windowDuration) == kind
        }
        guard !matching.isEmpty else { return nil }
        let preferred = matching.filter(\.isGeminiSpecific)
        let pool = preferred.isEmpty ? matching : preferred
        guard let tightest = pool.max(by: { lhs, rhs in
            if lhs.usedPercent != rhs.usedPercent {
                return lhs.usedPercent < rhs.usedPercent
            }
            // Deterministic tie-break: prefer bucket with a reset timestamp, then alphabetical key.
            if (lhs.resetsAt == nil) != (rhs.resetsAt == nil) {
                return lhs.resetsAt == nil
            }
            return lhs.key > rhs.key
        }) else {
            return nil
        }
        return QuotaWindow(
            usedPercent: tightest.usedPercent,
            resetsAt: tightest.resetsAt,
            windowDuration: tightest.windowDuration,
            poolID: tightest.key
        )
    }

    private static func normalizePlan(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let lowered = trimmed.lowercased()
        switch lowered {
        case "pro", "google_ai_pro", "google ai pro", "ai pro", "ai_pro":
            return "AI Pro"
        case "ultra", "google_ai_ultra", "google ai ultra", "ai ultra", "ai_ultra":
            return "AI Ultra"
        case "free", "individual", "personal":
            return "Free"
        case "standard", "workspace_standard":
            return "Standard"
        case "enterprise", "workspace_enterprise":
            return "Enterprise"
        default:
            return String(trimmed.prefix(24))
        }
    }

    private static func positiveInterval(_ value: Any?) -> TimeInterval? {
        guard let number = finiteNumber(value), number > 0 else { return nil }
        return number
    }

    private static func timestamp(_ value: Any?) -> Date? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: trimmed) { return date }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: trimmed) { return date }
            return nil
        }
        if let seconds = finiteNumber(value), seconds > 0 {
            if seconds > 10_000_000_000 && seconds <= 253_402_300_799_000 {
                return Date(timeIntervalSince1970: seconds / 1_000)
            }
            if seconds <= 253_402_300_799 {
                return Date(timeIntervalSince1970: seconds)
            }
        }
        return nil
    }

    private static func finiteNumber(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }
}
