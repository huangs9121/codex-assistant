import AppKit
import Testing
@testable import CodexQuotaApp

@Suite(.serialized) @MainActor
struct BackgroundWorkTests {
    @Test func onlyCompletedNetworkFailuresCanKeepTheQuotaServer() {
        typealias Failure = CodexRateLimitController.Failure
        for message in ["Error sending request", "DNS error", "connection reset", "connection refused", "timed out"] {
            #expect(Failure.serverError(message).canReuseServer)
        }
        for failure in [Failure.exited, .timedOut, .unreadable, .serverError("authentication required")] {
            #expect(!failure.canReuseServer)
        }
    }

    @Test func closedPopoverReleasesItsContentAndCanReopen() async throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        let controller = delegate.panelController
        weak var oldPanel: NSPopover?
        controller.close()
        #expect(controller.activePopover == nil)
        weak var old: NSViewController?
        autoreleasepool {
            old = controller.hostingController
            oldPanel = controller.activePopover
            #expect(oldPanel != nil)
            #expect(old != nil)
            controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        }
        try await Task.sleep(for: .milliseconds(120))
        #expect(old == nil)
        #expect(oldPanel == nil)
        let reopened = controller.hostingController
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: NSPopover()))
        #expect(reopened === controller.hostingController)
        withExtendedLifetime(delegate) {}
    }
}

import CodexQuotaCore

@Suite(.serialized) @MainActor
struct IdleRefreshTests {
    @Test func idleScansAvoidRepeatedWritesButPersistProgressOnExit() async throws {
        let suite = "CodexQuota.Idle.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TaskStatusStore(defaults: defaults)
        let controller = TaskStatusController(environment: [:], homeDirectory: home, defaults: defaults)
        func scan() async {
            await withCheckedContinuation { continuation in
                controller.check { _ in continuation.resume() }
            }
        }
        await scan()
        let first = try #require(store.notificationState)
        await scan()
        #expect(store.notificationState == first)
        controller.invalidate()
        #expect(try #require(store.notificationState).lastScannedAt > first.lastScannedAt)
    }

    @Test func hiddenProviderScansOnlyForReactivatingClearedConversations() throws {
        let suite = "CodexQuota.Visibility.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for provider in ["claude", "gemini"] {
            defaults.set(provider, forKey: "selectedQuotaProvider")
            let model = StatusPanelModel(defaults: defaults)
            #expect(!model.needsProviderSessionScan(listVisible: false))
            #expect(model.needsProviderSessionScan(listVisible: true))
            defaults.set(["recent"], forKey: provider == "claude" ? "hiddenClaudeSessionIDs" : "hiddenGeminiSessionIDs")
            let restored = StatusPanelModel(defaults: defaults)
            #expect(restored.needsProviderSessionScan(listVisible: false))
        }
    }
}

extension IdleRefreshTests {
    @Test func changedJobsAreDurableAndLateHistoryIsNotANewCompletion() throws {
        let suite = "CodexQuota.Completions.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TaskStatusStore(defaults: defaults)
        let controller = TaskStatusController(environment: [:], defaults: defaults)
        func time(_ t: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(t)) }
        func job(_ id: String, _ t: Int, _ status: TaskExecutionStatus) -> TaskStatusSnapshot {
            .init(id: id, startedAt: time(t), sessionUUID: id, mode: nil, taskName: nil,
                  isBackgroundTask: false, status: status, exitCode: nil, lastMessage: nil)
        }
        _ = controller.detectCompletion([], now: time(100))
        _ = controller.detectCompletion([], now: time(200))
        #expect(store.notificationState?.lastScannedAt == time(100))
        let late = controller.detectCompletion([job("past", 150, .done)], now: time(220))
        #expect(late.completedTasks.isEmpty)
        _ = controller.detectCompletion([job("current", 230, .running)], now: time(240))
        #expect(store.notificationState?.unfinishedSessionUUIDs == ["current"])
        let done = controller.detectCompletion([job("current", 230, .done)], now: time(255))
        #expect(done.completedTasks.map(\.id) == ["current"])
        #expect(store.notificationState?.notifiedSessionUUIDs == ["current"])
        for t in stride(from: 270, through: 540, by: 15) {
            #expect(controller.detectCompletion([job("current", 230, .done)], now: time(t)).completedTasks.isEmpty)
            #expect(store.notificationState?.lastScannedAt == time(255))
        }
        _ = controller.detectCompletion([], now: time(555))
        #expect(store.notificationState?.lastScannedAt == time(555))
        _ = controller.detectCompletion([], now: time(570))
        store.notificationState = nil
        controller.invalidate()
        #expect(store.notificationState == nil)
    }
}

extension IdleRefreshTests {
    @Test func unchangedGuideRefreshDoesNotInvalidateItsViews() {
        var next = OnboardingWindowController.Snapshot()
        let guide = OnboardingWindowController(
            snapshot: { next }, setFeatureEnabled: { _, _ in }, openSettings: { _ in },
            requestAccessibility: {}, requestInputMonitoring: {}
        )
        var changes = 0
        let token = guide.objectWillChange.sink { changes += 1 }
        for _ in 0..<3 { guide.refresh() }
        #expect(changes == 0)
        next.accessibilityTrusted = true
        guide.refresh()
        guide.refresh()
        #expect(changes == 1)
        withExtendedLifetime(token) {}
    }
}
