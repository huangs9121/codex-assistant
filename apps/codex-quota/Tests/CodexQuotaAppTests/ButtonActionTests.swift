import AppKit
import CodexQuotaCore
import SwiftUI
import Testing
@testable import CodexQuotaApp

@MainActor
private func control<T: NSControl>(_ type: T.Type, _ selector: String, in view: NSView) throws -> T {
    try #require(descendants(type, in: view).first { $0.action == NSSelectorFromString(selector) })
}

@MainActor
private func checkRemoveButton(in view: NSView, table: NSTableView) throws {
    let minus = try control(NSButton.self, "removeRule", in: view)
    table.deselectAll(nil)
    #expect(!minus.isEnabled)
    table.selectRowIndexes([0], byExtendingSelection: false)
    #expect(minus.isEnabled)
    table.deselectAll(nil)
    #expect(!minus.isEnabled)
}

@Suite(.serialized) @MainActor
struct ButtonActionTests {
    private let text = AppText(language: .simplifiedChinese)

    init() { _ = NSApplication.shared }

    @Test func multiPanelPreviewsKeepTheirProviders() {
        #expect(NotchPreview(state: "multi-panel").model.statusBarProviders == [.codex, .gemini])
        #expect(NotchPreview(state: "triple-panel").model.statusBarProviders == [.codex, .gemini, .claude])
    }

    @Test func saveUnchangedSourcePreservesBothCommandKeys() throws {
        let suite = "CodexQuota.KeyEditor.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = DoubleCommandTapController(defaults: defaults)
        let editor = CodexInvocationSettingsPanelController(
            defaults: defaults, text: text, doubleCommandTapController: keys,
            onEnabledChanged: { _ in }, onGestureSaved: {}, onPermissionRefresh: {}
        )
        let view = editor.contentView
        let window = testWindow(view, size: NSSize(width: 850, height: 520))
        editor.didBecomeVisible()
        defer { editor.didHide(); window.orderOut(nil) }
        let table = try #require(descendants(NSTableView.self, in: view).first)
        try checkRemoveButton(in: view, table: table)
        let original = keys.rules
        try #require(original.first?.trigger == .modifierTap(keyCodes: [54, 55], tapCount: 2))
        let cell = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        try control(NSButton.self, "showManual:", in: cell).performClick(nil)
        let sheet = try #require(window.attachedSheet?.contentView)
        try control(NSButton.self, "saveManual", in: sheet).performClick(nil)
        #expect(DoubleCommandTapController.loadRules(from: defaults) == original)
    }

    @Test func editingFirstDirectionPreservesSecondUntilExplicitlyCleared() throws {
        let suite = "CodexQuota.GestureEditor.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: MouseGesturePreferences.enabledDefaultsKey)
        MouseGestureController.saveRules([.init(gesture: [.down, .left])], to: defaults)
        let editor = MouseGestureSettingsPanelController(
            defaults: defaults, text: text, controller: MouseGestureController(defaults: defaults),
            onRulesChanged: {}
        )
        let view = editor.contentView
        let window = testWindow(view, size: NSSize(width: 850, height: 520))
        editor.didBecomeVisible()
        defer { editor.didHide(); window.orderOut(nil) }
        let table = try #require(descendants(NSTableView.self, in: view).first)
        try checkRemoveButton(in: view, table: table)
        table.moveColumn(0, toColumn: 1)
        func directionPopup(_ tag: Int) throws -> NSPopUpButton {
            let index = table.column(withIdentifier: NSUserInterfaceItemIdentifier("gesture"))
            try #require(index == 1)
            let cell = try #require(table.view(atColumn: index, row: 0, makeIfNecessary: true))
            return try #require(descendants(NSPopUpButton.self, in: cell).first { $0.tag == tag })
        }
        func choose(_ tag: Int, title: String, enabled: Bool = true) throws {
            let popup = try directionPopup(tag)
            let item = try #require(popup.item(withTitle: title))
            #expect(item.isEnabled == enabled)
            popup.selectItem(withTitle: title)
            try #require(popup.sendAction(popup.action, to: popup.target))
        }
        try choose(0, title: MouseGestureDirection.left.symbol, enabled: false)
        #expect(MouseGestureController.loadRules(from: defaults).first?.gesture == [.down, .left])
        try choose(1, title: MouseGestureDirection.down.symbol, enabled: false)
        #expect(MouseGestureController.loadRules(from: defaults).first?.gesture == [.down, .left])
        try choose(0, title: MouseGestureDirection.right.symbol)
        #expect(MouseGestureController.loadRules(from: defaults).first?.gesture == [.right, .left])
        let second = try directionPopup(1)
        #expect(second.item(withTitle: MouseGestureDirection.down.symbol)?.isEnabled == true)
        #expect(second.item(withTitle: MouseGestureDirection.right.symbol)?.isEnabled == false)
        try choose(1, title: MouseGestureDirection.right.symbol, enabled: false)
        #expect(try directionPopup(1).titleOfSelectedItem == MouseGestureDirection.left.symbol)
        try choose(1, title: text.none)
        #expect(MouseGestureController.loadRules(from: defaults).first?.gesture == [.right])
    }

    @Test func presetAfterFnCannotBeOverwrittenByAModifier() throws {
        var saved: KeyMappingShortcut?
        let view = SystemActionPicker(selection: .init(keyCode: 63, flags: 0), language: text.language,
                                      onSave: { saved = $0 }, onCancel: {})
        let modifier = try #require(descendants(NSButton.self, in: view).first { $0.title == "Command" })
        let preset = try control(NSButton.self, "selectAction:", in: view)
        #expect(!modifier.isEnabled)
        preset.performClick(nil)
        #expect(!modifier.isEnabled)
        modifier.performClick(nil)
        try control(NSButton.self, "saveSelection", in: view).performClick(nil)
        #expect(saved?.keyCode == UInt16(preset.tag))
        let popup = try control(NSPopUpButton.self, "selectCustom", in: view)
        popup.selectItem(at: 0)
        try #require(popup.sendAction(popup.action, to: popup.target))
        #expect(modifier.isEnabled)
    }

    @Test func calendarWithoutAnnouncementOpensTheCalendar() async throws {
        let suite = "CodexQuota.Calendar.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StatusPanelModel(defaults: defaults)
        model.update(showsResetForecast: true)
        var opened: [URL] = []
        let delegate = AppDelegate(panelModel: model, openResetURL: { opened.append($0) })
        defer { withExtendedLifetime(delegate) {} }
        let panel = DailyPanelContent(model: model, text: text, actions: delegate.notchActions)
        let window = testWindow(NSHostingView(rootView: panel))
        defer { window.orderOut(nil) }
        try await press("打开重置日历", in: window)
        #expect(opened == [CodexResetFeed.calendarURL])

        let feed = try CodexResetFeed.decode(Data("""
        {"schemaVersion":1,"timezone":"Asia/Shanghai","count":1,"events":[{
          "id":"event-100","type":"direct_reset","label":"测试","status":"announced",
          "title":"测试","scope":"","createdAt":"2026-09-12T11:20:36+08:00",
          "updatedAt":"2026-09-12T11:20:36+08:00","url":"https://aihot.news/resets",
          "posts":[{"id":"100","publishedAt":"2026-09-12T11:20:36+08:00","stage":"预告",
           "text":"测试","originalText":"Test","url":"https://x.com/thsottiaux/status/100"}]}]}
        """.utf8))
        model.tick(at: try #require(feed.events.first?.activityAt))
        model.update(resetCalendar: CodexResetCache(feed: feed, etag: nil))
        delegate.notchActions.reset()
        #expect(opened.last?.absoluteString == "https://x.com/thsottiaux/status/100")
    }

    @Test func nodeHistoryRespondsInTheMiddleAndProtectsUnreadableFiles() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let damaged = Data("{bad".utf8)
        try damaged.write(to: file)
        let blocked = NodeScoreModel(file: file)
        blocked.name = "sample"
        #expect(!blocked.canStart)
        #expect(try Data(contentsOf: file) == damaged)
        var earlier = NodeScore(name: "sample")
        earlier.date = Date().addingTimeInterval(-3600)
        let recent = NodeScore(name: "sample")
        try JSONEncoder().encode([earlier, recent]).write(to: file)
        let model = NodeScoreModel(file: file)
        #expect(model.canStart)
        let view = NSHostingView(rootView: NodeScoreView(model: model))
        view.sizingOptions = []
        let window = testWindow(view, size: NSSize(width: 1120, height: 760))
        defer { window.orderOut(nil) }
        try #require(model.selected == recent.id)
        try await press("查看这次测试的评分", in: window, index: 1)
        #expect(model.selected == earlier.id)
        try await press("查看这次测试的评分", in: window)
        #expect(model.selected == recent.id)
    }
}

extension ButtonActionTests {
    @Test func staleTerminalReportsFailureAndRefreshes() async throws {
        let suite = "CodexQuota.CLI.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let model = StatusPanelModel(defaults: defaults)
        let tasks = TaskStatusController(environment: ["CODEX_QUOTA_TASKS_DIR": home.path],
                                         homeDirectory: home, defaults: defaults)
        let delegate = AppDelegate(panelModel: model, taskStatusController: tasks)
        let stale = CodexCLIProcess(pid: -1, tty: nil)
        model.update(tasks: [], desktopThreads: [], desktopThreadGroups: [], cliProcesses: ["stale": stale],
                     hasCompletedTasks: false)
        var messages = [String]()
        delegate.presentAlert = { messages.append($0.messageText) }
        let action = delegate.notchActions.cli
        let result = action("stale", stale)
        #expect(result == .unavailable)
        try #require(messages.count == 1 && !messages[0].isEmpty)
        let deadline = ContinuousClock.now + .seconds(12)
        while model.cliProcesses["stale"] != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.cliProcesses["stale"] == nil)
        withExtendedLifetime(delegate) {}
    }

    @Test func islandResumeChecksExecutableAvailability() async throws {
        let suite = "CodexQuota.Resume.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StatusPanelModel(defaults: defaults)
        let id = UUID().uuidString
        let task = TaskStatusSnapshot(id: "sample", startedAt: Date(), sessionUUID: id, mode: nil,
                                      taskName: "sample", isBackgroundTask: false, status: .done,
                                      exitCode: 0, lastMessage: nil)
        model.update(tasks: [task], desktopThreads: [], desktopThreadGroups: [], cliProcesses: [:],
                     hasCompletedTasks: true)
        let delegate = AppDelegate(panelModel: model)
        var actions = delegate.notchActions
        var requested = [String]()
        actions.resume = { uuid, _ in requested.append(uuid); return .openedTerminal }
        let panel = DailyPanelContent(model: model, text: text, actions: actions)
        let window = testWindow(NSHostingView(rootView: panel))
        defer { window.orderOut(nil) }
        try await press(text.codexCLIUnavailable, in: window)
        #expect(requested.isEmpty)
        model.canResumeTaskSessions = true
        try await Task.sleep(for: .milliseconds(80))
        try await press("恢复任务", in: window)
        #expect(requested == [id])
    }
}
