import AppKit
import ApplicationServices
import CodexQuotaCore
import Foundation

enum SystemPrivacyAccess {
    static var isAccessibilityTrusted: Bool {
        checkAccessibilityTrust(prompt: false)
    }

    @discardableResult
    static func requestAccessibilityPermission() -> Bool {
        checkAccessibilityTrust(prompt: true)
    }

    @discardableResult
    static func openSettings(for pane: SystemPrivacyPane) -> Bool {
        for url in SystemPrivacyGuidance.settingsURLs(for: pane) {
            if NSWorkspace.shared.open(url) {
                return true
            }
        }
        return false
    }

    private static func checkAccessibilityTrust(prompt: Bool) -> Bool {
        if #available(macOS 27.3, *) {
            // macOS 27.3 distinguishes per-app control from full system override.
            // Global CGEvent taps require control over all applications.
            var options: [String: Any] = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications as String
            ]
            if prompt {
                options["AXTrustedCheckOptionPrompt"] = true
            }
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        if prompt {
            // Documented string value of kAXTrustedCheckOptionPrompt avoids Swift 6's
            // shared-C-global concurrency warning.
            return AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        return AXIsProcessTrusted()
    }
}
