import AppKit
import CodexQuotaCore
import Testing
@testable import CodexQuotaApp

@MainActor
func testWindow(_ view: NSView, size: NSSize? = nil) -> NSWindow {
    let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    window.setContentSize(size ?? view.fittingSize)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.orderFrontRegardless()
    view.layoutSubtreeIfNeeded()
    return window
}

@MainActor
func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    var result = [T]()
    if let match = view as? T { result.append(match) }
    for child in view.subviews { result += descendants(type, in: child) }
    return result
}

// Send events only to the test window. No global pointer or Accessibility grant is needed.
@MainActor
func press(_ label: String, in window: NSWindow, index: Int = 0) async throws {
    let view = try #require(window.contentView)
    view.layoutSubtreeIfNeeded()
    let anchors = descendants(HelpAnchorView.self, in: view).filter { $0.text == label }
    try #require(anchors.indices.contains(index), "Missing button: \(label)")
    let anchor = anchors[index]
    let point = anchor.convert(NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        window.sendEvent(event)
    }

    try await Task.sleep(for: .milliseconds(80))
}

@Test @MainActor
func menuBarEraserOnlyHidesCompletedCodexSessions() async throws {
    try await checkClearScope(.sessions)
}

@Test @MainActor
func menuBarSchedulerOnlyArchivesScheduledTasks() async throws {
    try await checkClearScope(.scheduled)
}

@Test @MainActor
func islandClearProcessesBothLists() async throws {
    try await checkClearScope(.island)
}

private enum ClearEntry { case sessions, scheduled, island }

@MainActor
private func checkClearScope(_ entry: ClearEntry) async throws {
    _ = NSApplication.shared
    let suite = "CodexQuota.SessionClearTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let sessions = home.appendingPathComponent(".codex/sessions")
    let scheduler = home.appendingPathComponent("scheduler")
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: scheduler, withIntermediateDirectories: true)

    let completed = sessions.appendingPathComponent("rollout-finished.jsonl")
    let content = """
    {"type":"session_meta","payload":{"originator":"Codex Desktop","source":"vscode","id":"finished"}}
    {"type":"event_msg","payload":{"type":"task_complete"}}

    """
    try content.write(to: completed, atomically: true, encoding: .utf8)
    let unknown = sessions.appendingPathComponent("rollout-unknown.jsonl")
    try #"{"type":"session_meta","payload":{"originator":"Codex Desktop","source":"vscode","id":"unknown"}}"#
        .write(to: unknown, atomically: true, encoding: .utf8)
    let scheduled = scheduler.appendingPathComponent("20260818-110736-events.jsonl")
    try "EXIT_CODE=0\n".write(to: scheduled, atomically: true, encoding: .utf8)

    let taskID = "00000000-0000-4000-8000-000000000009"
    if entry == .sessions {
        try "2026-08-18 11:07:36 \(taskID) sync sample.md\n"
            .write(to: scheduler.appendingPathComponent("sessions.log"), atomically: true, encoding: .utf8)
    }

    // A miswired global clear must fail the scheduler assertion instead of blocking on its alert.
    UserDefaults.standard.register(defaults: [
        "skipClearCompletedTasksConfirmation": true,
        "skipClearScheduledTasksConfirmation": true
    ])
    let model = StatusPanelModel(defaults: defaults)
    let tasks = TaskStatusController(
        environment: ["CODEX_QUOTA_TASKS_DIR": scheduler.path], homeDirectory: home, defaults: defaults
    )
    let delegate = AppDelegate(panelModel: model, taskStatusController: tasks)
    defer { withExtendedLifetime(delegate) {} }
    let result = await withCheckedContinuation { continuation in
        tasks.check { continuation.resume(returning: $0) }
    }
    model.update(tasks: result.tasks, desktopThreads: result.desktopThreads,
                 desktopThreadGroups: result.desktopThreadGroups, cliProcesses: result.cliProcesses,
                 hasCompletedTasks: result.hasCompletedTasks)
    try #require(model.hasCompletedTasks && model.canClearCompletedSessions)
    try #require(Set(model.desktopThreadGroups.map(\.id)) == ["finished", "unknown"])

    if entry == .sessions {
        // Model a scheduler job that completed between the last poll and the eraser click.
        try #require(result.tasks.first?.sessionUUID == taskID)
        TaskStatusStore(defaults: defaults).notificationState = TaskNotificationState(
            lastScannedAt: Date(), unfinishedSessionUUIDs: [taskID], notifiedSessionUUIDs: []
        )
    }

    let host = delegate.panelController.hostingController
    if entry == .island {
        delegate.notchActions.clear()
    } else {
        let window = testWindow(host.view)
        defer { window.orderOut(nil) }
        let text = host.rootView.text
        try await press(entry == .sessions ? text.clearFinishedThreads : text.clearCompletedTasks, in: window)
    }

    let deadline = ContinuousClock.now + .seconds(12)
    while ((entry != .scheduled && model.canClearCompletedSessions) ||
           (entry != .sessions && model.hasCompletedTasks)) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(model.canClearCompletedSessions == (entry == .scheduled))
    try #require(model.hasCompletedTasks == (entry == .sessions))
    // A miswired clear can queue a second scan after the first visible update.
    // Wait for a fresh accepted scan so an early check cannot miss that second mutation.
    var refreshed: TaskStatusController.Result?
    while refreshed == nil && ContinuousClock.now < deadline {
        tasks.check { refreshed = $0 }
        try await Task.sleep(for: .milliseconds(25))
    }
    let final = try #require(refreshed)
    #expect(final.hasCompletedTasks == (entry == .sessions))
    #expect(final.desktopThreadGroups.contains { $0.id == "finished" } == (entry == .scheduled))
    let hidden = TaskStatusStore(defaults: defaults).hiddenDesktopThreadIDs
    #expect(hidden == (entry == .scheduled ? [] : ["finished"]))
    #expect(model.canClearCompletedSessions == (entry == .scheduled))
    #expect(model.hasCompletedTasks == (entry == .sessions))
    #expect(model.desktopThreadGroups.contains { $0.id == "unknown" })
    #expect(try String(contentsOf: completed, encoding: .utf8) == content)
    if entry == .sessions {
        #expect(final.completedTasks.compactMap(\.sessionUUID) == [taskID])
        #expect(try String(contentsOf: scheduled, encoding: .utf8) == "EXIT_CODE=0\n")
    } else {
        #expect(!FileManager.default.fileExists(atPath: scheduled.path))
    }
}

@Test @MainActor
func providerClearIncludesCompletedSessionsBeyondTheDisplayLimit() async throws {
    _ = NSApplication.shared
    UserDefaults.standard.register(defaults: [
        "skipClearClaudeSessionsConfirmation": true, "skipClearGeminiSessionsConfirmation": true
    ])
    for provider in [QuotaProvider.claude, .gemini] {
        let suite = "CodexQuota.ProviderClear.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StatusPanelModel(defaults: defaults)
        model.selectQuotaProvider(provider)
        var claude = [ClaudeCodeSession]()
        var gemini = [AntigravitySession]()
        for index in 0..<23 {
            let id = "sample-\(index)"
            let date = Date(timeIntervalSince1970: Double(1000 + index))
            claude.append(.init(id: id, title: id, folderName: nil, lastActiveAt: date,
                                status: index == 0 ? .running : index == 1 ? .waiting : .completed,
                                origin: .desktop(sessionID: id)))
            gemini.append(.init(id: id, title: id, folderName: nil, lastActiveAt: date,
                                status: index == 0 ? .running : index == 1 ? .waiting : .completed,
                                origin: .desktop(conversationID: id)))
        }
        model.updateClaudeSessions(claude)
        model.updateGeminiSessions(gemini)
        let delegate = AppDelegate(panelModel: model)
        defer { withExtendedLifetime(delegate) {} }
        let host = delegate.panelController.hostingController
        let window = testWindow(host.view)
        defer { window.orderOut(nil) }
        try #require(model.claudeSessions.count == 10 && model.geminiSessions.count == 10)
        try await press(host.rootView.text.language == .simplifiedChinese ? "清理已完成" : "Clear completed", in: window)

        let restored = StatusPanelModel(defaults: defaults)
        restored.updateClaudeSessions(claude)
        restored.updateGeminiSessions(gemini)
        for state in [model, restored] {
            let ids = provider == .claude ? state.claudeSessions.map(\.id) : state.geminiSessions.map(\.id)
            #expect(Set(ids) == ["sample-0", "sample-1"])
            #expect(state.canClearClaudeSessions == (provider != .claude))
            #expect(state.canClearGeminiSessions == (provider != .gemini))
            #expect((provider == .claude ? state.geminiSessions.count : state.claudeSessions.count) == 10)
        }
    }
}

@Test @MainActor
func offscreenCompletionsAreClearableAndReactivatedSessionsReturn() throws {
    let suite = "CodexQuota.Offscreen.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = StatusPanelModel(defaults: defaults)
    func scan(activeCount: Int, total: Int) {
        model.updateClaudeSessions((0..<total).map { index in
            ClaudeCodeSession(id: "\(index)", title: "sample", folderName: nil,
                              lastActiveAt: Date(timeIntervalSince1970: Double(index)),
                              status: index < activeCount ? .running : .completed,
                              origin: .desktop(sessionID: "\(index)"))
        })
        model.updateGeminiSessions((0..<total).map { index in
            AntigravitySession(id: "\(index)", title: "sample", folderName: nil,
                               lastActiveAt: Date(timeIntervalSince1970: Double(index)),
                               status: index < activeCount ? .running : .completed,
                               origin: .desktop(conversationID: "\(index)"))
        })
    }
    scan(activeCount: 10, total: 10)
    #expect(!model.canClearClaudeSessions && !model.canClearGeminiSessions)
    scan(activeCount: 10, total: 11)
    #expect(model.canClearClaudeSessions && model.canClearGeminiSessions)
    model.hideCompletedClaudeSessions()
    model.hideCompletedGeminiSessions()
    scan(activeCount: 10, total: 11)
    #expect(!model.canClearClaudeSessions && !model.canClearGeminiSessions)
    #expect(model.claudeSessions.count == 10 && model.geminiSessions.count == 10)
    scan(activeCount: 11, total: 11)
    #expect(model.claudeSessions.contains { $0.id == "10" })
    #expect(model.geminiSessions.contains { $0.id == "10" })
    scan(activeCount: 10, total: 11)
    #expect(model.canClearClaudeSessions && model.canClearGeminiSessions)
}
