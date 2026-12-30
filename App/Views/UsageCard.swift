import SwiftUI
import AILimitShared

extension ProviderID {
    var accent: Color { let rgb = accentRGB; return Color(red: rgb.red, green: rgb.green, blue: rgb.blue) }
}

extension QuotaLevel {
    func color(_ scheme: ColorScheme) -> Color {
        let rgb = accentRGB(dark: scheme == .dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

extension ShapeStyle where Self == Color {
    /// Supporting text that stays readable at small sizes.
    static var subdued: Color { Color(nsColor: .supportingText) }
}

private extension NSColor {
    static let supportingText = NSColor(name: nil) { appearance in
        NSColor(white: UsageFormat.supportingTextWhite(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua), alpha: 1)
    }
}

extension ConnectionStatus {
    var needsAttention: Bool { [.needsAuthentication, .failed, .unavailable].contains(self) }
}

struct ProviderMark: View {
    let provider: ProviderID
    var size: CGFloat = 36
    var body: some View {
        Image(systemName: provider.symbolName).font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(provider.accent).frame(width: size, height: size)
            .background(provider.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

private func resetReading(_ window: QuotaWindow, at now: Date) -> (primary: String, secondary: String?) {
    let label = UsageFormat.resetLabel(window, at: now)
    if window.resetPrecision == .dateOnly {
        return (label + (window.hasResetElapsed(at: now) ? " · " + String(localized: "시각 알 수 없음") : ""), nil)
    }
    guard window.resetsAt != nil else { return (label, nil) }
    if window.resetPrecision == .exact {
        let summary = UsageFormat.resetSummary(window, at: now)
        return (summary, label == summary ? nil : label)
    }
    return (label + " · " + String(localized: "시각 알 수 없음"), nil)
}

private struct AccountObservation: View {
    let state: ProviderState
    let now: Date
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let status = UsageFormat.connectionStatusPresentation(state.status)
        let fullTime = state.lastSuccess.map { String(localized: "\($0.fetchedAt.formatted(date: .abbreviated, time: .shortened)) 확인") }
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Label(status.label, systemImage: status.symbol)
                .foregroundStyle(state.status.needsAttention ? QuotaLevel.low.color(colorScheme) : .subdued)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            Text(state.lastSuccess.map { UsageFormat.checkedTime($0.fetchedAt, at: now) } ?? String(localized: "아직 확인 전"))
                .monospacedDigit().foregroundStyle(.subdued).lineLimit(1).help(fullTime ?? "")
        }.font(.subheadline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.label + ", " + (fullTime ?? String(localized: "아직 확인 전")))
    }
}

private struct QuotaReading: View {
    let window: QuotaWindow
    let state: ProviderState
    let now: Date
    var compact = false
    var detail = false
    @Environment(\.colorScheme) private var colorScheme

    private var historical: Bool { UsageFormat.observationIssue(state, at: now) != nil }
    private var tint: Color { historical ? .subdued : UsageFormat.level(window).color(colorScheme) }
    private var usedUp: Bool { [.exhausted, .exceeded].contains(UsageFormat.level(window)) }
    /// What is left is the answer people open the app for, so its number is the largest text.
    private var reading: AttributedString {
        var reading = AttributedString(UsageFormat.compactQuota(window))
        reading.font = .system(size: detail ? 13 : 11, weight: .medium)
        if let number = UsageFormat.remainingText(window), let range = reading.range(of: number) {
            reading[range].font = .system(size: detail ? 26 : compact ? 18 : 20, weight: .semibold, design: .rounded).monospacedDigit()
        }
        return reading
    }
    private var accessibilityReading: String {
        let reset = resetReading(window, at: now)
        return [window.title, detail ? UsageFormat.quota(window) : UsageFormat.compactQuota(window),
                UsageFormat.quotaWarning(window), reset.primary, reset.secondary, window.resetDescription]
            .compactMap { $0 }.joined(separator: ", ")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: detail ? 5 : 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(window.title).font(.system(size: detail ? 13 : 11, weight: .medium)).lineLimit(detail ? nil : 1).help(window.title)
                Spacer(minLength: 2)
                if let warning = UsageFormat.shortWarning(window) {
                    HStack(spacing: 3) { Image(systemName: warning.symbol); Text(warning.label) }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(tint).fixedSize()
                }
                Text(reading).foregroundStyle(UsageFormat.shortWarning(window) == nil ? (historical ? Color.subdued : .primary) : tint)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if let remaining = UsageFormat.remainingPercent(window) {
                GeometryReader { geometry in
                    // An empty track would hide the most serious state.
                    Capsule().fill(usedUp ? tint.opacity(0.35) : Color.secondary.opacity(0.18)).overlay(alignment: .leading) {
                        Capsule().fill(historical ? Color.secondary : tint).frame(width: geometry.size.width * remaining / 100)
                    }
                }.frame(height: detail ? 6 : 4).accessibilityHidden(true)
            }
            let reset = resetReading(window, at: now)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(detail ? reset.primary : UsageFormat.resetDisplay(window, at: now), systemImage: "arrow.clockwise")
                    .font(.system(size: detail ? 12 : 11)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .help([reset.primary, reset.secondary].compactMap { $0 }.joined(separator: " · "))
                if detail, let more = UsageFormat.quotaDetail(window) {
                    Spacer(minLength: 8)
                    Text(more).font(.subheadline).monospacedDigit().multilineTextAlignment(.trailing).foregroundStyle(.subdued)
                }
            }
            if detail, let secondary = reset.secondary {
                Text(secondary).font(.subheadline).foregroundStyle(.subdued)
            }
            if !compact, let description = window.resetDescription, !description.isEmpty {
                Text(description).font(.subheadline).foregroundStyle(.subdued)
            }
        }
        .foregroundStyle(historical ? Color.subdued : Color.primary)
        .accessibilityElement(children: .ignore).accessibilityLabel(accessibilityReading)
    }
}

struct AccountSummary: View {
    let state: ProviderState
    var compact = false
    var pinned = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                HStack(spacing: 7) {
                    ProviderMark(provider: state.provider, size: compact ? 26 : 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.accountName).font(compact ? .callout.weight(.semibold) : .headline)
                            .lineLimit(1).truncationMode(.middle).help(state.displayTitle)
                        Text(state.provider.title + (state.lastSuccess?.plan.map { " · " + $0 } ?? "")).font(.subheadline).foregroundStyle(.subdued).lineLimit(1)
                    }.layoutPriority(1)
                    Spacer(minLength: 2)
                    if pinned { Image(systemName: "pin.fill").font(.subheadline).foregroundStyle(state.provider.accent).accessibilityLabel("메뉴 막대 고정") }
                    Image(systemName: "arrow.up.right").font(.subheadline).foregroundStyle(.tertiary)
                }
                AccountObservation(state: state, now: timeline.date)
                if let usage = state.lastSuccess {
                    let issue = UsageFormat.observationIssue(state, at: timeline.date)
                    if let aging = UsageFormat.agingIssue(state, at: timeline.date) {
                        Label(aging, systemImage: "clock.badge.exclamationmark")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.subdued)
                    }
                    ForEach(UsageFormat.summaryWindows(usage, maximum: compact ? 2 : usage.windows.count, at: timeline.date)) { window in
                        QuotaReading(window: window, state: state, now: timeline.date, compact: compact)
                    }
                    if compact, usage.windows.count > 2 {
                        Text("외 \(usage.windows.count - 2)개 한도 · 상세에서 확인").font(.subheadline).foregroundStyle(.subdued)
                    }
                    ForEach(usage.balances.prefix(compact ? 1 : usage.balances.count)) { balance in
                        HStack(alignment: .firstTextBaseline) {
                            Text(balance.title).font(.subheadline.weight(.medium))
                            Spacer()
                            Text(UsageFormat.amount(balance.amount, unit: balance.unit)).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                        }.foregroundStyle(issue == nil ? Color.primary : Color.subdued)
                    }
                    if usage.windows.isEmpty && usage.balances.isEmpty { Text("사용량 정보 없음").font(.subheadline).foregroundStyle(.subdued) }
                } else { Text("사용량 정보 없음").font(.subheadline).foregroundStyle(.subdued) }
                if state.provider == .codex {
                    Label(UsageFormat.resetCreditsSummary(state.lastSuccess), systemImage: "ticket")
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                        .foregroundStyle(UsageFormat.observationIssue(state, at: timeline.date) == nil ? Color.primary : Color.subdued)
                }
                if !state.localTokens.isEmpty || state.localMessage != nil {
                    Divider()
                    Text(UsageFormat.localTokens(state, at: timeline.date))
                        .font(.subheadline).foregroundStyle(.subdued)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("별도로 읽기 동의한 이 Mac의 기록입니다. 현재 원격 계정의 전체 토큰 사용량이 아니며, 토큰을 한도 퍼센트에서 추정하지 않습니다.")
                }
                // The status line already says that the account needs a new sign-in.
                if !compact, state.status != .needsAuthentication, let message = state.message { Text(message).font(.subheadline).foregroundStyle(.subdued).lineLimit(2) }
            }
        }
    }
}

struct DashboardAccountCard: View {
    let state: ProviderState
    var pinned = false
    let open: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: open) {
            AccountSummary(state: state, pinned: pinned)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(state.provider.accent.opacity(hovered ? 0.55 : 0.18), lineWidth: 1))
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityElement(children: .combine).accessibilityHint("계정 사용량 상세와 연결 관리 열기")
    }
}

struct MenuAccountCard: View {
    let state: ProviderState
    var body: some View {
        AccountSummary(state: state, compact: true).padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(state.provider.accent.opacity(0.18), lineWidth: 1))
    }
}

struct UsageCard<Actions: View>: View {
    let state: ProviderState
    @ViewBuilder let actions: Actions
    private var sourceLabel: String {
        guard let source = state.lastSuccess?.source else {
            return state.localTokens.isEmpty ? String(localized: "구독 한도 미연결") : String(localized: "로컬 기록")
        }
        switch source {
        case .officialAPI: return String(localized: "공식 API · OAuth")
        case .publicCLI: return String(localized: "CLI 보고")
        case .unofficialWeb: return String(localized: "비공식 연동")
        case .localLog: return String(localized: "로컬 기록")
        }
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                ProviderMark(provider: state.provider)
                Text(state.displayTitle).font(.system(.title2, design: .rounded, weight: .semibold))
                Spacer()
                if state.status == .loading { ProgressView().controlSize(.small) }
                Text(sourceLabel).font(.subheadline.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 4).background(.quaternary, in: Capsule())
            }
            AccountObservation(state: state, now: timeline.date)
            if let plan = state.lastSuccess?.plan { Text(plan).font(.subheadline).foregroundStyle(.subdued) }
            if let message = state.message { Text(message).font(.callout).fixedSize(horizontal: false, vertical: true) }
            actions
            if let usage = state.lastSuccess {
                if usage.source == .publicCLI { Text("선택한 CLI 로그인 계정").font(.subheadline).foregroundStyle(.subdued) }
                let issue = UsageFormat.observationIssue(state, at: timeline.date)
                if let aging = UsageFormat.agingIssue(state, at: timeline.date) {
                    Label(aging, systemImage: "clock.badge.exclamationmark").font(.subheadline.weight(.semibold)).foregroundStyle(.subdued)
                }
                ForEach(usage.windows) { window in
                    QuotaReading(window: window, state: state, now: timeline.date, detail: true)
                }
                if state.provider == .codex {
                    ResetCreditsDetail(credits: usage.resetCredits, now: timeline.date)
                        .foregroundStyle(issue == nil ? Color.primary : Color.subdued)
                }
                ForEach(usage.balances) { balance in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack { Text(balance.title); Spacer(); Text(UsageFormat.amount(balance.amount, unit: balance.unit)).monospacedDigit() }
                        if let expiration = balance.expiresAt { Text("갱신/만료 \(expiration.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.subdued) }
                    }.font(.subheadline).foregroundStyle(issue == nil ? Color.primary : Color.subdued)
                }
                if usage.windows.isEmpty && usage.balances.isEmpty { Text("사용량 정보 없음").font(.subheadline).foregroundStyle(.subdued) }
            }
            if !state.localTokens.isEmpty || state.localMessage != nil {
                Divider()
                Text("로컬 기록").font(.subheadline.weight(.semibold)).foregroundStyle(.subdued)
                Text(UsageFormat.localTokens(state, at: timeline.date)).font(.subheadline.weight(.medium))
                Text("이 Mac에 남아 있는 기록이며 원격 계정 전체 사용량이 아닙니다. 일부 기록이나 출력 토큰이 누락될 수 있습니다.")
                    .font(.subheadline).foregroundStyle(.subdued)
                DisclosureGroup("이 Mac의 로컬 토큰") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(state.localTokens.enumerated()), id: \.offset) { _, summary in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(summary.note ?? summary.scope).font(.subheadline)
                                let counters = summary.counters
                                let readings = [
                                    (String(localized: "입력"), counters.input),
                                    (String(localized: "출력"), counters.output),
                                    (String(localized: "캐시 읽기"), counters.cacheRead),
                                    (String(localized: "캐시 쓰기"), counters.cacheWrite),
                                    (String(localized: "추론"), counters.reasoning),
                                    (String(localized: "총 토큰"), counters.total)
                                ]
                                ForEach(Array(readings.enumerated()), id: \.offset) { _, item in if let value = item.1 { HStack { Text(item.0); Spacer(); Text(value.formatted()).monospacedDigit() }.font(.subheadline) } }
                                Text(String(localized: "\(summary.observedAt.formatted()) 확인")
                                    + (timeline.date.timeIntervalSince(summary.observedAt) >= 900 ? " · " + String(localized: "오래된 기록") : "")
                                    + (summary.isPartial ? " · " + String(localized: "일부 기록") : "")).font(.subheadline).foregroundStyle(.subdued)
                            }
                        }
                        if let message = state.localMessage { Text(message).font(.subheadline).foregroundStyle(.subdued) }
                    }.padding(.top, 8)
                }.font(.subheadline)
            }
        }.padding(24).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(state.provider.accent.opacity(0.18), lineWidth: 1))
        }
    }
}

private struct ResetCreditsDetail: View {
    let credits: ResetCredits?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("리셋권", systemImage: "ticket").font(.headline)
            if let credits {
                Text("남은 리셋권 \(credits.availableCount)개").font(.subheadline.weight(.semibold)).monospacedDigit()
                if let details = credits.credits {
                    ForEach(details.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 2) {
                            if let expiration = details[index].expiresAt {
                                Text("리셋권 \(String(index + 1)) · 사용기한 \(expiration.formatted(date: .abbreviated, time: .shortened))")
                                if expiration <= now { Text("사용기한 지남 · 갱신 필요").foregroundStyle(.subdued) }
                            } else {
                                Text("리셋권 \(index + 1) · 사용기한 없음")
                            }
                        }.font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                    let missing = credits.availableCount - Int64(details.count)
                    if missing > 0 { Text("\(missing)개는 사용기한 정보 없음").font(.subheadline).foregroundStyle(.subdued) }
                } else if credits.availableCount > 0 {
                    Text("사용기한 정보 없음").font(.subheadline).foregroundStyle(.subdued)
                }
            } else {
                Text("리셋권 정보 없음").font(.subheadline).foregroundStyle(.subdued)
            }
            Text("한도 리셋 시각·크레딧 잔액과 별개이며, 이 앱에서는 리셋권을 사용하지 않습니다.")
                .font(.subheadline).foregroundStyle(.subdued).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct UsageOverviewView: View {
    let overview: UsageOverview?
    let hasLocalSource: Bool
    var compact = false
    let openConnections: () -> Void
    @State private var showingBasis = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            VStack(alignment: .leading, spacing: 5) {
                if hasLocalSource {
                    HStack(spacing: 8) {
                        ForEach(UsagePeriod.allCases) { period in
                            periodCard(period, at: timeline.date)
                        }
                    }
                }
                HStack(spacing: 5) {
                    if hasLocalSource {
                        Text("이 Mac 기록 · API 환산액(USD) · 실제 청구액 아님")
                            .font(.system(size: 11)).foregroundStyle(.subdued)
                        if let overview, timeline.date.timeIntervalSince(overview.generatedAt) >= 900 {
                            Text("이전 집계").font(.system(size: 11, weight: .semibold)).foregroundStyle(.subdued)
                        }
                    } else {
                        Label("선택 기능 · 이 Mac의 로컬 토큰 기록", systemImage: "doc.text")
                            .font(.subheadline).foregroundStyle(.subdued)
                    }
                    Spacer(minLength: 4)
                    if !hasLocalSource {
                        Button("로컬 기록 연결", action: openConnections).font(.subheadline).buttonStyle(.plain)
                    }
                    Button { showingBasis = true } label: {
                        Label("집계 기준", systemImage: "info.circle").font(.system(size: 11))
                    }.buttonStyle(.plain).popover(isPresented: $showingBasis, arrowEdge: .bottom) {
                        basis(at: timeline.date)
                    }
                }
            }
        }
    }

    private func periodCard(_ period: UsagePeriod, at now: Date) -> some View {
        let totals = overview?.totals(for: period, at: now)
        let partial = totals?.isPartial == true || overview?.isPartial == true || (totals?.missingTokenRecords ?? 0) > 0
        let costPartial = (totals?.unpricedRecords ?? 0) > 0
        let tokenText: String
        if let tokens = totals?.tokens {
            tokenText = String(localized: "\(tokens.formatted(.number.notation(.compactName).precision(.fractionLength(0...2)))) 토큰")
        } else {
            tokenText = !hasLocalSource ? String(localized: "연결 필요") : totals == nil ? String(localized: "집계 대기") : totals?.recordCount == 0 ? String(localized: "기록 없음") : String(localized: "토큰 수 없음")
        }
        let cost: String = costText(totals?.estimatedUSD)
        // Built step by step: older compilers time out on one long concatenation.
        var spoken: [String] = [period.title]
        spoken.append(totals?.tokens.map { String(localized: "\($0.formatted()) 토큰") } ?? tokenText)
        spoken.append(String(localized: "API 환산액 \(cost)"))
        if partial { spoken.append(String(localized: "일부 기록")) }
        if costPartial { spoken.append(String(localized: "일부 요청 금액 미산정")) }
        let tokenSize: CGFloat = compact ? 14 : 17
        let costSize: CGFloat = compact ? 13 : 15
        let horizontal: CGFloat = compact ? 8 : 12
        let vertical: CGFloat = compact ? 5 : 9
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(period.title).font(.subheadline.weight(.semibold)).foregroundStyle(.subdued)
                Spacer()
                if partial || costPartial {
                    Text(partial ? String(localized: "일부 기록") : String(localized: "금액 일부"))
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.subdued)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(tokenText).font(.system(size: tokenSize, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).layoutPriority(1)
                Spacer(minLength: 6)
                Text(cost).font(.system(size: costSize, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.indigo).lineLimit(1).layoutPriority(1)
            }
        }.padding(.horizontal, horizontal).padding(.vertical, vertical).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken.joined(separator: ", "))
    }

    private func costText(_ amount: Decimal?) -> String {
        guard let amount else { return String(localized: "금액 미산정") }
        if amount > 0 && amount < Decimal(string: "0.01")! { return "≈ <$0.01" }
        return "≈ " + amount.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(2)))
    }

    private func basis(at now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("토큰·API 환산액 집계 기준").font(.headline)
                Text("이번 주는 월요일부터, 이번 달은 1일부터 현재까지입니다. Mac의 시간대를 사용합니다. 읽기 동의한 로컬 기록만 중복 제거하여 합산하며, 원격 계정 전체 사용량이나 구독 결제액이 아닙니다.")
                if let overview {
                    Text("단가 기준일: \(overview.pricingAsOf)")
                    Text("집계 확인: \(overview.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                    ForEach(UsagePeriod.allCases) { period in
                        if let totals = overview.totals(for: period, at: now) {
                            Text("\(period.title): \(totals.recordCount)건 · 토큰 미제공 \(totals.missingTokenRecords)건 · 금액 미산정 \(totals.unpricedRecords)건")
                        }
                    }
                    ForEach(overview.notes, id: \.self) { Text($0) }
                } else {
                    Text("계정 관리 → 로컬 기록 · 별도 읽기 동의에서 기록 폴더를 연결하면 집계를 시작합니다.")
                }
                Text("모델·입력·출력·캐시 단가가 확인되는 요청만 금액을 계산합니다. 추론 토큰은 출력에 포함되므로 중복 과금하지 않습니다. 미산정 요청이 있으면 표시 금액은 계산 가능한 요청의 소계입니다.")
                Button("로컬 기록 연결 설정") {
                    showingBasis = false
                    openConnections()
                }
            }.font(.subheadline).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }.frame(width: 390, height: 340)
    }
}
