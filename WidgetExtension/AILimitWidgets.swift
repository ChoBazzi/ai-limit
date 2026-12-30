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
    var body: some View {
        let providers = entry.providers
        let overflow = max(0, providers.count - maximum)
        let overflowID = overflow > 0 ? providers[family == .systemSmall ? 0 : 1].id : nil
        VStack(alignment: .leading, spacing: family == .systemMedium ? 0 : 2) {
            if providers.isEmpty {
                Label("AI Limit", systemImage: "gauge.with.dots.needle.67percent")
                    .symbolRenderingMode(.hierarchical).foregroundStyle(.indigo).font(.system(size: 12, weight: .semibold))
                Spacer()
                Label(entry.selection.isEmpty ? String(localized: "앱을 열어 연결 상태 확인") : String(localized: "선택한 계정의 연결 상태 확인"), systemImage: "link.badge.plus").font(.callout)
                Spacer()
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: family == .systemSmall ? 1 : 2), alignment: .leading, spacing: family == .systemMedium ? 1 : 2) {
                    ForEach(providers.prefix(maximum)) { state in
                        Link(destination: state.deepLink) { row(state, overflow: state.id == overflowID ? overflow : 0) }
                            .buttonStyle(.plain)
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
        let windows = usage.map { UsageFormat.summaryWindows($0, maximum: 2, at: entry.date) } ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: state.provider.symbolName).foregroundStyle(accent).accessibilityHidden(true)
                Text(state.accountName).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    .privacySensitive().help(privacyRedacted ? state.provider.title : state.displayTitle)
                Spacer(minLength: 0)
                if overflow > 0 {
                    Text(verbatim: "+\(overflow.formatted())").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize()
                        .help("외 \(overflow)개 계정")
                }
            }.font(.system(size: family == .systemMedium ? 11 : 12, weight: .semibold))
            if state.provider == .codex || historical || state.status != .ready {
                HStack(spacing: 4) {
                    if state.provider == .codex {
                        HStack(spacing: 2) {
                            Text("리셋권")
                            Text(usage?.resetCredits.map { String(localized: "\(String($0.availableCount))개") } ?? "—")
                                .monospacedDigit().privacySensitive()
                        }
                        .foregroundStyle(historical ? Color.secondary : Color.primary)
                        .help(privacyRedacted ? String(localized: "리셋권") : UsageFormat.resetCreditsSummary(usage))
                    }
                    if state.status != .ready {
                        let status = UsageFormat.connectionStatusPresentation(state.status)
                        Image(systemName: status.symbol).help(status.label)
                            .foregroundStyle([.needsAuthentication, .failed, .unavailable].contains(state.status) ? quotaAccent(.low) : Color.secondary)
                    }
                    if historical {
                        Text("이전 관찰").foregroundStyle(.secondary).help(privacyRedacted ? String(localized: "이전 관찰") : issue ?? "")
                    }
                }.font(.system(size: 10, weight: .semibold)).lineLimit(1)
            }
            if !windows.isEmpty {
                ForEach(windows) { window in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 2) {
                            Text(window.title).lineLimit(1)
                            Spacer(minLength: 0)
                            if !privacyRedacted, let warning = warningCaption(window) {
                                Label(warning, systemImage: warningSymbol(window))
                                    .font(.system(size: 10, weight: .semibold)).fixedSize()
                                    .foregroundStyle(quotaColor(window, historical: historical))
                                    .privacySensitive()
                            }
                            Text(UsageFormat.compactQuota(window)).fontWeight(.semibold)
                                .monospacedDigit().fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(quotaColor(window, historical: historical)).privacySensitive()
                        }.font(.system(size: family == .systemMedium ? 10 : 11))
                        if family == .systemSmall {
                            if let remaining = UsageFormat.remainingPercent(window) {
                                GeometryReader { geometry in
                                    Capsule().fill(Color.secondary.opacity(0.15)).overlay(alignment: .leading) {
                                        if !privacyRedacted {
                                            Capsule().fill(quotaColor(window, historical: historical)).frame(width: geometry.size.width * remaining / 100)
                                                .privacySensitive()
                                        }
                                    }
                                }.frame(height: 3).accessibilityHidden(true)
                            }
                            ViewThatFits(in: .horizontal) {
                                Text(UsageFormat.resetDisplay(window, at: entry.date))
                                Text(UsageFormat.resetSummary(window, at: entry.date)).lineLimit(1)
                            }
                            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(historical ? Color.secondary : Color.primary)
                            .privacySensitive().help(privacyRedacted ? String(localized: "리셋") : UsageFormat.resetLabel(window, at: entry.date))
                        }
                    }
                }
            } else if let balance = usage?.balances.first {
                HStack(spacing: 2) {
                    Text(balance.title).lineLimit(1)
                    Text(UsageFormat.amount(balance.amount, unit: balance.unit))
                        .lineLimit(1).monospacedDigit().layoutPriority(1).privacySensitive()
                }.font(.system(size: 10)).foregroundStyle(historical ? Color.secondary : Color.primary)
            } else {
                Text("사용량 미제공").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if family != .systemSmall, let selected = usage?.mostLimited ?? windows.first {
                let extraWindows = (usage?.windows.count ?? 0) - windows.count
                ViewThatFits(in: .horizontal) {
                    resetLine(selected.title, countdown: UsageFormat.resetDisplay(selected, at: entry.date), extraWindows: extraWindows)
                    resetLine(selected.title, countdown: UsageFormat.resetSummary(selected, at: entry.date), extraWindows: extraWindows)
                }
                .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                .foregroundStyle(historical ? Color.secondary : Color.primary)
                .help(privacyRedacted ? String(localized: "리셋") : selected.title + " · " + UsageFormat.resetLabel(selected, at: entry.date))
            }
            if !state.localTokens.isEmpty || state.localMessage != nil {
                localSummary(state)
            }
            if family == .systemSmall {
                HStack(spacing: 2) {
                    if let usage {
                        Text("관찰")
                        Text(usage.fetchedAt.formatted(date: historical ? .abbreviated : .omitted, time: .shortened))
                            .privacySensitive()
                        if usage.windows.count > windows.count { Text("+\(usage.windows.count - windows.count) 한도") }
                    } else {
                        Text("아직 관찰 없음")
                    }
                }.font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, family == .systemSmall ? 0 : 4)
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
    private func localSummary(_ state: ProviderState) -> some View {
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
                    if entry.date.timeIntervalSince(summary.observedAt) >= 900 { Image(systemName: "clock.badge.exclamationmark").help("오래된 로컬 관찰") }
                    if state.localMessage != nil { Image(systemName: "exclamationmark.triangle").help("로컬 기록 확인 필요") }
                }
            } else {
                Label("로컬 기록 확인 필요", systemImage: "exclamationmark.triangle")
            }
        }
        .font(.system(size: 10)).foregroundStyle(.secondary)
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
        case (.none, .none): return String(localized: "토큰 미제공")
        }
    }
    private func quotaColor(_ window: QuotaWindow, historical: Bool) -> Color {
        if historical || privacyRedacted { return .secondary }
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
        case .low: return String(localized: "임박")
        case .exhausted: return String(localized: "소진")
        case .exceeded: return String(localized: "초과")
        default: return nil
        }
    }
    private func accessibilitySummary(_ state: ProviderState) -> String {
        let status = UsageFormat.connectionStatusPresentation(state.status).label
        if privacyRedacted { return state.provider.title + ", " + status }
        var result = state.displayTitle + ", " + status
        result += ", " + (state.lastSuccess.map {
            String(localized: "관찰 \($0.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
        } ?? String(localized: "아직 관찰 없음"))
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
                        result += " · " + String(localized: "시각 미제공")
                    }
                }
                if let note = window.resetDescription { result += ", " + note }
            }
            for balance in usage.balances { result += ", " + balance.title + " " + UsageFormat.amount(balance.amount, unit: balance.unit) }
        } else { result += ", " + String(localized: "사용량 미제공") }
        if !state.localTokens.isEmpty || state.localMessage != nil {
            result += ", " + UsageFormat.localTokens(state, at: entry.date)
            result += ", " + String(localized: "이 Mac의 로컬 기록이며 원격 계정 전체 사용량이 아닙니다")
            if let message = state.localMessage { result += ", " + message }
        }
        if state.provider == .codex { result += ", " + UsageFormat.resetCreditsSummary(state.lastSuccess) }
        return result
    }
}
