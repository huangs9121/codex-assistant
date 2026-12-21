import CodexQuotaCore
import Foundation

enum SystemPrivacyPermissionTests {
    static var all: [(name: String, run: () -> Bool)] { [
        ("protection override pane activates starting on macOS 27.3", {
            let legacyVersions = [
                OperatingSystemVersion(majorVersion: 13, minorVersion: 0, patchVersion: 0),
                OperatingSystemVersion(majorVersion: 15, minorVersion: 7, patchVersion: 2),
                OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 2),
                OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 9)
            ]
            let modernVersions = [
                OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0),
                OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1),
                OperatingSystemVersion(majorVersion: 27, minorVersion: 4, patchVersion: 0),
                OperatingSystemVersion(majorVersion: 28, minorVersion: 0, patchVersion: 0)
            ]
            return legacyVersions.allSatisfy { !SystemPrivacyGuidance.usesProtectionOverridePane(for: $0) }
                && modernVersions.allSatisfy { SystemPrivacyGuidance.usesProtectionOverridePane(for: $0) }
        }),
        ("privacy settings URLs prefer modern extension with legacy fallback", {
            let accessibility = SystemPrivacyGuidance.settingsURLStrings(for: .accessibility)
            let inputMonitoring = SystemPrivacyGuidance.settingsURLStrings(for: .inputMonitoring)
            return accessibility == [
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            ]
                && inputMonitoring == [
                    "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent",
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
                ]
                && SystemPrivacyGuidance.settingsURLs(for: .accessibility).count == 2
                && SystemPrivacyGuidance.settingsURLs(for: .inputMonitoring).count == 2
        }),
        ("legacy macOS guidance preserves Accessibility naming and updates Input Monitoring", {
            let os26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0)
            let zh = SystemPrivacyGuidance(language: .simplifiedChinese, osVersion: os26)
            let en = SystemPrivacyGuidance(language: .english, osVersion: os26)
            return !zh.usesProtectionOverride
                && zh.accessibilityPaneName == "辅助功能"
                && zh.inputMonitoringPaneName == "输入监控"
                && zh.accessibilitySettingsMenuItem == "辅助功能设置…"
                && zh.inputMonitoringSettingsMenuItem == "输入监控设置…"
                && zh.scrollPermissionUnauthorizedStatus == "尚未授权辅助功能，滚轮监听无法运行。"
                && zh.rightClickPermissionRequired == "辅助功能权限：未授权，右键快捷操作不可用。"
                && zh.keyMappingPermissionSummary(inputMonitoringAuthorized: false, accessibilityAuthorized: false) == "输入监控：未授权   ·   辅助功能：未授权"
                && !zh.onboardingPermissionFootnote.contains("系统与 App 保护覆盖")
                && en.accessibilityPaneName == "Accessibility"
                && en.inputMonitoringPaneName == "Input Monitoring"
                && en.accessibilitySettingsMenuItem == "Accessibility Settings…"
        }),
        ("macOS 27.3 guidance names Protection Override and explains re-adding stale entries", {
            let os273 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
            let zh = SystemPrivacyGuidance(language: .simplifiedChinese, osVersion: os273)
            let en = SystemPrivacyGuidance(language: .english, osVersion: os273)
            let keySummaryMissingAX = zh.keyMappingPermissionSummary(
                inputMonitoringAuthorized: true,
                accessibilityAuthorized: false
            )
            let keySummaryOnlyMissingInput = zh.keyMappingPermissionSummary(
                inputMonitoringAuthorized: false,
                accessibilityAuthorized: true
            )
            return zh.usesProtectionOverride
                && zh.accessibilityPaneName == "系统与 App 保护覆盖"
                && zh.accessibilitySettingsMenuItem == "系统与 App 保护覆盖设置…"
                && zh.inputMonitoringSettingsMenuItem == "输入监控设置…"
                && zh.mouseScrollReversalHint.contains("系统与 App 保护覆盖")
                && zh.scrollPermissionUnauthorizedStatus.contains("系统与 App 保护覆盖")
                && zh.scrollPermissionUnauthorizedStatus.contains("覆盖系统保护")
                && zh.scrollPermissionUnauthorizedStatus.contains("Codex Quota")
                && zh.scrollPermissionStoppedStatus.contains("控制整台 Mac 和所有 App")
                && zh.rightClickPermissionGranted == "系统与 App 保护覆盖：已授权"
                && zh.rightClickPermissionRequired.contains("覆盖系统保护")
                && keySummaryMissingAX.contains("系统与 App 保护覆盖：未授权")
                && keySummaryMissingAX.contains("\n")
                && keySummaryMissingAX.contains("覆盖系统保护")
                && keySummaryOnlyMissingInput == "输入监控：未授权   ·   系统与 App 保护覆盖：已授权"
                && zh.onboardingAccessibilityRequiredSummary.contains("系统与 App 保护覆盖")
                && zh.onboardingPermissionFootnote.contains("覆盖系统保护")
                && en.accessibilityPaneName == "System & App Protection Override"
                && en.scrollPermissionUnauthorizedStatus.contains("Override System Protections")
                && en.scrollPermissionStoppedStatus.contains("Control Your Entire Mac and All Apps")
                && en.rightClickPermissionRequired.contains("Override System Protections")
        })
    ] }
}
