import Foundation

public struct QuotaResetNotificationState: Codable, Equatable, Sendable {
    public let lastObservedCycleStart: Date?
    public let isArmed: Bool
    fileprivate let cyclesByDuration: [TimeInterval: QuotaResetCycle]?

    public init(lastObservedCycleStart: Date?, isArmed: Bool) {
        self.init(lastObservedCycleStart: lastObservedCycleStart, isArmed: isArmed, cyclesByDuration: nil)
    }

    fileprivate init(
        lastObservedCycleStart: Date?,
        isArmed: Bool,
        cyclesByDuration: [TimeInterval: QuotaResetCycle]?
    ) {
        self.lastObservedCycleStart = lastObservedCycleStart
        self.isArmed = isArmed
        self.cyclesByDuration = cyclesByDuration
    }
}

private struct QuotaResetCycle: Codable, Equatable, Sendable {
    let start: Date?
    let isArmed: Bool
    let poolID: String?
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
        var latestReset: Date?
        for window in windows {
            guard let duration = window.duration, duration.isFinite, duration > 0 else { continue }
            // A different limiting model can have a later reset even in the same
            // reporting period. Start a new baseline only for the affected window.
            let old = cycles[duration].flatMap { $0.poolID == window.poolID ? $0 : nil }
            let drift = old?.start.flatMap { start in window.cycleStart?.timeIntervalSince(start) }
            if let drift, drift < -sameCycleTimestampTolerance { continue }

            if old?.isArmed == true,
               let drift, drift > sameCycleTimestampTolerance,
               let cycleStart = window.cycleStart
            {
                cycles[duration] = QuotaResetCycle(start: cycleStart, isArmed: false, poolID: window.poolID)
                latestReset = latest(latestReset, cycleStart)
            } else {
                cycles[duration] = QuotaResetCycle(
                    start: latest(old?.start, window.cycleStart),
                    isArmed: old?.isArmed == true || window.hasUsage,
                    poolID: window.poolID
                )
            }
        }

        let primaryCycle = primary.duration.flatMap { cycles[$0] }
        return QuotaResetDetection(
            state: QuotaResetNotificationState(
                lastObservedCycleStart: primaryCycle?.start,
                isArmed: primaryCycle?.isArmed ?? primary.hasUsage,
                cyclesByDuration: cycles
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
