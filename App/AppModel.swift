import SwiftUI
import AppKit
import WidgetKit
import AILimitCore
import AILimitShared

enum EditorSection: Equatable {
    case login
    case local(LocalTokenSource)
}

/// The outcome of an action, shown next to the control that started it.
struct SectionNotice: Equatable {
    enum Section { case login, manual, local }
    enum Kind { case success, failure, info }
    let section: Section
    let kind: Kind
    let text: String
}

enum Destination: Equatable {
    case provider(ProviderID)
    case account(String)
    case newAccount(ProviderID)
}

struct EditorReveal: Identifiable, Equatable {
    let id = UUID()
    let connectionID: String
    let section: EditorSection
}

@MainActor
final class AppModel: ObservableObject {
    @Published var settings = ConnectionSettings()
    @Published var snapshot = SharedSnapshot(updatedAt: Date(), providers: [])
    @Published private(set) var menuDate = Date()
    @Published var showOverview = true {
        didSet { if showOverview && !oldValue { cancelOAuth() } }
    }
    @Published var selected: ProviderID = .codex {
        didSet {
            showOverview = false
            if selected != oldValue { cancelOAuth(); selectDefaultAccount(); message = nil; organizations = [] }
        }
    }
    @Published private(set) var selectedConnectionID: String?
    @Published var accountName = AppModel.defaultAccountName(1)
    @Published private(set) var draft = Connection(provider: .codex, accountName: AppModel.defaultAccountName(1))
    /// Only the latest outcome is shown, here or in `sectionNotice`.
    @Published var message: String? { didSet { sectionNotice = nil } }
    @Published private(set) var sectionNotice: SectionNotice?
    /// Waits for the user to decide about an account name they typed but did not save.
    @Published var pendingDestination: Destination?
    @Published private(set) var publicationResult: SnapshotPublicationResult?
    @Published var editorReveal: EditorReveal?
    @Published var showingLocalSetup = false
    @Published var showingWidgetHelp = false
    @Published var showingAppSettings = false
    @Published private(set) var loginItemStatus = LoginItemStatus.off
    @Published private(set) var alertsBlocked = false
    @Published private(set) var updatingAlerts = false
    @Published private(set) var appSettingsMessage: String?
    enum UpdateStatus: Equatable { case idle, checking, unpublished, current, available(UpdateChecker.Release), failed }
    @Published private(set) var updateStatus = UpdateStatus.idle
    @Published private(set) var isOnline = true
    @Published private(set) var usageHistory = UsageHistory()
    /// A snapshot copy may still show a deleted account or revoked local records.
    @Published private(set) var snapshotCleanupPending = false
    @Published private(set) var localDraftID: String?
    @Published var settingsCorrupt = false
    @Published var busy = false
    @Published var organizations: [ClaudeOrganization] = []
    @Published private(set) var oauthProgress: String?
    @Published private(set) var oauthUserCode: String?
    @Published private(set) var oauthVerificationURL: URL?
    private let webLogin = PerplexityWebLogin()
    private var oauthTask: Task<Void, Never>?
    private var oauthGeneration = UUID()
    private var oauthCommitting = false
    /// Storing a verified connection. Neither cancelling a login nor quitting interrupts it.
    private var commitTask: Task<Void, any Error>?
    /// Account change already on disk whose Keychain step is still running.
    private var pendingChange: ((inout ConnectionSettings) -> Void)?
    private weak var oauthWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?
    private let settingsStore: SettingsStore
    private let secrets: RetainingSecretStore
    private let http: any HTTPTransport
    private let diagnostics = DiagnosticLog()
    private let connectivity: any ConnectivityMonitoring
    private let historyStore: UsageHistoryStore
    private var widgetReloads = WidgetReloadPolicy()
    private let loginItem: any LoginItemControlling
    private let notifier: any AlertDelivering
    private let alertStore: QuotaAlertStore
    private var alertMemory: QuotaAlertMemory?
    private var loop: Task<Void, Never>?
    @Published private(set) var terminating = false
    private weak var application: NSApplication?
    private var localRevocationTask: Task<Void, Never>?
    private let hasSharingLocation: Bool
    private var wakeObserver: NSObjectProtocol?
    lazy var coordinator = UsageCoordinator(connections: settings.connections, secrets: secrets, http: http, store: SnapshotStore(fallbackDirectory: settingsStore.url.deletingLastPathComponent()), diagnostics: diagnostics, changed: { [weak self] snapshot, result in
        Task { @MainActor in self?.receive(snapshot, result) }
    })
    init(settingsStore: SettingsStore = SettingsStore(), secrets: any SecretStore = KeychainStore(), http: any HTTPTransport = SecureHTTPTransport(),
         loginItem: any LoginItemControlling = SystemLoginItem(), notifier: any AlertDelivering = SystemNotifier(),
         connectivity: any ConnectivityMonitoring = SystemConnectivity()) {
        self.settingsStore = settingsStore; self.secrets = RetainingSecretStore(secrets); self.http = LoggingTransport(http, log: diagnostics)
        self.loginItem = loginItem; self.notifier = notifier; self.connectivity = connectivity
        let directory = settingsStore.url.deletingLastPathComponent()
        alertStore = QuotaAlertStore(directory: directory)
        historyStore = UsageHistoryStore(directory: directory)
        usageHistory = historyStore.load()
        hasSharingLocation = SnapshotReader.groupURL() != nil
        do { settings = try settingsStore.load() } catch { settingsCorrupt = true; message = String(localized: "설정 파일이 손상되었습니다. 자동으로 덮어쓰지 않습니다. 재설정을 선택하세요.") }
        let retiredLogins = settings.disableUnsupportedLogins()
        if !retiredLogins.isEmpty { Task { await removeRetiredLogins(retiredLogins) } }
        selectDefaultAccount()
        loop = Task { [weak self] in
            guard let self else { return }; snapshot = await coordinator.current()
            // Without saved, readable settings every account would look deleted.
            if !settingsCorrupt, FileManager.default.fileExists(atPath: settingsStore.url.path) {
                do { try await coordinator.cleanStaleSnapshotCopies() } catch { snapshotCleanupPending = true }
            }
            let clock = ContinuousClock()
            var lastRefresh: ContinuousClock.Instant?
            while !Task.isCancelled {
                // Ticks arrive slightly late, never early; allow for that when comparing.
                if lastRefresh.map({ $0.duration(to: clock.now) >= .seconds(refreshMinutes * 60 - 5) }) ?? true {
                    lastRefresh = clock.now
                    // Do not wait: one unanswered account must not stop the others' schedule.
                    await coordinator.startRefresh(trigger: .scheduled)
                }
                // Drive the clock outside MenuBarExtra's label to avoid repeated status-item layout.
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                menuDate = Date()
            }
        }
        connectivity.start { [weak self] online in
            guard let self, isOnline != online else { return }
            isOnline = online
            Task { await self.coordinator.setOnline(online) }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in await self?.coordinator.refresh(trigger: .activation) } }
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] notification in
            guard let window = notification.object as? NSWindow else { return }
            let closedWindowID = ObjectIdentifier(window)
            MainActor.assumeIsolated {
                guard let self, self.oauthWindow.map(ObjectIdentifier.init) == closedWindowID else { return }
                self.cancelOAuth()
            }
        }
    }
    /// The accounts are already off. Their mark is cleared only after the token is gone,
    /// so a failed removal is tried again at the next launch.
    private func removeRetiredLogins(_ accountIDs: [String]) async {
        for id in accountIDs {
            do { try await secrets.removeDetached(id) } catch { continue }
            var updated = settings
            // The user may have reconnected or deleted the account meanwhile.
            guard let index = updated.connections.firstIndex(where: { $0.id == id && $0.directAuthentication == true && !$0.enabled }) else { continue }
            updated.connections[index].directAuthentication = nil
            do { try persist(updated); settings = updated } catch { continue }
        }
    }
    /// Low Power Mode lengthens the chosen interval without changing the setting.
    static func refreshMinutes(chosen: Int, lowPower: Bool) -> Int { lowPower ? max(chosen, 10) : chosen }
    var refreshMinutes: Int { Self.refreshMinutes(chosen: settings.refreshMinutes, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) }
    var refreshStatusText: String {
        if !isOnline { return String(localized: "오프라인 · 연결되면 다시 조회") }
        return String(localized: "앱 실행 중 · \(String(refreshMinutes))분 주기 갱신") + (refreshMinutes > settings.refreshMinutes ? " · " + String(localized: "저전력") : "")
    }
    private func receive(_ snapshot: SharedSnapshot, _ result: SnapshotPublicationResult) {
        self.snapshot = snapshot
        publicationResult = result
        announceQuotaChanges()
        // Without readable settings every account would look deleted.
        if !settingsCorrupt, usageHistory.record(snapshot.providers, accountIDs: Set(settings.connections.map(\.id))) {
            try? historyStore.save(usageHistory) // A lost sample is only a gap in the chart.
        }
        if widgetReloads.shouldReload(snapshot, at: Date()) { WidgetCenter.shared.reloadTimelines(ofKind: "dev.bazzi.ai-limit.usage") }
    }
    var colorScheme: ColorScheme? { settings.theme == "dark" ? .dark : settings.theme == "light" ? .light : nil }
    var canResetSettings: Bool { settingsCorrupt && !busy && !terminating }
    var isLocalOnlyDraft: Bool { selectedConnectionID == nil && localDraftID == draft.id }
    var hasUnsavedAccountName: Bool { accountName != connection(selected).accountName }
    var sharingMessage: String? {
        switch publicationResult {
        case .shared: nil
        case .appOnly: String(localized: "앱 내부에만 저장됨 · 위젯 공유 확인 필요")
        case .failed: String(localized: "스냅샷 저장 실패 · 디스크와 권한을 확인하세요.")
        case nil: hasSharingLocation ? nil : String(localized: "위젯 공유 설정 필요")
        }
    }
    var widgetSharingStatusText: String {
        switch publicationResult {
        case .shared: String(localized: "마지막 스냅샷 공유 저장 성공")
        case .appOnly: String(localized: "앱 내부에만 저장됨 · 위젯 공유 확인 필요")
        case .failed: String(localized: "스냅샷 저장 실패 · 디스크와 권한을 확인하세요.")
        case nil: hasSharingLocation ? String(localized: "공유 경로 접근 가능 · 저장 결과 미확인") : String(localized: "위젯 공유 설정 필요 · 저장 결과 미확인")
        }
    }
    var menuReading: MenuBarReading { UsageFormat.menuBarReading(snapshot.providers, pinnedID: settings.pinnedConnectionID, at: menuDate) }
    var accounts: [Connection] { settings.connections.filter { $0.provider == selected } }
    var canChangeAccount: Bool { !terminating && (!busy || canCancelOAuth) }
    func connection(_ provider: ProviderID) -> Connection {
        if provider == selected {
            return settings.connections.first { $0.id == selectedConnectionID && $0.provider == provider } ?? draft
        }
        return settings.connections.first { $0.provider == provider } ?? Connection(provider: provider)
    }
    private static func defaultAccountName(_ number: Int) -> String {
        String(localized: "계정 \(String(number))")
    }
    private func makeDraft() -> Connection {
        let existing = accounts
        var number = existing.count + 1
        var name = Self.defaultAccountName(number)
        while existing.contains(where: { $0.accountName == name }) { number += 1; name = Self.defaultAccountName(number) }
        return Connection(provider: selected, accountName: name)
    }
    private func selectDefaultAccount() {
        draft = makeDraft()
        selectedConnectionID = accounts.first?.id
        accountName = connection(selected).accountName
    }
    /// Opens an account screen, asking first when that would drop an unsaved name.
    func navigate(to destination: Destination) {
        guard canChangeAccount else { return }
        var target = destination
        if case .provider(let provider) = destination {
            let current = selected == provider ? selectedConnectionID : nil
            if let id = current ?? settings.connections.first(where: { $0.provider == provider })?.id { target = .account(id) }
        }
        let staysOnEditor = switch target {
        case .provider(let provider): provider == selected
        case .account(let id): id == selectedConnectionID
        case .newAccount: false
        }
        if staysOnEditor { showOverview = false }
        else if hasUnsavedAccountName { pendingDestination = target }
        else { open(target) }
    }
    func resolveUnsavedName(saving: Bool, thenOpen destination: Destination) async {
        if saving {
            if canCancelOAuth { cancelOAuth(); await oauthTask?.value }
            await renameSelectedAccount()
            guard !hasUnsavedAccountName else { showOverview = false; return }
        }
        guard canChangeAccount else { return }
        open(destination)
    }
    private func open(_ destination: Destination) {
        switch destination {
        case .provider(let provider): selected = provider
        case .account(let id): selectAccount(id)
        case .newAccount(let provider): selected = provider; addAccount()
        }
    }
    func selectAccount(_ accountID: String) {
        guard canChangeAccount, let account = settings.connections.first(where: { $0.id == accountID }) else { return }
        editorReveal = nil; localDraftID = nil
        cancelOAuth(); selected = account.provider; selectedConnectionID = accountID
        accountName = account.accountName; message = nil; organizations = []
    }
    func addAccount() {
        guard canChangeAccount else { return }
        editorReveal = nil; localDraftID = nil
        cancelOAuth(); showOverview = false; draft = makeDraft()
        selectedConnectionID = nil; accountName = draft.accountName; message = nil; organizations = []
    }
    func openLocalSetup() {
        guard canChangeAccount, !settingsCorrupt else { return }
        showingWidgetHelp = false; showingAppSettings = false
        showingLocalSetup = true
    }
    @discardableResult
    func finishLocalSetup(provider: ProviderID, accountID: String?, source: LocalTokenSource) -> Bool {
        guard canChangeAccount, !settingsCorrupt, provider == .codex || provider == .claude else { return false }
        if let accountID {
            guard settings.connections.contains(where: { $0.id == accountID && $0.provider == provider }) else {
                message = String(localized: "선택한 계정이 없어졌습니다. 다시 선택하세요.")
                return false
            }
            revealEditor(accountID: accountID, section: .local(source))
        } else {
            selected = provider
            addAccount()
            localDraftID = draft.id
            editorReveal = EditorReveal(connectionID: draft.id, section: .local(source))
        }
        showingLocalSetup = false
        return true
    }
    func revealEditor(accountID: String, section: EditorSection) {
        guard canChangeAccount, settings.connections.contains(where: { $0.id == accountID }) else { return }
        if case .local = section {
            guard let account = settings.connections.first(where: { $0.id == accountID }),
                  account.provider == .codex || account.provider == .claude else { return }
        }
        if selectedConnectionID != accountID { selectAccount(accountID) }
        else { cancelOAuth(); showOverview = false }
        editorReveal = EditorReveal(connectionID: accountID, section: section)
    }
    func consumeEditorReveal(_ requestID: UUID) {
        if editorReveal?.id == requestID { editorReveal = nil }
    }
    func refreshAccount(_ accountID: String) async {
        guard !terminating, !busy, !settingsCorrupt,
              settings.connections.contains(where: { $0.id == accountID }) else { return }
        await coordinator.refresh(only: accountID)
    }
    private func validatedAccountName() throws -> String {
        let name = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw UsageError.configuration(String(localized: "계정 이름은 줄바꿈 없이 1~64자로 입력하세요."))
        }
        return name
    }
    func renameSelectedAccount() async {
        guard !settingsCorrupt, !busy else { return }
        busy = true; defer { busy = false }
        do {
            let name = try validatedAccountName()
            guard let id = selectedConnectionID, let index = settings.connections.firstIndex(where: { $0.id == id }) else {
                // Nothing is saved until the account connects, so the name still counts as unsaved.
                accountName = name; message = nil; return
            }
            var updated = settings; updated.connections[index].accountName = name
            try settingsStore.save(updated); settings = updated; accountName = name
            await coordinator.rename(id, accountName: name)
            message = String(localized: "계정 이름을 저장했습니다. 사용량과 로그인은 유지됩니다.")
        } catch { message = (error as? UsageError)?.localizedDescription ?? String(localized: "계정 이름 저장 실패") }
    }
    func persistPreferences() { applyAppearance(); guard !settingsCorrupt else { return }; do { try persist(settings) } catch { message = String(localized: "설정을 저장하지 못했습니다.") } }
    /// Preferences can change during a Keychain prompt; the file must keep the account change.
    private func persist(_ value: ConnectionSettings) throws {
        var value = value
        pendingChange?(&value)
        try settingsStore.save(value)
    }
    func attachApplication(_ application: NSApplication) {
        self.application = application
        applyAppearance()
        notifier.activate()
    }
    /// Reads system state only; never prompts.
    func refreshAppSettingsStatus() async {
        loginItemStatus = loginItem.status
        guard settings.alertWarnings || settings.alertRecoveries || alertsBlocked else { return }
        alertsBlocked = !(await notifier.isAuthorized())
    }
    func setLaunchAtLogin(_ enabled: Bool) {
        guard !terminating else { return }
        appSettingsMessage = nil
        do { try loginItem.setEnabled(enabled) }
        catch {
            // Registration also fails while the user still has to approve the item.
            if !(enabled && loginItem.status == .needsApproval) {
                appSettingsMessage = enabled ? String(localized: "자동 실행을 켜지 못했습니다. 서명된 앱인지 확인하고 다시 시도하세요.") : String(localized: "자동 실행을 끄지 못했습니다. 시스템 설정의 로그인 항목에서 끄세요.")
            }
        }
        loginItemStatus = loginItem.status
    }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    func checkForUpdate() async {
        guard updateStatus != .checking, !terminating else { return }
        updateStatus = .checking
        do {
            let release = try await UpdateChecker(http: http).latest()
            updateStatus = release.map { UpdateChecker.isNewer($0.version, than: Self.version) ? .available($0) : .current } ?? .unpublished
        } catch { updateStatus = .failed }
    }
    var diagnosticReport: String {
        let system = ProcessInfo.processInfo
        let accounts = settings.connections.map { account in
            let state = snapshot.providers.first { $0.connectionID == account.id }
            let mode = !account.enabled ? "local only" : account.directAuthentication == true ? "direct" : account.provider.isCLI ? "CLI" : "manual"
            return "\(account.provider.rawValue) #\(account.id.prefix(8)): \(mode), \(state?.status.rawValue ?? "no state"), local records \(account.localConsentedAt != nil ? "on" : "off")"
        }
        return diagnostics.report(header: ["AI Limit \(Self.version)", "macOS \(system.operatingSystemVersionString)",
                                           "Refresh \(refreshMinutes) min, \(isOnline ? "online" : "offline"), sharing \(publicationResult.map { "\($0)" } ?? "unknown")", "", "Accounts"] + accounts)
    }
    func exportDiagnostics() {
        appSettingsMessage = nil
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "AI-Limit-diagnostics.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(diagnosticReport.utf8).write(to: url, options: .atomic) }
        catch { appSettingsMessage = String(localized: "진단 기록을 저장하지 못했습니다.") }
    }
    func openLoginItemSettings() { loginItem.openSystemSettings() }
    func openAlertSettings() { notifier.openSystemSettings() }
    /// macOS permission is requested only here, when the user turns an alert on.
    func setAlerts(warnings: Bool? = nil, recoveries: Bool? = nil) {
        guard !terminating, !settingsCorrupt, !updatingAlerts else { return }
        updatingAlerts = true; appSettingsMessage = nil
        Task {
            defer { updatingAlerts = false }
            if warnings == true || recoveries == true {
                alertsBlocked = !(await notifier.requestAuthorization())
                guard !alertsBlocked, !terminating, !settingsCorrupt else { return }
            }
            var updated = settings
            if let warnings { updated.alertWarnings = warnings }
            if let recoveries { updated.alertRecoveries = recoveries }
            do { try persist(updated) }
            catch { appSettingsMessage = String(localized: "알림 설정을 저장하지 못했습니다."); return }
            // Changes made while alerts were off are not news, even if an old record remains.
            if !settings.alertWarnings, !settings.alertRecoveries { alertMemory = QuotaAlertMemory() }
            settings = updated
            if updated.alertWarnings || updated.alertRecoveries { announceQuotaChanges() }
            else {
                alertsBlocked = false; alertMemory = nil
                try? alertStore.clear()
            }
        }
    }
    private func announceQuotaChanges() {
        guard settings.alertWarnings || settings.alertRecoveries else { return }
        let previous = alertMemory ?? alertStore.load()
        var memory = previous
        let alerts = memory.observe(snapshot.providers, accountIDs: Set(settings.connections.map(\.id)))
        if memory != previous { try? alertStore.save(memory) } // Losing this can only repeat one alert after a restart.
        alertMemory = memory
        for alert in alerts {
            guard let body = alert.body(warnings: settings.alertWarnings, recoveries: settings.alertRecoveries, at: Date()) else { continue }
            notifier.deliver(accountID: alert.accountID, title: alert.title, body: body, link: alert.link)
        }
    }
    private func applyAppearance() {
        guard let application else { return } // The launch callback applies the latest saved preference.
        application.appearance = settings.theme == "dark" ? NSAppearance(named: .darkAqua) : settings.theme == "light" ? NSAppearance(named: .aqua) : nil
    }
    func chooseFile(directory: Bool, codexHome: Bool = false, initialDirectory: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directory; panel.canChooseFiles = !directory; panel.allowsMultipleSelection = false
        panel.directoryURL = initialDirectory
        panel.prompt = codexHome ? String(localized: "이 CODEX_HOME 선택") : directory ? String(localized: "이 폴더 읽기에 동의") : String(localized: "이 CLI 선택")
        panel.message = directory ? String(localized: "선택한 폴더만 읽습니다. 원본 기록은 수정하지 않습니다.") : String(localized: "선택한 기존 CLI를 읽기 전용 사용량 조회에만 사용합니다. AI Limit 자체 OAuth가 아니며 앱이 CLI 로그인을 시작하지 않습니다.")
        return panel.runModal() == .OK ? panel.url : nil
    }
    func startDirectLogin(_ id: ProviderID) {
        guard id.supportsDirectLogin, !terminating, !settingsCorrupt, !busy, oauthTask == nil else { return }
        var candidate = connection(id)
        do { candidate.accountName = try validatedAccountName() }
        catch { report(.login, .failure, error.localizedDescription); return }
        let generation = UUID()
        oauthGeneration = generation; oauthWindow = NSApp.keyWindow
        busy = true; oauthProgress = String(localized: "\(id.title) 로그인 준비 중…"); message = nil
        oauthTask = Task { [weak self] in
            guard let self else { return }
            defer {
                oauthTask = nil; oauthProgress = nil; oauthUserCode = nil; oauthVerificationURL = nil
                oauthWindow = nil; oauthCommitting = false; busy = false
            }
            do {
                let opener: @Sendable (URL) async throws -> Void = { [weak self] url in
                    try await MainActor.run {
                        guard let self else { throw CancellationError() }
                        try self.checkOAuth(generation)
                        try self.openAuthorizationURL(url, provider: id)
                    }
                }
                let ui = DirectSignInUI(openURL: opener, showCode: { [weak self] code, url in
                    try await MainActor.run {
                        guard let self else { throw CancellationError() }
                        try self.checkOAuth(generation)
                        self.oauthUserCode = code; self.oauthVerificationURL = url
                        self.oauthProgress = String(localized: "브라우저에서 이 창의 코드를 확인하고 로그인 승인을 완료하세요.")
                    }
                    try await opener(url)
                }, authorize: { url, redirect, state in
                    try await OAuthLoopback.authorize(authorizationURL: url, redirectURL: redirect, state: state, openURL: opener)
                })
                let credential: DirectCredential
                if id == .perplexity { credential = try await webLogin.signIn() }
                else { credential = try await DirectAuthentication.signIn(id, http: http, ui: ui) }
                try checkOAuth(generation)
                oauthUserCode = nil; oauthVerificationURL = nil
                oauthProgress = String(localized: "인증 완료 · 실제 계정 사용량 확인 중…")
                try await validateAccountBinding(credential, replacing: candidate)
                try checkOAuth(generation)
                candidate.enabled = true; candidate.consentedAt = Date(); candidate.directAuthentication = true
                candidate.credentialReference = candidate.id
                candidate.executable = nil; candidate.codexHome = nil; candidate.claudeOrganization = nil
                let issued = try credential.encoded()
                let pending = PendingCredentialStore(issued, for: candidate.id)
                let initial = try await Providers.make(id).fetch(context: FetchContext(connection: candidate, secrets: pending, http: http))
                try checkOAuth(generation)
                guard let encoded = try pending.load(candidate.id) else { throw UsageError.authentication }
                if encoded != issued {
                    // Verification rotated the token, which can reveal a previously unknown identity.
                    try await validateAccountBinding(DirectCredential.decode(encoded, for: id), replacing: candidate)
                }
                try checkOAuth(generation)
                oauthCommitting = true
                pendingDestination = nil // The typed name is being saved; there is nothing left to discard.
                oauthProgress = String(localized: "검증된 연결 저장 중…")
                try await commit(candidate, secret: encoded, initial: initial)
                report(.login, .success, String(localized: "연결 완료 · 외부 앱 없이 로그인하고 실제 사용량을 확인했습니다."))
            } catch {
                if !(error is CancellationError) { diagnostics.record("login \(id.rawValue) → \(DiagnosticLog.category(error))") }
                guard oauthGeneration == generation else { return }
                if error is CancellationError {
                    report(.login, .info, String(localized: "로그인을 취소했습니다. 기존 연결은 유지됩니다."))
                } else if case UsageError.cancelled = error {
                    report(.login, .info, String(localized: "로그인을 취소했습니다. 기존 연결은 유지됩니다."))
                } else {
                    report(.login, .failure, (error as? UsageError)?.localizedDescription ?? String(localized: "로그인 연결 실패. 기존 연결은 유지됩니다."))
                }
            }
        }
    }
    // Called only during an explicitly requested login, never during migration/startup.
    func validateAccountBinding(_ credential: DirectCredential, replacing candidate: Connection) async throws {
        for account in settings.connections where account.provider == candidate.provider && account.directAuthentication == true {
            let replacing = account.id == candidate.id
            // Only Codex also rejects connecting one login twice.
            guard replacing || account.provider == .codex else { continue }
            let encoded: String?
            do { encoded = try await secrets.loadDetached(account.id) }
            catch let error as CancellationError { throw error }
            catch {
                // Another account's unreadable record must not block this login.
                if replacing { throw error }
                continue
            }
            guard let encoded else { continue }
            // An unreadable record has no known identity; signing in again repairs it.
            guard let existing = try? DirectCredential.decode(encoded, for: account.provider) else { continue }
            if replacing {
                if credential.belongsToDifferentAccount(than: existing) {
                    throw UsageError.configuration(String(localized: "선택한 계정과 다른 로그인입니다. 다른 계정은 ‘계정 추가’로 연결하세요. 기존 연결은 유지됩니다."))
                }
            } else if credential.isSameCodexAccount(as: existing) {
                throw UsageError.configuration(String(localized: "이미 ‘\(account.accountName)’에 연결된 계정입니다. 해당 계정을 선택해 재로그인하거나 브라우저에서 다른 계정으로 로그인하세요."))
            }
        }
    }
    /// Once this starts the verified connection is stored even if the user cancels or quits.
    private func commit(_ candidate: Connection, secret: String?, initial: UsageSnapshot) async throws {
        try initial.requireObservedUsage()
        try await finishing { [self] in try await store(candidate, secret: secret, initial: initial) }
    }
    /// Runs a settings and Keychain change to its end; quitting waits for it.
    private func finishing(_ change: @escaping @MainActor () async throws -> Void) async throws {
        guard !terminating, commitTask == nil else { throw CancellationError() }
        let task = Task { try await change() }
        commitTask = task
        defer { commitTask = nil }
        try await task.value
    }
    private func store(_ candidate: Connection, secret: String?, initial: UsageSnapshot) async throws {
        await coordinator.pause(candidate.id)
        do {
            try await saveSettings { settings in
                if let index = settings.connections.firstIndex(where: { $0.id == candidate.id }) { settings.connections[index] = candidate }
                else { settings.connections.append(candidate) }
            } thenKeychain: {
                if let secret { try await secrets.saveDetached(secret, for: candidate.id) } else { try await secrets.removeDetached(candidate.id) }
            }
            selectedConnectionID = candidate.id; accountName = candidate.accountName
            await coordinator.replace(candidate, initial: initial)
        } catch {
            await coordinator.resume(candidate.id)
            throw error
        }
    }
    /// Settings go first because they can be written back; the Keychain change comes last,
    /// so a failure in either leaves the previous login and settings in place.
    private func saveSettings(_ change: @escaping (inout ConnectionSettings) -> Void, thenKeychain store: () async throws -> Void) async throws {
        pendingChange = change
        defer { pendingChange = nil }
        try persist(settings)
        do { try await store() } catch {
            try? settingsStore.save(settings) // If this fails too, the next save restores the file.
            throw error
        }
        change(&settings)
    }
    private func openAuthorizationURL(_ url: URL, provider: ProviderID) throws {
        let hosts: Set<String>
        switch provider {
        case .codex: hosts = ["auth.openai.com"]
        case .claude: hosts = ["claude.ai"]
        case .antigravity: hosts = []
        case .copilot: hosts = ["github.com"]
        case .cursor: hosts = ["cursor.com"]
        case .grok: hosts = ["auth.x.ai"]
        case .windsurf: hosts = ["app.devin.ai"]
        case .kiro: hosts = ["view.awsapps.com", "oidc.us-east-1.amazonaws.com"]
        case .perplexity: hosts = ["www.perplexity.ai"]
        }
        guard url.scheme == "https", hosts.contains(url.host ?? ""), url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { throw UsageError.configuration(String(localized: "허용되지 않은 로그인 주소")) }
        guard NSWorkspace.shared.open(url) else { throw UsageError.configuration(String(localized: "기본 브라우저를 열 수 없습니다.")) }
    }
    private func checkOAuth(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard oauthGeneration == generation else { throw CancellationError() }
    }
    func cancelOAuth() {
        guard let oauthTask, !oauthCommitting else { return }
        oauthGeneration = UUID(); oauthTask.cancel(); webLogin.cancel(); oauthUserCode = nil; oauthVerificationURL = nil
        oauthProgress = String(localized: "인증 취소 중…")
        report(.login, .info, String(localized: "로그인을 취소했습니다. 기존 연결은 유지됩니다. 이미 승인한 권한은 서비스 설정에서 별도로 철회할 수 있습니다."))
    }
    private func report(_ section: SectionNotice.Section, _ kind: SectionNotice.Kind, _ text: String) {
        message = nil
        sectionNotice = SectionNotice(section: section, kind: kind, text: text)
    }
    var canCancelOAuth: Bool { oauthTask != nil && !oauthCommitting }
    func prepareForTermination() async {
        terminating = true
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        loop?.cancel()
        connectivity.stop()
        cancelOAuth()
        // A verified login is still being stored; the coordinator must drain the account first.
        _ = await commitTask?.result
        // Cancelling the loop alone does not cancel the coordinator's unstructured
        // jobs. Stop admission and drain protected credential rotations as well.
        await coordinator.shutdown()
        await localRevocationTask?.value
        await loop?.value
        await oauthTask?.value
        loop = nil
    }
    /// Returns whether the connection was saved.
    func connect(_ id: ProviderID, rawSecret: String, executable: URL?, organization: String?, codexHome: URL?) async -> Bool {
        guard !terminating, !settingsCorrupt, !busy else { return false }; busy = true; message = nil; defer { busy = false }
        do {
            let credential = id.isCLI ? "" : try Credentials.validate(rawSecret, for: id)
            var candidate = connection(id)
            candidate.accountName = try validatedAccountName()
            candidate.enabled = true; candidate.consentedAt = Date(); candidate.executable = executable; candidate.codexHome = codexHome
            candidate.credentialReference = id.isCLI ? nil : candidate.id; candidate.claudeOrganization = organization
            candidate.directAuthentication = nil
            if id == .claude {
                let choices = try await ClaudeProvider().organizations(context: FetchContext(connection: candidate, secrets: SuppliedSecret(credential), http: http))
                guard !choices.isEmpty else { throw UsageError.configuration(String(localized: "연결 가능한 Claude 조직이 없습니다.")) }
                organizations = choices
                if choices.count == 1 { candidate.claudeOrganization = choices[0].id }
                else if !choices.contains(where: { $0.id == organization }) { report(.manual, .info, String(localized: "위에서 Claude 조직을 선택하고 다시 연결하세요.")); return false }
            }
            let initial = try await Providers.make(id).fetch(context: FetchContext(connection: candidate, secrets: SuppliedSecret(credential), http: http))
            try await commit(candidate, secret: id.isCLI ? nil : Credentials.sealed(credential, for: id), initial: initial)
            report(.manual, .success, String(localized: "연결 완료 · 실측 사용량을 저장했습니다."))
            return true
        } catch {
            report(.manual, .failure, (error as? UsageError)?.localizedDescription ?? String(localized: "연결 또는 저장 실패. 기존 연결은 유지됩니다."))
            return false
        }
    }
    func disconnect(_ accountID: String) async {
        guard !terminating, !settingsCorrupt else { return }
        cancelOAuth(); await oauthTask?.value
        guard !terminating, !busy else { return }
        busy = true
        defer { busy = false }
        guard settings.connections.contains(where: { $0.id == accountID }) else { return }
        do {
            // Drain this account only: no late refresh can recreate its Keychain item.
            await coordinator.pause(accountID)
            guard !terminating else { return }
            try await finishing { [self] in
                try await saveSettings { settings in
                    settings.connections.removeAll { $0.id == accountID }
                    if settings.pinnedConnectionID == accountID { settings.pinnedConnectionID = nil }
                } thenKeychain: { try await secrets.removeDetached(accountID) }
                notifier.withdraw(accountIDs: [accountID])
                if selectedConnectionID == accountID { selectDefaultAccount() }
                do {
                    try await coordinator.disconnect(accountID)
                    snapshotCleanupPending = false
                    message = String(localized: "이 계정의 연결과 전용 Keychain을 삭제했습니다. 다른 계정은 유지됩니다. 승인 권한은 서비스 설정에서 별도로 철회하세요. 기존 CLI 로그인과 원본 로그는 유지됩니다.")
                } catch {
                    snapshotCleanupPending = true
                    message = String(localized: "계정과 전용 Keychain은 삭제했지만 저장된 사용량 표시를 모두 지우지 못했습니다. 표시 정리를 다시 시도하세요.")
                }
            }
        } catch {
            await coordinator.resume(accountID)
            message = String(localized: "계정을 삭제하지 못했습니다. 로그인과 연결은 그대로 유지됩니다. 디스크 공간과 Keychain 권한을 확인하고 다시 시도하세요.")
        }
    }
    func disconnectLocal(_ accountID: String) async {
        guard !terminating, !settingsCorrupt, !busy,
              let index = settings.connections.firstIndex(where: { $0.id == accountID }) else { return }
        busy = true
        defer { busy = false }
        var updated = settings
        updated.connections[index].localFolder = nil
        updated.connections[index].localConsentedAt = nil
        updated.connections[index].localSource = nil
        do { try settingsStore.save(updated) }
        catch {
            report(.local, .failure, String(localized: "읽기 동의 철회 저장 실패 · 기존 로컬 연결을 유지합니다."))
            return
        }
        settings = updated
        report(.local, .info, String(localized: "로컬 읽기 중단 및 표시 정리 중…"))
        let task = Task {
            do {
                try await coordinator.revokeLocalConsent(accountID)
                snapshotCleanupPending = false
                report(.local, .success, String(localized: "이 계정의 로컬 읽기 동의와 표시를 해제했습니다. 원격 연결과 원본 파일은 유지됩니다."))
            } catch {
                snapshotCleanupPending = true
                report(.local, .failure, String(localized: "로컬 읽기는 해제했지만 위젯 캐시 정리에 실패했습니다. 표시 정리를 다시 시도하세요."))
            }
            snapshot = await coordinator.current()
        }
        localRevocationTask = task
        await task.value
        localRevocationTask = nil
    }
    /// Rewrites saved snapshots only. Accounts and folders connected meanwhile stay as they are.
    func retrySnapshotCleanup() async {
        guard snapshotCleanupPending, !terminating, !settingsCorrupt, !busy else { return }
        busy = true; defer { busy = false }
        do {
            try await coordinator.cleanSnapshotCopies()
            snapshotCleanupPending = false
            message = String(localized: "이전 표시를 정리했습니다. 현재 계정과 로컬 기록 연결은 바뀌지 않았습니다.")
        } catch { message = String(localized: "표시 정리에 다시 실패했습니다. 디스크 공간과 폴더 권한을 확인하세요.") }
    }
    func connectLocal(_ id: ProviderID, source: LocalTokenSource = .native) async {
        guard !terminating, !settingsCorrupt, !busy else { return }
        busy = true; defer { busy = false }
        var candidate = connection(id)
        do {
            candidate.accountName = try validatedAccountName()
            let initialDirectory = source == .omp ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".omp/agent/sessions") : nil
            guard let folder = chooseFile(directory: true, initialDirectory: initialDirectory) else { return }
            candidate.localFolder = folder; candidate.localConsentedAt = Date(); candidate.localSource = source
            var updated = settings
            if let index = updated.connections.firstIndex(where: { $0.id == candidate.id }) { updated.connections[index] = candidate }
            else { updated.connections.append(candidate) }
            try settingsStore.save(updated); settings = updated; message = nil
            selectedConnectionID = candidate.id; accountName = candidate.accountName
            let initial = snapshot.providers.first { $0.connectionID == candidate.id }?.lastSuccess
            report(.local, .success, String(localized: "로컬 기록을 연결했습니다. 집계한 토큰은 위의 사용량 카드에 표시됩니다."))
            await coordinator.replace(candidate, initial: initial)
            await coordinator.startRefresh(only: candidate.id, trigger: .manual)
        } catch { report(.local, .failure, (error as? UsageError)?.localizedDescription ?? String(localized: "로컬 연결 저장 실패")) }
    }
    func resetSettings() async {
        guard canResetSettings else { return }
        busy = true
        defer { busy = false }
        var stage = String(localized: "저장된 사용량·위젯 캐시 정리")
        do {
            try await coordinator.reset()
            alertMemory = nil; try alertStore.clear()
            usageHistory = UsageHistory(); try historyStore.clear()
            snapshot = await coordinator.current()
            guard !terminating else { message = String(localized: "종료로 초기화가 중단됐습니다. 완료된 캐시 정리는 되돌리지 않습니다."); return }
            stage = String(localized: "앱 전용 로그인 정보 삭제와 기본 설정 저장")
            try await finishing { [self] in
                try await secrets.removeAllDetached()
                let fresh = ConnectionSettings()
                try settingsStore.save(fresh)
                settings = fresh; settingsCorrupt = false
            }
            editorReveal = nil; localDraftID = nil; snapshotCleanupPending = false
            selectDefaultAccount(); applyAppearance()
            message = String(localized: "모든 앱 연결과 설정을 초기화했습니다. 원본 로그·CLI 로그인·서비스 승인 권한은 유지됩니다.")
        } catch {
            snapshot = await coordinator.current()
            message = String(localized: "\(stage) 실패 · 완료된 삭제는 되돌리지 않습니다. 파일·Keychain 권한을 확인하고 다시 시도하세요.")
        }
    }
    func handle(_ url: URL) {
        guard url.scheme == "ailimit", url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        guard canChangeAccount else { message = String(localized: "계정 저장 작업이 끝난 뒤 다시 여세요."); return }
        if url.host == "account", let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard segments.count == 2, segments[0].isEmpty, let accountID = String(segments[1]).removingPercentEncoding else { return }
            if settings.connections.contains(where: { $0.id == accountID }) { navigate(to: .account(accountID)) }
            else {
                // Keep what the user is doing in the open editor.
                if hasUnsavedAccountName || oauthTask != nil { showOverview = false } else { addAccount() }
                message = String(localized: "삭제되었거나 이 Mac에 없는 계정입니다. 위젯 편집에서 계정을 다시 선택하세요.")
            }
        } else if url.host == "provider", let provider = ProviderID(rawValue: url.lastPathComponent) { navigate(to: .provider(provider)) }
        else if url.host == "settings" { showOverview = true }
    }
}
