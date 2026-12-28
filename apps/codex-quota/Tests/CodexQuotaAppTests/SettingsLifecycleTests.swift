import AppKit
import CodexQuotaCore
import Testing
@testable import CodexQuotaApp

@Suite(.serialized) @MainActor
struct SettingsLifecycleTests {
    @MainActor
    private final class Fixture {
        let suite = "CodexQuota.SettingsLifecycle.\(UUID().uuidString)"
        let defaults: UserDefaults
        let text = AppText(language: .simplifiedChinese)
        var requestedEditors: [QuickToolsPanelController.Page] = []
        weak var keyboard: CodexInvocationSettingsPanelController?
        weak var gesture: MouseGestureSettingsPanelController?

        init() throws {
            _ = NSApplication.shared
            defaults = try #require(UserDefaults(suiteName: suite))
            defaults.set(false, forKey: DoubleCommandTapController.isEnabledDefaultsKey)
            defaults.set(false, forKey: MouseGesturePreferences.enabledDefaultsKey)
        }

        func makeController() -> QuickToolsPanelController {
            QuickToolsPanelController(
                defaults: defaults, text: text,
                mouseScrollReversalController: MouseScrollReversalController(defaults: defaults),
                codexInvocationSettingsController: makeKeyboard,
                mouseGestureSettingsController: makeGesture,
                onScrollReversalEnabledChanged: { _ in }
            )
        }

        func makeKeyboard() -> CodexInvocationSettingsPanelController {
            requestedEditors.append(.globalShortcut)
            let editor = CodexInvocationSettingsPanelController(
                defaults: defaults, text: text, doubleCommandTapController: DoubleCommandTapController(defaults: defaults),
                onEnabledChanged: { _ in }, onGestureSaved: {}, onPermissionRefresh: {}
            )
            keyboard = editor
            return editor
        }

        func makeGesture() -> MouseGestureSettingsPanelController {
            requestedEditors.append(.rightClickGesture)
            let editor = MouseGestureSettingsPanelController(
                defaults: defaults, text: text, controller: MouseGestureController(defaults: defaults), onRulesChanged: {}
            )
            gesture = editor
            return editor
        }
    }

    @Test func backgroundSyncDoesNotBuildWindowOrEditors() throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let controller = fixture.makeController()
        controller.configureSettings(stateProvider: { _ in
            Issue.record("Hidden settings requested a page snapshot")
            return .init()
        }, actions: .init())
        controller.refreshSettings()
        #expect(!controller.isQuotaPageVisible)
        #expect(!controller.needsPeriodicRefresh)
        #expect(!NSApp.windows.contains { $0.delegate === controller })
        #expect(controller.sidebarHost == nil)
        #expect(fixture.requestedEditors.isEmpty)
    }

    @Test func closeDetachesContentAndReopensTheSamePageInTheSameWindow() throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let controller = fixture.makeController()
        var closes = 0
        var actions = QuickToolsPanelController.SettingsActions()
        actions.onClose = { closes += 1 }
        controller.configureSettings(stateProvider: { _ in .init() }, actions: actions)
        // Prepare but never present, activate the app or request permission.
        let window = controller.prepare(page: .quota)
        let frame = window.frame
        let host = try #require(controller.sidebarHost)
        let page = try #require(controller.activeContentView)
        let scroll = try #require(controller.activeScrollView)
        #expect(scroll.documentView === page)
        #expect(host.window === window)
        window.close()
        controller.refreshSettings()
        #expect(closes == 1)
        #expect(controller.sidebarHost == nil && host.superview == nil)
        #expect(controller.activeContentView == nil && page.superview == nil)
        #expect(controller.activeScrollView == nil && scroll.superview == nil)
        #expect(scroll.documentView == nil)
        #expect(!controller.needsPeriodicRefresh)
        let reopened = controller.prepare()
        defer { reopened.close() }
        #expect(reopened === window)
        #expect(reopened.frame == frame)
        #expect(reopened.title == "额度 — 趁手设置")
        let nextHost = try #require(controller.sidebarHost)
        #expect(nextHost !== host)
        #expect(nextHost.superview?.subviews.count == 1)
        #expect(controller.activeScrollView?.documentView !== page)
        #expect(controller.activeContentView?.window === reopened)
        #expect(fixture.requestedEditors.isEmpty)
    }

    @Test func onlyTheCurrentEditorIsLoadedAndReleasedWhenHidden() throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let controller = fixture.makeController()
        let window = controller.prepare(page: .general)
        let resign = Notification(name: NSWindow.didResignKeyNotification, object: window)
        controller.windowDidResignKey(resign)
        #expect(fixture.requestedEditors.isEmpty)
        _ = controller.prepare(page: .globalShortcut)
        _ = controller.prepare(page: .globalShortcut)
        controller.windowDidResignKey(resign)
        #expect(fixture.keyboard?.contentView.window === window)
        #expect(fixture.requestedEditors == [.globalShortcut])
        _ = controller.prepare(page: .rightClickGesture)
        #expect(fixture.keyboard == nil)
        #expect(fixture.gesture?.contentView.window === window)
        window.close()
        controller.windowDidResignKey(resign)
        #expect(fixture.gesture == nil)
        #expect(fixture.requestedEditors == [.globalShortcut, .rightClickGesture])
    }

    @Test func recreatedEditorsKeepIndependentColumnOrderAndScrollPosition() throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        DoubleCommandTapController.saveRules((0..<32).map { KeyMappingRule(note: "Key \($0)") }, to: fixture.defaults)
        MouseGestureController.saveRules((0..<32).map { MouseGestureRule(gesture: [.down], note: "Gesture \($0)") },
                                         to: fixture.defaults)
        let controller = fixture.makeController()
        let window = controller.prepare(page: .globalShortcut)
        defer { window.close() }

        func rearrange(_ table: NSTableView, row: Int) throws -> ([NSUserInterfaceItemIdentifier], CGFloat) {
            window.contentView?.layoutSubtreeIfNeeded()
            table.moveColumn(0, toColumn: 2)
            table.scrollRowToVisible(row)
            let clip = try #require(table.enclosingScrollView?.contentView)
            try #require(clip.bounds.minY > 0)
            return (table.tableColumns.map(\.identifier), clip.bounds.minY)
        }
        func check(_ table: NSTableView, _ expected: ([NSUserInterfaceItemIdentifier], CGFloat)) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            let clip = try #require(table.enclosingScrollView?.contentView)
            #expect(table.tableColumns.map(\.identifier) == expected.0)
            #expect(abs(clip.bounds.minY - expected.1) < 1)
        }

        let keys = try rearrange(#require(fixture.keyboard?.table), row: 18)
        _ = controller.prepare(page: .rightClickGesture)
        #expect(fixture.keyboard == nil)
        let gestures = try rearrange(#require(fixture.gesture?.tableView), row: 26)
        _ = controller.prepare(page: .globalShortcut)
        #expect(fixture.gesture == nil)
        try check(#require(fixture.keyboard?.table), keys)
        _ = controller.prepare(page: .rightClickGesture)
        try check(#require(fixture.gesture?.tableView), gestures)
        window.close()
        #expect(fixture.gesture == nil)
        _ = controller.prepare()
        try check(#require(fixture.gesture?.tableView), gestures)

        // A saved offset must not leave a blank document after the rule list shrinks.
        _ = controller.prepare(page: .general)
        MouseGestureController.saveRules([MouseGestureRule(gesture: [.down])], to: fixture.defaults)
        _ = controller.prepare(page: .rightClickGesture)
        window.contentView?.layoutSubtreeIfNeeded()
        let shortened = try #require(fixture.gesture?.tableView)
        #expect(shortened.numberOfRows == 1)
        #expect(shortened.visibleRect.intersects(shortened.rect(ofRow: 0)))
    }

    @Test func switchingEditorsDismissesTheGestureActionSheetWithoutSaving() throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let rules = [MouseGestureRule(gesture: [.down, .left])]
        MouseGestureController.saveRules(rules, to: fixture.defaults)
        let controller = fixture.makeController()
        let window = controller.prepare(page: .rightClickGesture)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        let view = try #require(controller.activeContentView)
        window.contentView?.layoutSubtreeIfNeeded()
        let table = try #require(descendants(NSTableView.self, in: view).first)
        let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("action"))
        let cell = try #require(table.view(atColumn: column, row: 0, makeIfNecessary: true))
        let button = try #require(descendants(NSButton.self, in: cell).first {
            $0.action == NSSelectorFromString("showManualShortcut:")
        })
        try #require(button.sendAction(button.action, to: button.target))
        let picker = try #require(window.attachedSheet?.contentView as? SystemActionPicker)
        let choice = try #require(descendants(NSButton.self, in: picker).first {
            $0.action == NSSelectorFromString("selectAction:") && $0.tag != Int(rules[0].keyCode)
        })
        try #require(choice.sendAction(choice.action, to: choice.target))

        // The island can switch settings pages while a sheet blocks the sidebar.
        _ = controller.prepare(page: .globalShortcut)
        #expect(window.attachedSheet == nil)
        #expect(fixture.gesture == nil)
        #expect(fixture.keyboard?.contentView.window === window)
        #expect(MouseGestureController.loadRules(from: fixture.defaults) == rules)
    }

    @Test func sidebarUsesASmallThumbnailForThe32PointIcon() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let icon = QuickToolsPanelController.sidebarIcon(at: root.appendingPathComponent("Resources/chenshou-icon.png"))
        let bitmap = try #require((icon.representations.first as? NSBitmapImageRep)?.cgImage)
        #expect(icon.size == NSSize(width: 32, height: 32))
        #expect(bitmap.width == 96)
        #expect(bitmap.height == 96)
    }

    @Test func closingReleasesAllThreeViewsWhileTheControllerLives() throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let controller = fixture.makeController()
        weak var host: NSView?
        weak var scroll: NSScrollView?
        weak var page: NSView?
        autoreleasepool {
            let window = controller.prepare(page: .quota)
            host = controller.sidebarHost
            scroll = controller.activeScrollView
            page = controller.activeContentView
            #expect(host != nil && scroll != nil && page != nil)
            window.close()
        }
        withExtendedLifetime(controller) {
            #expect(host == nil && scroll == nil && page == nil)
        }
    }

    @Test func closingCommitsTheEditedNoteBeforeReleasingItsDelegate() throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let controller = fixture.makeController()
        let window = controller.prepare(page: .globalShortcut)
        defer { if controller.activeContentView != nil { window.close() } }
        let view = try #require(controller.activeContentView)
        window.contentView?.layoutSubtreeIfNeeded()
        let table = try #require(descendants(NSTableView.self, in: view).first)
        let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("note"))
        let field = try #require(table.view(atColumn: column, row: 0, makeIfNecessary: true) as? NSTextField)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        editor.string = "TestNote"
        window.close()
        #expect(DoubleCommandTapController.loadRules(from: fixture.defaults).first?.note == "TestNote")
    }
}

extension SettingsLifecycleTests {
    @Test func trialColumnsStillScrollIndependentlyAtBothWindowWidths() async throws {
        let fixture = try Fixture()
        defer { fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        let controller = fixture.makeController()
        let window = controller.prepare(page: .scrollReversal)
        defer { window.close() }
        let view = try #require(controller.activeContentView)
        for width in [880.0, 1120.0] {
            window.setContentSize(NSSize(width: width, height: 620))
            window.contentView?.layoutSubtreeIfNeeded()
            // AppKit can change the preferred scroller style on the next main-loop pass.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            window.contentView?.layoutSubtreeIfNeeded()
            let columns = descendants(NSScrollView.self, in: view)
            try #require(columns.count == 2)
            for (index, column) in columns.enumerated() {
                let document = try #require(column.documentView)
                let text = try #require(descendants(NSTextField.self, in: document).first)
                #expect(text.stringValue.hasPrefix("顶部 · 起点"))
                #expect(text.stringValue.contains(index == 0 ? "外接鼠标" : "触控板双指"))
                #expect(text.stringValue.contains("底部 · 终点"))
                #expect(text.stringValue.contains("中部 · 对照"))
                #expect(document.isFlipped && document.frame.height > column.contentSize.height * 2)
                #expect(abs(document.frame.width - column.contentSize.width) < 1)
                let clip = column.contentView
                clip.scroll(to: NSPoint(x: 0, y: document.frame.height - clip.bounds.height))
                column.reflectScrolledClipView(clip)
                #expect(clip.bounds.minY > 50)
                #expect(columns[1 - index].contentView.bounds.minY == 0)
                clip.scroll(to: .zero)
                column.reflectScrolledClipView(clip)
                #expect(clip.bounds.minY == 0)
            }
        }
    }
}
