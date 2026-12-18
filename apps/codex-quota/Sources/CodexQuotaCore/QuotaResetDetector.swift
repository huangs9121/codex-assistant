import Foundation

public struct QuotaResetNotificationState: Codable, Equatable, Sendable {
    public let lastObservedCycleStart: Date?
    public let isArmed: Bool
    fileprivate let cyclesByDuration: [TimeInterval: QuotaResetCycle]?
    fileprivate let poolHistoryByDuration: [TimeInterval: QuotaPoolHistory]?

    public init(lastObservedCycleStart: Date?, isArmed: Bool) {
        self.init(lastObservedCycleStart: lastObservedCycleStart, isArmed: isArmed, cyclesByDuration: nil)
    }

    fileprivate init(
        lastObservedCycleStart: Date?,
        isArmed: Bool,
        cyclesByDuration: [TimeInterval: QuotaResetCycle]?,
        poolHistoryByDuration: [TimeInterval: QuotaPoolHistory]? = nil
    ) {
        self.lastObservedCycleStart = lastObservedCycleStart
        self.isArmed = isArmed
        self.cyclesByDuration = cyclesByDuration
        self.poolHistoryByDuration = poolHistoryByDuration
    }
}

private struct QuotaResetCycle: Codable, Equatable, Sendable {
    let start: Date?
    let isArmed: Bool
    let poolID: String?
}

private struct QuotaPoolHistory: Codable, Equatable, Sendable {
    var cycles: [String: QuotaResetCycle] = [:]
    var lastNotifiedStart: Date?
}

public struct QuotaResetDetection: Equatable, Sendable {
    public let state: QuotaResetNotificationState
    public let cycleStartToNotify: Date?

    public init(
        state: QuotaResetNotificationState,
        cycleStartToNotify: Date?
    ) {
        self.state = state
        self.cycleStartToNotify = cycleStartToNotify
    }
}

public enum QuotaResetDetector {
    private static let sameCycleTimestampTolerance: TimeInterval = 60

    public static func evaluate(
        _ snapshot: QuotaSnapshot,
        state previousState: QuotaResetNotificationState?
    ) -> QuotaResetDetection {
        let primary = (
            duration: snapshot.windowDuration,
            cycleStart: snapshot.windowStartedAt,
            hasUsage: snapshot.remainingPercent < 100,
            poolID: snapshot.poolID
        )
        var windows = [primary]
        if let secondary = snapshot.secondaryWindow,
           let duration = secondary.windowDuration, duration.isFinite, duration > 0,
           duration != primary.duration
        {
            let cycleStart = secondary.resetsAt?.addingTimeInterval(-duration)
            windows.append((duration, cycleStart, secondary.usedPercent > 0.5, secondary.poolID))
        }

        // Legacy state did not record which window supplied the cycle start.
        var cycles = previousState?.cyclesByDuration ?? [:]
        if previousState?.poolHistoryByDuration == nil {
            cycles = cycles.mapValues { cycle in
                guard let id = cycle.poolID else { return cycle }
                return QuotaResetCycle(
                    start: cycle.start, isArmed: cycle.isArmed, poolID: GeminiUsageParser.legacyPoolID(id)
                )
            }
        }
        var histories = previousState?.poolHistoryByDuration ?? [:]
        var latestReset: Date?
        for window in windows {
            guard let duration = window.duration, duration.isFinite, duration > 0 else { continue }
            // Switching limiting models must neither compare unrelated reset
            // times nor discard the baseline we need when a model returns.
            var history = histories[duration] ?? QuotaPoolHistory()
            let previous = cycles[duration]
            let old = previous?.poolID == window.poolID
                ? previous : window.poolID.flatMap { history.cycles[$0] }
            let drift = old?.start.flatMap { start in window.cycleStart?.timeIntervalSince(start) }
            if let drift, drift < -sameCycleTimestampTolerance { continue }

            if old?.isArmed == true,
               let drift, drift > sameCycleTimestampTolerance,
               let cycleStart = window.cycleStart
            {
                // Multiple model pools can enter the same new cycle on different polls.
                let notified = history.lastNotifiedStart.map {
                    cycleStart.timeIntervalSince($0) <= sameCycleTimestampTolerance
                } ?? false
                cycles[duration] = QuotaResetCycle(
                    start: cycleStart, isArmed: notified && window.hasUsage, poolID: window.poolID
                )
                if !notified {
                    latestReset = latest(latestReset, cycleStart)
                    if window.poolID != nil { history.lastNotifiedStart = cycleStart }
                }
            } else {
                cycles[duration] = QuotaResetCycle(
                    start: latest(old?.start, window.cycleStart),
                    isArmed: old?.isArmed == true || window.hasUsage,
                    poolID: window.poolID
                )
            }
            if let poolID = window.poolID {
                if let previous, let previousID = previous.poolID, previousID != poolID {
                    history.cycles[previousID] = previous
                }
                history.cycles.removeValue(forKey: poolID)
                histories[duration] = history
            }
        }

        let primaryCycle = primary.duration.flatMap { cycles[$0] }
        return QuotaResetDetection(
            state: QuotaResetNotificationState(
                lastObservedCycleStart: primaryCycle?.start,
                isArmed: primaryCycle?.isArmed ?? primary.hasUsage,
                cyclesByDuration: cycles,
                poolHistoryByDuration: histories.isEmpty ? nil : histories
            ),
            cycleStartToNotify: latestReset
        )
    }

    private static func latest(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (lhs?, rhs?):
            return max(lhs, rhs)
        case let (lhs?, nil):
            return lhs
        case let (nil, rhs?):
            return rhs
        case (nil, nil):
            return nil
        }
    }
}
