import Foundation

public enum ProviderID: String, Codable, CaseIterable, Sendable, Identifiable {
    case codex, claude, antigravity, cursor, copilot, windsurf, perplexity, grok, kiro
    public var id: String { rawValue }
    public var title: String { switch self { case .codex: "Codex"; case .claude: "Claude"; case .antigravity: "Antigravity"; case .cursor: "Cursor"; case .copilot: "GitHub Copilot"; case .windsurf: "Windsurf"; case .perplexity: "Perplexity"; case .grok: "Grok"; case .kiro: "Kiro" } }
    public var symbolName: String {
        switch self {
        case .codex: "terminal"
        case .claude: "asterisk"
        case .antigravity: "sparkles"
        case .cursor: "cursorarrow"
        case .copilot: "chevron.left.forwardslash.chevron.right"
        case .windsurf: "wind"
        case .perplexity: "magnifyingglass"
        case .grok: "bolt"
        case .kiro: "hexagon"
        }
    }
    public var accentRGB: (red: Double, green: Double, blue: Double) {
        switch self {
        case .codex: (0.10, 0.55, 0.47)
        case .claude: (0.76, 0.39, 0.25)
        case .antigravity: (0.22, 0.48, 0.86)
        case .cursor: (0.48, 0.39, 0.78)
        case .copilot: (0.35, 0.43, 0.78)
        case .windsurf: (0.10, 0.53, 0.64)
        case .perplexity: (0.18, 0.51, 0.55)
        case .grok: (0.67, 0.34, 0.52)
        case .kiro: (0.57, 0.36, 0.78)
        }
    }
    public var isCLI: Bool { [.codex, .antigravity, .copilot, .kiro].contains(self) }
    public var unofficial: Bool { ![.codex, .antigravity, .kiro].contains(self) }
    /// Antigravity's terms forbid using its sign-in tokens outside the official client,
    /// but allow running that client headless.
    public var supportsDirectLogin: Bool { self != .antigravity }
    public var dashboard: URL {
        let address = switch self { case .codex: "https://chatgpt.com/codex/cloud/settings/analytics#usage"; case .claude: "https://claude.ai/settings/usage"; case .antigravity: "https://antigravity.google/"; case .cursor: "https://cursor.com/dashboard"; case .copilot: "https://github.com/settings/copilot"; case .windsurf: "https://windsurf.com/profile"; case .perplexity: "https://www.perplexity.ai/account/usage"; case .grok: "https://grok.com/"; case .kiro: "https://app.kiro.dev/account/usage" }
        return URL(string: address)!
    }
}
public enum UsageSource: String, Codable, Sendable { case publicCLI, unofficialWeb, localLog, officialAPI }
public enum MetricUnit: Codable, Sendable, Equatable {
    case percent, credits, requests, reportedUnits, currency(code: String), providerUnits(name: String)
    public var label: String { switch self { case .percent: "%"; case .credits: String(localized: "크레딧"); case .requests: String(localized: "요청"); case .reportedUnits: String(localized: "보고된 추가 사용 단위"); case .currency(let code): code; case .providerUnits(let name): name } }
}
public enum ResetPrecision: String, Codable, Sendable {
    case exact, dateOnly, approximate, unknown
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
/// A Gregorian civil date, not an instant in the machine's time zone.
public struct ResetCalendarDate: Codable, Sendable, Equatable {
    public let year: Int
    public let month: Int
    public let day: Int
    public var rawValue: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public init?(_ value: String) {
        guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard parts[0] > 0,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              calendar.component(.year, from: date) == parts[0],
              calendar.component(.month, from: date) == parts[1],
              calendar.component(.day, from: date) == parts[2] else { return nil }
        year = parts[0]; month = parts[1]; day = parts[2]
    }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = Self(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid reset calendar date")
        }
        self = value
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
    public func endBoundary(calendar: Calendar = .current) -> Date? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let start = gregorian.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        return gregorian.date(byAdding: .day, value: 1, to: start)
    }
}
public struct QuotaWindow: Codable, Sendable, Identifiable {
    public var id: String; public var title: String; public var used: Decimal?; public var limit: Decimal?; public var remaining: Decimal?; public var unit: MetricUnit; public var usedPercent: Double?; public var unlimited: Bool; public var resetsAt: Date?; public var resetPrecision: ResetPrecision?; public var resetDate: ResetCalendarDate?; public var resetDescription: String?
    public init(id: String, title: String, used: Decimal? = nil, limit: Decimal? = nil, remaining: Decimal? = nil, unit: MetricUnit = .percent, usedPercent: Double? = nil, unlimited: Bool = false, resetsAt: Date? = nil, resetPrecision: ResetPrecision? = nil, resetDate: ResetCalendarDate? = nil, resetDescription: String? = nil) {
        self.id = id; self.title = title; self.used = used; self.limit = limit; self.remaining = remaining; self.unit = unit; self.usedPercent = usedPercent; self.unlimited = unlimited; self.resetsAt = resetsAt; self.resetPrecision = resetPrecision; self.resetDate = resetDate; self.resetDescription = resetDescription
        if self.usedPercent == nil, let used, let limit, limit > 0 { self.usedPercent = NSDecimalNumber(decimal: used / limit * 100).doubleValue }
    }
    public var remainingPercent: Double? { usedPercent.map { 100 - $0 } }
    /// Only known exact instants or the end of a reported civil day can expire an observation.
    /// Approximate/unknown values (including legacy date-only timestamps) age normally instead.
    public func resetBoundary(calendar: Calendar = .current) -> Date? {
        switch resetPrecision {
        case .exact: return resetsAt
        case .dateOnly: return resetDate?.endBoundary(calendar: calendar)
        default: return nil
        }
    }
    public func hasResetElapsed(at now: Date, calendar: Calendar = .current) -> Bool {
        resetBoundary(calendar: calendar).map { $0 <= now } ?? false
    }
}
public struct BalanceMetric: Codable, Sendable, Identifiable {
    public var id: String; public var title: String; public var amount: Decimal; public var unit: MetricUnit; public var expiresAt: Date?
    public init(id: String, title: String, amount: Decimal, unit: MetricUnit, expiresAt: Date? = nil) { self.id = id; self.title = title; self.amount = amount; self.unit = unit; self.expiresAt = expiresAt }
}
public struct TokenCounters: Codable, Sendable, Equatable {
    public var input: Int64?; public var output: Int64?; public var cacheRead: Int64?; public var cacheWrite: Int64?; public var reasoning: Int64?; public var total: Int64?
    public init(input: Int64? = nil, output: Int64? = nil, cacheRead: Int64? = nil, cacheWrite: Int64? = nil, reasoning: Int64? = nil, total: Int64? = nil) { self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.reasoning = reasoning; self.total = total }
}
public struct TokenSummary: Codable, Sendable {
    public var scope: String; public var counters: TokenCounters; public var observedAt: Date; public var periodStart: Date?; public var periodEnd: Date?; public var isPartial: Bool; public var note: String?
    public init(scope: String, counters: TokenCounters, observedAt: Date, periodStart: Date? = nil, periodEnd: Date? = nil, isPartial: Bool = false, note: String? = nil) { self.scope = scope; self.counters = counters; self.observedAt = observedAt; self.periodStart = periodStart; self.periodEnd = periodEnd; self.isPartial = isPartial; self.note = note }
}
public struct UsageSnapshot: Codable, Sendable {
    public var provider: ProviderID; public var plan: String?; public var windows: [QuotaWindow]; public var balances: [BalanceMetric]; public var source: UsageSource; public var fetchedAt: Date
    public var resetCredits: ResetCredits?
    public init(provider: ProviderID, plan: String? = nil, windows: [QuotaWindow] = [], balances: [BalanceMetric] = [], source: UsageSource, fetchedAt: Date, resetCredits: ResetCredits? = nil) {
        self.provider = provider; self.plan = plan; self.windows = windows; self.balances = balances; self.source = source; self.fetchedAt = fetchedAt
        self.resetCredits = resetCredits
        if provider == .codex {
            for index in self.windows.indices {
                self.windows[index].title = Self.normalizedCodexTitle(self.windows[index].title)
            }
        }
    }
    private enum CodingKeys: String, CodingKey { case provider, plan, windows, balances, source, fetchedAt, resetCredits }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(provider: container.decode(ProviderID.self, forKey: .provider),
                      plan: container.decodeIfPresent(String.self, forKey: .plan),
                      windows: container.decode([QuotaWindow].self, forKey: .windows),
                      balances: container.decode([BalanceMetric].self, forKey: .balances),
                      source: container.decode(UsageSource.self, forKey: .source),
                      fetchedAt: container.decode(Date.self, forKey: .fetchedAt),
                      resetCredits: container.decodeIfPresent(ResetCredits.self, forKey: .resetCredits))
    }
    private static let legacyCodexTitle = try! NSRegularExpression(pattern: #"^(?:(.+?\s*·\s*))?(?:기본|추가\s*기간)\s*한도(?:\s*[·-]\s*([0-9]+)\s*초)?$"#)
    private static func normalizedCodexTitle(_ title: String) -> String {
        let range = NSRange(title.startIndex..., in: title)
        guard let match = legacyCodexTitle.firstMatch(in: title, range: range) else { return title }
        let prefix = Range(match.range(at: 1), in: title).map { String(title[$0]) } ?? ""
        let seconds = Range(match.range(at: 2), in: title).flatMap { Int64(title[$0]) }
        return prefix + UsageFormat.limitTitle(seconds: seconds)
    }
    public func isStale(at date: Date, calendar: Calendar = .current) -> Bool {
        date.timeIntervalSince(fetchedAt) >= 900
            || windows.contains { $0.hasResetElapsed(at: date, calendar: calendar) }
            || resetCredits?.credits?.contains { $0.expiresAt.map { $0 <= date } ?? false } == true
    }
    public var mostLimited: QuotaWindow? { windows.filter { $0.usedPercent != nil && !$0.unlimited }.max { $0.usedPercent! < $1.usedPercent! } }
}
public enum ConnectionStatus: String, Codable, Sendable { case disconnected, loading, ready, needsAuthentication, unavailable, failed }
public struct ProviderState: Codable, Sendable, Identifiable {
    public var provider: ProviderID; public var status: ConnectionStatus; public var lastSuccess: UsageSnapshot?; public var lastAttemptAt: Date?; public var message: String?; public var retryAfter: Date?; public var localTokens: [TokenSummary]; public var localMessage: String?
    public var connectionID: String
    public var accountName: String
    public var id: String { connectionID }
    public var displayTitle: String { provider.title + " · " + accountName }
    public var deepLink: URL {
        var components = URLComponents()
        components.scheme = "ailimit"
        components.host = "account"
        let safeCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        components.percentEncodedPath = "/" + connectionID.addingPercentEncoding(withAllowedCharacters: safeCharacters)!
        return components.url!
    }
    public init(provider: ProviderID, status: ConnectionStatus = .disconnected, lastSuccess: UsageSnapshot? = nil, lastAttemptAt: Date? = nil, message: String? = nil, retryAfter: Date? = nil, localTokens: [TokenSummary] = [], localMessage: String? = nil, connectionID: String? = nil, accountName: String = String(localized: "기본 계정")) {
        self.provider = provider; self.status = status; self.lastSuccess = lastSuccess; self.lastAttemptAt = lastAttemptAt; self.message = message; self.retryAfter = retryAfter; self.localTokens = localTokens; self.localMessage = localMessage
        self.connectionID = connectionID ?? provider.rawValue; self.accountName = accountName
    }
    private enum CodingKeys: String, CodingKey {
        case provider, status, lastSuccess, lastAttemptAt, message, retryAfter, localTokens, localMessage, connectionID, accountName
    }
    public init(from decoder: any Decoder) throws {
        try self.init(from: decoder, allowsLegacyIdentity: true)
    }
    fileprivate init(from decoder: any Decoder, allowsLegacyIdentity: Bool) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(ProviderID.self, forKey: .provider)
        status = try container.decode(ConnectionStatus.self, forKey: .status)
        lastSuccess = try container.decodeIfPresent(UsageSnapshot.self, forKey: .lastSuccess)
        lastAttemptAt = try container.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        retryAfter = try container.decodeIfPresent(Date.self, forKey: .retryAfter)
        localTokens = try container.decodeIfPresent([TokenSummary].self, forKey: .localTokens) ?? []
        localMessage = try container.decodeIfPresent(String.self, forKey: .localMessage)
        if allowsLegacyIdentity && !container.contains(.connectionID) {
            connectionID = provider.rawValue
        } else {
            connectionID = try container.decode(String.self, forKey: .connectionID)
        }
        if allowsLegacyIdentity && !container.contains(.accountName) {
            accountName = "기본 계정"
        } else {
            accountName = try container.decode(String.self, forKey: .accountName)
        }
        try validate()
    }
    fileprivate func validate() throws {
        guard !connectionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              connectionID.rangeOfCharacter(from: .controlCharacters) == nil,
              !accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              lastSuccess == nil || lastSuccess?.provider == provider else {
            throw CocoaError(.coderReadCorrupt)
        }
    }
}
public struct SharedSnapshot: Codable, Sendable {
    public var schemaVersion: Int = 2
    public var updatedAt: Date
    public var providers: [ProviderState]
    public var displayOrder: [String]
    public var usageOverview: UsageOverview?
    public private(set) var skippedProviderCount = 0
    public init(updatedAt: Date, providers: [ProviderState], displayOrder: [String]? = nil, usageOverview: UsageOverview? = nil) {
        self.updatedAt = updatedAt; self.providers = providers; self.displayOrder = displayOrder ?? providers.map(\.id)
        self.usageOverview = usageOverview
    }
    private enum CodingKeys: String, CodingKey { case schemaVersion, updatedAt, providers, displayOrder, usageOverview }
    private enum ProviderIdentityKey: String, CodingKey { case connectionID, provider }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == 1 || version == 2 else { throw CocoaError(.coderReadCorrupt) }
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        var states = try container.nestedUnkeyedContainer(forKey: .providers)
        var ids = Set<String>()
        var duplicates = Set<String>()
        providers = []
        while !states.isAtEnd {
            // Advance before decoding so a malformed row cannot stall iteration.
            let row = try states.superDecoder()
            let state = try? ProviderState(from: row, allowsLegacyIdentity: version == 1)
            let id = state?.id ?? Self.providerIdentity(from: row, allowsLegacyIdentity: version == 1)
            if let id, !ids.insert(id).inserted { duplicates.insert(id) }
            if let state { providers.append(state) }
        }
        if !duplicates.isEmpty { providers.removeAll { duplicates.contains($0.id) } }
        skippedProviderCount = states.currentIndex - providers.count
        displayOrder = (try? container.decode([String].self, forKey: .displayOrder)) ?? []
        usageOverview = try? container.decodeIfPresent(UsageOverview.self, forKey: .usageOverview)
        displayOrder = orderedProviders().map(\.id)
    }
    private static func providerIdentity(from decoder: any Decoder, allowsLegacyIdentity: Bool) -> String? {
        // A corrupt row can still make an otherwise valid identity ambiguous.
        guard let row = try? decoder.container(keyedBy: ProviderIdentityKey.self) else { return nil }
        if allowsLegacyIdentity && !row.contains(.connectionID) {
            return (try? row.decode(ProviderID.self, forKey: .provider))?.rawValue
        }
        return try? row.decode(String.self, forKey: .connectionID)
    }
    public func encode(to encoder: any Encoder) throws {
        try validate()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(providers, forKey: .providers)
        try container.encode(displayOrder, forKey: .displayOrder)
        try container.encodeIfPresent(usageOverview, forKey: .usageOverview)
    }
    private func validate() throws {
        guard schemaVersion == 2 else { throw CocoaError(.coderReadCorrupt) }
        var ids = Set<String>()
        for state in providers {
            try state.validate()
            guard ids.insert(state.id).inserted else { throw CocoaError(.coderReadCorrupt) }
        }
    }
    public func orderedProviders(selection: [String] = []) -> [ProviderState] {
        var byID: [String: ProviderState] = [:]
        for state in providers where byID[state.id] == nil { byID[state.id] = state }
        var result: [ProviderState] = []
        for id in selection.isEmpty ? displayOrder : selection {
            if let state = byID.removeValue(forKey: id) { result.append(state) }
        }
        if selection.isEmpty {
            for state in providers {
                if let remaining = byID.removeValue(forKey: state.id) { result.append(remaining) }
            }
        }
        return result
    }
    public static func decode(_ data: Data) throws -> SharedSnapshot {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
    public func encoded() throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
public enum SnapshotReader {
    public static func groupURL() -> URL? { guard let group = Bundle.main.object(forInfoDictionaryKey: "AILimitAppGroup") as? String, !group.hasPrefix("."), !group.contains("$(") else { return nil }; return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("snapshot-v1.json") }
    public static func read(_ url: URL? = groupURL()) -> SharedSnapshot? { guard let url, let data = try? Data(contentsOf: url) else { return nil }; return try? SharedSnapshot.decode(data) }
}
public enum QuotaLevel: Sendable, Equatable {
    case normal, low, exhausted, exceeded, unknown, unlimited
    public func accentRGB(dark: Bool) -> (red: Double, green: Double, blue: Double) {
        let rgb: (Double, Double, Double)
        switch self {
        case .low: rgb = dark ? (255, 183, 77) : (148, 84, 0)
        case .exhausted, .exceeded: rgb = dark ? (255, 138, 128) : (179, 38, 30)
        default: rgb = dark ? (91, 213, 203) : (0, 111, 123)
        }
        return (rgb.0 / 255, rgb.1 / 255, rgb.2 / 255)
    }
}

/// What the menu bar shows without opening the menu.
public struct MenuBarReading: Sendable, Equatable {
    /// Nil shows the icon only.
    public let title: String?
    public let summary: String
    public let isUrgent: Bool
}

public enum UsageFormat {
    /// Grey level for supporting text. The system secondary color stays near 3:1 on light cards.
    public static func supportingTextWhite(dark: Bool) -> Double { dark ? 0.72 : 0.34 }
    public static func connectionStatusPresentation(_ status: ConnectionStatus) -> (label: String, symbol: String) {
        switch status {
        case .disconnected: return (String(localized: "구독 한도 미연결"), "link.badge.plus")
        case .loading: return (String(localized: "갱신 중"), "arrow.triangle.2.circlepath")
        case .ready: return (String(localized: "연결됨"), "checkmark.circle")
        case .needsAuthentication: return (String(localized: "재로그인 필요"), "exclamationmark.circle.fill")
        case .unavailable: return (String(localized: "조회 불가"), "exclamationmark.circle.fill")
        case .failed: return (String(localized: "조회 실패"), "exclamationmark.circle.fill")
        }
    }
    public static func limitTitle(seconds: Int64?) -> String {
        guard let seconds, seconds > 0 else { return String(localized: "한도 · 기간 미제공") }
        if seconds == 604_800 { return String(localized: "주간 한도") }
        if seconds == 86_400 { return String(localized: "일간 한도") }
        if seconds % 3_600 == 0 { return String(localized: "\(String(seconds / 3_600))시간 한도") }
        if seconds % 60 == 0 { return String(localized: "\(String(seconds / 60))분 한도") }
        return String(localized: "사용 한도")
    }
    public static func remainingPercent(_ window: QuotaWindow) -> Double? {
        guard !window.unlimited, let remaining = window.remainingPercent, remaining.isFinite else { return nil }
        return min(100, max(0, remaining))
    }
    public static func level(_ window: QuotaWindow) -> QuotaLevel {
        if window.unlimited { return .unlimited }
        guard let used = window.usedPercent, used.isFinite else { return .unknown }
        if used > 100 { return .exceeded }
        if used == 100 { return .exhausted }
        return used >= 90 ? .low : .normal
    }
    public static func quotaWarning(_ window: QuotaWindow) -> String? {
        switch level(window) {
        case .low: return String(localized: "한도 임박")
        case .exhausted: return String(localized: "한도 소진")
        case .exceeded: return String(localized: "한도 초과")
        default: return nil
        }
    }
    public static func shortWarning(_ window: QuotaWindow) -> (label: String, symbol: String)? {
        switch level(window) {
        case .low: return (String(localized: "임박"), "exclamationmark.triangle.fill")
        case .exhausted: return (String(localized: "소진"), "nosign")
        case .exceeded: return (String(localized: "초과"), "exclamationmark.octagon.fill")
        default: return nil
        }
    }
    /// The limit that stops this account first. A limit whose reset has passed no longer counts.
    public static func limitingWindow(_ usage: UsageSnapshot, at now: Date) -> QuotaWindow? {
        usage.windows.filter { remainingPercent($0) != nil && !$0.hasResetElapsed(at: now) }
            .max { $0.usedPercent! < $1.usedPercent! }
    }
    public static func limitingWindow(_ state: ProviderState, at now: Date) -> QuotaWindow? {
        state.lastSuccess.flatMap { limitingWindow($0, at: now) }
    }
    /// Used up, then running low, then the rest. Ordering by level instead of percentage or
    /// connection status keeps cards in place while numbers move and accounts refresh.
    public static func byUrgency(_ states: [ProviderState], at now: Date) -> [ProviderState] {
        var usedUp: [ProviderState] = [], low: [ProviderState] = [], rest: [ProviderState] = []
        for state in states {
            switch limitingWindow(state, at: now).map(level) {
            case .exhausted, .exceeded: usedUp.append(state)
            case .low: low.append(state)
            default: rest.append(state)
            }
        }
        return usedUp + low + rest
    }
    /// The pinned account, or without one the account with the least left.
    public static func menuBarReading(_ states: [ProviderState], pinnedID: String?, at now: Date) -> MenuBarReading {
        // Age only: one limit that has reset must not hide another that still applies.
        func isCurrent(_ state: ProviderState) -> Bool { state.lastSuccess.map { now.timeIntervalSince($0.fetchedAt) < 900 } ?? false }
        guard let pinnedID else {
            let lowest = states.lazy.filter(isCurrent).compactMap { state in limitingWindow(state, at: now).map { (state, $0) } }
                .max { $0.1.usedPercent! < $1.1.usedPercent! }
            guard let (state, window) = lowest else { return MenuBarReading(title: nil, summary: "", isUrgent: false) }
            return menuBarReading(state, window: window)
        }
        guard let state = states.first(where: { $0.connectionID == pinnedID }) else { return MenuBarReading(title: "—", summary: "", isUrgent: false) }
        if isCurrent(state) {
            if let window = limitingWindow(state, at: now) { return menuBarReading(state, window: window) }
            if let window = state.lastSuccess?.windows.first(where: \.unlimited) {
                return MenuBarReading(title: compactQuota(window), summary: state.displayTitle + " · " + window.title + " " + compactQuota(window), isUrgent: false)
            }
        }
        // Balances are not shown: some report what was spent, which reads as what is left.
        let reason = observationIssue(state, at: now) ?? (state.lastSuccess == nil ? connectionStatusPresentation(state.status).label : String(localized: "남은 비율 알 수 없음"))
        return MenuBarReading(title: "—", summary: state.displayTitle + " · " + reason, isUrgent: false)
    }
    private static func menuBarReading(_ state: ProviderState, window: QuotaWindow) -> MenuBarReading {
        let remaining = remainingPercent(window) ?? 0
        // Rounded down so the menu bar never promises more than is left, but 0% only when used up.
        let title = remaining > 0 && remaining < 1 ? "<1%" : "\(Int(remaining))%"
        return MenuBarReading(title: title,
                              summary: state.displayTitle + " · " + window.title + " " + compactQuota(window) + (quotaWarning(window).map { " · " + $0 } ?? ""),
                              isUrgent: quotaWarning(window) != nil)
    }
    /// The number inside `compactQuota`, for emphasis.
    public static func remainingText(_ window: QuotaWindow) -> String? {
        remainingPercent(window).map { $0.formatted(.number.precision(.fractionLength(0...1))) + "%" }
    }
    public static func compactQuota(_ window: QuotaWindow) -> String {
        if window.unlimited { return String(localized: "무제한") }
        if let remaining = remainingPercent(window) { return String(localized: "\(remaining.formatted(.number.precision(.fractionLength(0...1))))% 남음") }
        if let remaining = window.remaining { return String(localized: "잔여 \(amount(remaining, unit: window.unit))") }
        return String(localized: "남은 비율 알 수 없음")
    }
    public static func summaryWindows(_ usage: UsageSnapshot, maximum: Int, at now: Date) -> [QuotaWindow] {
        guard maximum > 0 else { return [] }
        var result = Array(usage.windows.prefix(maximum))
        if let limiting = limitingWindow(usage, at: now) ?? usage.mostLimited, !result.contains(where: { $0.id == limiting.id }), !result.isEmpty {
            result[result.count - 1] = limiting
        }
        return result
    }
    /// `observationIssue` without the reasons a visible connection status already gives.
    public static func agingIssue(_ state: ProviderState, at now: Date) -> String? {
        switch state.status {
        case .ready, .loading: observationIssue(state, at: now)
        default: state.lastSuccess.flatMap { elapsedIssue($0, at: now, calendar: .current) }
        }
    }
    private static func elapsedIssue(_ usage: UsageSnapshot, at now: Date, calendar: Calendar) -> String? {
        if usage.windows.contains(where: { $0.hasResetElapsed(at: now, calendar: calendar) }) { return String(localized: "리셋 지남 · 갱신 필요") }
        if usage.resetCredits?.credits?.contains(where: { $0.expiresAt.map { $0 <= now } ?? false }) == true {
            return String(localized: "리셋권 사용기한 지남 · 갱신 필요")
        }
        return nil
    }
    /// Time only for today, otherwise a short date that still fits a card.
    public static func checkedTime(_ date: Date, at now: Date) -> String {
        let time = Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
        return String(localized: "\(time) 확인")
    }
    public static func observationIssue(_ state: ProviderState, at now: Date, calendar: Calendar = .current) -> String? {
        guard let usage = state.lastSuccess else { return nil }
        if let elapsed = elapsedIssue(usage, at: now, calendar: calendar) { return elapsed }
        switch state.status {
        case .needsAuthentication: return String(localized: "재로그인 필요 · 마지막 확인 값")
        case .failed, .unavailable: return String(localized: "조회 실패 · 마지막 확인 값")
        case .disconnected: return String(localized: "구독 한도 미연결 · 마지막 확인 값")
        default: return usage.isStale(at: now, calendar: calendar) ? String(localized: "이전 값 · 갱신 필요") : nil
        }
    }
    public static func resetSummary(_ window: QuotaWindow, at now: Date, calendar: Calendar = .current) -> String {
        if window.hasResetElapsed(at: now, calendar: calendar) { return String(localized: "리셋 지남 · 갱신 필요") }
        if window.resetPrecision == .dateOnly {
            guard let date = window.resetDate else { return String(localized: "리셋 날짜 확인 필요 · 시각 알 수 없음") }
            return String(localized: "\(date.rawValue) 리셋 · 시각 알 수 없음")
        }
        guard let reset = window.resetsAt else { return String(localized: "리셋 시각 알 수 없음") }
        guard window.resetPrecision == .exact else {
            let date = reset.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
            return window.resetPrecision == .approximate ? String(localized: "약 \(date) 리셋 · 시각 알 수 없음") : String(localized: "\(date) 리셋 · 시각 알 수 없음")
        }
        let seconds = reset.timeIntervalSince(now)
        if seconds < 60 { return String(localized: "1분 이내 리셋") }
        let minutes = ceil(seconds / 60)
        let hours = floor(minutes / 60)
        let days = floor(hours / 24)
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0))) }
        if days > 0 {
            let remainder = hours.truncatingRemainder(dividingBy: 24)
            return remainder > 0 ? String(localized: "\(number(days))일 \(number(remainder))시간 후 리셋") : String(localized: "\(number(days))일 후 리셋")
        }
        if hours > 0 {
            let remainder = minutes.truncatingRemainder(dividingBy: 60)
            return remainder > 0 ? String(localized: "\(number(hours))시간 \(number(remainder))분 후 리셋") : String(localized: "\(number(hours))시간 후 리셋")
        }
        return String(localized: "\(number(minutes))분 후 리셋")
    }

    public static func resetTime(_ window: QuotaWindow, at now: Date) -> String? {
        guard let reset = window.resetsAt, window.resetPrecision == .exact else { return nil }
        let time = reset.formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: .current, calendar: .current
        ))
        if Calendar.current.isDate(reset, inSameDayAs: now) { return time }
        return reset.formatted(.dateTime.month(.twoDigits).day(.twoDigits)) + " " + time
    }

    public static func resetDisplay(_ window: QuotaWindow, at now: Date) -> String {
        let summary = resetSummary(window, at: now)
        guard let time = resetTime(window, at: now) else { return summary }
        return summary + " (" + time + ")"
    }

    public static func resetLabel(_ window: QuotaWindow, at now: Date, calendar: Calendar = .current) -> String {
        if window.resetPrecision == .dateOnly {
            guard let date = window.resetDate else { return String(localized: "리셋 날짜 확인 필요 · 시각 알 수 없음") }
            return window.hasResetElapsed(at: now, calendar: calendar) ? String(localized: "리셋 지남 · \(date.rawValue)") : String(localized: "\(date.rawValue) 리셋 · 시각 알 수 없음")
        }
        guard let reset = window.resetsAt else { return String(localized: "리셋 시각 알 수 없음") }
        let formatted = reset.formatted(date: .abbreviated, time: window.resetPrecision == .exact ? .shortened : .omitted)
        let date = window.resetPrecision == .approximate ? String(localized: "약 \(formatted)") : formatted
        return window.hasResetElapsed(at: now, calendar: calendar) ? String(localized: "리셋 지남 · \(date)") : String(localized: "\(date) 리셋")
    }
    public static func menuTitle(_ state: ProviderState, at now: Date) -> String {
        guard let usage = state.lastSuccess else { return state.displayTitle + " · " + String(localized: "한도 미제공") }
        let prefix = state.displayTitle + (observationIssue(state, at: now) == nil ? " · " : " · " + String(localized: "이전 관찰") + " · ")
        guard let window = usage.mostLimited ?? usage.windows.first(where: { !$0.unlimited }) ?? usage.windows.first else { return prefix + String(localized: "한도 미제공") }
        return prefix + window.title + " " + compactQuota(window) + (quotaWarning(window).map { " · " + $0 } ?? "")
    }
    public static func localTokens(_ state: ProviderState, at now: Date) -> String {
        guard let summary = state.localTokens.first(where: { $0.scope == "localSession" || $0.scope == "ompSession" }) ?? state.localTokens.first else {
            if state.localMessage != nil { return String(localized: "토큰 기록 · 확인 필요") }
            return state.provider == .codex || state.provider == .claude ? String(localized: "토큰 · 로컬 기록 연결 필요") : String(localized: "토큰 수 알 수 없음")
        }
        let scope: String
        if summary.scope == "localSession" || summary.scope == "ompSession" { scope = String(localized: "최근 세션") }
        else if let start = summary.periodStart, Calendar.current.isDate(start, inSameDayAs: now) { scope = String(localized: "오늘") }
        else if let start = summary.periodStart, let end = summary.periodEnd, Calendar.current.dateComponents([.day], from: start, to: end).day == 7 { scope = String(localized: "최근 7일") }
        else { scope = String(localized: "로컬 기록") }
        let counters = summary.counters
        let value: String
        if let total = counters.total { value = String(localized: "\(total.formatted()) 토큰") }
        else {
            var parts: [String] = []
            if let input = counters.input { parts.append(String(localized: "입력 \(input.formatted())")) }
            if let output = counters.output { parts.append(String(localized: "출력 \(output.formatted())")) }
            value = parts.isEmpty ? String(localized: "토큰 수 알 수 없음") : parts.joined(separator: " · ")
        }
        let source = summary.scope == "ompSession" || summary.scope == "ompHistory" ? String(localized: "이 Mac OMP") : String(localized: "이 Mac")
        return String(localized: "\(source) \(scope) · \(value)")
            + (summary.isPartial ? " · " + String(localized: "일부 기록") : "")
            + (now.timeIntervalSince(summary.observedAt) >= 900 ? " · " + String(localized: "오래됨") : "")
            + (state.localMessage != nil ? " · " + String(localized: "확인 필요") : "")
    }
    public static func amount(_ amount: Decimal, unit: MetricUnit) -> String {
        if case .currency(let code) = unit { return amount.formatted(.currency(code: code).locale(Locale(identifier: "en_US"))) }
        return "\(NSDecimalNumber(decimal: amount).stringValue) \(unit.label)"
    }
    public static func quota(_ window: QuotaWindow) -> String {
        [compactQuota(window), quotaDetail(window)].compactMap { $0 }.joined(separator: " · ")
    }
    /// Everything known about the limit besides what is left.
    public static func quotaDetail(_ window: QuotaWindow) -> String? {
        guard !window.unlimited else { return nil }
        var parts: [String] = []
        if let used = window.usedPercent, used.isFinite {
            parts.append(String(localized: "\(used.formatted(.number.precision(.fractionLength(0...1))))% 사용"))
            if used > 100 { parts.append(String(localized: "\((used - 100).formatted(.number.precision(.fractionLength(0...1))))%p 초과")) }
        }
        if let used = window.used { parts.append(String(localized: "사용 \(amount(used, unit: window.unit))")) }
        if let limit = window.limit { parts.append(String(localized: "한도 \(amount(limit, unit: window.unit))")) }
        if let remaining = window.remaining, remainingPercent(window) != nil { parts.append(String(localized: "잔여 \(amount(remaining, unit: window.unit))")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
