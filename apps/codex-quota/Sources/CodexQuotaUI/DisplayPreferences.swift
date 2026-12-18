import CoreFoundation
import CodexQuotaCore
import Foundation

public struct DisplayPreferences {
    public static let batteryStyleKey = "batteryStyle"
    public static let showsCodexLabelKey = "showsCodexLabel"
    public static let statusIdentityModeKey = "statusIdentityMode"
    public static let statusBarProvidersKey = "statusBarProviders"
    public static let showsResetForecastKey = "showsResetForecast"
    public static let showsResetCountdownInStatusBarKey = "showsResetCountdownInStatusBar"
    public static let hasShownAutoRefreshNoticeKey = "hasShownAutoRefreshNotice"
    public static let lastUpdateCheckSuccessKey = "lastUpdateCheckSuccess"
    public static let lastUpdateCheckFailureKey = "lastUpdateCheckFailure"
    public static let lastPromptedVersionKey = "lastPromptedVersion"
    public static let quotaResetNotificationStateKey = "quotaResetNotificationState"
    public static let resetCalendarCacheKey = "aihotResetCalendarCache"

    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var batteryStyle: BatteryStyle {
        get {
            guard
                let rawValue = defaults.string(forKey: Self.batteryStyleKey),
                let style = BatteryStyle(rawValue: rawValue)
            else {
                return .native
            }
            return style
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.batteryStyleKey)
        }
    }

    public var showsCodexLabel: Bool {
        get {
            guard defaults.object(forKey: Self.showsCodexLabelKey) != nil else {
                return true
            }
            return defaults.bool(forKey: Self.showsCodexLabelKey)
        }
        set {
            defaults.set(newValue, forKey: Self.showsCodexLabelKey)
        }
    }

    public var identityMode: StatusIdentityMode {
        get {
            if defaults.object(forKey: Self.statusIdentityModeKey) != nil {
                guard
                    let rawValue = defaults.string(forKey: Self.statusIdentityModeKey),
                    let mode = StatusIdentityMode(rawValue: rawValue)
                else {
                    return .text
                }
                return mode
            }

            let mode: StatusIdentityMode
            if
                let legacyValue = defaults.object(
                    forKey: Self.showsCodexLabelKey
                ) as? NSNumber,
                CFGetTypeID(legacyValue) == CFBooleanGetTypeID()
            {
                mode = legacyValue.boolValue ? .text : .hidden
            } else {
                mode = .text
            }
            defaults.set(mode.rawValue, forKey: Self.statusIdentityModeKey)
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.statusIdentityModeKey)
        }
    }

    public var showsResetCountdownInStatusBar: Bool {
        get {
            defaults.bool(forKey: Self.showsResetCountdownInStatusBarKey)
        }
        set {
            defaults.set(newValue, forKey: Self.showsResetCountdownInStatusBarKey)
        }
    }

    public var showsResetForecast: Bool {
        get { defaults.bool(forKey: Self.showsResetForecastKey) }
        set { defaults.set(newValue, forKey: Self.showsResetForecastKey) }
    }

    /// Providers simultaneously shown in the top menu bar, preserving user order.
    /// Defaults to the single selected provider for backward compatibility, and always retains at least one item.
    public var statusBarProviders: [QuotaProvider] {
        get {
            if let rawValues = defaults.stringArray(forKey: Self.statusBarProvidersKey) {
                let normalized = Self.normalizeStatusBarProviders(
                    rawValues.compactMap(QuotaProvider.init(rawValue:))
                )
                if !normalized.isEmpty {
                    return normalized
                }
            }
            let selected = QuotaProvider(
                rawValue: defaults.string(forKey: "selectedQuotaProvider") ?? ""
            ) ?? .codex
            return [selected]
        }
        set {
            let normalized = Self.normalizeStatusBarProviders(newValue)
            guard !normalized.isEmpty else { return }
            defaults.set(normalized.map(\.rawValue), forKey: Self.statusBarProvidersKey)
        }
    }

    @discardableResult
    public mutating func toggleStatusBarProvider(_ provider: QuotaProvider) -> [QuotaProvider] {
        var current = statusBarProviders
        if current.contains(provider) {
            guard current.count > 1 else { return current }
            current.removeAll { $0 == provider }
        } else {
            current.append(provider)
        }
        statusBarProviders = current
        return statusBarProviders
    }

    /// Rotates the display order of enabled menu bar providers (swapping top/bottom when two are enabled).
    @discardableResult
    public mutating func rotateStatusBarProviders() -> [QuotaProvider] {
        var current = statusBarProviders
        guard current.count > 1 else { return current }
        let first = current.removeFirst()
        current.append(first)
        statusBarProviders = current
        return statusBarProviders
    }

    private static func normalizeStatusBarProviders(_ providers: [QuotaProvider]) -> [QuotaProvider] {
        var seen = Set<QuotaProvider>()
        var ordered: [QuotaProvider] = []
        for provider in providers where seen.insert(provider).inserted {
            ordered.append(provider)
        }
        return ordered
    }

    public var hasShownAutoRefreshNotice: Bool {
        get {
            defaults.bool(forKey: Self.hasShownAutoRefreshNoticeKey)
        }
        set {
            defaults.set(newValue, forKey: Self.hasShownAutoRefreshNoticeKey)
        }
    }

    public var lastUpdateCheckSuccess: Date? {
        get {
            defaults.object(forKey: Self.lastUpdateCheckSuccessKey) as? Date
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastUpdateCheckSuccessKey)
            } else {
                defaults.removeObject(forKey: Self.lastUpdateCheckSuccessKey)
            }
        }
    }

    public var lastUpdateCheckFailure: Date? {
        get {
            defaults.object(forKey: Self.lastUpdateCheckFailureKey) as? Date
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastUpdateCheckFailureKey)
            } else {
                defaults.removeObject(forKey: Self.lastUpdateCheckFailureKey)
            }
        }
    }

    public var lastPromptedVersion: String? {
        get {
            guard
                let value = defaults.object(forKey: Self.lastPromptedVersionKey) as? String,
                !value.isEmpty
            else {
                return nil
            }
            return value
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastPromptedVersionKey)
            } else {
                defaults.removeObject(forKey: Self.lastPromptedVersionKey)
            }
        }
    }

    public var quotaResetNotificationState: QuotaResetNotificationState? {
        get {
            guard
                let data = defaults.data(
                    forKey: Self.quotaResetNotificationStateKey
                ),
                let state = try? JSONDecoder().decode(
                    QuotaResetNotificationState.self,
                    from: data
                )
            else {
                return nil
            }
            return state
        }
        set {
            if
                let newValue,
                let data = try? JSONEncoder().encode(newValue)
            {
                defaults.set(data, forKey: Self.quotaResetNotificationStateKey)
            } else {
                defaults.removeObject(
                    forKey: Self.quotaResetNotificationStateKey
                )
            }
        }
    }

    public var resetCalendarCache: CodexResetCache? {
        get {
            guard
                let data = defaults.data(forKey: Self.resetCalendarCacheKey),
                let signal = try? JSONDecoder().decode(CodexResetCache.self, from: data)
            else {
                return nil
            }
            return signal
        }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                defaults.removeObject(forKey: Self.resetCalendarCacheKey)
                return
            }
            defaults.set(data, forKey: Self.resetCalendarCacheKey)
        }
    }
}
