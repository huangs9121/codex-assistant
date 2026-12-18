import CodexQuotaCore
import Foundation

public enum PanelDisplayMode: String, CaseIterable, Sendable {
    case menuBar
    case island

    public func refreshProviders(menu: [QuotaProvider], selected: QuotaProvider, dual: Bool) -> Set<QuotaProvider> {
        switch self {
        case .menuBar: return Set(menu).union([selected])
        case .island: return dual ? [.codex, .claude] : [selected == .claude ? .claude : .codex]
        }
    }
}

extension DisplayPreferences {
    public static let panelDisplayModeKey = "panelDisplayMode"

    public var panelDisplayMode: PanelDisplayMode {
        get { PanelDisplayMode(rawValue: defaults.string(forKey: Self.panelDisplayModeKey) ?? "") ?? .menuBar }
        set { defaults.set(newValue.rawValue, forKey: Self.panelDisplayModeKey) }
    }
}
