import AppKit
import CodexQuotaCore
import CodexQuotaUI
import Foundation

enum GeminiUsageTests {
    static var all: [(String, () -> Bool)] { [
        ("Gemini statusLine map parses five-hour and weekly quotas with plan", statusLineMapBothWindows),
        ("Gemini bridge envelope preserves receivedAt and reset_in_seconds", bridgeEnvelopeAndRelativeReset),
        ("Gemini quota picks tightest Gemini pool and ignores foreign or disabled buckets", tightestPoolAndFiltering),
        ("Gemini weekly-only payload stays single-window without inventing 5h", weeklyOnlyPayload),
        ("Gemini array usage_windows format parses percentages and resets", arrayUsageWindowsFormat),
        ("Gemini parser rejects malformed or out-of-range payloads", rejectsMalformedPayloads),
        ("Gemini CLI usage JSON parses 5h and weekly windows while excluding 3p pools", cliUsageJSONParsesAndFiltersThirdParty),
        ("Gemini group labels do not mask third-party bucket IDs", mixedGroup),
        ("Gemini ignores unsupported explicit periods even near reset", unsupportedPeriods),
        ("Gemini changing the limiting model does not count as a reset", switchingModels),
        ("Gemini remembers each pool and notifies once for a shared reset", sharedReset),
        ("Gemini retains the same reset baseline across CLI and statusLine", switchingSources),
        ("Gemini generic window keys keep model identity", genericWindowKeys),
        ("Gemini migrates compatible legacy compound IDs only", legacyPoolID),
        ("Status bar provider multi-select preserves custom order, rotates, and keeps at least one", statusBarMultiSelectPreferences),
        ("Dual-row status bar renders compact template image with 2D hit-test segments", mergedStatusBarRendering)
    ] }

    private static func data(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private static func date(_ value: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: value)!
    }

    private static func statusLineMapBothWindows() -> Bool {
        let now = date("2026-11-23T14:00:00Z")
        let payload = data([
            "plan_tier": "Pro",
            "product": "antigravity",
            "quota": [
                "gemini-5h": [
                    "remaining_fraction": 0.72,
                    "reset_time": "2026-11-23T18:30:00Z",
                    "reset_in_seconds": 16_200
                ],
                "gemini-weekly": [
                    "remaining_fraction": 0.9378,
                    "reset_time": "2026-11-28T07:50:32Z",
                    "reset_in_seconds": 409_832
                ]
            ]
        ])

        guard let snapshot = GeminiUsageParser.statusLineSnapshot(from: payload, fallbackObservedAt: now) else {
            return false
        }
        return snapshot.remainingPercent == 72
            && snapshot.windowDuration == 18_000
            && snapshot.resetsAt == date("2026-11-23T18:30:00Z")
            && snapshot.planName == "AI Pro"
            && snapshot.planBadgeName == "AI Pro"
            && snapshot.secondaryWindow?.remainingPercent(at: now) == 94
            && snapshot.secondaryWindow?.windowDuration == 604_800
            && snapshot.secondaryWindow?.resetsAt == date("2026-11-28T07:50:32Z")
    }

    private static func bridgeEnvelopeAndRelativeReset() -> Bool {
        let received = date("2026-11-23T15:00:00Z")
        let envelope = data([
            "version": 1,
            "receivedAt": Int(received.timeIntervalSince1970),
            "payload": [
                "plan_tier": "Google AI Ultra",
                "quota": [
                    "gemini-5h": [
                        "remaining_fraction": 0.65,
                        "reset_in_seconds": 7_200
                    ],
                    "gemini-weekly": [
                        "remaining_fraction": 0.80,
                        "reset_in_seconds": 432_000
                    ]
                ]
            ]
        ])

        guard let snapshot = GeminiUsageParser.statusLineSnapshot(
            from: envelope,
            fallbackObservedAt: date("2026-11-23T12:00:00Z")
        ) else {
            return false
        }
        return snapshot.observedAt == received
            && snapshot.planName == "AI Ultra"
            && snapshot.remainingPercent == 65
            && snapshot.resetsAt == received.addingTimeInterval(7_200)
            && snapshot.secondaryWindow?.remainingPercent(at: received) == 80
            && snapshot.secondaryWindow?.resetsAt == received.addingTimeInterval(432_000)
    }

    private static func tightestPoolAndFiltering() -> Bool {
        let now = date("2026-11-23T14:00:00Z")
        let payload = data([
            "quota": [
                "claude-5h": ["remaining_fraction": 0.05, "reset_in_seconds": 3_600],
                "gpt-weekly": ["remaining_fraction": 0.02, "reset_in_seconds": 200_000],
                "gemini-disabled-5h": ["remaining_fraction": 0.01, "disabled": true, "reset_in_seconds": 3_600],
                "gemini-flash-5h": ["remaining_fraction": 0.90, "reset_in_seconds": 10_000],
                "gemini-pro-5h": ["remaining_fraction": 0.40, "reset_in_seconds": 9_000],
                "gemini-pro-weekly": ["remaining_fraction": 0.85, "reset_in_seconds": 300_000]
            ]
        ])

        guard let snapshot = GeminiUsageParser.statusLineSnapshot(from: payload, fallbackObservedAt: now) else {
            return false
        }
        return snapshot.remainingPercent == 40
            && snapshot.resetsAt == now.addingTimeInterval(9_000)
            && snapshot.secondaryWindow?.remainingPercent(at: now) == 85
    }

    private static func weeklyOnlyPayload() -> Bool {
        let now = date("2026-11-23T14:00:00Z")
        let payload = data([
            "quota": [
                "gemini-weekly": [
                    "remaining_fraction": 0.9378,
                    "reset_time": "2026-11-29T07:50:32Z"
                ]
            ]
        ])

        guard let snapshot = GeminiUsageParser.statusLineSnapshot(from: payload, fallbackObservedAt: now) else {
            return false
        }
        return snapshot.remainingPercent == 94
            && snapshot.windowDuration == 604_800
            && snapshot.secondaryWindow == nil
    }

    private static func arrayUsageWindowsFormat() -> Bool {
        let now = date("2026-11-23T14:00:00Z")
        let payload = data([
            "quota": [
                "plan": "pro",
                "usage_windows": [
                    ["type": "5_hour", "remaining_percent": 58, "reset_time": "2026-11-23T17:00:00Z"],
                    ["type": "7_day", "used_percent": 18, "reset_time": "2026-11-28T00:00:00Z"]
                ]
            ]
        ])

        guard let snapshot = GeminiUsageParser.statusLineSnapshot(from: payload, fallbackObservedAt: now) else {
            return false
        }
        return snapshot.planName == "AI Pro"
            && snapshot.remainingPercent == 58
            && snapshot.windowDuration == 18_000
            && snapshot.secondaryWindow?.remainingPercent(at: now) == 82
            && snapshot.secondaryWindow?.windowDuration == 604_800
    }

    private static func rejectsMalformedPayloads() -> Bool {
        let outOfRange = data(["quota": ["gemini-5h": ["remaining_fraction": 1.5]]])
        let booleanValue = data(["quota": ["gemini-5h": ["remaining_fraction": true]]])
        let foreignOnly = data(["quota": ["claude-5h": ["remaining_fraction": 0.5]]])
        let empty = data(["quota": [:]])
        return GeminiUsageParser.statusLineSnapshot(from: outOfRange) == nil
            && GeminiUsageParser.statusLineSnapshot(from: booleanValue) == nil
            && GeminiUsageParser.statusLineSnapshot(from: foreignOnly) == nil
            && GeminiUsageParser.statusLineSnapshot(from: empty) == nil
            && GeminiUsageParser.statusLineSnapshot(from: Data("not json".utf8)) == nil
    }

    private static func cliUsageJSONParsesAndFiltersThirdParty() -> Bool {
        let now = date("2026-12-11T06:30:00Z")
        let payload = data([
            "conversation_id": "",
            "status": "SUCCESS",
            "command": [
                "name": "usage",
                "data": [
                    "groups": [
                        [
                            "name": "Gemini Models",
                            "buckets": [
                                [
                                    "id": "gemini-weekly",
                                    "name": "Weekly Limit Remaining",
                                    "window": "weekly",
                                    "remaining_fraction": 0.7574,
                                    "reset_time": "2026-12-13T15:17:21Z"
                                ],
                                [
                                    "id": "gemini-5h",
                                    "name": "Five Hour Limit Remaining",
                                    "window": "5h",
                                    "remaining_fraction": 0.9768,
                                    "reset_time": "2026-12-11T11:21:38Z"
                                ]
                            ]
                        ],
                        [
                            "name": "Claude and GPT models",
                            "buckets": [
                                [
                                    "id": "3p-weekly",
                                    "window": "weekly",
                                    "remaining_fraction": 0.05
                                ],
                                [
                                    "id": "3p-5h",
                                    "window": "5h",
                                    "remaining_fraction": 0.02
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ])

        guard let snapshot = GeminiUsageParser.cliUsageSnapshot(from: payload, observedAt: now) else {
            return false
        }
        guard snapshot.remainingPercent == 98,
              snapshot.windowDuration == 18_000,
              snapshot.resetsAt == date("2026-12-11T11:21:38Z"),
              snapshot.secondaryWindow?.remainingPercent(at: now) == 76,
              snapshot.secondaryWindow?.windowDuration == 604_800,
              snapshot.secondaryWindow?.resetsAt == date("2026-12-13T15:17:21Z")
        else {
            return false
        }

        // Spinner preamble before JSON is tolerated; failed status is rejected.
        var prefixed = Data("\rFetching...\n".utf8)
        prefixed.append(payload)
        let prefixedParsed = GeminiUsageParser.cliUsageSnapshot(from: prefixed, observedAt: now)
        let failed = data(["status": "ERROR", "command": ["data": ["groups": []]]])
        return prefixedParsed?.remainingPercent == 98
            && GeminiUsageParser.cliUsageSnapshot(from: failed, observedAt: now) == nil
    }

    private static func mixedGroup() -> Bool {
        let payload = data(["groups": [[
            "name": "Gemini Models",
            "buckets": [
                ["id": "gemini-5h", "remaining_percent": 75],
                ["id": "3p-5h", "remaining_percent": 1],
                ["id": "claude-5h", "remaining_percent": 2],
                ["id": "gpt-weekly", "remaining_percent": 3]
            ]
        ]]])
        let snapshot = GeminiUsageParser.cliUsageSnapshot(from: payload)
        return snapshot?.remainingPercent == 75 && snapshot?.secondaryWindow == nil
    }

    private static func unsupportedPeriods() -> Bool {
        let payload = data(["quota": [
            "gemini-5h": ["remaining_percent": 87, "window_seconds": 18_000],
            "gemini-daily": ["remaining_percent": 1, "window_seconds": 86_400, "reset_in_seconds": 1_800],
            "gemini-monthly": ["remaining_percent": 3, "window_duration_mins": 43_200, "reset_in_seconds": 300_000]
        ]])
        let snapshot = GeminiUsageParser.statusLineSnapshot(from: payload)
        return snapshot?.remainingPercent == 87 && snapshot?.secondaryWindow == nil
    }

    private static func switchingModels() -> Bool {
        let now = date("2030-01-01T00:00:00Z")
        func read(pro: Int, proReset: Int, weeklyReset: Int) -> QuotaSnapshot? {
            let payload = data(["quota": [
                "gemini-flash-5h": ["remaining_percent": 40, "reset_in_seconds": 1_000],
                "gemini-pro-5h": ["remaining_percent": pro, "reset_in_seconds": proReset],
                "gemini-weekly": ["remaining_percent": 80, "reset_in_seconds": weeklyReset]
            ]])
            return GeminiUsageParser.statusLineSnapshot(from: payload, fallbackObservedAt: now)
        }
        guard let flash = read(pro: 70, proReset: 2_000, weeklyReset: 100_000),
              let pro = read(pro: 35, proReset: 2_000, weeklyReset: 100_000),
              let renewed = read(pro: 38, proReset: 18_000, weeklyReset: 100_000),
              let week = read(pro: 70, proReset: 2_000, weeklyReset: 604_800) else { return false }
        let first = QuotaResetDetector.evaluate(flash, state: nil)
        let switched = QuotaResetDetector.evaluate(pro, state: first.state)
        guard let data = try? JSONEncoder().encode(switched.state),
              let restored = try? JSONDecoder().decode(QuotaResetNotificationState.self, from: data)
        else { return false }
        return flash.remainingPercent == 40 && pro.remainingPercent == 35
            && switched.cycleStartToNotify == nil
            && QuotaResetDetector.evaluate(renewed, state: restored).cycleStartToNotify == now
            && QuotaResetDetector.evaluate(week, state: restored).cycleStartToNotify == now
    }

    private static func sharedReset() -> Bool {
        let reset = date("2030-01-01T05:00:00Z")
        func read(_ flash: Int, _ pro: Int, at seconds: TimeInterval) -> QuotaSnapshot? {
            let end = reset.addingTimeInterval(seconds < 0 ? 0 : 18_000).timeIntervalSince1970
            let payload = data(["quota": [
                "gemini-flash-5h": ["remaining_percent": flash, "resets_at": end],
                "gemini-pro-5h": ["remaining_percent": pro, "resets_at": end]
            ]])
            return GeminiUsageParser.statusLineSnapshot(from: payload, fallbackObservedAt: reset.addingTimeInterval(seconds))
        }
        guard let flash = read(30, 40, at: -600), let pro = read(30, 20, at: -100),
              let renewed = read(100, 100, at: 1), let later = read(100, 88, at: 150) else { return false }
        let first = QuotaResetDetector.evaluate(flash, state: nil)
        let second = QuotaResetDetector.evaluate(pro, state: first.state)
        guard let data = try? JSONEncoder().encode(second.state),
              let restored = try? JSONDecoder().decode(QuotaResetNotificationState.self, from: data)
        else { return false }
        let third = QuotaResetDetector.evaluate(renewed, state: restored)
        let fourth = QuotaResetDetector.evaluate(later, state: third.state)
        return first.cycleStartToNotify == nil && second.cycleStartToNotify == nil
            && third.cycleStartToNotify == reset && fourth.cycleStartToNotify == nil
    }

    private static func switchingSources() -> Bool {
        let now = date("2030-01-01T00:00:00Z")
        let usage = data(["groups": [[
            "name": "Gemini Models",
            "buckets": [["id": "gemini-pro-5h", "model": "gemini-pro", "model_group": "gemini",
                         "remaining_percent": 37, "reset_in_seconds": 1_000]]
        ]]])
        let push = data(["quota": [
            "gemini-pro-5h": ["remaining_percent": 100, "reset_in_seconds": 18_000]
        ]])
        guard let before = GeminiUsageParser.cliUsageSnapshot(from: usage, observedAt: now),
              let after = GeminiUsageParser.statusLineSnapshot(from: push, fallbackObservedAt: now)
        else { return false }
        let initial = QuotaResetDetector.evaluate(before, state: nil)
        return QuotaResetDetector.evaluate(after, state: initial.state).cycleStartToNotify == now
    }

    private static func genericWindowKeys() -> Bool {
        let now = date("2030-01-01T00:00:00Z")
        func read(_ model: String, id: String?, in seconds: Int) -> QuotaSnapshot? {
            var bucket: [String: Any] = ["model": model, "remaining_percent": 30, "reset_in_seconds": seconds]
            bucket["id"] = id
            return GeminiUsageParser.statusLineSnapshot(from: data(["quota": ["5h": bucket]]), fallbackObservedAt: now)
        }
        let cli = data(["groups": [[
            "name": "Gemini Models",
            "buckets": [["id": "5h", "model": "gemini-pro", "remaining_percent": 100, "reset_in_seconds": 18_000]]
        ]]])
        guard let flash = read("gemini-flash", id: "gemini-flash-5h", in: 1_000),
              let pro = read("gemini-pro", id: "gemini-pro-5h", in: 2_000),
              let flashOnly = read("gemini-flash", id: nil, in: 1_000),
              let proOnly = read("gemini-pro", id: nil, in: 2_000),
              let renewed = read("gemini-pro", id: "gemini-pro-5h", in: 18_000),
              let cliRenewed = GeminiUsageParser.cliUsageSnapshot(from: cli, observedAt: now)
        else { return false }
        let first = QuotaResetDetector.evaluate(flash, state: nil)
        let second = QuotaResetDetector.evaluate(pro, state: first.state)
        let third = QuotaResetDetector.evaluate(flashOnly, state: nil)
        let fourth = QuotaResetDetector.evaluate(proOnly, state: third.state)
        return second.cycleStartToNotify == nil
            && fourth.cycleStartToNotify == nil
            && QuotaResetDetector.evaluate(cliRenewed, state: fourth.state).cycleStartToNotify == now
            && QuotaResetDetector.evaluate(renewed, state: second.state).cycleStartToNotify == now
    }

    private static func legacyPoolID() -> Bool {
        // Generated by the previous CLI parser, with both group and model metadata.
        let legacy = #"{"cyclesByDuration":[18000,{"start":915131800,"isArmed":true,"poolID":"gemini-pro-5h|gemini|gemini-pro"}],"lastObservedCycleStart":915131800,"isArmed":true}"#
        let conflict = legacy.replacingOccurrences(of: "|gemini-pro", with: "|gemini-flash")
        let now = date("2030-01-01T00:00:00Z")
        let push = data(["quota": ["gemini-pro-5h": ["remaining_percent": 100, "reset_in_seconds": 18_000]]])
        let decoder = JSONDecoder()
        guard let before = try? decoder.decode(QuotaResetNotificationState.self, from: Data(legacy.utf8)),
              let other = try? decoder.decode(QuotaResetNotificationState.self, from: Data(conflict.utf8)),
              let after = GeminiUsageParser.statusLineSnapshot(from: push, fallbackObservedAt: now)
        else { return false }
        let renewed = QuotaResetDetector.evaluate(after, state: before)
        return renewed.cycleStartToNotify == now
            && QuotaResetDetector.evaluate(after, state: renewed.state).cycleStartToNotify == nil
            && QuotaResetDetector.evaluate(after, state: other).cycleStartToNotify == nil
    }

    private static func statusBarMultiSelectPreferences() -> Bool {
        let suite = "CodexQuotaTests.GeminiMulti.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return false }
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        var prefs = DisplayPreferences(defaults: defaults)
        // Defaults to selected provider for backward compatibility.
        guard prefs.statusBarProviders == [.codex] else { return false }
        defaults.set("claude", forKey: "selectedQuotaProvider")
        guard prefs.statusBarProviders == [.claude] else { return false }

        // Multi-select preserves user order and deduplicates.
        prefs.statusBarProviders = [.gemini, .codex, .gemini]
        guard prefs.statusBarProviders == [.gemini, .codex] else { return false }

        // Rotating swaps top and bottom for two providers.
        let swapped = prefs.rotateStatusBarProviders()
        guard swapped == [.codex, .gemini] else { return false }

        // Toggling adds Claude to the end, rotates cleanly across three, and refuses to uncheck the last item.
        let allThree = prefs.toggleStatusBarProvider(.claude)
        guard allThree == [.codex, .gemini, .claude] else { return false }
        let rotatedThree = prefs.rotateStatusBarProviders()
        guard rotatedThree == [.gemini, .claude, .codex] else { return false }
        _ = prefs.toggleStatusBarProvider(.codex)
        _ = prefs.toggleStatusBarProvider(.claude)
        guard prefs.statusBarProviders == [.gemini] else { return false }
        let kept = prefs.toggleStatusBarProvider(.gemini)
        guard kept == [.gemini] else { return false }

        // Empty write is ignored.
        prefs.statusBarProviders = []
        return prefs.statusBarProviders == [.gemini]
    }

    private static func mergedStatusBarRendering() -> Bool {
        let renderer = BatteryStatusRenderer()
        let single = renderer.multiPresentation(
            items: [StatusBarProviderItem(provider: .gemini, remainingPercent: 88)],
            style: .native,
            identityMode: .logo,
            language: .simplifiedChinese
        )
        guard single.image.isTemplate,
              single.segments.count == 1,
              single.segments[0].provider == .gemini,
              single.accessibilityLabel.contains("Gemini"),
              single.accessibilityLabel.contains("88%")
        else { return false }

        // Two providers stack into two compact rows with optional secondary mini-bars and top/bottom 2D hit testing.
        let dual = renderer.multiPresentation(
            items: [
                StatusBarProviderItem(provider: .codex, remainingPercent: 82, secondaryRemainingPercent: 64),
                StatusBarProviderItem(provider: .gemini, remainingPercent: 68, secondaryRemainingPercent: 91)
            ],
            style: .digits,
            identityMode: .hidden,
            language: .simplifiedChinese
        )
        let dualWidth = dual.image.size.width
        let dualHeight = dual.image.size.height
        guard dual.image.isTemplate,
              dualHeight == 20,
              dualWidth > 44 && dualWidth < 72,
              dual.segments.count == 2,
              dual.segments.map(\.provider) == [.codex, .gemini],
              dual.provider(at: CGPoint(x: dualWidth / 2, y: 4)) == .codex,
              dual.provider(at: CGPoint(x: dualWidth / 2, y: 15)) == .gemini,
              dual.accessibilityLabel.contains("Codex"),
              dual.accessibilityLabel.contains("Gemini")
        else { return false }

        // Three providers stack first two on the left and place the third on the right with a divider.
        let triple = renderer.multiPresentation(
            items: [
                StatusBarProviderItem(provider: .codex, remainingPercent: 82, secondaryRemainingPercent: 64),
                StatusBarProviderItem(provider: .gemini, remainingPercent: 94, secondaryRemainingPercent: 80),
                StatusBarProviderItem(provider: .claude, remainingPercent: 65, secondaryRemainingPercent: 72)
            ],
            style: .native,
            identityMode: .logo,
            language: .simplifiedChinese
        )
        let width = triple.image.size.width
        let height = triple.image.size.height
        guard triple.image.isTemplate,
              height == 20,
              width > 65 && width < 115,
              triple.segments.count == 3,
              triple.segments.map(\.provider) == [.codex, .gemini, .claude],
              triple.provider(at: CGPoint(x: 8, y: 4)) == .codex,
              triple.provider(at: CGPoint(x: 8, y: 15)) == .gemini,
              triple.provider(at: CGPoint(x: width - 8, y: 4)) == .claude,
              triple.provider(at: CGPoint(x: width - 8, y: 15)) == .claude,
              triple.accessibilityLabel.contains("Codex"),
              triple.accessibilityLabel.contains("Claude"),
              triple.accessibilityLabel.contains("Gemini")
        else { return false }

        let textMode = renderer.multiPresentation(
            items: [
                StatusBarProviderItem(provider: .codex, remainingPercent: 50),
                StatusBarProviderItem(provider: .gemini, remainingPercent: nil)
            ],
            style: .embedded,
            identityMode: .text,
            language: .english
        )
        return textMode.image.isTemplate
            && textMode.image.size.height == 20
            && textMode.segments.map(\.provider) == [.codex, .gemini]
            && textMode.provider(at: CGPoint(x: 10, y: 4)) == .codex
            && textMode.provider(at: CGPoint(x: 10, y: 15)) == .gemini
            && textMode.accessibilityLabel.contains("50%")
            && textMode.accessibilityLabel.contains("unknown")
    }
}
