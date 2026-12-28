import AppKit
import CodexQuotaCore
import CodexQuotaUI
import SwiftUI

// Reuse one short-time formatter across visible rows. The time zone can
// change while the app stays running, even when the UI language stays fixed.
@MainActor
private enum PanelTimeFormat {
    static var cached: (language: AppLanguage, zone: TimeZone, formatter: DateFormatter)?

    static func short(_ language: AppLanguage) -> DateFormatter {
        let zone = TimeZone.current
        if let cached, cached.language == language, cached.zone == zone { return cached.formatter }
        let formatter = DateFormatter()
        formatter.locale = language.locale
        formatter.timeZone = zone
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        cached = (language, zone, formatter)
        return formatter
    }
}

struct StatusPanelView: View {
    @ObservedObject var model: StatusPanelModel
    @FocusState private var isClearFinishedThreadsFocused: Bool

    let text: AppText
    let onSettingsMenu: (NSView) -> Void
    let onQuickTools: () -> Void
    let onNodeScores: () -> Void
    var onDisplaySleep: () -> Void = {}
    let onOpenResetAnnouncement: () -> Void
    let onResumeSession: (String, Bool) -> TaskResumeActionResult
    let onOpenCodexThread: (CodexDesktopThreadSnapshot) -> CodexThreadOpenActionResult
    let onOpenCLIProcess: (String, CodexCLIProcess) -> CodexCLIProcessOpenActionResult
    let onArchiveTask: (TaskStatusSnapshot) -> Void
    let onClearCompletedTasks: () -> Void
    let onClearFinishedThreads: () -> Void
    let onToggleSleep: () -> Void
    var onOpenClaudeSession: (ClaudeCodeSession) -> Void = { _ in }
    var onOpenGeminiSession: (AntigravitySession) -> Void = { _ in }
    var onOpenGeminiSettings: () -> Void = {}

    private var cn: Bool { text.language == .simplifiedChinese }
    private var displayedProviders: [QuotaProvider] {
        model.statusBarProviders.isEmpty ? [model.selectedQuotaProvider] : model.statusBarProviders
    }
    private var hiddenProviders: [QuotaProvider] {
        let shown = Set(displayedProviders)
        return QuotaProvider.allCases.filter { !shown.contains($0) }
    }

    private func brandColor(for provider: QuotaProvider) -> Color {
        switch provider {
        case .codex: Color(nsColor: .controlAccentColor)
        case .claude: Color(red: 0.85, green: 0.49, blue: 0.36)
        case .gemini: Color(red: 0.36, green: 0.48, blue: 0.96)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            quotaSection
            ShadowrocketTrafficView(controller: model.traffic, cn: cn)
            switch model.selectedQuotaProvider {
            case .claude:
                if !model.claudeSessions.isEmpty {
                    Divider()
                    claudeSection
                }
            case .gemini:
                if !model.geminiSessions.isEmpty {
                    Divider()
                    geminiSection
                }
            case .codex:
                if model.showsResetForecast {
                    resetForecastSection
                }
                if !model.tasks.isEmpty {
                    Divider()
                    taskSection
                }
                if !model.desktopThreadGroups.isEmpty {
                    Divider()
                    codexDesktopSection
                }
                if !model.cliProcesses.isEmpty {
                    Divider()
                    cliSection
                }
            }
            Divider()
            toolbar
        }
        .frame(width: StatusPanelController.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial)
    }

    private var quotaSection: some View {
        let providers = displayedProviders
        let isMulti = providers.count > 1
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(
                    isMulti
                        ? (cn ? "多平台额度总览" : "Multi-Platform Quotas")
                        : (cn ? "额度总览" : "Quota Overview")
                )
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                if isMulti {
                    Button {
                        model.onRotateStatusBarProviders?()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .buttonHelp(cn ? "调整菜单栏上下显示顺序" : "Switch menu bar display order")
                    .accessibilityLabel(cn ? "调整菜单栏上下显示顺序" : "Switch menu bar display order")
                }
                Button {
                    model.onRefreshQuota?()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .buttonHelp(cn ? "刷新当前显示的平台额度" : "Refresh displayed quotas")
                .accessibilityLabel(cn ? "刷新额度" : "Refresh quotas")
            }

            VStack(spacing: 8) {
                ForEach(providers, id: \.self) { provider in
                    ProviderQuotaOverviewCard(
                        provider: provider,
                        data: StatusPanelQuotaData(
                            snapshot: model.quotaSnapshot(for: provider),
                            now: model.now
                        ),
                        status: model.quotaStatus(for: provider),
                        detail: model.quotaDetail(for: provider),
                        isStale: model.isQuotaStale(for: provider),
                        needsGeminiBridgeSetup: provider == .gemini && model.geminiNeedsBridgeSetup,
                        isFocused: provider == model.selectedQuotaProvider,
                        showsFocusHighlight: isMulti,
                        canHideFromStatusBar: isMulti,
                        brandColor: brandColor(for: provider),
                        now: model.now,
                        text: text,
                        onSelect: {
                            if model.selectedQuotaProvider != provider {
                                model.selectQuotaProvider(provider)
                            }
                        },
                        onHide: {
                            model.onToggleStatusBarProvider?(provider)
                        },
                        onRotateOrder: {
                            model.onRotateStatusBarProviders?()
                        },
                        onOpenGeminiSettings: onOpenGeminiSettings
                    )
                }
            }

            if !hiddenProviders.isEmpty {
                HStack(spacing: 6) {
                    Text(cn ? "添加到菜单栏：" : "Add to bar:")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    ForEach(hiddenProviders, id: \.self) { provider in
                        Button {
                            model.onToggleStatusBarProvider?(provider)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9, weight: .bold))
                                Image(nsImage: BatteryStatusRenderer.logoImage(for: provider, size: 10))
                                    .renderingMode(.template)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 10, height: 10)
                                Text(provider.title)
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Color(nsColor: .separatorColor).opacity(0.18),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .buttonHelp(cn ? "在菜单栏同时显示 \(provider.title)" : "Show \(provider.title) in menu bar")
                        .accessibilityLabel(cn ? "添加 \(provider.title) 到菜单栏" : "Add \(provider.title) to menu bar")
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private var resetForecastSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            ResetCalendarRow(
                event: model.resetCalendar?.feed.upcomingAnnouncement(now: model.now),
                now: model.now, text: text, action: onOpenResetAnnouncement
            )
            HStack(spacing: 9) {
                Text(resetSyncText)
                    .foregroundStyle(model.resetSyncFailed || resetVerificationDelayed ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .buttonHelp(resetSyncDetail)
                Spacer(minLength: 0)
                Button {
                    NSWorkspace.shared.open(CodexResetFeed.calendarURL)
                } label: {
                    Text(text.language == .simplifiedChinese ? "重置日历 ↗" : "Reset calendar ↗")
                }
                .buttonHelp(text.language == .simplifiedChinese ? "在 AIHOT 查看历史、中文译文和原帖" : "View history, translations and sources on AIHOT")
                Button("Tibo · X") { NSWorkspace.shared.open(URL(string: "https://x.com/thsottiaux")!) }
                    .buttonHelp(text.language == .simplifiedChinese ? "打开 Tibo 的 X 主页" : "Open Tibo on X")
                    .fixedSize()
                Button("Andrew · X") { NSWorkspace.shared.open(URL(string: "https://x.com/ajambrosino")!) }
                    .buttonHelp(text.language == .simplifiedChinese ? "打开 Andrew 的 X 主页" : "Open Andrew on X")
                    .fixedSize()
            }
            .font(.system(size: 12))
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 13)
    }

    private var resetVerificationDelayed: Bool {
        model.resetCalendar?.feed.isVerificationDelayed(now: model.now) ?? false
    }

    private var resetSyncText: String {
        if model.resetSyncFailed { return text.language == .simplifiedChinese ? "AIHOT · 同步失败" : "AIHOT · Offline" }
        if resetVerificationDelayed { return text.language == .simplifiedChinese ? "暂无信息" : "No information" }
        return model.resetCalendar == nil
            ? (text.language == .simplifiedChinese ? "AIHOT · 同步中" : "AIHOT · Loading") : "AIHOT"
    }

    private var resetSyncDetail: String {
        let checked = model.resetCalendar?.feed.checkedAt.map(CodexResetEvent.beijingTime) ?? "--"
        return text.language == .simplifiedChinese
            ? "AIHOT 整理，非 OpenAI 官方。来源上次核验：\(checked)（北京时间）。超过 15 分钟未更新会提示暂无信息，不代表你的额度或重置延迟。每 10 分钟同步。"
            : "AIHOT, an independent source. Last verified: \(checked), Beijing time. Synced every 10 minutes; cached records remain available offline."
    }

    private var taskSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(text.scheduledTasks)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Button(text.clearCompletedTasks) {
                    onClearCompletedTasks()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.hasCompletedTasks)
                .buttonHelp(text.clearCompletedTasks)
                let runningCount = TaskStatusPresentationFormatter.runningCount(
                    in: model.tasks
                )
                if runningCount > 0 {
                    Circle()
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(width: 6, height: 6)
                    Text(text.runningTaskCount(runningCount))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .controlAccentColor))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 5)

            let tasks = Array(model.tasks.prefix(5))
            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                TaskStatusRow(
                    task: task,
                    now: model.now,
                    text: text,
                    canResumeTaskSessions: model.canResumeTaskSessions,
                    onResumeSession: onResumeSession,
                    onArchiveTask: onArchiveTask
                )
                if index < tasks.count - 1 {
                    Divider()
                        .padding(.leading, 40)
                }
            }
        }
        .padding(.bottom, 5)
    }

    private var codexDesktopSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(text.codexClientThreads)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                clearFinishedThreadsButton
                let runningCount = model.desktopThreadGroups.reduce(0) { $0 + $1.runningCount }
                if runningCount > 0 {
                    Circle()
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(width: 6, height: 6)
                    Text(text.runningTaskCount(runningCount))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .controlAccentColor))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 5)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(model.desktopThreadGroups) { group in
                        CodexDesktopThreadGroupView(
                            group: group,
                            isCollapsed: !model.expandedDesktopThreadGroupIDs.contains(group.id),
                            now: model.now,
                            text: text,
                            onToggle: { model.toggleDesktopThreadGroup(group.id) },
                            onOpenCodexThread: onOpenCodexThread
                        )
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(.bottom, 5)
    }

    private var claudeSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(cn ? "Claude 会话" : "Claude Sessions")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Button(action: onClearCompletedTasks) {
                    Image(systemName: "eraser")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(nsColor: .controlAccentColor))
                .disabled(!model.canClearClaudeSessions)
                .buttonHelp(cn ? "清理已完成" : "Clear completed")
                let running = model.claudeSessions.filter {
                    guard $0.status == .running, case .desktop = $0.origin else { return false }
                    return true
                }.count
                if running > 0 {
                    Circle()
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(width: 6, height: 6)
                    Text(text.runningTaskCount(running))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .controlAccentColor))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 5)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(model.claudeSessions) { session in
                        ClaudeSessionRow(session: session, text: text, onOpen: onOpenClaudeSession)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(.bottom, 5)
    }

    private var geminiSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(cn ? "Gemini 会话" : "Gemini Sessions")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Button(action: onClearCompletedTasks) {
                    Image(systemName: "eraser")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(nsColor: .controlAccentColor))
                .disabled(!model.canClearGeminiSessions)
                .buttonHelp(cn ? "清理已完成" : "Clear completed")
                let running = model.geminiSessions.filter {
                    guard $0.status == .running, case .desktop = $0.origin else { return false }
                    return true
                }.count
                if running > 0 {
                    Circle()
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(width: 6, height: 6)
                    Text(text.runningTaskCount(running))
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .controlAccentColor))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 5)

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(model.geminiSessions) { session in
                        GeminiSessionRow(session: session, text: text, onOpen: onOpenGeminiSession)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(.bottom, 5)
    }

    private var cliSection: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text(text.codexCLIProcesses).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                let count = model.cliProcesses.count
                if count > 0 {
                    Circle().fill(Color(nsColor: .controlAccentColor)).frame(width: 6, height: 6)
                    Text(text.cliOccupiedCount(count)).font(.system(size: 12)).foregroundStyle(Color(nsColor: .controlAccentColor)).monospacedDigit()
                }
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 5)
            ForEach(model.cliProcesses.keys.sorted(), id: \.self) { id in
                if let process = model.cliProcesses[id] {
                    CodexCLIProcessRow(id: id, title: model.desktopThreads.first(where: { $0.id == id })?.title ?? text.codexCLIProcesses, process: process, text: text, onOpen: onOpenCLIProcess)
                }
            }
        }
        .padding(.bottom, 5)
    }

    @ViewBuilder
    private var clearFinishedThreadsButton: some View {
        let button = Button {
            onClearFinishedThreads()
        } label: {
            Image(systemName: "eraser")
                .font(.system(size: 12))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(nsColor: .controlAccentColor))
        .buttonHelp(text.clearFinishedThreads)
        .accessibilityLabel(text.clearFinishedThreads)
        .focused($isClearFinishedThreadsFocused)
        .overlay(alignment: .bottom) {
            Color(nsColor: .controlAccentColor)
                .frame(height: 1)
                .opacity(isClearFinishedThreadsFocused ? 0.7 : 0)
        }
        .disabled(!model.canClearCompletedSessions)

        if #available(macOS 14.0, *) {
            button.focusEffectDisabled()
        } else {
            button
        }
    }


    private var toolbar: some View {
        HStack(spacing: 8) {
            SettingsMenuButton(
                accessibilityLabel: text.settings,
                action: onSettingsMenu
            )
            .frame(width: 24, height: 24)
            QuickToolsButton(
                accessibilityLabel: text.quickTools,
                action: onQuickTools
            )
            .frame(width: 24, height: 24)
            manualSleepButton
            Button(action: onNodeScores) {
                Image(systemName: "network").frame(width: 24, height: 24)
            }.buttonStyle(.plain).buttonHelp(text.language == .simplifiedChinese
                ? "节点评分：测试当前网络节点的 Codex、Claude Code、下载、依赖、视频和 IP 信誉，查看各项结果与本地历史排行榜。切换节点后可重新测试、比较；评分仅供参考，不代表账号安全保证。"
                : "Node scores: test the current connection for Codex, Claude Code, downloads, dependencies, video and IP reputation. Compare results with local history after switching nodes. Scores are indicative, not an account-safety guarantee.").accessibilityLabel("节点评分")
            Button(action: onDisplaySleep) {
                Image(systemName: "display")
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "moon.fill")
                            .font(.system(size: 8, weight: .semibold))
                            .offset(x: 3, y: -3)
                    }
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .buttonHelp(text.language == .simplifiedChinese
                ? "熄屏继续工作：任务执行期间防休眠，全部任务结束后立即恢复正常休眠。请插电、勿合盖。"
                : "Turn display off; prevent idle sleep while tasks run and restore normal sleep when all tasks finish. Keep plugged in and lid open.")
            .accessibilityLabel(text.language == .simplifiedChinese ? "熄屏继续工作" : "Turn display off and keep working")
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(
                    text.updatedAt(
                        UpdateTimeFormatter.string(
                            observedAt: model.latestDisplayedObservedAt()
                        )
                    )
                )
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                Text(text.moveHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
    }

    private var manualSleepButton: some View {
        Button(action: onToggleSleep) {
            Group {
                switch model.sleepState {
                case .off:
                    Image(systemName: "moon.zzz")
                        .foregroundStyle(.secondary)
                case .on:
                    Image(systemName: "sun.max.fill")
                        .foregroundStyle(.orange)
                        .frame(width: 24, height: 24)
                        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                case .pending:
                    ProgressView()
                        .controlSize(.small)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .font(.system(size: 15, weight: .medium))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.sleepState == .pending)
        .buttonHelp(manualSleepHelpText)
        .accessibilityLabel(manualSleepStatusText)
    }

    private var manualSleepHelpText: String {
        let description = text.language == .simplifiedChinese
            ? "点击切换合盖防睡眠：开启后即使合盖也保持电脑运行，任务结束不会自动关闭；再次点击关闭或退出应用后解除保护，重启默认关闭。首次使用需管理员授权，请保持通风。"
            : "Click to toggle keep-awake, including with the lid closed. It stays on after tasks finish until you turn it off or quit; restarting leaves it off. First use requires administrator approval. Keep the Mac ventilated."
        return "\(manualSleepStatusText)。\n\(description)"
    }

    private var manualSleepStatusText: String {
        let stateText: String
        switch model.sleepState {
        case .off:
            stateText = text.language == .simplifiedChinese
                ? "手动防睡眠已关"
                : "Manual keep-awake is off"
        case .on:
            stateText = text.language == .simplifiedChinese
                ? "手动防睡眠已开"
                : "Manual keep-awake is on"
        case .pending:
            stateText = text.language == .simplifiedChinese
                ? "手动防睡眠处理中"
                : "Manual keep-awake is processing"
        case .failed:
            stateText = text.language == .simplifiedChinese
                ? "手动防睡眠错误"
                : "Manual keep-awake error"
        }
        return stateText
    }

}

private struct ProviderQuotaOverviewCard: View {
    let provider: QuotaProvider
    let data: StatusPanelQuotaData
    let status: String
    let detail: String
    let isStale: Bool
    let needsGeminiBridgeSetup: Bool
    let isFocused: Bool
    let showsFocusHighlight: Bool
    let canHideFromStatusBar: Bool
    let brandColor: Color
    let now: Date
    let text: AppText
    let onSelect: () -> Void
    let onHide: () -> Void
    let onRotateOrder: () -> Void
    let onOpenGeminiSettings: () -> Void

    @State private var isHovered = false

    private var cn: Bool { text.language == .simplifiedChinese }
    private var windows: [StatusPanelQuotaWindow] {
        [data.primaryWindow, data.secondaryWindow].compactMap { $0 }
    }
    private var allResetsUnknown: Bool {
        StatusPanelResetSummary(windows: windows) == .allUnknown
    }
    private var missingResetText: String {
        cn ? "尚未获取重置时间" : "Reset time not received yet"
    }
    private var isLowPrimary: Bool {
        (data.primaryWindow?.remainingPercent ?? 100) <= 15
    }
    private var activeBarColor: Color {
        isLowPrimary ? Color(nsColor: .systemRed) : brandColor
    }
    private var planLabel: String? {
        data.planBadgeName ?? data.planName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerRow

            if let primary = data.primaryWindow {
                Group {
                    QuotaProgressBar(
                        percent: primary.remainingPercent,
                        height: 5,
                        color: activeBarColor
                    )

                    if let secondary = data.secondaryWindow {
                        dualWindowFooter(primary: primary, secondary: secondary)
                    } else {
                        singleWindowFooter(window: primary)
                    }
                }
                .opacity(isStale ? 0.45 : 1)

                if !status.isEmpty {
                    Text(status)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .buttonHelp(detail)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.isEmpty ? text.waitingForData : status)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .buttonHelp(detail)
                    if needsGeminiBridgeSetup {
                        Button(cn ? "配置 Antigravity 同步" : "Configure Antigravity Sync") {
                            onOpenGeminiSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(cardStroke, lineWidth: (showsFocusHighlight && isFocused) ? 1.1 : 0.75)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .contextMenu {
            if canHideFromStatusBar {
                Button(cn ? "调整上下顺序" : "Switch Display Order", action: onRotateOrder)
                Button(cn ? "从菜单栏隐藏 \(provider.title)" : "Hide \(provider.title) from Menu Bar", action: onHide)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var cardFill: Color {
        if showsFocusHighlight && isFocused {
            return Color.primary.opacity(0.075)
        }
        if isHovered {
            return Color.primary.opacity(0.055)
        }
        return Color.primary.opacity(0.032)
    }

    private var cardStroke: Color {
        if showsFocusHighlight && isFocused {
            return activeBarColor.opacity(0.55)
        }
        return Color(nsColor: .separatorColor).opacity(0.32)
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Image(nsImage: BatteryStatusRenderer.logoImage(for: provider, size: 13))
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 13, height: 13)
                .foregroundStyle(activeBarColor)
                .accessibilityHidden(true)

            Text(provider.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)

            if let planLabel {
                Text(planLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Color(nsColor: .separatorColor).opacity(0.22),
                        in: Capsule()
                    )
            }

            if canHideFromStatusBar, isHovered {
                Button(action: onHide) {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .buttonHelp(cn ? "从菜单栏隐藏 \(provider.title)" : "Hide \(provider.title) from menu bar")
                .accessibilityLabel(cn ? "隐藏 \(provider.title)" : "Hide \(provider.title)")
            }

            Spacer(minLength: 4)

            if let primary = data.primaryWindow {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(primary.remainingPercent)%")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isLowPrimary ? Color(nsColor: .systemRed) : .primary)
                        .monospacedDigit()
                        .opacity(isStale ? 0.45 : 1)
                    Text(shortWindowLabel(for: primary.windowDuration))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("--")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
    }

    private func dualWindowFooter(
        primary: StatusPanelQuotaWindow,
        secondary: StatusPanelQuotaWindow
    ) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Text("\(shortWindowLabel(for: secondary.windowDuration)) \(secondary.remainingPercent)%")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                QuotaProgressBar(
                    percent: secondary.remainingPercent,
                    height: 3.5,
                    color: brandColor.opacity(0.62)
                )
                .frame(width: 44)
                if let reset = secondary.resetsAt, reset.timeIntervalSince1970.isFinite {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .contentShape(Rectangle())
                        .resetTimeHelp(resetTimeHelp(for: reset, kind: StatusPanelQuotaWindowKind(windowDuration: secondary.windowDuration)))
                }
            }
            Spacer(minLength: 4)
            primaryResetBadge(for: primary)
        }
    }

    @ViewBuilder
    private func singleWindowFooter(window: StatusPanelQuotaWindow) -> some View {
        if allResetsUnknown || resetLabel(for: window) != nil {
            HStack(spacing: 5) {
                Spacer(minLength: 0)
                primaryResetBadge(for: window)
            }
        }
    }

    @ViewBuilder
    private func primaryResetBadge(for window: StatusPanelQuotaWindow) -> some View {
        if allResetsUnknown {
            Text(missingResetText)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        } else if let label = resetLabel(for: window) {
            resetInfoBadge(label: label, window: window)
        }
    }

    private func resetInfoBadge(label: String, window: StatusPanelQuotaWindow) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
            if let reset = window.resetsAt, reset.timeIntervalSince1970.isFinite {
                Image(systemName: "info.circle")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                    .resetTimeHelp(resetTimeHelp(for: reset, kind: StatusPanelQuotaWindowKind(windowDuration: window.windowDuration)))
                    .accessibilityLabel(cn ? "查看重置时间" : "View reset time")
            }
        }
    }

    private func shortWindowLabel(for duration: TimeInterval?) -> String {
        switch StatusPanelQuotaWindowKind(windowDuration: duration) {
        case .fiveHour: cn ? "5小时" : "5h"
        case .weekly: cn ? "本周" : "Week"
        case .generic: cn ? "额度" : "Quota"
        }
    }

    private func resetLabel(for window: StatusPanelQuotaWindow) -> String? {
        guard window.resetsAt != nil else {
            return window.remainingPercent >= 100 ? nil : missingResetText
        }
        guard let value = ResetCountdownFormatter.panelCountdownValue(
            resetsAt: window.resetsAt,
            now: now,
            language: text.language
        ) else {
            return "--"
        }
        return text.resetsIn(value)
    }

    private func resetTimeHelp(for date: Date, kind: StatusPanelQuotaWindowKind) -> ResetTimeHelp {
        let formatter = DateFormatter()
        formatter.locale = text.language.locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = cn ? "yyyy年M月d日 HH:mm" : "MMM d, yyyy HH:mm"
        let value = formatter.string(from: date)
        formatter.dateFormat = "ZZZZ"
        let zoneName = TimeZone.current.identifier == "Asia/Shanghai"
            ? (cn ? "北京时间" : "Beijing time")
            : (cn ? "本地时间" : "Local time")
        let title: String
        switch kind {
        case .fiveHour: title = cn ? "5小时窗口重置时间" : "5-hour reset time"
        case .weekly: title = cn ? "每周窗口重置时间" : "Weekly reset time"
        case .generic: title = cn ? "重置时间" : "Reset time"
        }
        return ResetTimeHelp(
            title: title,
            date: value,
            timeZone: "\(zoneName) · \(formatter.string(from: date))"
        )
    }
}

private struct ResetCalendarRow: View {
    let event: CodexResetEvent?
    let now: Date
    let text: AppText
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        if let event {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Image(systemName: event.type == .resetCredit ? "ticket" : "arrow.clockwise")
                            .foregroundStyle(accent(for: event))
                        Text(event.kindText(language: text.language))
                            .font(.system(size: 13, weight: .medium))
                        Spacer(minLength: 0)
                        Text(event.statusText(now: now, language: text.language))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(accent(for: event))
                    }
                    Text(event.timeText(now: now, language: text.language))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let post = event.latestPost {
                        Text((post.sourceName.map { $0 + " · " } ?? "") + (text.language == .simplifiedChinese ? post.text : post.originalText))
                            .font(.system(size: 12))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(accent(for: event).opacity(isHovered ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(event.sourceURL == nil)
            .buttonHelp(event.detailText(now: now, language: text.language) + (text.language == .simplifiedChinese ? "\n点击查看 X 原帖" : "\nClick to view the source on X"))
            .accessibilityLabel(event.detailText(now: now, language: text.language))
            .onHover { isHovered = $0 }
        } else {
            Label(text.language == .simplifiedChinese ? "重置预告 · 暂无预告" : "Reset forecast · No announcements", systemImage: "dot.radiowaves.left.and.right")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func accent(for event: CodexResetEvent) -> Color {
        if event.type == .resetCredit { return .orange }
        return event.status == .confirmed ? .green : .accentColor
    }
}

private struct QuotaProgressBar: View {
    let percent: Int?
    let height: CGFloat
    var color = Color(nsColor: .controlAccentColor)

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(nsColor: .separatorColor).opacity(0.32))
                Capsule()
                    .fill(color)
                    .frame(
                        width: proxy.size.width
                            * CGFloat(min(max(percent ?? 0, 0), 100)) / 100
                    )
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityValue(percent.map { "\($0)%" } ?? "--")
    }
}

/// Same card as the 1.4.5 Codex session rows. Desktop sessions open in Claude; terminal ones
/// return to their terminal.
private struct ClaudeSessionRow: View {
    let session: ClaudeCodeSession
    let text: AppText
    let onOpen: (ClaudeCodeSession) -> Void

    private var cn: Bool { text.language == .simplifiedChinese }

    var body: some View {
        Button { onOpen(session) } label: {
            HStack(spacing: 8) {
                icon.frame(width: 18, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary).frame(width: 20, height: 20)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            Color(nsColor: .separatorColor).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .buttonHelp(terminalProcess == nil ? (cn ? "在 Claude 中打开" : "Open in Claude") : text.openCLIProcessHelp)
        .accessibilityLabel(session.title)
    }

    private var terminalProcess: CodexCLIProcess? {
        if case let .terminal(process) = session.origin { return process }
        return nil
    }

    @ViewBuilder
    private var icon: some View {
        if terminalProcess != nil {
            Image(systemName: "terminal.fill").font(.system(size: 12)).foregroundStyle(.orange)
        } else {
            Circle().fill(statusColor).frame(width: 7, height: 7)
        }
    }

    private var statusColor: Color {
        switch session.status {
        case .running: Color(nsColor: .controlAccentColor)
        case .waiting: .orange
        case .completed: .green
        }
    }

    private var subtitle: String {
        if let process = terminalProcess { return text.cliOccupied(process.pid, tty: process.tty) }
        let status = switch session.status {
        case .running: cn ? "运行中" : "Running"
        case .waiting: cn ? "等待你" : "Needs you"
        case .completed: cn ? "已完成" : "Completed"
        }
        let formatter = PanelTimeFormat.short(text.language)
        return [status, text.codexClientLastActive(formatter.string(from: session.lastActiveAt)), session.folderName]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct GeminiSessionRow: View {
    let session: AntigravitySession
    let text: AppText
    let onOpen: (AntigravitySession) -> Void

    private var cn: Bool { text.language == .simplifiedChinese }

    var body: some View {
        Button { onOpen(session) } label: {
            HStack(spacing: 8) {
                icon.frame(width: 18, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary).frame(width: 20, height: 20)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            Color(nsColor: .separatorColor).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .buttonHelp(terminalProcess == nil ? (cn ? "在 Antigravity 中打开" : "Open in Antigravity") : text.openCLIProcessHelp)
        .accessibilityLabel(session.title)
    }

    private var terminalProcess: CodexCLIProcess? {
        if case let .terminal(process) = session.origin { return process }
        return nil
    }

    @ViewBuilder
    private var icon: some View {
        if terminalProcess != nil {
            Image(systemName: "terminal.fill").font(.system(size: 12)).foregroundStyle(.orange)
        } else {
            Circle().fill(statusColor).frame(width: 7, height: 7)
        }
    }

    private var statusColor: Color {
        switch session.status {
        case .running: Color(red: 0.28, green: 0.48, blue: 0.96)
        case .waiting: .orange
        case .completed: .green
        }
    }

    private var subtitle: String {
        if let process = terminalProcess { return text.cliOccupied(process.pid, tty: process.tty) }
        let status = switch session.status {
        case .running: cn ? "运行中" : "Running"
        case .waiting: cn ? "等待你" : "Needs you"
        case .completed: cn ? "已完成" : "Completed"
        }
        let formatter = PanelTimeFormat.short(text.language)
        return [status, text.codexClientLastActive(formatter.string(from: session.lastActiveAt)), session.folderName]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct CodexCLIProcessRow: View {
    let id: String
    let title: String
    let process: CodexCLIProcess
    let text: AppText
    let onOpen: (String, CodexCLIProcess) -> CodexCLIProcessOpenActionResult

    var body: some View {
        Button { _ = onOpen(id, process) } label: {
            HStack(spacing: 8) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 12)).foregroundStyle(Color(nsColor: .controlAccentColor))
                    .frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary).frame(width: 20, height: 20)
            }
            .padding(.horizontal, 16).padding(.vertical, 7).contentShape(Rectangle())
        }
        .buttonStyle(.plain).buttonHelp(text.openCLIProcessHelp).accessibilityLabel(text.codexCLIProcesses)
    }

    private var subtitle: String {
        text.cliOccupied(process.pid, tty: process.tty)
    }
}

private struct TaskStatusRow: View {
    let task: TaskStatusSnapshot
    let now: Date
    let text: AppText
    let canResumeTaskSessions: Bool
    let onResumeSession: (String, Bool) -> TaskResumeActionResult
    let onArchiveTask: (TaskStatusSnapshot) -> Void

    @State private var isHovered = false
    @State private var isCopied = false
    @State private var showsResumeFallback = false
    @FocusState private var isRowFocused: Bool
    @FocusState private var isContinueFocused: Bool
    @FocusState private var isDeleteFocused: Bool

    private var sessionUUID: String? {
        guard let value = task.sessionUUID?.trimmingCharacters(
            in: .whitespacesAndNewlines
        ), UUID(uuidString: value) != nil else {
            return nil
        }
        return value
    }

    private var canContinue: Bool {
        sessionUUID != nil && canResumeTaskSessions
    }

    private var canDelete: Bool {
        task.status.isTerminal
    }

    private var showsActionButtons: Bool {
        isHovered
            || isRowFocused
            || isContinueFocused
            || isDeleteFocused
            || isCopied
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            TaskStatusIcon(status: task.status)
                .frame(width: 16, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(taskSubtitle)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            Button {
                guard let sessionUUID else {
                    return
                }
                let copyOnly = NSApp.currentEvent?
                    .modifierFlags.contains(.option) == true
                let result = onResumeSession(sessionUUID, copyOnly)
                if result == .copied || result == .copiedAfterLaunchFailure {
                    isCopied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        isCopied = false
                    }
                }
                if result == .copiedAfterLaunchFailure {
                    showsResumeFallback = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        showsResumeFallback = false
                    }
                }
            } label: {
                Image(systemName: isCopied ? "checkmark" : "play.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .disabled(!canContinue)
            .focused($isContinueFocused)
            .opacity(showsActionButtons ? (canContinue ? 1 : 0.35) : 0)
            .allowsHitTesting(showsActionButtons)
            .buttonHelp(canResumeTaskSessions ? text.continueTask : text.codexCLIUnavailable)
            .accessibilityLabel(text.continueTask)

            Button {
                onArchiveTask(task)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .disabled(!canDelete)
            .focused($isDeleteFocused)
            .opacity(showsActionButtons ? (canDelete ? 1 : 0.35) : 0)
            .allowsHitTesting(showsActionButtons)
            .buttonHelp(text.deleteTask)
            .accessibilityLabel(text.deleteTask)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .focusable(true)
        .focused($isRowFocused)
        .onHover { isHovered = $0 }
    }

    private var displayName: String {
        task.taskName
            ?? (task.isBackgroundTask ? text.backgroundTask : text.unknownTask)
    }

    private var taskSubtitle: String {
        if showsResumeFallback {
            return text.resumeCommandCopiedFallback
        }
        return TaskStatusPresentationFormatter.subtitle(
            for: task,
            now: now,
            language: text.language,
            text: text.taskStatusPresentationText
        )
    }
}

private struct CodexDesktopThreadGroupView: View {
    let group: CodexDesktopThreadGroup
    let isCollapsed: Bool
    let now: Date
    let text: AppText
    let onToggle: () -> Void
    let onOpenCodexThread: (CodexDesktopThreadSnapshot) -> CodexThreadOpenActionResult

    var body: some View {
        VStack(spacing: 0) {
            if let root = group.root {
                CodexDesktopThreadOpenButton(thread: root.thread, text: text, onOpenCodexThread: onOpenCodexThread) {
                    HStack(spacing: 8) {
                        Color.clear.frame(width: 18, height: 24)
                        CodexDesktopThreadSummary(thread: root.thread, now: now, text: text, childCount: group.descendantCount, showsMainTaskLabel: root.thread.source == .user, statusIcon: aggregateStatus)
                        Spacer(minLength: 4)
                        CodexDesktopThreadOpenChevron()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 5)
                }
                .overlay(alignment: .leading) {
                    disclosureButton.padding(.leading, 16)
                }
            } else {
                HStack(spacing: 8) {
                    disclosureButton
                    Text("所属聊天不可用")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
            }
            if !isCollapsed {
                CodexDesktopThreadChildren(nodes: childNodes, depth: group.root == nil ? 0 : 1, now: now, text: text, onOpenCodexThread: onOpenCodexThread)
                    .padding(.vertical, 4)
                    .background(
                        Color(nsColor: .separatorColor).opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
            }
        }
        .background(
            Color(nsColor: .separatorColor).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    @ViewBuilder
    private var disclosureButton: some View {
        if group.descendantCount > 0 {
            Button(action: onToggle) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .buttonHelp(isCollapsed ? "展开子任务" : "折叠子任务")
        }
    }

    private var childNodes: [CodexDesktopThreadNode] {
        group.root?.children ?? group.orphanNodes
    }

    private var aggregateStatus: CodexDesktopThreadStatus {
        let nodes = group.root.map { [$0] } ?? group.orphanNodes
        let statuses = nodes.flatMap(allStatuses)
        if statuses.contains(.running) { return .running }
        if statuses.contains(.unknown) { return .unknown }
        return .ended
    }

    private func allStatuses(_ node: CodexDesktopThreadNode) -> [CodexDesktopThreadStatus] {
        [node.thread.status] + node.children.flatMap(allStatuses)
    }
}

private struct CodexDesktopThreadChildren: View {
    let nodes: [CodexDesktopThreadNode]
    let depth: Int
    let now: Date
    let text: AppText
    let onOpenCodexThread: (CodexDesktopThreadSnapshot) -> CodexThreadOpenActionResult

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                CodexDesktopThreadOpenButton(thread: node.thread, text: text, onOpenCodexThread: onOpenCodexThread) {
                    HStack(spacing: 8) {
                        DesktopThreadStatusIcon(status: node.thread.status)
                            .frame(width: 16, height: 18)
                        CodexDesktopThreadSummary(thread: node.thread, now: now, text: text)
                        Spacer(minLength: 4)
                        CodexDesktopThreadOpenChevron()
                    }
                    .padding(.leading, CGFloat(34 + depth * 18))
                    .padding(.trailing, 16)
                    .padding(.vertical, 5)
                }
                if !node.children.isEmpty {
                    CodexDesktopThreadChildren(nodes: node.children, depth: depth + 1, now: now, text: text, onOpenCodexThread: onOpenCodexThread)
                }
                if index < nodes.count - 1 {
                    Divider().padding(.leading, CGFloat(34 + depth * 18))
                }
            }
        }
    }
}

private struct CodexDesktopThreadSummary: View {
    let thread: CodexDesktopThreadSnapshot
    let now: Date
    let text: AppText
    var childCount = 0
    var showsMainTaskLabel = false
    var statusIcon: CodexDesktopThreadStatus? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(thread.title)
                    .font(.system(size: 13, weight: childCount > 0 ? .semibold : .regular))
                    .foregroundStyle(thread.isRunning ? .primary : .secondary)
                    .lineLimit(1)
                if showsMainTaskLabel {
                    Text("主任务")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                if let statusIcon {
                    DesktopThreadStatusIcon(status: statusIcon)
                }
            }
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitle: String {
        let base: String
        if thread.isRunning {
            base = text.codexClientRunning(TaskStatusPresentationFormatter.durationString(max(0, now.timeIntervalSince(thread.startedAt)), language: text.language))
        } else {
            let formatter = PanelTimeFormat.short(text.language)
            base = text.codexClientLastActive(formatter.string(from: thread.lastActiveAt))
        }
        let origin = thread.createdByCLI ? text.createdByCLI : text.createdByDesktop
        let summary = "\(origin) · \(base)"
        guard childCount > 0 else { return summary }
        return "\(summary) · \(childCount) 子 Agent"
    }
}

private struct DesktopThreadStatusIcon: View {
    let status: CodexDesktopThreadStatus

    var body: some View {
        switch status {
        case .running:
            Circle().fill(Color(nsColor: .controlAccentColor)).frame(width: 8, height: 8)
                .accessibilityLabel("运行中")
                .buttonHelp("任务运行中")
        case .ended:
            Circle().fill(Color.secondary.opacity(0.55)).frame(width: 8, height: 8)
                .accessibilityLabel("已结束")
                .buttonHelp("已收到明确的完成事件")
        case .unknown:
            Image(systemName: "questionmark.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .buttonHelp("状态未知，尚未收到明确的完成事件")
                .accessibilityLabel("状态未知")
        }
    }
}

private struct CodexDesktopThreadOpenChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .frame(width: 20, height: 20)
    }
}

private struct CodexDesktopThreadOpenButton<Label: View>: View {
    let thread: CodexDesktopThreadSnapshot
    let text: AppText
    let onOpenCodexThread: (CodexDesktopThreadSnapshot) -> CodexThreadOpenActionResult
    @ViewBuilder let label: () -> Label

    private var canOpen: Bool {
        let id = thread.source == .subagent ? thread.parentThreadID : thread.id
        return id.flatMap(UUID.init(uuidString:)) != nil
    }

    var body: some View {
        Button { if canOpen { _ = onOpenCodexThread(thread) } } label: {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .buttonHelp(thread.source == .subagent ? text.openParentCodexThreadHelp : text.openCodexThreadHelp)
    }
}

private struct CodexDesktopThreadRow: View {
    let thread: CodexDesktopThreadSnapshot
    let now: Date
    let text: AppText
    let onOpenCodexThread: (CodexDesktopThreadSnapshot) -> CodexThreadOpenActionResult

    private var targetThreadID: String? {
        switch thread.source {
        case .user:
            return thread.id
        case .subagent:
            return thread.parentThreadID
        }
    }

    private var canOpenThread: Bool {
        guard let targetThreadID else {
            return false
        }
        return UUID(uuidString: targetThreadID) != nil
    }

    var body: some View {
        Button {
            guard canOpenThread else {
                return
            }
            _ = onOpenCodexThread(thread)
        } label: {
            HStack(alignment: .center, spacing: 8) {
                TaskStatusIcon(
                    status: thread.isRunning ? .running : .interrupted
                )
                .frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(thread.title)
                        .font(.system(size: 13))
                        .foregroundStyle(
                            thread.isRunning ? .primary : .secondary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .frame(width: 20, height: 20)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpenThread)
        .buttonHelp(threadHelp)
        .accessibilityLabel(thread.title)
    }

    private var threadHelp: String {
        guard canOpenThread else {
            return text.subagentThreadUnavailableHelp
        }
        return thread.source == .subagent
            ? text.openParentCodexThreadHelp
            : text.openCodexThreadHelp
    }

    private var subtitle: String {
        if thread.isRunning {
            return text.codexClientRunning(
                TaskStatusPresentationFormatter.durationString(
                    max(0, now.timeIntervalSince(thread.startedAt)),
                    language: text.language
                )
            )
        }
        let formatter = PanelTimeFormat.short(text.language)
        return text.codexClientLastActive(
            formatter.string(from: thread.lastActiveAt)
        )
    }
}

private struct TaskStatusIcon: View {
    let status: TaskExecutionStatus

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Group {
            switch status {
            case .running:
                ZStack {
                    Circle()
                        .stroke(
                            Color(nsColor: .controlAccentColor).opacity(
                                reduceMotion ? 0.32 : (pulse ? 0 : 0.5)
                            ),
                            lineWidth: 1
                        )
                        .frame(width: 10, height: 10)
                        .scaleEffect(reduceMotion ? 1.2 : (pulse ? 1.9 : 0.8))
                    Circle()
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(width: 7, height: 7)
                }
                .onAppear(perform: startPulseIfNeeded)
                .onChange(of: reduceMotion) { _ in
                    startPulseIfNeeded()
                }
            case .done:
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(Color(nsColor: .systemGreen))
            case .failed:
                Image(systemName: "xmark.circle")
                    .foregroundStyle(Color(nsColor: .systemRed))
            case .interrupted:
                Image(systemName: "minus.circle")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 12))
        .accessibilityHidden(true)
    }

    private func startPulseIfNeeded() {
        guard !reduceMotion else {
            pulse = false
            return
        }
        pulse = false
        withAnimation(
            .easeOut(duration: 1.25)
                .repeatForever(autoreverses: false)
        ) {
            pulse = true
        }
    }
}

private struct SettingsMenuButton: NSViewRepresentable {
    let accessibilityLabel: String
    let action: (NSView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = HelpButton()
        button.title = ""
        button.isBordered = false
        button.bezelStyle = .shadowlessSquare
        button.focusRingType = .exterior
        button.image = NSImage(
            systemSymbolName: "gearshape",
            accessibilityDescription: accessibilityLabel
        )
        button.image?.isTemplate = true
        button.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: 15,
            weight: .regular
        )
        button.contentTintColor = .secondaryLabelColor
        button.target = context.coordinator
        button.action = #selector(Coordinator.performAction(_:))
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = accessibilityLabel
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = accessibilityLabel
    }

    @MainActor
    final class Coordinator: NSObject {
        var action: (NSView) -> Void

        init(action: @escaping (NSView) -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            action(sender)
        }
    }
}

private final class HoverButton: HelpButton {
    private var isPointerInside = false

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        needsDisplay = true
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        needsDisplay = true
        super.mouseExited(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isPointerInside {
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(
                roundedRect: bounds.insetBy(dx: 1, dy: 1),
                xRadius: 6,
                yRadius: 6
            ).fill()
        }
        super.draw(dirtyRect)
    }
}

private struct QuickToolsButton: NSViewRepresentable {
    let accessibilityLabel: String
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = HoverButton()
        button.title = ""
        button.isBordered = false
        button.bezelStyle = .shadowlessSquare
        button.focusRingType = .exterior
        button.image = NSImage(
            systemSymbolName: "briefcase",
            accessibilityDescription: accessibilityLabel
        )
        button.image?.isTemplate = true
        button.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: 15,
            weight: .regular
        )
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = accessibilityLabel
        button.target = context.coordinator
        button.action = #selector(Coordinator.performAction(_:))
        button.setAccessibilityLabel(accessibilityLabel)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.toolTip = accessibilityLabel
        button.setAccessibilityLabel(accessibilityLabel)
    }

    @MainActor
    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            action()
        }
    }
}
