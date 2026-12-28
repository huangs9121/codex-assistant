import AppKit
import CodexQuotaCore

/// Run the packaged controllers against one disposable session. Do not start the
/// user's sleep lease, input listeners, updater, notifications or login item.
@MainActor
final class ReleaseProbe: NSObject, NSApplicationDelegate {
    private let suite = "CodexQuota.ReleaseCheck.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let cold: Bool
    private let scanner: TaskStatusController
    private let model: StatusPanelModel
    private let quota = CodexRateLimitController()
    private var timer: Timer?
    private var stage = 0
    private var scanning = false
    private var readingQuota = false
    private let text = AppText(language: .simplifiedChinese)
    private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private lazy var menu = StatusPanelController(
        model: model, text: text, onSettingsMenu: { _ in }, onQuickTools: {}, onNodeScores: {},
        onDisplaySleep: {}, onOpenResetAnnouncement: {}, onResumeSession: { _, _ in .copiedAfterLaunchFailure },
        onOpenCodexThread: { _ in .unavailable }, onOpenCLIProcess: { _, _ in .unavailable },
        onArchiveTask: { _ in }, onClearCompletedTasks: {}, onClearFinishedThreads: {},
        onToggleSleep: {}, onOpenClaudeSession: { _ in }
    )
    private lazy var settings = QuickToolsPanelController(
        defaults: defaults, text: text,
        mouseScrollReversalController: MouseScrollReversalController(defaults: defaults),
        codexInvocationSettingsController: { [unowned self] in
            CodexInvocationSettingsPanelController(
                defaults: defaults, text: text, doubleCommandTapController: DoubleCommandTapController(defaults: defaults),
                onEnabledChanged: { _ in }, onGestureSaved: {}, onPermissionRefresh: {}
            )
        },
        mouseGestureSettingsController: { [unowned self] in
            MouseGestureSettingsPanelController(
                defaults: defaults, text: text, controller: MouseGestureController(defaults: defaults), onRulesChanged: {}
            )
        }, onScrollReversalEnabledChanged: { _ in }
    )

    init?(arguments: [String]) {
        guard arguments.count == 2, ["--check-release-cold", "--check-release-warm"].contains(arguments[1]) else { exit(64) }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        guard root.deletingLastPathComponent().path == tmp.path, root.lastPathComponent.hasPrefix("quota-release-"),
              FileManager.default.fileExists(atPath: root.appendingPathComponent(".codex/sessions/rollout-release.jsonl").path),
              let defaults = UserDefaults(suiteName: suite) else { exit(64) }
        self.defaults = defaults
        cold = arguments[1].hasSuffix("-cold")
        scanner = TaskStatusController(environment: [:], homeDirectory: root, defaults: defaults)
        model = StatusPanelModel(defaults: defaults)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        DispatchQueue.main.asyncAfter(deadline: .now() + 150) { NSApp.terminate(nil) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            while let line = readLine() {
                DispatchQueue.main.async { [weak self] in self?.command(line) }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        send("launched")
    }

    private func command(_ line: String) {
        if line == "stop" { NSApp.terminate(nil); return }
        guard line == "scan-\(stage)", stage <= 3, !scanning else { fail("command"); return }
        scan()
    }

    private func send(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    private func fail(_ reason: String) {
        send("failed-\(reason)")
        NSApp.terminate(nil)
    }

    private func scan() {
        scanning = true
        scanner.check { [self] result in
            scanning = false
            guard result.desktopThreads.count == 1, let row = result.desktopThreads.first,
                  row.id == "fixture", row.startedAt == Date(timeIntervalSince1970: 1000000),
                  (stage < 3 ? row.status == .unknown : row.status == .ended) else { fail("fixture"); return }
            model.update(tasks: result.tasks, desktopThreads: result.desktopThreads,
                         desktopThreadGroups: result.desktopThreadGroups, cliProcesses: result.cliProcesses,
                         hasCompletedTasks: result.hasCompletedTasks)
            if stage <= 3 {
                send("scanned-\(stage)")
                stage += 1
                if !cold && stage == 4 { readQuota(initial: true) }
            } else { send("scan-tick") }
        }
    }

    private func readQuota(initial: Bool) {
        readingQuota = true
        quota.check { [self] result in
            readingQuota = false
            switch result {
            case let .failure(error):
                fail(error.canReuseServer ? "quota-network" : "quota")
                return
            case let .snapshot(snapshot):
                model.update(snapshot: snapshot)
            }
            if initial { Task { await self.exercisePanels() } }
            else { send("quota-tick") }
        }
    }

    private func exercisePanels() async {
        guard let button = item.button else { fail("status-item"); return }
        button.title = "✓"
        for _ in 0..<2 {
            let start = ProcessInfo.processInfo.systemUptime
            let panel = settings.prepare(page: .scrollReversal)
            panel.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(350))
            guard panel.isVisible, settings.activeContentView != nil else { fail("settings"); return }
            _ = settings.prepare(page: .sleep)
            try? await Task.sleep(for: .milliseconds(250))
            panel.close()
            try? await Task.sleep(for: .milliseconds(250))
            guard !panel.isVisible, settings.activeContentView == nil, settings.sidebarHost == nil else {
                fail("settings-retained"); return
            }
            menu.toggle(relativeTo: button)
            try? await Task.sleep(for: .milliseconds(500))
            guard menu.isShown else { fail("popover"); return }
            menu.close()
            for _ in 0..<20 where menu.activePopover != nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard menu.activePopover == nil else { fail("popover-retained"); return }
            send("cycle-\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))")
        }
        timer = scheduleQuotaRefresh(target: self, selector: #selector(refresh))
        send("ready")
    }

    @objc private func refresh() {
        guard !scanning, !readingQuota else { fail("stalled"); return }
        scan()
        readQuota(initial: false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        scanner.invalidate()
        quota.invalidate()
        defaults.removePersistentDomain(forName: suite)
    }
}
