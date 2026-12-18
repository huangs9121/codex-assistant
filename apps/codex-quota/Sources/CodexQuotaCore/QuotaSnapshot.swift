import Foundation

public enum QuotaProvider: String, CaseIterable, Sendable {
    case codex
    case claude
    case gemini

    public var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .gemini: "Gemini"
        }
    }
}

public struct QuotaWindow: Equatable, Sendable {
    public let usedPercent: Double
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?
    let poolID: String?

    public init(
        usedPercent: Double,
        resetsAt: Date? = nil,
        windowDuration: TimeInterval? = nil,
        poolID: String? = nil
    ) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.windowDuration = windowDuration
        self.poolID = poolID
    }

    public func remainingPercent(at date: Date) -> Int {
        guard let resetsAt, resetsAt <= date else {
            return Int(min(max((100 - usedPercent).rounded(), 0), 100))
        }
        return 100
    }
}

public struct QuotaSnapshot: Equatable, Sendable {
    public let remainingPercent: Int
    public let observedAt: Date
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?
    public let planName: String?
    public let planBadgeName: String?
    public let secondaryWindow: QuotaWindow?
    let poolID: String?

    public init(
        remainingPercent: Int,
        observedAt: Date,
        resetsAt: Date? = nil,
        windowDuration: TimeInterval? = nil,
        planName: String? = nil,
        planBadgeName: String? = nil,
        secondaryWindow: QuotaWindow? = nil,
        poolID: String? = nil
    ) {
        self.remainingPercent = remainingPercent
        self.observedAt = observedAt
        self.resetsAt = resetsAt
        self.windowDuration = windowDuration
        self.planName = planName
        self.planBadgeName = planBadgeName
        self.secondaryWindow = secondaryWindow
        self.poolID = poolID
    }

    public func remainingPercent(at date: Date) -> Int {
        guard let resetsAt, resetsAt <= date else {
            return remainingPercent
        }
        return 100
    }

    public func resetDate(at date: Date) -> Date? {
        guard let resetsAt, resetsAt > date else {
            return nil
        }
        return resetsAt
    }

    public var windowStartedAt: Date? {
        guard
            let resetsAt,
            let windowDuration,
            windowDuration.isFinite,
            windowDuration > 0
        else {
            return nil
        }
        return resetsAt.addingTimeInterval(-windowDuration)
    }
}
