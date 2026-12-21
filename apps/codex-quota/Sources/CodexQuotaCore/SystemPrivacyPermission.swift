import Foundation

public enum SystemPrivacyPane: Equatable, Sendable {
    case accessibility
    case inputMonitoring

    public var anchor: String {
        switch self {
        case .accessibility:
            "Privacy_Accessibility"
        case .inputMonitoring:
            "Privacy_ListenEvent"
        }
    }
}

public struct SystemPrivacyGuidance: Equatable, Sendable {
    public let language: AppLanguage
    public let usesProtectionOverride: Bool
    public let appName: String

    public init(
        language: AppLanguage,
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        appName: String = "Codex Quota"
    ) {
        self.language = language
        self.usesProtectionOverride = Self.usesProtectionOverridePane(for: osVersion)
        self.appName = appName
    }

    public static func usesProtectionOverridePane(for osVersion: OperatingSystemVersion) -> Bool {
        osVersion.majorVersion > 27 || (osVersion.majorVersion == 27 && osVersion.minorVersion >= 3)
    }

    public static func settingsURLStrings(for pane: SystemPrivacyPane) -> [String] {
        [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane.anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(pane.anchor)"
        ]
    }

    public static func settingsURLs(for pane: SystemPrivacyPane) -> [URL] {
        settingsURLStrings(for: pane).compactMap(URL.init(string:))
    }

    private func choose(_ chinese: String, _ english: String) -> String {
        language == .simplifiedChinese ? chinese : english
    }

    public var accessibilityPaneName: String {
        if usesProtectionOverride {
            return choose("系统与 App 保护覆盖", "System & App Protection Override")
        }
        return choose("辅助功能", "Accessibility")
    }

    public var inputMonitoringPaneName: String {
        choose("输入监控", "Input Monitoring")
    }

    public var accessibilitySettingsMenuItem: String {
        choose("\(accessibilityPaneName)设置…", "\(accessibilityPaneName) Settings…")
    }

    public var inputMonitoringSettingsMenuItem: String {
        choose("\(inputMonitoringPaneName)设置…", "\(inputMonitoringPaneName) Settings…")
    }

    public var mouseScrollReversalHint: String {
        if usesProtectionOverride {
            return choose(
                "反转外接鼠标滚轮方向；启用时需要“\(accessibilityPaneName)”权限。",
                "Reverse external mouse-wheel direction. \(accessibilityPaneName) permission is required when enabled."
            )
        }
        return choose(
            "反转外接鼠标滚轮方向；启用时需要辅助功能权限。",
            "Reverse external mouse-wheel direction. Accessibility permission is required when enabled."
        )
    }

    public var scrollPermissionUnauthorizedStatus: String {
        if usesProtectionOverride {
            return choose(
                "尚未获得全局控制授权，滚轮监听无法运行。请在“\(accessibilityPaneName)”中授权“覆盖系统保护”；若列表中已有 \(appName)，请先用“-”移除再点“+”重新添加。",
                "Global control is not authorized; scroll monitoring cannot run. Allow “Override System Protections” in \(accessibilityPaneName); if \(appName) is already listed, remove it with “-” and re-add with “+”."
            )
        }
        return choose(
            "尚未授权辅助功能，滚轮监听无法运行。",
            "Accessibility permission is required; scroll monitoring cannot run."
        )
    }

    public var scrollPermissionStoppedStatus: String {
        if usesProtectionOverride {
            return choose(
                "已授权，但滚轮监听未启动。若仅授权了部分 App，请在“\(accessibilityPaneName)”中改为“控制整台 Mac 和所有 App”。",
                "Authorized, but scroll monitoring is not running. If only specific apps were allowed, switch to “Control Your Entire Mac and All Apps” in \(accessibilityPaneName)."
            )
        }
        return choose(
            "已授权，但滚轮监听未启动。",
            "Authorized, but scroll monitoring is not running."
        )
    }

    public var rightClickPermissionGranted: String {
        if usesProtectionOverride {
            return choose("\(accessibilityPaneName)：已授权", "\(accessibilityPaneName): Authorized")
        }
        return choose("辅助功能权限：已授权", "Accessibility: Authorized")
    }

    public var rightClickPermissionRequired: String {
        if usesProtectionOverride {
            return choose(
                "\(accessibilityPaneName)：未授权。若列表已有 \(appName)，请先“-”移除再“+”重加并选“覆盖系统保护”。",
                "\(accessibilityPaneName): Not authorized. If \(appName) is listed, remove it with “-”, re-add with “+”, and choose “Override System Protections”."
            )
        }
        return choose(
            "辅助功能权限：未授权，右键快捷操作不可用。",
            "Accessibility permission is required; right-click shortcuts are unavailable."
        )
    }

    public func inputMonitoringStatus(isAuthorized: Bool) -> String {
        choose(
            "\(inputMonitoringPaneName)：\(isAuthorized ? "已授权" : "未授权")",
            "\(inputMonitoringPaneName): \(isAuthorized ? "Authorized" : "Not Authorized")"
        )
    }

    public func accessibilityStatus(isAuthorized: Bool) -> String {
        choose(
            "\(accessibilityPaneName)：\(isAuthorized ? "已授权" : "未授权")",
            "\(accessibilityPaneName): \(isAuthorized ? "Authorized" : "Not Authorized")"
        )
    }

    public func keyMappingPermissionSummary(
        inputMonitoringAuthorized: Bool,
        accessibilityAuthorized: Bool
    ) -> String {
        let base = inputMonitoringStatus(isAuthorized: inputMonitoringAuthorized)
            + "   ·   "
            + accessibilityStatus(isAuthorized: accessibilityAuthorized)
        guard usesProtectionOverride, !accessibilityAuthorized else {
            return base
        }
        return base + "\n" + choose(
            "若“\(accessibilityPaneName)”已有 \(appName)，请先“-”移除再“+”重加并选“覆盖系统保护”。",
            "If \(appName) is already in \(accessibilityPaneName), remove it with “-”, re-add with “+”, and choose “Override System Protections”."
        )
    }

    public var onboardingPermissionFootnote: String {
        if usesProtectionOverride {
            return choose(
                "鼠标与手势需要“\(accessibilityPaneName)”（选“覆盖系统保护”）；按键映射还需要“\(inputMonitoringPaneName)”。若列表已有旧条目，请先移除再“+”重加。",
                "Mouse and gestures require \(accessibilityPaneName) (“Override System Protections”); key mappings also require \(inputMonitoringPaneName). If an old entry exists, remove and re-add it with “+”."
            )
        }
        return choose(
            "鼠标与手势需要辅助功能；按键映射还需要输入监控。可以稍后再设。",
            "Mouse and gestures require Accessibility; key mappings also require Input Monitoring. You can set this up later."
        )
    }

    public var onboardingAccessibilityRequiredSummary: String {
        if usesProtectionOverride {
            return choose(
                "所选功能需要“\(accessibilityPaneName)”权限才能生效",
                "Selected features require \(accessibilityPaneName) permission"
            )
        }
        return choose(
            "所选功能需要辅助功能权限才能生效",
            "Selected features require Accessibility permission"
        )
    }
}
