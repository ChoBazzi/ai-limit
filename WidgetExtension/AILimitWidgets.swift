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
    private var maximum: Int { family == .systemSmall ? 1 : family == .systemMedium ? 4 : 8 }
    var body: some View {
        let providers = entry.providers
        let overflow = max(0, providers.count - maximum)
        let overflowID = overflow > 0 ? providers[family == .systemSmall ? 0 : 1].id : nil
        VStack(alignment: .leading, spacing: family == .systemMedium ? 0 : 2) {
            if providers.isEmpty {
                Label("AI Limit", systemImage: "gauge.with.dots.needle.67percent")
                    .symbolRenderingMode(.hierarchical).foregroundStyle(.indigo).font(.system(size: 12, weight: .semibold))
                Spacer()
                Label(entry.selection.isEmpty ? "앱을 열어 연결 상태 확인" : "선택한 계정의 연결 상태 확인", systemImage: "link.badge.plus").font(.callout)
                Spacer()
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: family == .systemSmall ? 1 : 2), alignment: .leading, spacing: family == .systemMedium ? 1 : 2) {
                    ForEach(providers.prefix(maximum)) { state in
                        Link(destination: state.deepLink) { row(state, overflow: state.id == overflowID ? overflow : 0) }
                    }
                }
                Spacer(minLength: 0)
            }
        }.padding(.horizontal, family == .systemSmall ? 8 : 6)
            .padding(.vertical, family == .systemSmall ? 8 : family == .systemMedium ? 2 : 6)
            .widgetURL(providers.first?.deepLink ?? URL(string: "ailimit://settings"))
    }
    private func row(_ state: ProviderState, overflow: Int) -> some View {
        let rgb = state.provider.accentRGB
        let accent = Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        let usage = state.lastSuccess
        let issue = UsageFormat.observationIssue(state, at: entry.date)
        let historical = issue != nil
        let windows = usage.map { UsageFormat.summaryWindows($0, maximum: 2) } ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: state.provider.symbolName).foregroundStyle(accent).accessibilityHidden(true)
                Text(state.accountName).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    .help(state.displayTitle)
                Spacer(minLength: 0)
                if overflow > 0 {
                    Text("+\(overflow)").font(.caption2).foregroundStyle(.secondary).fixedSize()
                        .help("외 \(overflow)개 계정")
                }
            }.font(.system(size: family == .systemMedium ? 11 : 12, weight: .semibold))
            if state.provider == .codex || historical || state.status != .ready {
                HStack(spacing: 4) {
                    if state.provider == .codex {
                        Text(usage?.resetCredits.map { "리셋권 \($0.availableCount)개" } ?? "리셋권 —")
                            .font(.system(size: family == .systemMedium ? 9 : 10, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(historical ? Color.secondary : Color.primary)
                            .help(UsageFormat.resetCreditsSummary(usage))
                    }
                    if state.status != .ready {
                        let status = UsageFormat.connectionStatusPresentation(state.status)
                        Image(systemName: status.symbol).help(status.label)
                            .foregroundStyle([.needsAuthentication, .failed, .unavailable].contains(state.status) ? quotaAccent(.low) : Color.secondary)
                    }
                    if historical {
                        Text("이전 관찰").foregroundStyle(.secondary).help(issue ?? "")
                    }
                }.font(.system(size: 9, weight: .semibold)).lineLimit(1)
            }
            if !windows.isEmpty {
                ForEach(windows) { window in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 2) {
                            Text(window.title).lineLimit(1)
                            Spacer(minLength: 0)
                            if let warning = warningCaption(window) {
                                Label(warning, systemImage: warningSymbol(window))
                                    .font(.system(size: 8, weight: .semibold)).fixedSize()
                                    .foregroundStyle(quotaColor(window, historical: historical))
                            }
                            Text(UsageFormat.compactQuota(window)).fontWeight(.semibold)
                                .monospacedDigit().fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(quotaColor(window, historical: historical))
                        }.font(.system(size: family == .systemMedium ? 10 : 11))
                        if family == .systemSmall {
                            if let remaining = UsageFormat.remainingPercent(window) {
                                GeometryReader { geometry in
                                    Capsule().fill(Color.secondary.opacity(0.15)).overlay(alignment: .leading) {
                                        Capsule().fill(quotaColor(window, historical: historical)).frame(width: geometry.size.width * remaining / 100)
                                    }
                                }.frame(height: 3).accessibilityHidden(true)
                            }
                            Text(UsageFormat.resetDisplay(window, at: entry.date))
                                .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(historical ? Color.secondary : Color.primary).lineLimit(1)
                                .help(UsageFormat.resetLabel(window, at: entry.date))
                        }
                    }
                }
            } else if let balance = usage?.balances.first {
                Text(balance.title + " " + UsageFormat.amount(balance.amount, unit: balance.unit))
                    .font(.system(size: 10)).foregroundStyle(historical ? Color.secondary : Color.primary).lineLimit(2)
            } else {
                Text("사용량 미제공").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if family != .systemSmall, let selected = usage?.mostLimited ?? windows.first {
                HStack(spacing: 2) {
                    Text(UsageFormat.resetDisplay(selected, at: entry.date))
                        .lineLimit(1).help(selected.title + " · " + UsageFormat.resetLabel(selected, at: entry.date))
                    if let usage, usage.windows.count > windows.count {
                        Text("+\(usage.windows.count - windows.count)").fixedSize()
                    }
                }.font(.system(size: family == .systemMedium ? 9.5 : 10, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(historical ? Color.secondary : Color.primary)
            }
            if !state.localTokens.isEmpty || state.localMessage != nil {
                localSummary(state)
            }
            if family == .systemSmall {
                HStack(spacing: 2) {
                    if let usage {
                        Text("관찰 " + usage.fetchedAt.formatted(date: historical ? .abbreviated : .omitted, time: .shortened))
                        if usage.windows.count > windows.count { Text("+\(usage.windows.count - windows.count) 한도") }
                    } else {
                        Text("아직 관찰 없음")
                    }
                }.font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, family == .systemSmall ? 0 : 4)
        .background(Color.secondary.opacity(family == .systemSmall ? 0 : 0.06), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(state) + (overflow > 0 ? ", 외 \(overflow)개 계정" : ""))
    }
    private func localSummary(_ state: ProviderState) -> some View {
        Group {
            if let summary = state.localTokens.first(where: { $0.scope == "localSession" || $0.scope == "ompSession" }) ?? state.localTokens.first {
                HStack(spacing: 2) {
                    Text(localScope(summary)).lineLimit(1)
                    Text(compactTokens(summary.counters)).monospacedDigit().lineLimit(1).truncationMode(.middle)
                    if summary.isPartial { Image(systemName: "circle.lefthalf.filled").help("일부 기록") }
                    if entry.date.timeIntervalSince(summary.observedAt) >= 900 { Image(systemName: "clock.badge.exclamationmark").help("오래된 로컬 관찰") }
                    if state.localMessage != nil { Image(systemName: "exclamationmark.triangle").help("로컬 기록 확인 필요") }
                }
            } else {
                Label("로컬 기록 확인 필요", systemImage: "exclamationmark.triangle")
            }
        }
        .font(.system(size: family == .systemMedium ? 8.5 : 10)).foregroundStyle(.secondary)
        .help(UsageFormat.localTokens(state, at: entry.date))
    }
    private func localScope(_ summary: TokenSummary) -> String {
        let source = summary.scope == "ompSession" || summary.scope == "ompHistory" ? "OMP" : "로컬"
        if summary.scope == "localSession" || summary.scope == "ompSession" { return source + " 최근 세션" }
        if let start = summary.periodStart, Calendar.current.isDate(start, inSameDayAs: entry.date) { return source + " 오늘" }
        if let start = summary.periodStart, let end = summary.periodEnd,
           Calendar.current.dateComponents([.day], from: start, to: end).day == 7 { return source + " 최근 7일" }
        return source + " 기록"
    }
    private func compactTokens(_ counters: TokenCounters) -> String {
        if let total = counters.total { return total.formatted(.number.notation(.compactName)) + " 토큰" }
        switch (counters.input, counters.output) {
        case let (.some(input), .some(output)): return "입력 \(input.formatted(.number.notation(.compactName))) · 출력 \(output.formatted(.number.notation(.compactName)))"
        case let (.some(input), .none): return "입력 " + input.formatted(.number.notation(.compactName))
        case let (.none, .some(output)): return "출력 " + output.formatted(.number.notation(.compactName))
        case (.none, .none): return "토큰 미제공"
        }
    }
    private func quotaColor(_ window: QuotaWindow, historical: Bool) -> Color {
        if historical { return .secondary }
        let level = UsageFormat.level(window)
        switch level {
        case .unknown, .unlimited: return .secondary
        default: return quotaAccent(level)
        }
    }
    private func quotaAccent(_ level: QuotaLevel) -> Color {
        let rgb = level.accentRGB(dark: colorScheme == .dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
    private func warningSymbol(_ window: QuotaWindow) -> String {
        switch UsageFormat.level(window) {
        case .exhausted: return "nosign"
        case .exceeded: return "exclamationmark.octagon.fill"
        default: return "exclamationmark.triangle.fill"
        }
    }
    private func warningCaption(_ window: QuotaWindow) -> String? {
        switch UsageFormat.level(window) {
        case .low: return "임박"
        case .exhausted: return "소진"
        case .exceeded: return "초과"
        default: return nil
        }
    }
    private func accessibilitySummary(_ state: ProviderState) -> String {
        var result = state.displayTitle + ", " + UsageFormat.connectionStatusPresentation(state.status).label
        result += ", " + (state.lastSuccess.map {
            "관찰 " + $0.fetchedAt.formatted(date: .abbreviated, time: .shortened)
        } ?? "아직 관찰 없음")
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
                        result += " · 시각 미제공"
                    }
                }
                if let note = window.resetDescription { result += ", " + note }
            }
            for balance in usage.balances { result += ", " + balance.title + " " + UsageFormat.amount(balance.amount, unit: balance.unit) }
        } else { result += ", 사용량 미제공" }
        if !state.localTokens.isEmpty || state.localMessage != nil {
            result += ", " + UsageFormat.localTokens(state, at: entry.date)
            result += ", 이 Mac의 로컬 기록이며 원격 계정 전체 사용량이 아닙니다"
            if let message = state.localMessage { result += ", " + message }
        }
        if state.provider == .codex { result += ", " + UsageFormat.resetCreditsSummary(state.lastSuccess) }
        return result
    }
}
