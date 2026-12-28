import AppKit
import CodexQuotaCore
import CodexQuotaUI
import SwiftUI

enum TaskResumeActionResult: Equatable {
    case openedTerminal
    case copied
    case copiedAfterLaunchFailure
    case unavailable
}

enum CodexThreadOpenActionResult: Equatable {
    case openRequested
    case unavailable
}

enum CodexCLIProcessOpenActionResult: Equatable { case opened, unavailable }

@MainActor
final class StatusPanelModel: ObservableObject {
    @Published private(set) var snapshot: QuotaSnapshot?
    @Published private(set) var selectedQuotaProvider: QuotaProvider
    @Published private(set) var statusBarProviders: [QuotaProvider]
    @Published private(set) var codexQuotaStatus = "正在读取额度…"
    @Published private(set) var codexQuotaDetail = ""
    @Published private(set) var claudeQuotaStatus = "正在读取额度…"
    @Published private(set) var claudeQuotaDetail = ""
    @Published private(set) var claudeQuotaStale = false
    @Published private(set) var geminiQuotaStatus = "正在读取额度…"
    @Published private(set) var geminiQuotaDetail = ""
    @Published private(set) var geminiQuotaStale = false
    @Published private(set) var geminiNeedsBridgeSetup = false
    @Published private(set) var codexSnapshot: QuotaSnapshot?
    @Published private(set) var claudeSnapshot: QuotaSnapshot?
    @Published private(set) var geminiSnapshot: QuotaSnapshot?
    /// Island only: both providers beside the notch, one per side.
    @Published private(set) var islandDual: Bool
    @Published private(set) var islandDualLeft: QuotaProvider
    var onIslandLayoutChange: (() -> Void)?
    private let defaults: UserDefaults
    var onQuotaProviderChange: (() -> Void)?
    var onRefreshQuota: (() -> Void)?
    var onToggleStatusBarProvider: ((QuotaProvider) -> Void)?
    var onRotateStatusBarProviders: (() -> Void)?
    /// Short line shown in the panel.
    var quotaStatus: String {
        quotaStatus(for: selectedQuotaProvider)
    }
    /// Full explanation for settings and the panel line's help.
    var quotaDetail: String {
        quotaDetail(for: selectedQuotaProvider)
    }
    var quotaStale: Bool {
        isQuotaStale(for: selectedQuotaProvider)
    }

    func quotaStatus(for provider: QuotaProvider) -> String {
        switch provider {
        case .codex: codexQuotaStatus
        case .claude: claudeQuotaStatus
        case .gemini: geminiQuotaStatus
        }
    }

    func quotaDetail(for provider: QuotaProvider) -> String {
        let detail = switch provider {
        case .codex: codexQuotaDetail
        case .claude: claudeQuotaDetail
        case .gemini: geminiQuotaDetail
        }
        return detail.isEmpty ? quotaStatus(for: provider) : detail
    }

    func isQuotaStale(for provider: QuotaProvider) -> Bool {
        switch provider {
        case .codex: false
        case .claude: claudeQuotaStale
        case .gemini: geminiQuotaStale
        }
    }

    func latestDisplayedObservedAt() -> Date? {
        let providers = statusBarProviders.isEmpty ? [selectedQuotaProvider] : statusBarProviders
        return providers.compactMap { quotaSnapshot(for: $0)?.observedAt }.max()
    }
    @Published var canResumeTaskSessions = false
    @Published private(set) var tasks: [TaskStatusSnapshot] = []
    @Published private(set) var desktopThreads: [CodexDesktopThreadSnapshot] = []
    @Published private(set) var desktopThreadGroups: [CodexDesktopThreadGroup] = []
    @Published private(set) var cliProcesses: [String: CodexCLIProcess] = [:]
    /// Claude Code sessions shown instead of Codex tasks while Claude is selected.
    @Published private(set) var claudeSessions: [ClaudeCodeSession] = []
    private var scannedClaudeSessions: [ClaudeCodeSession] = []
    private var hiddenClaudeSessionIDs: Set<String>
    /// Antigravity (Gemini) sessions shown while Gemini is selected.
    @Published private(set) var geminiSessions: [AntigravitySession] = []
    private var scannedGeminiSessions: [AntigravitySession] = []
    private var hiddenGeminiSessionIDs: Set<String>
    @Published private(set) var expandedDesktopThreadGroupIDs: Set<String>
    @Published private(set) var hasCompletedTasks = false
    @Published private(set) var showsResetForecast = false
    @Published private(set) var resetCalendar: CodexResetCache?
    @Published private(set) var resetSyncFailed = false
    @Published private(set) var now = Date()
    @Published private(set) var sleepState: ManualSleepState = .off
    @Published private(set) var sleepDetail = ""
    @Published var displayMode: PanelDisplayMode = .menuBar
    @Published private(set) var scrollEnabled = false
    @Published private(set) var gesturesEnabled = false
    @Published private(set) var keyMappingCount = 0
    @Published private(set) var keyMappingEnabled = false

    var canClearCompletedSessions: Bool {
        !CodexDesktopThreadTree.clearableThreadIDs(
            in: desktopThreads, hiddenIDs: store.hiddenDesktopThreadIDs
        ).isEmpty
    }

    var onContentChange: (() -> Void)?
    var onIslandContentChange: (() -> Void)?
    private var contentChangePending = false

    func updateQuickTools(scroll: Bool, gestures: Bool, mappingCount: Int, mappingEnabled: Bool) {
        guard scrollEnabled != scroll || gesturesEnabled != gestures
            || keyMappingCount != mappingCount || keyMappingEnabled != mappingEnabled else { return }
        scrollEnabled = scroll
        gesturesEnabled = gestures
        keyMappingCount = mappingCount
        keyMappingEnabled = mappingEnabled
        notifyContentChange()
    }

    func needsTrafficRefresh(menuVisible: Bool) -> Bool {
        menuVisible && defaults.bool(forKey: "shadowrocketTrafficEnabled")
    }

    let traffic: ShadowrocketTrafficController
    private let store: TaskStatusStore

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        traffic = ShadowrocketTrafficController(defaults: defaults)
        selectedQuotaProvider = QuotaProvider(rawValue: defaults.string(forKey: "selectedQuotaProvider") ?? "") ?? .codex
        statusBarProviders = DisplayPreferences(defaults: defaults).statusBarProviders
        islandDual = defaults.bool(forKey: Self.islandDualKey)
        let savedDualLeft = QuotaProvider(rawValue: defaults.string(forKey: Self.islandDualLeftKey) ?? "") ?? .codex
        islandDualLeft = savedDualLeft == .claude ? .claude : .codex
        store = TaskStatusStore(defaults: defaults)
        expandedDesktopThreadGroupIDs = store.expandedDesktopThreadGroupIDs
        hiddenClaudeSessionIDs = Set(defaults.stringArray(forKey: Self.hiddenClaudeSessionsKey) ?? [])
        hiddenGeminiSessionIDs = Set(defaults.stringArray(forKey: Self.hiddenGeminiSessionsKey) ?? [])
        traffic.onResize = { [weak self] in self?.notifyContentChange() }
    }

    private static let hiddenClaudeSessionsKey = "hiddenClaudeSessionIDs"
    private static let hiddenGeminiSessionsKey = "hiddenGeminiSessionIDs"
    private static let islandDualKey = "islandDualProviders"
    private static let islandDualLeftKey = "islandDualLeftProvider"

    func quotaSnapshot(for provider: QuotaProvider) -> QuotaSnapshot? {
        switch provider {
        case .codex: codexSnapshot
        case .claude: claudeSnapshot
        case .gemini: geminiSnapshot
        }
    }

    func updateStatusBarProviders(_ providers: [QuotaProvider]) {
        guard !providers.isEmpty, statusBarProviders != providers else { return }
        statusBarProviders = providers
        notifyContentChange()
    }

    func setIslandDual(_ value: Bool) {
        islandDual = value
        defaults.set(value, forKey: Self.islandDualKey)
        onIslandLayoutChange?()
    }

    func setIslandDualLeft(_ provider: QuotaProvider) {
        let normalized: QuotaProvider = provider == .claude ? .claude : .codex
        islandDualLeft = normalized
        defaults.set(normalized.rawValue, forKey: Self.islandDualLeftKey)
        onIslandLayoutChange?()
    }

    func swapIslandDualSides() { setIslandDualLeft(islandDualLeft == .codex ? .claude : .codex) }

    @Published private(set) var canClearClaudeSessions = false
    @Published private(set) var canClearGeminiSessions = false

    // Continue observing cleared conversations so an active turn restores
    // them even if it finishes before the list is next opened.
    func needsProviderSessionScan(listVisible: Bool) -> Bool {
        switch selectedQuotaProvider {
        case .claude: listVisible || !hiddenClaudeSessionIDs.isEmpty
        case .gemini: listVisible || !hiddenGeminiSessionIDs.isEmpty
        case .codex: false
        }
    }

    func updateClaudeSessions(_ sessions: [ClaudeCodeSession]) {
        scannedClaudeSessions = sessions
        // A new active turn makes a previously cleared conversation eligible again.
        let known = hiddenClaudeSessionIDs.intersection(sessions.filter { $0.status == .completed }.map(\.id))
        if known != hiddenClaudeSessionIDs { setHiddenClaudeSessionIDs(known) }
        applyClaudeSessions()
    }

    /// Hides completed sessions from this list only; Claude itself keeps them.
    func hideCompletedClaudeSessions() {
        setHiddenClaudeSessionIDs(Set(scannedClaudeSessions.filter { $0.status == .completed }.map(\.id)))
        applyClaudeSessions()
    }

    private func setHiddenClaudeSessionIDs(_ ids: Set<String>) {
        hiddenClaudeSessionIDs = ids
        defaults.set(ids.sorted(), forKey: Self.hiddenClaudeSessionsKey)
    }

    private func applyClaudeSessions() {
        let visible = ClaudeCodeSessionParser.visible(scannedClaudeSessions, hiddenIDs: hiddenClaudeSessionIDs, limit: 10)
        let canClear = scannedClaudeSessions.contains { $0.status == .completed && !hiddenClaudeSessionIDs.contains($0.id) }
        guard claudeSessions != visible || canClear != canClearClaudeSessions else { return }
        canClearClaudeSessions = canClear
        claudeSessions = visible
        notifyContentChange()
    }

    func updateGeminiSessions(_ sessions: [AntigravitySession]) {
        scannedGeminiSessions = sessions
        let known = hiddenGeminiSessionIDs.intersection(sessions.filter { $0.status == .completed }.map(\.id))
        if known != hiddenGeminiSessionIDs { setHiddenGeminiSessionIDs(known) }
        applyGeminiSessions()
    }

    /// Hides completed Antigravity sessions from this list only; Antigravity itself keeps them.
    func hideCompletedGeminiSessions() {
        setHiddenGeminiSessionIDs(Set(scannedGeminiSessions.filter { $0.status == .completed }.map(\.id)))
        applyGeminiSessions()
    }

    private func setHiddenGeminiSessionIDs(_ ids: Set<String>) {
        hiddenGeminiSessionIDs = ids
        defaults.set(ids.sorted(), forKey: Self.hiddenGeminiSessionsKey)
    }

    private func applyGeminiSessions() {
        let visible = AntigravitySessionParser.visible(scannedGeminiSessions, hiddenIDs: hiddenGeminiSessionIDs, limit: 10)
        let canClear = scannedGeminiSessions.contains { $0.status == .completed && !hiddenGeminiSessionIDs.contains($0.id) }
        guard geminiSessions != visible || canClear != canClearGeminiSessions else { return }
        canClearGeminiSessions = canClear
        geminiSessions = visible
        notifyContentChange()
    }

    func update(snapshot: QuotaSnapshot?) {
        guard codexSnapshot != snapshot else { return }
        codexSnapshot = snapshot
        if selectedQuotaProvider == .codex { self.snapshot = snapshot }
        notifyContentChange()
    }

    func updateClaude(snapshot: QuotaSnapshot?, status: String, detail: String = "", stale: Bool = false) {
        guard claudeSnapshot != snapshot || claudeQuotaStatus != status
            || claudeQuotaDetail != detail || claudeQuotaStale != stale else { return }
        claudeSnapshot = snapshot
        claudeQuotaStatus = status
        claudeQuotaDetail = detail
        claudeQuotaStale = stale
        if selectedQuotaProvider == .claude { self.snapshot = snapshot }
        notifyContentChange()
    }

    func updateGemini(
        snapshot: QuotaSnapshot?,
        status: String,
        detail: String = "",
        stale: Bool = false,
        needsBridgeSetup: Bool = false
    ) {
        guard geminiSnapshot != snapshot || geminiQuotaStatus != status || geminiQuotaDetail != detail
            || geminiQuotaStale != stale || geminiNeedsBridgeSetup != needsBridgeSetup else { return }
        geminiSnapshot = snapshot
        geminiQuotaStatus = status
        geminiQuotaDetail = detail
        geminiQuotaStale = stale
        geminiNeedsBridgeSetup = needsBridgeSetup
        if selectedQuotaProvider == .gemini { self.snapshot = snapshot }
        notifyContentChange()
    }

    func updateCodexStatus(_ status: String, detail: String = "") {
        guard codexQuotaStatus != status || codexQuotaDetail != detail else { return }
        codexQuotaStatus = status
        codexQuotaDetail = detail
    }

    func selectQuotaProvider(_ provider: QuotaProvider) {
        guard displayMode != .island || provider != .gemini else { return }
        selectedQuotaProvider = provider
        defaults.set(provider.rawValue, forKey: "selectedQuotaProvider")
        // Prior to explicit multi-selection the menu follows the selected provider.
        updateStatusBarProviders(DisplayPreferences(defaults: defaults).statusBarProviders)
        snapshot = quotaSnapshot(for: provider)
        notifyContentChange()
        onQuotaProviderChange?()
    }

    func update(
        tasks: [TaskStatusSnapshot],
        desktopThreads: [CodexDesktopThreadSnapshot],
        desktopThreadGroups: [CodexDesktopThreadGroup],
        cliProcesses: [String: CodexCLIProcess],
        hasCompletedTasks: Bool
    ) {
        guard self.tasks != tasks || self.desktopThreads != desktopThreads
            || self.desktopThreadGroups != desktopThreadGroups || self.cliProcesses != cliProcesses
            || self.hasCompletedTasks != hasCompletedTasks else { return }
        self.tasks = tasks
        self.desktopThreads = desktopThreads
        self.desktopThreadGroups = desktopThreadGroups
        self.cliProcesses = cliProcesses
        self.hasCompletedTasks = hasCompletedTasks
        notifyContentChange()
    }

    func toggleDesktopThreadGroup(_ id: String) {
        if expandedDesktopThreadGroupIDs.contains(id) {
            expandedDesktopThreadGroupIDs.remove(id)
        } else {
            expandedDesktopThreadGroupIDs.insert(id)
        }
        store.expandedDesktopThreadGroupIDs = expandedDesktopThreadGroupIDs
        notifyContentChange()
    }

    func update(showsResetForecast: Bool) {
        guard self.showsResetForecast != showsResetForecast else { return }
        self.showsResetForecast = showsResetForecast
        notifyContentChange()
    }

    func update(resetCalendar: CodexResetCache?, syncFailed: Bool = false) {
        guard self.resetCalendar != resetCalendar || resetSyncFailed != syncFailed else { return }
        self.resetCalendar = resetCalendar
        resetSyncFailed = syncFailed
        notifyContentChange()
    }

    func updateSleep(state: ManualSleepState, detail: String) {
        guard sleepState != state || sleepDetail != detail else { return }
        sleepState = state
        sleepDetail = detail
        notifyContentChange()
    }

    func tick(at date: Date = Date()) {
        now = date
        notifyContentChange()
    }

    private func notifyContentChange() {
        guard !contentChangePending else { return }
        contentChangePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            contentChangePending = false
            onContentChange?()
            onIslandContentChange?()
        }
    }
}

@MainActor
final class StatusPanelController: NSObject, NSPopoverDelegate {
    /// Compact width tailored for the stacked multi-platform quota overview cards.
    static let panelWidth: CGFloat = 332

    private(set) var activePopover: NSPopover?
    private var popover: NSPopover {
        if let activePopover { return activePopover }
        let panel = NSPopover()
        panel.behavior = .transient
        panel.animates = true
        panel.delegate = self
        activePopover = panel
        return panel
    }
    private let makeContent: (NSPopover) -> StatusPanelView
    var hostingController: NSHostingController<StatusPanelView> {
        if let existing = popover.contentViewController as? NSHostingController<StatusPanelView> {
            return existing
        }
        let host = NSHostingController(rootView: makeContent(popover))
        popover.contentViewController = host
        return host
    }
    private let model: StatusPanelModel
    private weak var statusButton: NSStatusBarButton?
    var onVisibilityChange: (() -> Void)?
    private var countdownTimer: Timer?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    init(
        model: StatusPanelModel,
        text: AppText,
        onSettingsMenu: @escaping (NSView) -> Void,
        onQuickTools: @escaping () -> Void,
        onNodeScores: @escaping () -> Void,
        onDisplaySleep: @escaping () -> Void,
        onOpenResetAnnouncement: @escaping () -> Void,
        onResumeSession: @escaping (String, Bool) -> TaskResumeActionResult,
        onOpenCodexThread: @escaping (CodexDesktopThreadSnapshot) -> CodexThreadOpenActionResult,
        onOpenCLIProcess: @escaping (String, CodexCLIProcess) -> CodexCLIProcessOpenActionResult,
        onArchiveTask: @escaping (TaskStatusSnapshot) -> Void,
        onClearCompletedTasks: @escaping () -> Void,
        onClearFinishedThreads: @escaping () -> Void,
        onToggleSleep: @escaping () -> Void,
        onOpenClaudeSession: @escaping (ClaudeCodeSession) -> Void,
        onOpenGeminiSession: @escaping (AntigravitySession) -> Void = { _ in },
        onOpenGeminiSettings: @escaping () -> Void = {}
    ) {
        self.model = model
        makeContent = { panelPopover in
            StatusPanelView(
                model: model,
                text: text,
                onSettingsMenu: onSettingsMenu,
                onQuickTools: { [weak panelPopover] in
                    panelPopover?.performClose(nil)
                    onQuickTools()
                },
                onNodeScores: { [weak panelPopover] in
                    panelPopover?.performClose(nil)
                    onNodeScores()
                },
                onDisplaySleep: { [weak panelPopover] in
                    panelPopover?.performClose(nil)
                    onDisplaySleep()
                },
                onOpenResetAnnouncement: onOpenResetAnnouncement,
                onResumeSession: onResumeSession,
                onOpenCodexThread: onOpenCodexThread,
                onOpenCLIProcess: onOpenCLIProcess,
                onArchiveTask: onArchiveTask,
                onClearCompletedTasks: onClearCompletedTasks,
                onClearFinishedThreads: onClearFinishedThreads,
                onToggleSleep: onToggleSleep,
                onOpenClaudeSession: { [weak panelPopover] session in
                    panelPopover?.performClose(nil)
                    onOpenClaudeSession(session)
                },
                onOpenGeminiSession: { [weak panelPopover] session in
                    panelPopover?.performClose(nil)
                    onOpenGeminiSession(session)
                },
                onOpenGeminiSettings: { [weak panelPopover] in
                    panelPopover?.performClose(nil)
                    onOpenGeminiSettings()
                }
            )
        }
        super.init()

        model.onContentChange = { [weak self] in
            guard let self, self.isShown else { return }
            resizeToFit()
        }
    }

    var isShown: Bool {
        activePopover?.isShown == true
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        if isShown {
            close()
            return
        }
        model.traffic.refresh()
        model.tick()
        resizeToFit()
        statusButton = button
        button.highlight(true)
        popover.show(
            relativeTo: button.bounds,
            of: button,
            preferredEdge: .minY
        )
        // AppKit otherwise assigns first responder to the first toolbar button.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShown else { return }
            self.hostingController.view.window?.makeFirstResponder(nil)
            self.resizeToFit()
        }
    }

    func close() {
        activePopover?.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if let source = notification.object as? NSPopover, source !== activePopover { return }
        removeClickMonitors()
        // Drop the offscreen SwiftUI graph and its running-task animations.
        // All persistent selection and expansion state belongs to the model.
        activePopover?.delegate = nil
        activePopover?.contentViewController = nil
        activePopover = nil
        model.traffic.setExpanded(false)
        stopCountdownTimer()
        statusButton?.highlight(false)
        statusButton = nil
        onVisibilityChange?()
    }

    func popoverDidShow(_ notification: Notification) {
        installClickMonitors()
        startCountdownTimer()
        onVisibilityChange?()
    }

    private func installClickMonitors() {
        guard globalClickMonitor == nil, localClickMonitor == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Transient popovers do not dismiss for every menu bar or non-key panel click.
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.isShown else { return }
                if event.window === self.hostingController.view.window { return }
                // The status button toggles on mouse-up; closing on mouse-down would reopen it.
                if let button = self.statusButton, event.window === button.window,
                   button.bounds.contains(button.convert(event.locationInWindow, from: nil)) {
                    return
                }
                self.close()
            }
            return event
        }
    }

    private func removeClickMonitors() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        globalClickMonitor = nil
        localClickMonitor = nil
    }

    private func startCountdownTimer() {
        stopCountdownTimer()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.model.tick()
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func stopCountdownTimer() {
        countdownTimer?.invalidate()
        countdownTimer = nil
    }

    private func resizeToFit() {
        hostingController.view.frame.size.width = Self.panelWidth
        hostingController.view.layoutSubtreeIfNeeded()
        let height = ceil(hostingController.view.fittingSize.height)
        guard height.isFinite, height > 0 else {
            return
        }
        let size = NSSize(width: Self.panelWidth, height: height)
        if popover.contentSize != size { popover.contentSize = size }
    }
}
