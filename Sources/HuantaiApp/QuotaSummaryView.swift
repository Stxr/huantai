import HuantaiCore
import SwiftUI

enum UsagePanelTab: String, CaseIterable, Identifiable {
    case codex
    case agy

    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .agy: return "AGY"
        }
    }
}

struct QuotaSummaryView: View {
    let usage: UsageSummary
    let selectedTab: UsagePanelTab
    let onSelectTab: (UsagePanelTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if selectedTab == .codex {
                codexContent
            } else {
                agyContent
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(selectedTab == .codex ? "周额度" : "AGY 额度")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            sourceSwitcher
            Spacer(minLength: 4)
            if selectedTab == .codex {
                if let window = usage.weekly {
                    Text("剩余 \(percent(remaining(window.usedPercent)))")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                } else {
                    Text("未连接").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            } else if usage.agy?.groups.isEmpty ?? true {
                Text("未连接").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private var sourceSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(UsagePanelTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    onSelectTab(tab)
                } label: {
                    Text(tab.title)
                        .font(.system(size: 10, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            active ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换额度来源：\(tab.title)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("quota-tab-\(tab.rawValue)")
            }
        }
        .padding(2)
        .background(.quaternary, in: Capsule())
    }

    private var codexContent: some View {
        let projection = UsageProjection.calculate(window: usage.weekly)
        return VStack(alignment: .leading, spacing: 8) {
            weeklyBar(window: usage.weekly, projection: projection, height: 10)
            HStack(alignment: .top) {
                if let today = projection.todayReferenceRemainingPercent {
                    Text(today < 0 ? "今日超出 \(dailyPercent(-today))" : "今日参考剩余 \(dailyPercent(today))")
                        .monospacedDigit()
                        .foregroundStyle(today < 0 ? Color.red : Color.green)
                        .help(
                            "从官方周重置时间起，每24小时分配周额度的1/7；本周未用部分结转，新周重新计算。百分比以全周额度为100%。本日截止：\(UsageDate.referenceEndText(endsAt: projection.todayReferenceEndsAt))"
                        )
                } else {
                    Text(usage.weekly == nil ? "用量来源待配置" : "今日参考待更新")
                }
                Spacer(minLength: 8)
                Text(UsageDate.resetText(resetsAt: usage.weekly?.resetsAt))
                    .monospacedDigit()
                    .accessibilityLabel("周额度重置时间")
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .help(
            usage.status
                + "；进度条表示周剩余额度，超出截至今日的累计参考时变红；虚线为本参考日结束时的周剩余参考线。参考节奏不是官方日额度。")
    }

    private var agyContent: some View {
        let groups = usage.agy?.groups ?? []
        return Group {
            if groups.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    weeklyBar(window: nil, projection: UsageProjection.calculate(window: nil), height: 10)
                    HStack {
                        Text(usage.agy?.status ?? "AGY 额度待刷新")
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        Text("需已登录 agy CLI")
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(groups) { group in
                        agyGroupRow(group)
                    }
                }
            }
        }
        .help(
            (usage.agy?.status ?? "未连接 AGY 额度")
                + "；每个模型组展示周剩余进度条、今日参考节奏与 5 小时窗口剩余。")
    }

    private func agyGroupRow(_ group: AgyUsageGroup) -> some View {
        let projection = UsageProjection.calculate(window: group.weekly)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(group.displayName)
                    .font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                if let window = group.weekly {
                    Text("周剩余 \(percent(remaining(window.usedPercent)))")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                } else {
                    Text("周额度未连接").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            weeklyBar(window: group.weekly, projection: projection, height: 7)
            HStack(alignment: .top) {
                if let today = projection.todayReferenceRemainingPercent {
                    Text(today < 0 ? "今日超出 \(dailyPercent(-today))" : "今日参考剩余 \(dailyPercent(today))")
                        .monospacedDigit()
                        .foregroundStyle(today < 0 ? Color.red : Color.green)
                } else {
                    Text(group.weekly == nil ? "周窗口待更新" : "今日参考待更新")
                }
                Spacer(minLength: 8)
                Text(UsageDate.resetText(resetsAt: group.weekly?.resetsAt))
                    .monospacedDigit()
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            if let fiveHour = group.fiveHour {
                fiveHourMiniRow(fiveHour)
            }
        }
    }

    private func fiveHourMiniRow(_ window: UsageWindow) -> some View {
        let left = remaining(window.usedPercent)
        let resetLabel =
            window.resetsAt > Date()
            ? UsageDate.shortResetTimeText(resetsAt: window.resetsAt) : "等待刷新"
        let barColor: Color = left < 15 ? .red : left < 35 ? .orange : .green
        return HStack(alignment: .center, spacing: 7) {
            Text("5h")
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(barColor.opacity(0.85))
                        .frame(width: max(0, width * bounded(left)))
                }
            }
            .frame(height: 4.5)
            HStack(spacing: 4) {
                Text(percent(left))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(left < 15 ? Color.red : .primary.opacity(0.85))
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(resetLabel)
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 9.5))
            .monospacedDigit()
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.top, 1)
        .help("5 小时窗口剩余 \(dailyPercent(left))，\(UsageDate.shortResetTimeText(resetsAt: window.resetsAt))")
    }

    private func weeklyBar(window: UsageWindow?, projection: UsageProjection, height: CGFloat) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                if let window {
                    Capsule().fill(
                        (projection.todayReferenceRemainingPercent ?? 0) < 0 ? Color.red : Color.green
                    )
                    .frame(width: width * bounded(remaining(window.usedPercent)))
                    if let budget = projection.todayReferenceBudgetPercent {
                        Path { path in
                            let position = width * bounded(remaining(budget))
                            path.move(to: CGPoint(x: position, y: -3))
                            path.addLine(to: CGPoint(x: position, y: height + 3))
                        }
                        .stroke(.primary.opacity(0.65), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    }
                }
            }
        }
        .frame(height: height)
    }

    private func dailyPercent(_ value: Double) -> String {
        value > 0 && value < 0.1 ? "<0.1%" : String(format: "%.1f%%", value)
    }
    private func remaining(_ used: Double) -> Double { min(100, max(0, 100 - used)) }
    private func bounded(_ value: Double) -> Double { min(100, max(0, value)) / 100 }
    private func percent(_ value: Double) -> String { String(format: "%.0f%%", value) }
}
