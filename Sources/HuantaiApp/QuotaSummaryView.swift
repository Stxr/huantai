import HuantaiCore
import SwiftUI

struct QuotaSummaryView: View {
    let usage: UsageSummary
    let balanceLastDay: Date?
    let selectedProviderID: String
    let activeProviderTabs: [(id: String, name: String)]
    let onSelectProvider: (String) -> Void

    private var tabs: [(id: String, name: String)] {
        if !activeProviderTabs.isEmpty { return activeProviderTabs }
        return usage.providers.map { ($0.pluginID, $0.name) }
    }

    private var effectiveProviderID: String {
        if tabs.contains(where: { $0.id == selectedProviderID }) {
            return selectedProviderID
        }
        return tabs.first?.id ?? ""
    }

    private var activeProvider: QuotaProviderSnapshot? {
        usage.provider(id: effectiveProviderID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            providerContent(activeProvider)
        }
    }

    private var header: some View {
        let name = tabs.first(where: { $0.id == effectiveProviderID })?.name
        let titleText = name.map { "\($0) 额度" } ?? "额度"
        return HStack(alignment: .center, spacing: 8) {
            Text(titleText)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if tabs.count > 1 {
                sourceSwitcher
            }
            Spacer(minLength: 4)
            if let provider = activeProvider {
                if provider.tracks.count == 1, let primary = provider.tracks.first?.primaryWindow {
                    Text("剩余 \(percent(primary.remainingPercent))")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                } else if provider.tracks.isEmpty {
                    Text("未连接")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                Text("未连接")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    var sourceSwitcher: some View {
        ViewThatFits(in: .horizontal) {
            switcherButtons
                .padding(2)
                .background(.quaternary, in: Capsule())
            ScrollView(.horizontal, showsIndicators: false) {
                switcherButtons
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(2)
            .background(.quaternary, in: Capsule())
            .clipShape(Capsule())
        }
    }

    private var switcherButtons: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.id) { tab in
                let active = effectiveProviderID == tab.id
                Button {
                    onSelectProvider(tab.id)
                } label: {
                    Text(tab.name)
                        .font(.system(size: 10, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            active ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换额度来源：\(tab.name)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("quota-tab-\(tab.id)")
            }
        }
    }

    private func providerContent(_ provider: QuotaProviderSnapshot?) -> some View {
        let tracks = provider?.tracks ?? []
        return Group {
            if tracks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    weeklyBar(window: nil, projection: UsageProjection.calculate(window: nil), height: 10)
                    HStack {
                        Text(provider?.status ?? "用量来源待配置或待刷新")
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        Text(UsageDate.resetText(resetsAt: nil))
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }
            } else if let provider {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(tracks) { track in
                        trackRow(track, provider: provider)
                    }
                    if provider.refreshFailed == true {
                        Label("刷新失败 · 显示上次读取", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .help(provider.status)
                    }
                }
            }
        }
        .help(provider?.status ?? "进度条表示周期剩余额度，超出截至今日的累计参考时变红；虚线为本参考日结束时的参考线。")
    }

    private func trackRow(_ track: QuotaTrack, provider: QuotaProviderSnapshot) -> some View {
        let primary = track.primaryWindow?.usageWindow
        let projection = UsageProjection.calculate(window: primary)
        let multiTrack = provider.tracks.count > 1
        let showHeader = multiTrack || !track.secondaryWindows.isEmpty || track.name != provider.name
        return VStack(alignment: .leading, spacing: 6) {
            if showHeader {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if multiTrack || track.name != provider.name {
                        Text(track.name)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    ForEach(track.secondaryWindows) { win in
                        let left = win.remainingPercent
                        let resetLabel =
                            win.resetsAt > Date()
                            ? UsageDate.shortResetTimeText(resetsAt: win.resetsAt) : "等待刷新"
                        Text("\(win.label) \(percent(left)) · \(resetLabel)")
                            .font(.system(size: 9.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(.quaternary, in: Capsule())
                            .help(
                                "\(win.label) 窗口剩余 \(dailyPercent(left))，\(UsageDate.shortResetTimeText(resetsAt: win.resetsAt))"
                            )
                    }
                    Spacer(minLength: 4)
                    if multiTrack {
                        if let window = primary {
                            Text("剩余 \(percent(remaining(window.usedPercent)))")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                        } else {
                            Text("未连接").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if primary != nil || track.balance == nil {
                weeklyBar(window: primary, projection: projection, height: multiTrack ? 7 : 10)
                HStack(alignment: .top) {
                    if let today = projection.todayReferenceRemainingPercent {
                        Text(today < 0 ? "今日超出 \(dailyPercent(-today))" : "今日参考剩余 \(dailyPercent(today))")
                            .monospacedDigit()
                            .foregroundStyle(today < 0 ? Color.red : Color.green)
                            .help(
                                "从周期重置时间起按每 24 小时计算参考节奏；未用部分可结转。本日截止：\(UsageDate.referenceEndText(endsAt: projection.todayReferenceEndsAt))"
                            )
                    } else {
                        Text(primary == nil ? "用量来源待配置" : "今日参考待更新")
                    }
                    Spacer(minLength: 8)
                    Text(UsageDate.resetText(resetsAt: primary?.resetsAt))
                        .monospacedDigit()
                        .accessibilityLabel("额度重置时间")
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
            if let balance = track.balance {
                balanceRow(balance, track: track, provider: provider)
            }
        }
    }

    private func balanceRow(
        _ balance: QuotaBalance, track: QuotaTrack, provider: QuotaProviderSnapshot
    ) -> some View {
        let budget = provider.balanceBudget(trackID: track.id, through: balanceLastDay)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(balance.label).foregroundStyle(.secondary)
                Text(balance.displayValue).fontWeight(.semibold)
                Spacer(minLength: 4)
                if let budget {
                    Text(budget.reserveText).fontWeight(.semibold)
                } else if let subtitle = track.subtitle, !subtitle.isEmpty {
                    Text(subtitle).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12, weight: .medium))
            if let budget, let lastDay = balanceLastDay {
                HStack {
                    Text(budget.availableText)
                        .foregroundStyle(budget.remaining < 0 ? Color.red : Color.green)
                    Spacer(minLength: 4)
                    let date = lastDay.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day())
                    Text("计划至 " + date).foregroundStyle(.secondary)
                }
                .font(.system(size: 10))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quota-balance-\(provider.pluginID)-\(track.id)")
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
