import Foundation

public enum AccountRateLimitsParser {
    public static func snapshot(
        from data: Data,
        observedAt: Date = Date()
    ) -> QuotaSnapshot? {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let result = root["result"] as? [String: Any],
            let rateLimits = codexRateLimits(from: result)
        else {
            return nil
        }

        let windows = ["primary", "secondary"].compactMap { name -> QuotaWindow? in
            guard
                let window = rateLimits[name] as? [String: Any],
                let usedPercent = QuotaParser.finiteNumber(window["usedPercent"])
            else {
                return nil
            }
            return QuotaWindow(
                usedPercent: usedPercent,
                resetsAt: QuotaParser.resetDate(from: window["resetsAt"]),
                windowDuration: QuotaParser.duration(fromMinutes: window["windowDurationMins"])
            )
        }

        guard !windows.isEmpty else {
            return nil
        }
        var selectedIndex = 0
        for index in windows.indices.dropFirst()
            where windows[index].usedPercent > windows[selectedIndex].usedPercent
        {
            selectedIndex = index
        }
        let selectedWindow = windows[selectedIndex]
        let secondaryWindow = windows.indices
            .first { $0 != selectedIndex }
            .map { windows[$0] }

        let remaining = Int(min(
            max((100 - selectedWindow.usedPercent).rounded(), 0),
            100
        ))
        let rawPlanType = rateLimits["planType"] as? String
        return QuotaSnapshot(
            remainingPercent: remaining,
            observedAt: observedAt,
            resetsAt: selectedWindow.resetsAt,
            windowDuration: selectedWindow.windowDuration,
            planName: PlanInfo.normalizedName(rawPlanType),
            planBadgeName: PlanInfo.normalizedBadgeName(rawPlanType),
            secondaryWindow: secondaryWindow
        )
    }

    private static func codexRateLimits(
        from result: [String: Any]
    ) -> [String: Any]? {
        if
            let byLimitID = result["rateLimitsByLimitId"] as? [String: Any],
            let codex = byLimitID["codex"] as? [String: Any]
        {
            return codex
        }
        guard
            let rateLimits = result["rateLimits"] as? [String: Any],
            rateLimits["limitId"] as? String == "codex"
        else {
            return nil
        }
        return rateLimits
    }
}
