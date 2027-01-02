import SwiftUI
import WidgetKit
import AILimitShared

@main
struct AILimitWidgets: Widget {
    let kind = "dev.bazzi.ai-limit.usage"
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: ProviderSelectionIntent.self, provider: SnapshotTimelineProvider()) { entry in
            UsageWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }.configurationDisplayName("AI Limit").description("개인 AI 구독의 남은 한도와 이 Mac의 로컬 토큰 기록").supportedFamilies([.systemSmall, .systemMedium, .systemLarge]).contentMarginsDisabled()
    }
}
struct UsageWidgetView: View {
    let entry: UsageEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.redactionReasons) private var redactionReasons
    private var privacyRedacted: Bool { redactionReasons.contains(.privacy) }
    private var maximum: Int { family == .systemSmall ? 1 : family == .systemMedium ? 4 : 8 }
    private var subdued: Color { Color(white: UsageFormat.supportingTextWhite(dark: colorScheme == .dark)) }

    /// Fewer accounts get more limits, bars and larger text instead of empty space.
    private struct Layout {
        let columns: Int
        let windows: Int
        /// Bars and a reset for every limit, instead of one reset line per account.
        let detailed: Bool
        let size: CGFloat
        /// One account across a wide widget: the reset fits beside the limit title.
        var wide = false
        var spacing: CGFloat = 0
        var small: CGFloat { max(10, size - 1) }
    }
    /// Preferred first. Optional rows and the widget's height differ, so denser ones follow.
    private func layouts(for count: Int) -> [Layout] {
        func wide(_ windows: Int, _ size: CGFloat, _ spacing: CGFloat) -> Layout {
            Layout(columns: 1, windows: windows, detailed: true, size: size, wide: true, spacing: spacing)
        }
        func grid(_ windows: Int, _ size: CGFloat, detailed: Bool = false) -> Layout { Layout(columns: 2, windows: windows, detailed: detailed, size: size) }
        return switch (family, count) {
        case (.systemSmall, _): [2, 1].map { Layout(columns: 1, windows: $0, detailed: true, size: 11) }
        case (.systemMedium, 1): [wide(3, 12, 5), wide(3, 11, 2), wide(2, 11, 2)]
        case (.systemMedium, 2): [grid(2, 11, detailed: true), grid(2, 11)]
        case (.systemMedium, _): [grid(2, 10), grid(1, 10)]
        case (_, 1): [wide(6, 15, 12), wide(6, 13, 6), wide(4, 12, 3)]
        case (_, 2): [wide(3, 13, 7), wide(3, 12, 3), wide(2, 11, 2)]
        case (_, 3...4): [grid(2, 11, detailed: true), grid(2, 11)]
        default: [grid(2, 11), grid(2, 10), grid(1, 10)]
        }
    }
    var body: some View {
        let providers = entry.providers
        let visible = entry.rotates ? UsageFormat.rotating(providers, size: maximum, at: entry.date) : Array(providers.prefix(maximum))
        let layouts = layouts(for: providers.count)
        let inset: CGFloat = layouts[0].detailed ? 8 : 6
        VStack(alignment: .leading, spacing: family == .systemMedium ? 0 : 2) {
            if providers.isEmpty {
                Label("AI Limit", systemImage: "gauge.with.dots.needle.67percent")
                    .symbolRenderingMode(.hierarchical).foregroundStyle(.indigo).font(.system(size: 12, weight: .semibold))
                Spacer()
                Label(entry.selection.isEmpty ? String(localized: "앱을 열어 연결 상태 확인") : String(localized: "선택한 계정의 연결 상태 확인"), systemImage: "link.badge.plus").font(.callout)
                Spacer()
            } else {
                ViewThatFits(in: .vertical) {
                    ForEach(layouts.indices, id: \.self) { accounts(visible, overflow: providers.count - visible.count, layout: layouts[$0]) }
                }
                Spacer(minLength: 0)
            }
        }.padding(.horizontal, inset)
            .padding(.vertical, family == .systemMedium && !layouts[0].detailed ? 2 : inset)
            .widgetURL(visible.first?.deepLink ?? URL(string: "ailimit://settings"))
    }
    private func accounts(_ providers: [ProviderState], overflow: Int, layout: Layout) -> some View {
        let overflowID = overflow > 0 ? providers[layout.columns - 1].id : nil
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: layout.columns), alignment: .leading, spacing: layout.detailed ? 6 : family == .systemMedium ? 1 : 2) {
            ForEach(providers) { state in
                Link(destination: state.deepLink) { row(state, layout: layout, overflow: state.id == overflowID ? overflow : 0) }
                    .buttonStyle(.plain)
            }
        }
    }
    private func row(_ state: ProviderState, layout: Layout, overflow: Int) -> some View {
        let usage = state.lastSuccess
        let issue = UsageFormat.observationIssue(state, at: entry.date)
        let historical = issue != nil
        let windows = usage.map { UsageFormat.summaryWindows($0, maximum: layout.windows, at: entry.date) } ?? []
        let status = UsageFormat.connectionStatusPresentation(state.status)
        let needsAttention = [.needsAuthentication, .failed, .unavailable].contains(state.status)
        return VStack(alignment: .leading, spacing: layout.spacing) {
            HStack(spacing: 4) {
                ProviderIcon(state.provider, size: layout.size + 3)
                let name = Text(state.accountName).lineLimit(1).truncationMode(.middle).privacySensitive()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        name
                        Text(state.provider.title).fontWeight(.regular).foregroundStyle(subdued).lineLimit(1)
                    }
                    name
                }.layoutPriority(1).help(privacyRedacted ? state.provider.title : state.displayTitle)
                Spacer(minLength: 0)
                if overflow > 0 {
                    Text(verbatim: "+\(overflow.formatted())").font(.system(size: 10)).foregroundStyle(subdued).fixedSize()
                        .help("외 \(overflow)개 계정")
                }
            }.font(.system(size: layout.size + 1, weight: .semibold))
            if state.provider == .codex || historical || state.status != .ready {
                HStack(spacing: 4) {
                    if state.provider == .codex {
                        HStack(spacing: 2) {
                            Text("리셋권")
                            Text(usage?.resetCredits.map { String(localized: "\(String($0.availableCount))개") } ?? "—")
                                .monospacedDigit().privacySensitive()
                        }
                        .foregroundStyle(historical ? subdued : Color.primary)
                        .help(privacyRedacted ? String(localized: "리셋권") : UsageFormat.resetCreditsSummary(usage))
                    }
                    if state.status != .ready {
                        // The reason, not only a symbol: it tells the user what to do.
                        HStack(spacing: 2) {
                            Image(systemName: status.symbol)
                            if state.status != .loading { Text(status.label) }
                        }.layoutPriority(1).help(status.label).foregroundStyle(needsAttention ? quotaAccent(.low) : subdued)
                    }
                    if historical, !needsAttention, state.status != .disconnected {
                        Text("이전 값").foregroundStyle(subdued).help(privacyRedacted ? String(localized: "이전 값") : issue ?? "")
                    }
                }.font(.system(size: layout.small, weight: .semibold)).lineLimit(1)
            }
            if !windows.isEmpty {
                ForEach(windows) { window in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: layout.wide ? 6 : 2) {
                            Text(window.title).lineLimit(1)
                            if layout.wide {
                                ViewThatFits(in: .horizontal) {
                                    Text(UsageFormat.resetDisplay(window, at: entry.date))
                                    Text(UsageFormat.resetSummary(window, at: entry.date))
                                }.font(.system(size: layout.small)).monospacedDigit().lineLimit(1).foregroundStyle(subdued).privacySensitive()
                            }
                            Spacer(minLength: 0)
                            if !privacyRedacted, let warning = UsageFormat.shortWarning(window) {
                                HStack(spacing: 2) {
                                    Image(systemName: warning.symbol)
                                    // Narrow columns need the space for the limit title.
                                    if layout.wide { Text(warning.label) }
                                }
                                    .font(.system(size: layout.small, weight: .semibold)).fixedSize()
                                    .foregroundStyle(quotaColor(window, historical: historical))
                                    .privacySensitive()
                            }
                            Text(UsageFormat.compactQuota(window)).font(.system(size: layout.size + (layout.wide ? 3 : layout.detailed ? 1 : 0), weight: .semibold))
                                .monospacedDigit().fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(quotaColor(window, historical: historical)).privacySensitive()
                        }.font(.system(size: layout.size))
                        if layout.detailed {
                            if let remaining = UsageFormat.remainingPercent(window) {
                                GeometryReader { geometry in
                                    Capsule().fill(remaining == 0 && !privacyRedacted ? quotaColor(window, historical: historical).opacity(0.35) : Color.secondary.opacity(0.18)).overlay(alignment: .leading) {
                                        if !privacyRedacted {
                                            Capsule().fill(historical ? Color.secondary : quotaColor(window, historical: false)).frame(width: geometry.size.width * remaining / 100)
                                                .privacySensitive()
                                        }
                                    }
                                }.frame(height: layout.wide ? 5 : 3).accessibilityHidden(true)
                            }
                            if !layout.wide {
                                ViewThatFits(in: .horizontal) {
                                    Text(UsageFormat.resetDisplay(window, at: entry.date))
                                    Text(UsageFormat.resetSummary(window, at: entry.date)).lineLimit(1)
                                }
                                .font(.system(size: 11)).monospacedDigit()
                                .foregroundStyle(historical ? subdued : Color.primary)
                                .privacySensitive().help(privacyRedacted ? String(localized: "리셋") : UsageFormat.resetLabel(window, at: entry.date))
                            }
                        }
                    }
                }
            } else if let balance = usage?.balances.first {
                HStack(spacing: 2) {
                    Text(balance.title).lineLimit(1)
                    Text(UsageFormat.amount(balance.amount, unit: balance.unit))
                        .lineLimit(1).monospacedDigit().layoutPriority(1).privacySensitive()
                }.font(.system(size: layout.size)).foregroundStyle(historical ? subdued : Color.primary)
            } else {
                Text("사용량 정보 없음").font(.system(size: layout.small)).foregroundStyle(subdued)
            }
            if !layout.detailed, let selected = UsageFormat.limitingWindow(state, at: entry.date) ?? windows.first {
                let extraWindows = (usage?.windows.count ?? 0) - windows.count
                ViewThatFits(in: .horizontal) {
                    resetLine(selected.title, countdown: UsageFormat.resetDisplay(selected, at: entry.date), extraWindows: extraWindows)
                    resetLine(selected.title, countdown: UsageFormat.resetSummary(selected, at: entry.date), extraWindows: extraWindows)
                }
                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                .foregroundStyle(historical ? subdued : Color.primary)
                .help(privacyRedacted ? String(localized: "리셋") : selected.title + " · " + UsageFormat.resetLabel(selected, at: entry.date))
            }
            if !state.localTokens.isEmpty || state.localMessage != nil {
                localSummary(state, size: layout.small)
            }
            if layout.detailed {
                HStack(spacing: 4) {
                    if let usage {
                        Text(UsageFormat.checkedTime(usage.fetchedAt, at: entry.date)).privacySensitive()
                        if usage.windows.count > windows.count { Text("+\(usage.windows.count - windows.count) 한도") }
                    } else {
                        Text("아직 확인 전")
                    }
                }.font(.system(size: layout.small)).foregroundStyle(subdued).lineLimit(1)
            }
        }
        .padding(.horizontal, family == .systemSmall ? 0 : layout.wide ? 8 : 4)
        .padding(.vertical, layout.wide ? 6 : 0)
        .background(Color.secondary.opacity(family == .systemSmall ? 0 : 0.06), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(overflow > 0 ? String(localized: "\(accessibilitySummary(state)), 외 \(String(overflow))개 계정") : accessibilitySummary(state))
    }
    private func resetLine(_ title: String, countdown: String, extraWindows: Int) -> some View {
        HStack(spacing: 2) {
            Text(title).lineLimit(1)
            Text("·")
            Text(countdown).lineLimit(1).layoutPriority(1).privacySensitive()
            if extraWindows > 0 { Text(verbatim: "+\(extraWindows.formatted())").fixedSize() }
        }
    }
    private func localSummary(_ state: ProviderState, size: CGFloat) -> some View {
        Group {
            if let summary = state.localTokens.first(where: { $0.scope == "localSession" || $0.scope == "ompSession" }) ?? state.localTokens.first {
                let value = Text(compactTokens(summary.counters)).monospacedDigit().lineLimit(1).truncationMode(.middle)
                HStack(spacing: 2) {
                    Text(summary.scope == "ompSession" || summary.scope == "ompHistory" ? "OMP" : String(localized: "로컬")).fixedSize()
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 2) {
                            Text(localScope(summary))
                            value.privacySensitive()
                        }
                        value.privacySensitive()
                    }
                    if summary.isPartial { Image(systemName: "circle.lefthalf.filled").help("일부 기록") }
                    if entry.date.timeIntervalSince(summary.observedAt) >= 900 { Image(systemName: "clock.badge.exclamationmark").help("오래된 로컬 기록") }
                    if state.localMessage != nil { Image(systemName: "exclamationmark.triangle").help("로컬 기록 확인 필요") }
                }
            } else {
                Label("로컬 기록 확인 필요", systemImage: "exclamationmark.triangle")
            }
        }
        .font(.system(size: size)).foregroundStyle(subdued)
        .help(privacyRedacted ? String(localized: "로컬 기록") : UsageFormat.localTokens(state, at: entry.date))
    }
    private func localScope(_ summary: TokenSummary) -> String {
        if summary.scope == "localSession" || summary.scope == "ompSession" { return String(localized: "최근 세션") }
        if let start = summary.periodStart, Calendar.current.isDate(start, inSameDayAs: entry.date) { return String(localized: "오늘") }
        if let start = summary.periodStart, let end = summary.periodEnd,
           Calendar.current.dateComponents([.day], from: start, to: end).day == 7 { return String(localized: "최근 7일") }
        return String(localized: "기록")
    }
    private func compactTokens(_ counters: TokenCounters) -> String {
        if let total = counters.total { return String(localized: "\(total.formatted(.number.notation(.compactName))) 토큰") }
        switch (counters.input, counters.output) {
        case let (.some(input), .some(output)): return String(localized: "입력 \(input.formatted(.number.notation(.compactName))) · 출력 \(output.formatted(.number.notation(.compactName)))")
        case let (.some(input), .none): return String(localized: "입력 \(input.formatted(.number.notation(.compactName)))")
        case let (.none, .some(output)): return String(localized: "출력 \(output.formatted(.number.notation(.compactName)))")
        case (.none, .none): return String(localized: "토큰 수 없음")
        }
    }
    private func quotaColor(_ window: QuotaWindow, historical: Bool) -> Color {
        if historical || privacyRedacted { return subdued }
        let level = UsageFormat.level(window)
        switch level {
        case .unknown, .unlimited: return subdued
        default: return quotaAccent(level)
        }
    }
    private func quotaAccent(_ level: QuotaLevel) -> Color {
        let rgb = level.accentRGB(dark: colorScheme == .dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
    private func accessibilitySummary(_ state: ProviderState) -> String {
        let status = UsageFormat.connectionStatusPresentation(state.status).label
        if privacyRedacted { return state.provider.title + ", " + status }
        var result = state.displayTitle + ", " + status
        result += ", " + (state.lastSuccess.map {
            String(localized: "\($0.fetchedAt.formatted(date: .abbreviated, time: .shortened)) 확인")
        } ?? String(localized: "아직 확인 전"))
        if let issue = UsageFormat.observationIssue(state, at: entry.date) { result += ", " + issue }
        if let usage = state.lastSuccess {
            for window in usage.windows {
                result += ", " + window.title + ", " + UsageFormat.quota(window)
                if let warning = UsageFormat.quotaWarning(window) { result += ", " + warning }
                let reset = UsageFormat.resetLabel(window, at: entry.date)
                if window.resetPrecision == .exact, window.resetsAt != nil {
                    result += ", " + UsageFormat.resetSummary(window, at: entry.date) + ", " + reset
                } else {
                    result += ", " + reset
                    if window.resetsAt != nil && window.resetPrecision != .dateOnly
                        || window.resetPrecision == .dateOnly && window.hasResetElapsed(at: entry.date) {
                        result += " · " + String(localized: "시각 알 수 없음")
                    }
                }
                if let note = window.resetDescription { result += ", " + note }
            }
            for balance in usage.balances { result += ", " + balance.title + " " + UsageFormat.amount(balance.amount, unit: balance.unit) }
        } else { result += ", " + String(localized: "사용량 정보 없음") }
        if !state.localTokens.isEmpty || state.localMessage != nil {
            result += ", " + UsageFormat.localTokens(state, at: entry.date)
            result += ", " + String(localized: "이 Mac의 로컬 기록이며 원격 계정 전체 사용량이 아닙니다")
            if let message = state.localMessage { result += ", " + message }
        }
        if state.provider == .codex { result += ", " + UsageFormat.resetCreditsSummary(state.lastSuccess) }
        return result
    }
}
