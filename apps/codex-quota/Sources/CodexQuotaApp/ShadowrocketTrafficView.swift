import SwiftUI

struct ShadowrocketTrafficView: View {
    @ObservedObject var controller: ShadowrocketTrafficController
    let cn: Bool

    private typealias Row = ShadowrocketTrafficController.Row

    var body: some View {
        let state = controller.display
        if state.unavailable || state.current != nil || !state.others.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if state.others.isEmpty {
                    summary
                } else {
                    Button {
                        controller.setExpanded(!state.expanded)
                    } label: {
                        summary
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("subscription-traffic")
                    .accessibilityHint(state.expanded
                        ? (cn ? "收起其他订阅" : "Collapse other subscriptions")
                        : (cn ? "展开其他订阅" : "Expand other subscriptions"))
                }
                if state.expanded {
                    otherSubscriptions(count: state.others.count) {
                        ForEach(state.others) { row in
                            line(row, current: false)
                        }
                    }
                    .padding(.bottom, 5)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
        }
    }

    private var summary: some View {
        let state = controller.display
        return HStack(spacing: 7) {
            Image(systemName: state.current != nil ? "lock.shield" : "shield")
                .foregroundStyle(.secondary)
                .frame(width: 15)
                .accessibilityHidden(true)
            if let current = state.current {
                line(current, current: true)
            } else {
                Text(cn ? "小火箭" : "Shadowrocket")
                Spacer()
                if state.unavailable {
                    Text(cn ? "暂时无法读取" : "Unavailable").foregroundStyle(.secondary)
                } else {
                    Text(state.connected
                         ? (cn ? "未匹配订阅" : "No matching subscription")
                         : (cn ? "未连接" : "Disconnected"))
                        .foregroundStyle(.secondary)
                }
            }
            if !state.others.isEmpty {
                Image(systemName: state.expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: 28)
        .contentShape(Rectangle())
    }

    private func line(_ row: Row, current: Bool) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: row.name)
                .fontWeight(current ? .medium : .regular)
                .foregroundStyle(current ? Color.primary : .secondary)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let quota = row.traffic {
                if let reset = row.reset {
                    Text(cn ? "\(reset.days)天" : "\(reset.days)d")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel(cn ? "预计 \(reset.days) 天后重置" : "Estimated reset in \(reset.days) days")
                }
                if row.cached {
                    Text(cacheLabel(row.date))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Text((cn ? "剩余 " : "") + amount(quota.remainingGB) + (cn ? "" : " left"))
                    .monospacedDigit()
                    .fixedSize()
                    .foregroundStyle(quota.isLow ? Color.red : (current ? .primary : .secondary))
            } else {
                Text(cn ? "暂无额度数据" : "Usage unavailable").foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(height: 24)
        .padding(.leading, current ? 0 : 22)
        .padding(.trailing, current ? 0 : 19)
        .buttonHelp(detail(row))
        .accessibilityElement(children: .combine)
    }

    private func amount(_ gb: Double) -> String {
        if gb > 0 && gb < 0.01 { return "<0.01 GB" }
        return String(format: "%.2f GB", gb)
    }

    private func cacheLabel(_ date: Date?) -> String {
        let label = cn ? "缓存" : "Cached"
        guard let date else { return label }
        let format = DateFormatter()
        format.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM/dd"
        return label + " " + format.string(from: date)
    }

    private func detail(_ row: Row) -> String {
        guard let usage = row.traffic else { return row.name }
        let fraction = String(format: "%.1f%%", usage.remainingFraction * 100)
        let total = amount(usage.totalGB)
        let updated = row.date?.formatted(date: .numeric, time: .shortened) ?? ""
        let source = row.cached ? (cn ? "缓存" : "Cached") : (cn ? "订阅源" : "Subscription")
        let reset = row.reset.map {
            cn ? "\n预计 \($0.dayLabel) 重置，按年包每 30 天推算"
                : "\nEstimated reset \($0.dayLabel) · 30-day cycle on annual plan"
        } ?? ""
        return "\(row.name) · \(amount(usage.remainingGB)) / \(total) · \(fraction)\n\(source) \(updated)\(reset)"
    }

    @ViewBuilder
    private func otherSubscriptions<Content: View>(count: Int, @ViewBuilder content: () -> Content) -> some View {
        if count > 4 {
            ScrollView { VStack(spacing: 0, content: content) }.frame(height: 96)
        } else {
            content()
        }
    }
}
