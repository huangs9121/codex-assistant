import AppKit
import CodexQuotaCore
import CodexQuotaUI
import ImageIO
import SwiftUI

private final class FlippedSettingsView: NSView {
    override var isFlipped: Bool { true }
}

private final class SettingsVerticalStack: NSStackView {
    override func addArrangedSubview(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        super.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

@MainActor
private final class SettingsSidebarSelection: ObservableObject {
    @Published var pageID: Int? = 0
    @Published var sidebarVisible = true
    var selectPage: (Int) -> Void = { _ in }
    var hideSidebar: () -> Void = {}
    var quit: () -> Void = {}
}

@MainActor
private struct SettingsSidebar: View {
    @ObservedObject var selection: SettingsSidebarSelection
    @FocusState private var isPageListFocused: Bool

    private static let appIcon = QuickToolsPanelController.sidebarIcon(
        at: Bundle.main.url(forResource: "chenshou-icon", withExtension: "png")
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: Self.appIcon).resizable().frame(width: 32, height: 32)
                Text("趁手").font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 8)
                Button(action: selection.hideSidebar) {
                    Image(systemName: "sidebar.left")
                }
                .buttonStyle(.borderless)
                .help("收起侧栏")
                .accessibilityLabel("收起侧栏")
            }
            .padding(.leading, 20).padding(.trailing, 16)
            .padding(.top, 20).padding(.bottom, 16)

            List(selection: Binding(get: { selection.pageID }, set: { id in
                if let id { selection.selectPage(id) }
            })) {
                row(.general)
                Section("便捷工具") {
                    ForEach([QuickToolsPanelController.Page.scrollReversal, .rightClickGesture, .globalShortcut, .sleep], id: \.rawValue) { row($0) }
                }
                Section("应用设置") {
                    ForEach([QuickToolsPanelController.Page.quota, .appearance, .about], id: \.rawValue) { row($0) }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .accessibilityLabel("设置页面")
            .focused($isPageListFocused)
            .onChange(of: selection.sidebarVisible) { visible in
                isPageListFocused = visible
            }

            Button(action: selection.quit) { Label("退出趁手", systemImage: "power") }
                .buttonStyle(.plain)
                .font(.system(size: NSFont.smallSystemFontSize))
                .foregroundStyle(.secondary)
                .padding(.leading, 20).padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func row(_ page: QuickToolsPanelController.Page) -> some View {
        Label(page.title, systemImage: page.symbol).tag(page.rawValue)
    }
}

@MainActor
final class QuickToolsPanelController: NSObject, NSWindowDelegate {
    enum Page: Int, CaseIterable {
        case general, scrollReversal, rightClickGesture, globalShortcut
        case sleep, quota, appearance, about

        // Editor permission labels share the visible settings refresh.
        // Sleep state changes and appearance changes update via callbacks.
        var needsPeriodicRefresh: Bool {
            switch self {
            case .general, .quota, .scrollReversal, .rightClickGesture, .globalShortcut: true
            case .sleep, .appearance, .about: false
            }
        }

        var title: String {
            switch self {
            case .general: "通用"
            case .scrollReversal: "鼠标滚轮"
            case .rightClickGesture: "右键手势"
            case .globalShortcut: "按键映射"
            case .sleep: "防睡眠"
            case .quota: "额度"
            case .appearance: "外观"
            case .about: "关于"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .scrollReversal: "computermouse"
            case .rightClickGesture: "hand.draw"
            case .globalShortcut: "keyboard"
            case .sleep: "moon"
            case .quota: "chart.pie"
            case .appearance: "paintbrush"
            case .about: "info.circle"
            }
        }
    }

    struct SettingsState: Equatable {
        var launchAtLogin = false
        var launchAtLoginDetail = "登录 Mac 后自动在菜单栏运行趁手。"
        var displayModeIndex = 0
        var islandDisplayOptions: [IslandDisplayOption] = []
        var islandDisplayID: String?
        var islandDisplayDetail = "选择灵动岛显示在哪块屏幕。"
        var islandDualIndex = 0
        var islandDualLeftIndex = 0
        var manualSleepEnabled = false
        var manualSleepDetail = "合盖后继续运行，直到手动关闭或退出趁手。"
        var quotaProviderIndex = 0
        var statusBarProviders: [QuotaProvider] = [.codex]
        var quotaStatus = ""
        var geminiBridgeConfigured = false
        var geminiBridgeDetail = ""
        var batteryStyleIndex = 0
        var identityStyleIndex = 0
        var showsResetCountdown = true
        var showsResetForecast = true
        var version = ""
    }

    struct SettingsActions {
        var setLaunchAtLogin: (Bool) -> Void = { _ in }
        var setDisplayMode: (Int) -> Void = { _ in }
        var setIslandDisplay: (String?) -> Void = { _ in }
        var setIslandDual: (Int) -> Void = { _ in }
        var setIslandDualLeft: (Int) -> Void = { _ in }
        var setManualSleep: (Bool) -> Void = { _ in }
        var setQuotaProvider: (Int) -> Void = { _ in }
        var toggleStatusBarProvider: (QuotaProvider) -> Void = { _ in }
        var rotateStatusBarProviders: () -> Void = {}
        var configureGeminiBridge: () -> Void = {}
        var removeGeminiBridge: () -> Void = {}
        var copyGeminiBridgeCommand: () -> Void = {}
        var setBatteryStyle: (Int) -> Void = { _ in }
        var setIdentityStyle: (Int) -> Void = { _ in }
        var setResetCountdown: (Bool) -> Void = { _ in }
        var setResetForecast: (Bool) -> Void = { _ in }
        var openNodeScores: () -> Void = {}
        var checkUpdates: () -> Void = {}
        var showOnboarding: (() -> Void)?
        var openResetCalendar: () -> Void = {}
        var openDisplaySleep: () -> Void = {}
        var refreshQuota: () -> Void = {}
        var quit: () -> Void = {}
        var onClose: () -> Void = {}
    }

    // This key belongs to the original three-tab window. Keep it for existing callers.
    static let selectedPageDefaultsKey = "quickToolsSelectedPage"
    private static let settingsSelectedPageDefaultsKey = "settingsSelectedPage"
    private let defaults: UserDefaults
    private let text: AppText
    private let mouseScrollReversalController: MouseScrollReversalController
    private let codexInvocationSettingsController: () -> CodexInvocationSettingsPanelController
    private let mouseGestureSettingsController: () -> MouseGestureSettingsPanelController
    private var activeKeyEditor: CodexInvocationSettingsPanelController?
    private var activeGestureEditor: MouseGestureSettingsPanelController?
    private var activeRuleTable: NSTableView? { activeKeyEditor?.table ?? activeGestureEditor?.tableView }
    private var tablePositions: [Page: RuleTablePosition] = [:]
    private let onScrollReversalEnabledChanged: (Bool) -> Void
    private var stateProvider: (Page) -> SettingsState = { _ in SettingsState() }
    var onRefreshDemandChange: (() -> Void)?
    private var actions = SettingsActions()
    private var renderedState: SettingsState?
    // Preserve the user's place in each editor without retaining its views or rules.
    @MainActor private struct RuleTablePosition {
        let columns: [NSUserInterfaceItemIdentifier]
        let origin: NSPoint

        init(_ table: NSTableView) {
            columns = table.tableColumns.map(\.identifier)
            origin = table.enclosingScrollView?.contentView.bounds.origin ?? .zero
        }

        func restore(in table: NSTableView) {
            for (index, id) in columns.prefix(table.numberOfColumns).enumerated() {
                let current = table.column(withIdentifier: id)
                if current >= 0, current != index { table.moveColumn(current, toColumn: index) }
            }
            guard let scroll = table.enclosingScrollView, scroll.contentView.bounds.origin != origin else { return }
            // A different window size or shorter rules list may reduce the scrollable range.
            table.window?.contentView?.layoutSubtreeIfNeeded()
            let clip = scroll.contentView
            let target = NSRect(origin: origin, size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
    }

    private struct ScrollRuntimeState: Equatable {
        let enabled: Bool
        let trusted: Bool
        let running: Bool
    }
    private var renderedScrollState: ScrollRuntimeState?

    private lazy var sidebar = NSView()
    private lazy var sidebarSelection = SettingsSidebarSelection()
    private lazy var sidebarDivider = NSBox()
    private lazy var rightPane = NSView()
    private lazy var titleLabel = NSTextField(labelWithString: "")
    private lazy var revealSidebarButton = HelpButton(image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "展开侧栏") ?? NSImage(), target: nil, action: nil)
    private lazy var contentContainer = NSView()
    private weak var scrollReversalEnabledButton: NSButton?
    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var expandedTitleConstraint: NSLayoutConstraint?
    private var collapsedTitleConstraint: NSLayoutConstraint?
    private var activePage: Page?
    private(set) weak var sidebarHost: NSView?
    private(set) var activeContentView: NSView?
    private(set) var activeScrollView: NSScrollView?
    private lazy var panel = makePanel()

    init(
        defaults: UserDefaults = .standard,
        text: AppText,
        mouseScrollReversalController: MouseScrollReversalController,
        codexInvocationSettingsController: @escaping () -> CodexInvocationSettingsPanelController,
        mouseGestureSettingsController: @escaping () -> MouseGestureSettingsPanelController,
        onScrollReversalEnabledChanged: @escaping (Bool) -> Void
    ) {
        self.defaults = defaults
        self.text = text
        self.mouseScrollReversalController = mouseScrollReversalController
        self.codexInvocationSettingsController = codexInvocationSettingsController
        self.mouseGestureSettingsController = mouseGestureSettingsController
        self.onScrollReversalEnabledChanged = onScrollReversalEnabledChanged
        super.init()
    }

    func configureSettings(
        stateProvider: @escaping (Page) -> SettingsState,
        actions: SettingsActions
    ) {
        self.stateProvider = stateProvider
        self.actions = actions
        renderedState = nil
        refreshSettings()
    }

    var isQuotaPageVisible: Bool {
        activePage == .quota && panel.isVisible && !panel.isMiniaturized
    }

    var needsPeriodicRefresh: Bool {
        activePage?.needsPeriodicRefresh == true && panel.isVisible && !panel.isMiniaturized
            && panel.occlusionState.contains(.visible)
    }

    func refreshSettings() {
        // A background settings sync must not materialize the lazy window.
        if activePage != nil && panel.isVisible { refreshActivePage() }
    }

    func show() {
        present(prepare())
    }

    // 0/1/2 remain the original scroll/mapping/gesture entry points.
    func show(pageIndex: Int) {
        defaults.set(pageIndex, forKey: Self.selectedPageDefaultsKey)
        let page: Page
        switch pageIndex {
        case 0: page = .scrollReversal
        case 1: page = .globalShortcut
        case 2: page = .rightClickGesture
        default: page = .general
        }
        show(page: page)
    }

    func show(page: Page) {
        present(prepare(page: page))
    }

    func prepare(page: Page? = nil) -> NSWindow {
        let window = panel
        let selection = page ?? Page(rawValue: defaults.integer(forKey: Self.settingsSelectedPageDefaultsKey)) ?? .general
        if sidebarHost == nil {
            sidebarSelection.pageID = selection.rawValue
            buildSidebar()
        }
        select(page: selection, persistSelection: page != nil)
        return window
    }

    private func present(_ panel: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        onRefreshDemandChange?()
    }

    func windowWillClose(_ notification: Notification) {
        // Keep window geometry and the sidebar's collapsed state across presentations.
        deactivateActivePage()
        sidebarHost?.removeFromSuperview()
        sidebarHost = nil
        onRefreshDemandChange?()
        actions.onClose()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { onRefreshDemandChange?() }
    func windowDidMiniaturize(_ notification: Notification) { onRefreshDemandChange?() }
    func windowDidDeminiaturize(_ notification: Notification) { onRefreshDemandChange?() }

    func windowDidResignKey(_ notification: Notification) {
        activeKeyEditor?.hostWindowDidResignKey()
        activeGestureEditor?.hostWindowDidResignKey()
    }

    private func makePanel() -> NSWindow {
        let window = QuickToolsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "趁手设置"
        // Preserve the approved light settings appearance. Controls and surfaces use
        // semantic system colors within that appearance, including hosted sidebar rows.
        window.appearance = NSAppearance(named: .aqua)
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.contentMinSize = NSSize(width: 880, height: 620)
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        let root = NSView(frame: window.contentView?.bounds ?? .zero)
        root.wantsLayer = true
        root.layer?.backgroundColor = surfaceColor(.windowBackgroundColor)
        window.contentView = root
        // Auto Layout can override NSWindow.contentMinSize. Keep the settings
        // controls readable by also constraining the content's minimum size.
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 880),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: 620)
        ])
        for view in [sidebar, rightPane] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        sidebar.wantsLayer = true
        sidebar.layer?.backgroundColor = surfaceColor(.windowBackgroundColor)
        rightPane.wantsLayer = true
        rightPane.layer?.backgroundColor = surfaceColor(.windowBackgroundColor)
        let sidebarWidth = sidebar.widthAnchor.constraint(equalToConstant: 190)
        sidebarWidthConstraint = sidebarWidth
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarWidth,
            rightPane.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            rightPane.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rightPane.topAnchor.constraint(equalTo: root.topAnchor),
            rightPane.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        sidebarDivider.boxType = .separator
        sidebarDivider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebarDivider)
        NSLayoutConstraint.activate([
            sidebarDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarDivider.topAnchor.constraint(equalTo: root.topAnchor),
            sidebarDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebarDivider.widthAnchor.constraint(equalToConstant: 1)
        ])
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        revealSidebarButton.target = self
        revealSidebarButton.action = #selector(toggleSidebar)
        revealSidebarButton.isBordered = false
        revealSidebarButton.toolTip = "展开侧栏"
        revealSidebarButton.setAccessibilityLabel("展开侧栏")
        revealSidebarButton.translatesAutoresizingMaskIntoConstraints = false
        revealSidebarButton.isHidden = true
        rightPane.addSubview(revealSidebarButton)
        rightPane.addSubview(titleLabel)
        rightPane.addSubview(contentContainer)
        expandedTitleConstraint = titleLabel.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor, constant: 28)
        collapsedTitleConstraint = titleLabel.leadingAnchor.constraint(equalTo: revealSidebarButton.trailingAnchor, constant: 12)
        NSLayoutConstraint.activate([
            expandedTitleConstraint!,
            titleLabel.topAnchor.constraint(equalTo: rightPane.topAnchor, constant: 26),
            revealSidebarButton.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor, constant: 28),
            revealSidebarButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            revealSidebarButton.widthAnchor.constraint(equalToConstant: 22),
            revealSidebarButton.heightAnchor.constraint(equalToConstant: 22),
            contentContainer.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            contentContainer.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 24),
            contentContainer.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor)
        ])
        return window
    }

    static func sidebarIcon(at url: URL?) -> NSImage {
        guard let url else { return NSImage() }
        // A 32pt icon needs at most 96 pixels at 3x. Avoid decoding the full app icon.
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            return NSImage(contentsOf: url) ?? NSImage()
        }
        let bitmap = NSBitmapImageRep(cgImage: thumbnail)
        bitmap.size = NSSize(width: 32, height: 32)
        let icon = NSImage(size: bitmap.size)
        icon.addRepresentation(bitmap)
        return icon
    }

    private func buildSidebar() {
        sidebarSelection.selectPage = { [weak self] id in
            guard let self, self.activePage != nil, let page = Page(rawValue: id) else { return }
            self.select(page: page, persistSelection: true)
        }
        sidebarSelection.hideSidebar = { [weak self] in self?.toggleSidebar() }
        sidebarSelection.quit = { [weak self] in self?.actions.quit() }
        let host = NSHostingView(rootView: SettingsSidebar(selection: sidebarSelection))
        host.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(host)
        sidebarHost = host
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            host.topAnchor.constraint(equalTo: sidebar.topAnchor),
            host.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor)
        ])
    }

    @objc private func toggleSidebar() {
        let isHidden = !sidebar.isHidden
        sidebar.isHidden = isHidden
        sidebarDivider.isHidden = isHidden
        sidebarWidthConstraint?.constant = isHidden ? 0 : 190
        revealSidebarButton.isHidden = !isHidden
        expandedTitleConstraint?.isActive = !isHidden
        collapsedTitleConstraint?.isActive = isHidden
        panel.contentView?.layoutSubtreeIfNeeded()
        sidebarSelection.sidebarVisible = !isHidden
        if isHidden { panel.makeFirstResponder(revealSidebarButton) }
    }

    private func select(page: Page, persistSelection: Bool) {
        if persistSelection { defaults.set(page.rawValue, forKey: Self.settingsSelectedPageDefaultsKey) }
        titleLabel.stringValue = page.title
        panel.title = "\(page.title) — 趁手设置"
        if sidebarSelection.pageID != page.rawValue { sidebarSelection.pageID = page.rawValue }
        if activePage == page { refreshActivePage(); return }
        deactivateActivePage()
        let view: NSView
        switch page {
        case .scrollReversal: view = makeScrollReversalContentView()
        case .globalShortcut:
            let editor = codexInvocationSettingsController()
            activeKeyEditor = editor
            view = editor.contentView
        case .rightClickGesture:
            let editor = mouseGestureSettingsController()
            activeGestureEditor = editor
            view = editor.contentView
        default: view = makeSettingsPage(page, state: stateProvider(page))
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        if [.globalShortcut, .rightClickGesture].contains(page) {
            // Their native tables, editors and sheets keep the existing lifecycle.
            // The outer 8pt plus the editors' own 20pt align with the 28pt page inset.
            contentContainer.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 8),
                view.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -8),
                view.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 2),
                view.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -16)
            ])
        } else {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = view
            contentContainer.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                view.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
            ])
            activeScrollView = scroll
        }
        activePage = page
        activeContentView = view
        activeKeyEditor?.didBecomeVisible()
        activeGestureEditor?.didBecomeVisible()
        if let table = activeRuleTable { tablePositions[page]?.restore(in: table) }
        if panel.isVisible { onRefreshDemandChange?() }
    }

    private func refreshActivePage() {
        switch activePage {
        case .scrollReversal:
            refreshScrollReversalConfiguration()
            if scrollRuntimeState() != renderedScrollState { replaceScrollPage() }
        // A periodic state refresh must not reload a rule currently being edited.
        case .globalShortcut: activeKeyEditor?.updatePermissionLabel()
        case .rightClickGesture: activeGestureEditor?.refreshPermissionStatus()
        case .general, .sleep, .quota, .appearance, .about:
            guard let page = activePage else { return }
            let state = stateProvider(page)
            guard state != renderedState else { return }
            activeContentView?.removeFromSuperview()
            activeContentView = makeSettingsPage(page, state: state)
            if let scroll = activeScrollView {
                let view = activeContentView!
                view.translatesAutoresizingMaskIntoConstraints = false
                scroll.documentView = view
                view.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            }
        case nil: break
        }
    }

    private func deactivateActivePage() {
        if let page = activePage, let table = activeRuleTable {
            tablePositions[page] = RuleTablePosition(table)
        }
        activeKeyEditor?.didHide()
        activeGestureEditor?.didHide()
        activePage = nil
        activeScrollView?.documentView = nil
        activeContentView?.removeFromSuperview()
        activeScrollView?.removeFromSuperview()
        activeContentView = nil
        activeScrollView = nil
        // Removing the view can finish a field edit. Its delegate must still be alive.
        activeKeyEditor = nil
        activeGestureEditor = nil
        scrollReversalEnabledButton = nil
        renderedState = nil
        renderedScrollState = nil
    }

    private func makeScrollReversalContentView() -> NSView {
        let button = scrollReversalEnabledButton ?? HelpButton(checkboxWithTitle: "", target: nil, action: nil)
        scrollReversalEnabledButton = button
        refreshScrollReversalConfiguration()
        renderedScrollState = scrollRuntimeState()
        let view = makePageCanvas()
        let stack = makeVerticalStack()
        attach(stack, to: view)
        addGroupHeading("滚轮反转", to: stack)
        let card = makeCard()
        button.title = "启用滚轮反转"
        button.target = self
        button.action = #selector(toggleScrollReversal)
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.allowsMixedState = false
        let row = makeRow("鼠标滚轮方向", detail: text.mouseScrollReversalHint, symbol: "computermouse", accessory: button)
        card.addArrangedSubview(row)
        stack.addArrangedSubview(card)
        addGroupHeading("所需权限", to: stack)
        let permissionCard = makeCard()
        let status: String
        let buttonTitle: String
        if !mouseScrollReversalController.isAccessibilityTrusted {
            status = text.scrollPermissionUnauthorizedStatus
            buttonTitle = "打开设置"
        } else if mouseScrollReversalController.isEnabled && !mouseScrollReversalController.isRunning {
            status = text.scrollPermissionStoppedStatus
            buttonTitle = "重新检查"
        } else {
            status = mouseScrollReversalController.isRunning
                ? "已授权，滚轮监听正在运行。"
                : "已授权，滚轮反转未启用。"
            buttonTitle = "检查权限"
        }
        permissionCard.addArrangedSubview(makeRow(text.accessibilityPaneName, detail: status, symbol: "checkmark.shield",
            accessory: makeActionButton(buttonTitle, action: #selector(checkScrollPermission))))
        stack.addArrangedSubview(permissionCard)
        addGroupHeading("试滚区域", to: stack)
        let trialCard = makeCard()
        let trialRow = NSView()
        trialRow.translatesAutoresizingMaskIntoConstraints = false
        let mouseTrial = makeScrollTrialColumn("鼠标滚轮")
        let trackpadTrial = makeScrollTrialColumn("触控板")
        trialRow.addSubview(mouseTrial)
        trialRow.addSubview(trackpadTrial)
        NSLayoutConstraint.activate([
            mouseTrial.leadingAnchor.constraint(equalTo: trialRow.leadingAnchor, constant: 14),
            mouseTrial.topAnchor.constraint(equalTo: trialRow.topAnchor, constant: 12),
            mouseTrial.bottomAnchor.constraint(equalTo: trialRow.bottomAnchor, constant: -12),
            trackpadTrial.leadingAnchor.constraint(equalTo: mouseTrial.trailingAnchor, constant: 12),
            trackpadTrial.trailingAnchor.constraint(equalTo: trialRow.trailingAnchor, constant: -14),
            trackpadTrial.topAnchor.constraint(equalTo: trialRow.topAnchor, constant: 12),
            trackpadTrial.bottomAnchor.constraint(equalTo: trialRow.bottomAnchor, constant: -12),
            mouseTrial.widthAnchor.constraint(equalTo: trackpadTrial.widthAnchor)
        ])
        trialRow.heightAnchor.constraint(equalToConstant: 170).isActive = true
        trialCard.addArrangedSubview(trialRow)
        stack.addArrangedSubview(trialCard)
        trialCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        trialRow.widthAnchor.constraint(equalTo: trialCard.widthAnchor).isActive = true
        return view
    }

    @objc private func toggleScrollReversal() {
        guard let button = scrollReversalEnabledButton else { return }
        onScrollReversalEnabledChanged(button.state == .on)
        replaceScrollPage()
    }

    private func refreshScrollReversalConfiguration() {
        scrollReversalEnabledButton?.state = mouseScrollReversalController.isEnabled ? .on : .off
    }

    @objc private func checkScrollPermission() {
        if !mouseScrollReversalController.isAccessibilityTrusted {
            mouseScrollReversalController.requestAccessibilityPermission()
            mouseScrollReversalController.openAccessibilitySettings()
        } else if mouseScrollReversalController.isEnabled,
                  !mouseScrollReversalController.startIfPermitted() {
            mouseScrollReversalController.requestAccessibilityPermission()
            mouseScrollReversalController.openAccessibilitySettings()
        }
        replaceScrollPage()
    }

    private func scrollRuntimeState() -> ScrollRuntimeState {
        ScrollRuntimeState(
            enabled: mouseScrollReversalController.isEnabled,
            trusted: mouseScrollReversalController.isAccessibilityTrusted,
            running: mouseScrollReversalController.isRunning
        )
    }

    private func replaceScrollPage() {
        guard activePage == .scrollReversal, let scroll = activeScrollView else { return }
        activeContentView?.removeFromSuperview()
        let view = makeScrollReversalContentView()
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = view
        view.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        activeContentView = view
    }

    private func makeScrollTrialColumn(_ title: String) -> NSView {
        let column = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        // Static instructions need wrapping and scrolling, never an editor.
        let sample = NSTextField(wrappingLabelWithString: "")
        let deviceInstructions = title == "鼠标滚轮"
            ? "使用外接鼠标向下滚动。启用反转后，内容移动方向应与未启用时相反。"
            : "用触控板双指向下滑动。趁手不会改变触控板的系统滚动方向。"
        sample.stringValue = """
        顶部 · 起点
        先缓慢向下滚动，观察内容如何移动。
        再快速滚动一次，直到看见中部标记。

        第一段 · 设备行为
        \(deviceInstructions)
        在这里向上滚动一次，再继续向下。

        中部 · 对照
        试着停在这一段，确认滚动能准确停止。
        向上滚动回看第一段，再向下到下一段。
        两个试滚区可以分别操作，互不影响。

        第三段 · 往返
        连续向下滚动两次，然后向上滚动一次。
        对照鼠标与触控板的手感是否符合预期。

        底部 · 终点
        看到此行表示已经滚过整个试滚区。
        向上滚回顶部，可重复进行对照。
        """
        sample.font = .systemFont(ofSize: 11)
        sample.textColor = .secondaryLabelColor
        sample.translatesAutoresizingMaskIntoConstraints = false
        sample.setContentCompressionResistancePriority(.required, for: .vertical)
        let document = FlippedSettingsView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(sample)
        let scroll = NSScrollView()
        scroll.documentView = document
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            sample.topAnchor.constraint(equalTo: document.topAnchor, constant: 9),
            sample.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 12),
            sample.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -12),
            sample.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -9)
        ])
        // Both fixed-height samples always overflow. Reserve a legacy
        // scroller from the first layout to avoid reflow on style changes.
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.backgroundColor = surfaceColor(.controlBackgroundColor)
        scroll.layer?.borderWidth = 0.5
        scroll.layer?.borderColor = surfaceColor(.separatorColor)
        scroll.layer?.cornerRadius = 6
        for item in [label, scroll] {
            item.translatesAutoresizingMaskIntoConstraints = false
            column.addSubview(item)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            label.topAnchor.constraint(equalTo: column.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 7),
            scroll.bottomAnchor.constraint(equalTo: column.bottomAnchor)
        ])
        return column
    }

    private func makeSettingsPage(_ page: Page, state: SettingsState) -> NSView {
        let view = makePageCanvas()
        let stack = makeVerticalStack()
        attach(stack, to: view)
        renderedState = state
        switch page {
        case .general:
            addGroupHeading("启动与行为", to: stack)
            let card = makeCard()
            card.addArrangedSubview(makeRow("登录时启动", detail: state.launchAtLoginDetail, symbol: "arrow.clockwise",
                accessory: makeSwitch(state.launchAtLogin, label: "登录时启动", tag: 1, action: #selector(changeSwitch(_:)))))
            card.addArrangedSubview(makeSeparator())
            card.addArrangedSubview(makeRow("显示入口", detail: "选择趁手的主要常驻入口。", symbol: "display",
                accessory: makeSegments(["灵动岛", "菜单栏"], selected: state.displayModeIndex, tag: 1, action: #selector(changeSegment(_:)))))
            card.addArrangedSubview(makeSeparator())
            if state.displayModeIndex == 0 {
                card.addArrangedSubview(makeRow("灵动岛显示器", detail: state.islandDisplayDetail, symbol: "display",
                    accessory: makeDisplayPicker(state)))
                card.addArrangedSubview(makeSeparator())
                card.addArrangedSubview(makeRow("灵动岛内容", detail: "双持时刘海两侧各显示一个服务。", symbol: "circle.lefthalf.filled",
                    accessory: makeSegments(["单个", "双持"], selected: state.islandDualIndex, tag: 5, action: #selector(changeSegment(_:)))))
                card.addArrangedSubview(makeSeparator())
                if state.islandDualIndex == 1 {
                    card.addArrangedSubview(makeRow("双持方位", detail: "也可以右键灵动岛直接互换。", symbol: "arrow.left.arrow.right",
                        accessory: makeSegments(["Codex 在左", "Claude 在左"], selected: state.islandDualLeftIndex, tag: 6, action: #selector(changeSegment(_:)))))
                    card.addArrangedSubview(makeSeparator())
                }
            }
            card.addArrangedSubview(makeRow("节点评分", detail: "按需测试当前网络并查看本地历史排行。", symbol: "network",
                accessory: makeActionButton("打开", action: #selector(openNodeScores))))
            stack.addArrangedSubview(card)
        case .sleep:
            addGroupHeading("手动合盖防睡眠", to: stack)
            let card = makeCard()
            card.addArrangedSubview(makeRow("保持 Mac 运行", detail: state.manualSleepDetail, symbol: "moon",
                accessory: makeActionButton(state.manualSleepEnabled ? "关闭" : "开启…", action: #selector(toggleManualSleep))))
            stack.addArrangedSubview(card)
            addGroupHeading("熄屏继续工作", to: stack)
            let screen = makeCard()
            screen.addArrangedSubview(makeRow("关闭显示器", detail: "当前任务运行时防止闲置睡眠。", symbol: "display",
                accessory: makeActionButton("开始熄屏", action: #selector(openDisplaySleep))))
            stack.addArrangedSubview(screen)
        case .quota:
            addGroupHeading("额度显示", to: stack)
            let card = makeCard()
            card.addArrangedSubview(makeRow("额度来源", detail: "在同一页配置 Codex、Claude 与 Gemini 额度。", symbol: "chart.pie",
                accessory: makeSegments(["Codex", "Claude", "Gemini"], selected: state.quotaProviderIndex, tag: 2, action: #selector(changeSegment(_:)))))
            card.addArrangedSubview(makeSeparator())
            card.addArrangedSubview(makeRow("顶部菜单栏显示", detail: "支持同时勾选多个服务。多选采用双行超紧凑布局，点击上/下半区可直接聚焦对应平台。", symbol: "menubar.rectangle",
                accessory: makeStatusBarProviderCheckboxes(state.statusBarProviders)))
            card.addArrangedSubview(makeSeparator())
            card.addArrangedSubview(makeRow("当前状态", detail: state.quotaStatus, symbol: "arrow.clockwise",
                accessory: makeActionButton("刷新", action: #selector(refreshQuota))))
            card.addArrangedSubview(makeSeparator())
            card.addArrangedSubview(makeRow("显示重置倒计时", detail: "单选模式下在菜单栏显示当前额度窗口的重置倒计时。", symbol: "calendar",
                accessory: makeSwitch(state.showsResetCountdown, label: "显示重置倒计时", tag: 2, action: #selector(changeSwitch(_:)))))
            if state.quotaProviderIndex == 0 {
                card.addArrangedSubview(makeSeparator())
                card.addArrangedSubview(makeRow("显示 Codex 重置预告", detail: "有 AIHOT 公告时，在 Codex 额度区显示重置预告。", symbol: "bell",
                    accessory: makeSwitch(state.showsResetForecast, label: "显示 Codex 重置预告", tag: 3, action: #selector(changeSwitch(_:)))))
            }
            stack.addArrangedSubview(card)
            if state.quotaProviderIndex == 0 {
                addGroupHeading("Codex 重置日历", to: stack)
                let calendar = makeCard()
                calendar.addArrangedSubview(makeRow("重置日历 · AIHOT", detail: "查看 Codex 重置公告日历。", symbol: "calendar",
                    accessory: makeActionButton("打开日历", action: #selector(openResetCalendar))))
                stack.addArrangedSubview(calendar)
            } else if state.quotaProviderIndex == 2 {
                addGroupHeading("Antigravity 同步", to: stack)
                let bridge = makeCard()
                let buttons = NSStackView(views: [
                    makeActionButton("复制命令", action: #selector(copyGeminiBridgeCommand)),
                    makeActionButton(
                        state.geminiBridgeConfigured ? "移除桥接" : "一键配置",
                        action: state.geminiBridgeConfigured ? #selector(removeGeminiBridge) : #selector(configureGeminiBridge)
                    )
                ])
                buttons.orientation = .horizontal
                buttons.spacing = 6
                bridge.addArrangedSubview(makeRow("Antigravity CLI 桥接", detail: state.geminiBridgeDetail, symbol: "terminal",
                    accessory: buttons))
                stack.addArrangedSubview(bridge)
            }
        case .appearance:
            addGroupHeading("状态栏外观", to: stack)
            let card = makeCard()
            card.addArrangedSubview(makeRow("额度样式", detail: "选择菜单栏额度指示器的呈现方式。", symbol: "paintbrush",
                accessory: makeSegments(["原生电池", "数字徽章", "分段电池", "纯数字"], selected: state.batteryStyleIndex, tag: 3, action: #selector(changeSegment(_:)))))
            card.addArrangedSubview(makeSeparator())
            card.addArrangedSubview(makeRow("身份标识", detail: "标识随当前额度来源变化，可显示文字、图标或隐藏。", symbol: "person.crop.circle",
                accessory: makeSegments(["文字", "图标", "不显示"], selected: state.identityStyleIndex, tag: 4, action: #selector(changeSegment(_:)))))
            stack.addArrangedSubview(card)
        case .about:
            addGroupHeading("趁手", to: stack)
            let card = makeCard()
            let emptyAccessory = NSView()
            emptyAccessory.widthAnchor.constraint(equalToConstant: 0).isActive = true
            card.addArrangedSubview(makeRow("趁手", detail: "Mac 工具箱 · 版本 \(state.version)", symbol: "hand.raised.fill", accessory: emptyAccessory))
            card.addArrangedSubview(makeSeparator())
            card.addArrangedSubview(makeRow("检查更新", detail: "查看当前版本与可用更新。", symbol: "arrow.clockwise",
                accessory: makeActionButton("检查更新", action: #selector(checkUpdates))))
            stack.addArrangedSubview(card)
            if actions.showOnboarding != nil {
                addGroupHeading("支持与帮助", to: stack)
                let help = makeCard()
                help.addArrangedSubview(makeRow("欢迎与使用说明", detail: "重新查看趁手的功能介绍。", symbol: "info.circle",
                    accessory: makeActionButton("查看引导", action: #selector(showOnboarding))))
                stack.addArrangedSubview(help)
            }
        default: break
        }
        return view
    }

    private func makePageCanvas() -> NSView {
        let view = FlippedSettingsView(frame: NSRect(x: 0, y: 0, width: 690, height: 500))
        view.wantsLayer = true
        view.layer?.backgroundColor = surfaceColor(.windowBackgroundColor)
        return view
    }

    private func makeVerticalStack() -> NSStackView {
        let stack = SettingsVerticalStack()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func attach(_ stack: NSStackView, to canvas: NSView) {
        canvas.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: canvas.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: canvas.bottomAnchor, constant: -24)
        ])
    }

    private func addGroupHeading(_ title: String, to stack: NSStackView) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .left
        label.heightAnchor.constraint(equalToConstant: 22).isActive = true
        stack.addArrangedSubview(label)
    }

    private func makeCard() -> NSStackView {
        let card = SettingsVerticalStack()
        card.orientation = .vertical
        card.spacing = 0
        card.alignment = .leading
        card.wantsLayer = true
        card.layer?.backgroundColor = surfaceColor(.controlBackgroundColor)
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 1
        card.layer?.borderColor = surfaceColor(.separatorColor)
        card.translatesAutoresizingMaskIntoConstraints = false
        card.heightAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
        return card
    }

    private func makeRow(_ title: String, detail: String, symbol: String, accessory: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
        let preferredHeight = row.heightAnchor.constraint(equalToConstant: 68)
        preferredHeight.priority = .defaultHigh
        preferredHeight.isActive = true
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        let detailLabel = NSTextField(wrappingLabelWithString: detail)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        for item in [icon, titleLabel, detailLabel, accessory] {
            item.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(item)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -10),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
            detailLabel.trailingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: -10),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -12),
            accessory.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            accessory.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return row
    }

    private func makeSeparator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    private func makeSwitch(_ enabled: Bool, label: String, tag: Int, action: Selector) -> NSSwitch {
        let button = NSSwitch()
        button.target = self
        button.action = action
        button.tag = tag
        button.state = enabled ? .on : .off
        button.setAccessibilityLabel(label)
        return button
    }

    private func surfaceColor(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    private func makeSegments(_ titles: [String], selected: Int, tag: Int, action: Selector) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: self, action: action)
        control.tag = tag
        control.selectedSegment = min(max(selected, 0), titles.count - 1)
        control.segmentStyle = .rounded
        control.controlSize = .small
        control.font = .systemFont(ofSize: 11)
        return control
    }

    private func makeActionButton(_ title: String, action: Selector) -> NSButton {
        let button = HelpButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)
        return button
    }

    private func makeStatusBarProviderCheckboxes(_ selected: [QuotaProvider]) -> NSView {
        let selectedSet = Set(selected)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        for (index, provider) in QuotaProvider.allCases.enumerated() {
            let button = HelpButton(checkboxWithTitle: provider.title, target: self, action: #selector(toggleStatusBarProviderCheckbox(_:)))
            let isChecked = selectedSet.contains(provider)
            button.state = isChecked ? .on : .off
            button.tag = index
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.allowsMixedState = false
            button.isEnabled = !(isChecked && selectedSet.count <= 1)
            button.toolTip = button.isEnabled
                ? "在顶部菜单栏显示或隐藏 \(provider.title)"
                : "顶部菜单栏至少保留一个显示项"
            button.setAccessibilityLabel("顶部菜单栏显示 \(provider.title)")
            stack.addArrangedSubview(button)
        }
        if selected.count > 1 {
            let orderText = selected.map(\.title).joined(separator: " → ")
            let rotateButton = makeActionButton("调序", action: #selector(rotateStatusBarProvidersAction))
            rotateButton.toolTip = "当前顺序：\(orderText)，点击调整菜单栏上下排列顺序"
            rotateButton.setAccessibilityLabel("调整菜单栏显示顺序")
            stack.addArrangedSubview(rotateButton)
        }
        return stack
    }

    @objc private func toggleStatusBarProviderCheckbox(_ sender: NSButton) {
        guard QuotaProvider.allCases.indices.contains(sender.tag) else { return }
        actions.toggleStatusBarProvider(QuotaProvider.allCases[sender.tag])
        refreshActivePage()
    }

    @objc private func rotateStatusBarProvidersAction() {
        actions.rotateStatusBarProviders()
        refreshActivePage()
    }

    private func makeDisplayPicker(_ state: SettingsState) -> NSPopUpButton {
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.font = .systemFont(ofSize: 11)
        picker.controlSize = .small
        picker.target = self
        picker.action = #selector(changeIslandDisplay(_:))
        picker.setAccessibilityLabel("灵动岛显示器")
        picker.menu?.autoenablesItems = false
        for option in state.islandDisplayOptions {
            picker.addItem(withTitle: option.title)
            let item = picker.lastItem!
            item.representedObject = option.id ?? ""
            item.isEnabled = option.isAvailable
            if option.id == state.islandDisplayID { picker.select(item) }
        }
        picker.widthAnchor.constraint(equalToConstant: 210).isActive = true
        return picker
    }

    @objc private func changeIslandDisplay(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem, item.isEnabled,
              let id = item.representedObject as? String else { return }
        actions.setIslandDisplay(id.isEmpty ? nil : id)
        refreshActivePage()
    }

    @objc private func changeSwitch(_ sender: NSSwitch) {
        let value = sender.state == .on
        switch sender.tag {
        case 1: actions.setLaunchAtLogin(value)
        case 2: actions.setResetCountdown(value)
        case 3: actions.setResetForecast(value)
        default: break
        }
        refreshActivePage()
    }

    @objc private func changeSegment(_ sender: NSSegmentedControl) {
        switch sender.tag {
        case 1: actions.setDisplayMode(sender.selectedSegment)
        case 2: actions.setQuotaProvider(sender.selectedSegment)
        case 3: actions.setBatteryStyle(sender.selectedSegment)
        case 4: actions.setIdentityStyle(sender.selectedSegment)
        case 5: actions.setIslandDual(sender.selectedSegment)
        case 6: actions.setIslandDualLeft(sender.selectedSegment)
        default: break
        }
        refreshActivePage()
    }

    @objc private func toggleManualSleep() {
        actions.setManualSleep(!stateProvider(.sleep).manualSleepEnabled)
        refreshActivePage()
    }
    @objc private func openNodeScores() { actions.openNodeScores() }
    @objc private func openDisplaySleep() { actions.openDisplaySleep() }
    @objc private func refreshQuota() { actions.refreshQuota() }
    @objc private func configureGeminiBridge() { actions.configureGeminiBridge(); refreshActivePage() }
    @objc private func removeGeminiBridge() { actions.removeGeminiBridge(); refreshActivePage() }
    @objc private func copyGeminiBridgeCommand() { actions.copyGeminiBridgeCommand() }
    @objc private func openResetCalendar() { actions.openResetCalendar() }
    @objc private func checkUpdates() { actions.checkUpdates() }
    @objc private func showOnboarding() { actions.showOnboarding?() }
    @objc private func quitFromSettings() { actions.quit() }
}
