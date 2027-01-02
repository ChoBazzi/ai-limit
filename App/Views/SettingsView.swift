import SwiftUI
import AILimitCore
import AILimitShared

private struct SidebarRow<Content: View>: View {
    let isSelected: Bool
    let tint: Color
    let action: () -> Void
    @ViewBuilder let content: Content
    var body: some View {
        Button(action: action) { HStack(spacing: 10) { content }.contentShape(Rectangle()) }
            .buttonStyle(.plain).listRowBackground(isSelected ? tint.opacity(0.12) : Color.clear)
            .accessibilityElement(children: .combine).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The tightest limit of one account, or a sign that its connection needs attention.
private struct SidebarReading: View {
    let state: ProviderState
    let now: Date
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        if state.status.needsAttention {
            let status = UsageFormat.connectionStatusPresentation(state.status)
            Image(systemName: status.symbol).foregroundStyle(QuotaLevel.low.color(colorScheme)).help(status.label).accessibilityLabel(status.label)
        } else if let window = UsageFormat.limitingWindow(state, at: now), let number = UsageFormat.remainingText(window) {
            let level = UsageFormat.level(window)
            Text(number).font(.subheadline.weight(level == .normal ? .regular : .semibold)).monospacedDigit()
                .foregroundStyle(level == .normal || UsageFormat.observationIssue(state, at: now) != nil ? .subdued : level.color(colorScheme))
                .help(window.title).accessibilityLabel(window.title + " " + UsageFormat.compactQuota(window))
        } else {
            // Without a percentage the account would look like a service that was never added.
            let status = UsageFormat.connectionStatusPresentation(state.status)
            Image(systemName: status.symbol).foregroundStyle(.subdued).help(status.label).accessibilityLabel(status.label)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmReset = false
    @State private var localSheetActive = false
    private var states: [ProviderState] {
        ProviderID.allCases.flatMap { provider in
            model.settings.connections.filter { $0.provider == provider }.map { account in
                model.snapshot.providers.first { $0.connectionID == account.id }
                    ?? ProviderState(provider: provider, connectionID: account.id, accountName: account.accountName)
            }
        }
    }
    private var selectedState: ProviderState? {
        guard let account = model.settings.connections.first(where: { $0.id == model.selectedConnectionID }) else { return nil }
        return model.snapshot.providers.first { $0.connectionID == account.id }
            ?? ProviderState(provider: account.provider, connectionID: account.id, accountName: account.accountName)
    }
    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "gauge.with.dots.needle.67percent").symbolRenderingMode(.hierarchical).font(.title2.weight(.bold)).foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 2) { Text("AI Limit").font(.title3.bold()); Text("나의 AI 사용량").font(.subheadline).foregroundStyle(.subdued) }
                }.padding(22)
                List {
                    SidebarRow(isSelected: model.showOverview, tint: .indigo) { model.showOverview = true } content: {
                        Image(systemName: "square.grid.2x2.fill").accessibilityHidden(true)
                        Text("사용량 대시보드").padding(.vertical, 8)
                        Spacer(minLength: 0)
                    }.font(.headline).foregroundStyle(model.showOverview ? Color.indigo : Color.primary)
                    Section("계정 관리") {
                        let states = self.states
                        ForEach(ProviderID.allCases) { provider in
                            let accounts = states.filter { $0.provider == provider }
                            let current = !model.showOverview && model.selected == provider
                            SidebarRow(isSelected: current && (accounts.count < 2 || model.selectedConnectionID == nil), tint: provider.accent) {
                                model.navigate(to: .provider(provider))
                            } content: {
                                ProviderMark(provider: provider, size: 28)
                                Text(provider.title).font(.callout.weight(.medium)).padding(.vertical, 6)
                                Spacer(minLength: 4)
                                if accounts.count == 1 { SidebarReading(state: accounts[0], now: model.menuDate) }
                                else if accounts.count > 1 { Text("계정 \(accounts.count)개").font(.subheadline).foregroundStyle(.subdued) }
                            }
                            if accounts.count > 1 {
                                ForEach(accounts) { state in
                                    SidebarRow(isSelected: current && model.selectedConnectionID == state.connectionID, tint: provider.accent) {
                                        model.navigate(to: .account(state.connectionID))
                                    } content: {
                                        Text(state.accountName).font(.callout).lineLimit(1).truncationMode(.middle).help(state.displayTitle)
                                            .padding(.leading, 38).padding(.vertical, 3)
                                        Spacer(minLength: 4)
                                        SidebarReading(state: state, now: model.menuDate)
                                    }
                                }
                            }
                        }
                    }
                    Section("웹 서비스") {
                        Link(destination: URL(string: "https://chatgpt.com/")!) { Label("ChatGPT 열기", systemImage: "arrow.up.right") }
                        Link(destination: URL(string: "https://gemini.google.com/")!) { Label("Gemini 열기", systemImage: "arrow.up.right") }
                        Text("채팅 사용량 자동 조회는 미포함").font(.subheadline).foregroundStyle(.subdued)
                    }
                }.listStyle(.sidebar).disabled(!model.canChangeAccount)
                VStack(alignment: .leading, spacing: 10) {
                    Picker("화면 모드", selection: $model.settings.theme) { Text("시스템").tag("system"); Text("라이트").tag("light"); Text("다크").tag("dark") }
                        .onChange(of: model.settings.theme) { model.persistPreferences() }
                    Label(model.refreshStatusText, systemImage: model.isOnline ? "arrow.triangle.2.circlepath" : "wifi.slash").font(.subheadline).foregroundStyle(.subdued)
                    Button("앱 설정") { model.showingAppSettings = true }.keyboardShortcut(",").help("앱 설정 (⌘,)")
                        .font(.subheadline).accessibilityHint("갱신 주기, 한도 알림, 자동 실행, 업데이트와 진단")
                    Button("위젯 추가 및 공유 안내") { model.showingWidgetHelp = true }
                        .font(.subheadline).accessibilityHint("공유 저장 상태와 macOS 위젯 추가 방법")
                }.padding(18)
            }.navigationSplitViewColumnWidth(min: 210, ideal: 225, max: 260)
        } detail: {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.settingsCorrupt {
                        Label(model.message ?? String(localized: "설정 읽기 실패"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Button("손상된 설정 재설정", role: .destructive) { confirmReset = true }
                            .disabled(!model.canResetSettings)
                    }
                    if model.snapshotCleanupPending {
                        HStack(spacing: 12) {
                            Label("삭제하거나 해제한 기록이 저장된 표시에 남아 있을 수 있습니다.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            Button("표시 정리 다시 시도") { Task { await model.retrySnapshotCleanup() } }
                                .disabled(model.busy || model.settingsCorrupt || model.terminating)
                        }.font(.callout)
                    }
                    if model.showOverview { overview }
                    else {
                        HStack {
                            Button { model.showOverview = true } label: { Label("대시보드", systemImage: "chevron.left") }.buttonStyle(.plain).foregroundStyle(.subdued).disabled(!model.canChangeAccount)
                            Spacer()
                            Text("계정 관리").font(.subheadline.weight(.semibold)).foregroundStyle(.subdued)
                        }
                        if let state = selectedState {
                            UsageCard(state: state) { AccountActions(state: state) }
                            if state.lastSuccess?.windows.isEmpty == false {
                                UsageTrendView(state: state, history: model.usageHistory).padding(24)
                                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
                            }
                        }
                        ConnectionEditor(id: model.selected, connectionID: model.connection(model.selected).id,
                                         scrollProxy: proxy, canFocus: !localSheetActive && !model.showingLocalSetup && !model.showingWidgetHelp)
                            .id(model.connection(model.selected).id)
                    }
                }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }.background(Color(nsColor: .windowBackgroundColor))
            }
        }.frame(minWidth: 900, minHeight: 600)
        .sheet(isPresented: $model.showingLocalSetup, onDismiss: { localSheetActive = false }) {
            LocalSetupSheet().onAppear { localSheetActive = true }
        }
        .sheet(isPresented: $model.showingWidgetHelp) { WidgetHelpSheet() }
        .sheet(isPresented: $model.showingAppSettings) { AppSettingsSheet() }
        .confirmationDialog("미저장 계정 이름을 어떻게 할까요?", isPresented: Binding(get: { model.pendingDestination != nil }, set: { if !$0 { model.pendingDestination = nil } }),
                            titleVisibility: .visible, presenting: model.pendingDestination) { destination in
            if model.selectedConnectionID != nil {
                Button("저장하고 이동") { Task { await model.resolveUnsavedName(saving: true, thenOpen: destination) } }
            }
            Button("변경 버리고 이동", role: .destructive) { Task { await model.resolveUnsavedName(saving: false, thenOpen: destination) } }
            Button("계속 편집", role: .cancel) { model.showOverview = false }
        } message: { _ in
            Text("현재 입력한 계정 이름은 자동 저장하지 않습니다. 계속 편집하면 원래 계정과 입력 내용을 유지합니다.")
        }
        .confirmationDialog("AI Limit의 모든 연결과 설정을 초기화할까요?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("모든 연결과 설정 초기화", role: .destructive) {
                guard model.canResetSettings else { return }
                Task { await model.resetSettings() }
            }.disabled(!model.canResetSettings)
            Button("취소", role: .cancel) {}
        } message: {
            Text("모든 계정 연결, AI Limit 전용 Keychain, 로컬 기록 읽기 동의, 메뉴 고정·화면 모드와 저장된 사용량 캐시를 초기화합니다. 원본 로그, CLI 로그인, 외부 서비스 계정·승인 권한은 삭제하지 않습니다. 일부 단계가 실패하면 이미 삭제한 항목은 복원되지 않습니다.")
        }
    }
    private var overview: some View {
        let states = UsageFormat.byUrgency(self.states, at: model.menuDate)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("사용량 대시보드").font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("기간별 남은 한도와 로컬 토큰을 계정별로.").font(.subheadline).foregroundStyle(.subdued)
                }
                Spacer()
                Button { Task { await model.coordinator.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .keyboardShortcut("r").help("전체 새로고침 (⌘R)").accessibilityLabel("전체 새로고침").disabled(model.busy || states.isEmpty)
                Menu {
                    ForEach(ProviderID.allCases) { provider in Button(provider.title) { model.navigate(to: .newAccount(provider)) } }
                } label: { Label("계정 추가", systemImage: "plus") }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 8)).disabled(!model.canChangeAccount || model.settingsCorrupt)
            }
            if !states.isEmpty {
                Text("계정 \(states.count) · 사용량 확인됨 \(states.filter { $0.lastSuccess != nil }.count) · 연결 확인 필요 \(states.filter(\.status.needsAttention).count)")
                    .font(.callout).foregroundStyle(.subdued)
                HStack {
                    Text("내 계정").font(.title3.bold())
                    Spacer()
                    Text("한도가 급한 계정부터 · 합산하지 않음").font(.subheadline).foregroundStyle(.subdued)
                }
            }
            if states.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 38, weight: .light)).foregroundStyle(.indigo)
                    Text("첫 계정을 연결해 보세요").font(.title2.bold())
                    Text("로그인하면 남은 한도와 리셋 시간을 여기에 모아 보여 드립니다.\n동의하기 전에는 계정이나 로컬 기록을 읽지 않습니다.").font(.callout).foregroundStyle(.subdued).multilineTextAlignment(.center)
                    Button("Codex 계정 연결") { model.navigate(to: .newAccount(.codex)) }.buttonStyle(.borderedProminent).tint(.indigo).disabled(model.settingsCorrupt || !model.canChangeAccount)
                    Text("다른 서비스는 왼쪽 계정 관리에서 선택하세요.").font(.subheadline).foregroundStyle(.subdued)
                }.frame(maxWidth: .infinity).padding(.vertical, 56).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 20))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 245), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                    ForEach(states) { state in
                        DashboardAccountCard(state: state, pinned: model.settings.pinnedConnectionID == state.connectionID) { model.navigate(to: .account(state.connectionID)) }.disabled(!model.canChangeAccount)
                    }
                }
            }
            if !states.isEmpty {
                Label("마지막으로 확인한 값입니다. 리셋 시각이 지나도 다시 조회하기 전에는 바꾸지 않습니다.", systemImage: "info.circle").font(.subheadline).foregroundStyle(.subdued)
            }
            UsageOverviewView(overview: model.snapshot.usageOverview,
                              hasLocalSource: model.settings.connections.contains { $0.localConsentedAt != nil && $0.localFolder != nil },
                              compact: false) {
                model.openLocalSetup()
            }
        }
    }
}

private struct EditorFocusRequest: Equatable {
    let reveal: EditorReveal?
    let ready: Bool
}

private struct ConnectionEditor: View {
    @EnvironmentObject var model: AppModel
    let id: ProviderID
    let connectionID: String
    let scrollProxy: ScrollViewProxy
    let canFocus: Bool
    @State private var initialized = false
    private enum FocusTarget: Hashable { case directConsent, executable, secret, native, omp }
    @FocusState private var keyboardFocus: FocusTarget?
    @AccessibilityFocusState private var accessibilityFocus: FocusTarget?
    @State private var localExpanded = false
    @State private var disconnectTarget: String?
    @State private var localDisconnectTarget: String?
    @State private var localDisconnectName = ""
    @State private var confirmLocalDisconnect = false
    @State private var secret = ""
    @State private var reveal = false
    @State private var consent = false
    @State private var oauthConsent = false
    @State private var legacyEnabled = false
    @State private var executable: URL?
    @State private var codexHome: URL?
    @State private var organization = ""
    @State private var confirmDisconnect = false
    @State private var loginExpanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { ProviderMark(provider: id, size: 40); VStack(alignment: .leading, spacing: 4) { Text(model.selectedConnectionID == nil ? String(localized: "새 \(id.title) 계정") : String(localized: "연결 설정")).font(.title2.weight(.semibold)); Text("로그인과 표시 설정을 계정별로 관리합니다.").font(.subheadline).foregroundStyle(.subdued) }; Spacer(); Link(destination: id.dashboard) { Image(systemName: "arrow.up.right.square").font(.title3) }.help("서비스 열기") }
            HStack {
                Picker("계정", selection: Binding(get: { model.selectedConnectionID ?? model.draft.id }, set: { model.navigate(to: .account($0)) })) {
                    ForEach(model.accounts) { account in Text(account.accountName).tag(account.id) }
                    if model.selectedConnectionID == nil { Text("새 계정 · \(model.accountName)").tag(model.draft.id) }
                }.disabled(!model.canChangeAccount)
                Button("계정 추가") { model.navigate(to: .newAccount(id)) }.disabled(!model.canChangeAccount || model.settingsCorrupt)
            }
            HStack {
                TextField("계정 이름 (예: 개인 / 업무)", text: $model.accountName).textFieldStyle(.roundedBorder).accessibilityLabel("계정 이름")
                    .onSubmit { Task { await model.renameSelectedAccount() } }
                if model.selectedConnectionID != nil { Button("이름 저장") { Task { await model.renameSelectedAccount() } } }
            }.disabled(model.busy || model.settingsCorrupt)
            Text(model.selectedConnectionID == nil
                 ? (model.isLocalOnlyDraft
                    ? String(localized: "원격 로그인 없이 폴더 선택·읽기 동의 후 저장합니다. 다른 계정의 로그인·로컬 폴더 동의를 복사하지 않습니다.")
                    : String(localized: "새 계정은 로그인과 사용량 확인에 성공한 뒤 저장됩니다. 다른 계정의 로그인·로컬 폴더 동의를 복사하지 않습니다."))
                 : String(localized: "선택한 계정만 갱신·재로그인·삭제합니다. 계정별 한도는 합산하지 않습니다."))
                .font(.subheadline).foregroundStyle(.subdued)
            if let message = model.message { Text(message).font(.callout).fixedSize(horizontal: false, vertical: true) }
            Divider()
            if id.supportsDirectLogin {
                DisclosureGroup(isExpanded: $loginExpanded) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(directInstructions).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        directLogin
                    }.padding(.top, 12)
                } label: { Label(model.connection(id).enabled ? String(localized: "로그인 관리 · 재연결") : String(localized: "로그인하여 연결"), systemImage: "lock.shield").font(.headline) }
                    .id(anchor("login"))
                // Collapsing the section hides the form, not a sign-in that is still running.
                if !loginExpanded { loginStatus }
                Toggle("고급: 기존 CLI / 수동 세션 연결", isOn: $legacyEnabled).font(.subheadline).disabled(model.busy)
            } else {
                Label("공식 CLI로 연결", systemImage: "terminal").font(.headline)
            }
            if legacyEnabled || !id.supportsDirectLogin {
            Text(legacyInstructions).font(.callout).foregroundStyle(.subdued).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if id.isCLI {
                if id.supportsDirectLogin {
                    Text("이미 설치·로그인한 도구의 선택적 읽기 전용 연결입니다. 자체 OAuth의 대체 방법으로 자동 설치하거나 실행하지 않습니다.").font(.subheadline).foregroundStyle(.subdued)
                }
                HStack {
                    Button("실행 파일 선택") { if let file = model.chooseFile(directory: false, initialDirectory: executableDirectory) { executable = file } }
                        .accessibilityLabel("실행 파일 선택")
                        .focused($keyboardFocus, equals: .executable)
                        .accessibilityFocused($accessibilityFocus, equals: .executable)
                        .id(anchor("legacy"))
                    Text(executable?.path ?? String(localized: "선택하지 않음")).font(.subheadline).foregroundStyle(.subdued).lineLimit(2).textSelection(.enabled)
                }.disabled(model.busy)
                if id == .codex {
                    HStack {
                        Button("별도 CODEX_HOME 선택(선택 사항)") { codexHome = model.chooseFile(directory: true, codexHome: true) }
                            .accessibilityLabel("별도 Codex 로그인 저장소 선택")
                        if codexHome != nil { Button("기본값") { codexHome = nil } }
                    }.disabled(model.busy)
                    Text(codexHome?.path ?? String(localized: "기본 Codex 로그인 저장소 사용")).font(.subheadline).foregroundStyle(.subdued).textSelection(.enabled)
                }
            } else {
                Label("세션은 사용량 조회보다 넓은 계정 권한을 가질 수 있습니다. 본인의 세션만 입력하세요. 앱 전용 Keychain에만 저장됩니다.", systemImage: "lock.shield").font(.subheadline).foregroundStyle(.subdued)
                Group {
                    if reveal { TextField(secretPlaceholder, text: $secret, axis: .vertical).lineLimit(2...7) }
                    else { SecureField(secretPlaceholder, text: $secret) }
                }.textFieldStyle(.roundedBorder)
                    .focused($keyboardFocus, equals: .secret)
                    .accessibilityFocused($accessibilityFocus, equals: .secret)
                    .accessibilityLabel(secretPlaceholder).id(anchor("legacy"))
                Toggle("입력 내용 보기", isOn: $reveal).font(.subheadline)
            }
            if id == .claude && !model.organizations.isEmpty { Picker("Claude 조직", selection: $organization) { Text("조직 선택").tag(""); ForEach(model.organizations) { org in Text(org.name).tag(org.id) } } }
            Toggle(id.unofficial ? String(localized: "비공식 연동의 위험을 이해하고 사용량 읽기에 동의합니다.") : String(localized: "선택한 CLI를 실행하여 사용량을 읽는 데 동의합니다."), isOn: $consent).font(.subheadline).disabled(model.busy)
                .accessibilityLabel(id.unofficial ? String(localized: "비공식 연동과 사용량 읽기 동의") : String(localized: "선택한 CLI 실행과 사용량 읽기 동의"))
            HStack {
                Button { Task { if await model.connect(id, rawSecret: secret, executable: executable, organization: organization.isEmpty ? nil : organization, codexHome: codexHome) { secret = "" } } } label: { HStack { if model.busy && model.oauthProgress == nil { ProgressView().controlSize(.small) }; Text(id.isCLI ? String(localized: "기존 CLI 읽기 연결 저장") : String(localized: "수동 세션 연결 테스트 및 저장")) } }.buttonStyle(.borderedProminent).disabled(!consent || model.busy || model.settingsCorrupt || (id.isCLI ? executable == nil : secret.isEmpty))
            }
            SectionNoticeView(section: .manual)
            }
            if let accountID = model.selectedConnectionID {
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("메뉴 막대에 이 계정 고정", isOn: Binding(get: { model.settings.pinnedConnectionID == accountID }, set: { model.settings.pinnedConnectionID = $0 ? accountID : nil; model.persistPreferences() })).font(.callout).disabled(model.busy || model.settingsCorrupt)
                        Text("고정한 계정이 없으면 가장 적게 남은 한도를 표시합니다.").font(.subheadline).foregroundStyle(.subdued)
                    }
                    Spacer()
                    Button("계정 삭제", role: .destructive) {
                        disconnectTarget = accountID
                        confirmDisconnect = true
                    }.disabled(model.busy || model.settingsCorrupt || model.terminating)
                }
            }
            if id == .codex || id == .claude {
                DisclosureGroup("로컬 기록 · 별도 읽기 동의", isExpanded: $localExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(id == .codex
                         ? String(localized: "~/.codex 폴더를 선택하세요. sessions와 archived_sessions의 가장 최근 세션 누적 카운터만 표시합니다. 계정/오늘/7일 총량이 아닙니다.")
                         : String(localized: "~/.claude/projects 폴더를 선택하세요. 이 Mac의 assistant 기록을 오늘/최근 7일로 집계합니다. 삭제·누락된 기록은 알 수 없습니다.")).font(.subheadline).foregroundStyle(.subdued)
                    Button("\(id.title) 로그 폴더 선택 및 읽기 동의") { Task { await model.connectLocal(id) } }
                        .disabled(model.settingsCorrupt || model.busy || model.terminating)
                        .focused($keyboardFocus, equals: .native)
                        .accessibilityFocused($accessibilityFocus, equals: .native).id(anchor("native"))
                    Divider()
                    Text("OMP: ~/.omp/agent/sessions 폴더를 선택하세요. \(id == .codex ? "openai-codex" : "anthropic") 요청만 최근 세션·오늘·최근 7일로 집계합니다. 다른 공급자의 사용량은 섞지 않습니다.").font(.subheadline).foregroundStyle(.subdued)
                    Button("OMP 세션 폴더 선택 및 읽기 동의") { Task { await model.connectLocal(id, source: .omp) } }
                        .disabled(model.settingsCorrupt || model.busy || model.terminating)
                        .focused($keyboardFocus, equals: .omp)
                        .accessibilityFocused($accessibilityFocus, equals: .omp).id(anchor("omp"))
                    if let folder = model.connection(id).localFolder {
                        Text("선택한 기록: \(model.connection(id).localSource == .omp ? "OMP" : id.title)").font(.subheadline.weight(.medium))
                        Text(folder.path).font(.subheadline).foregroundStyle(.subdued).textSelection(.enabled)
                    }
                    if model.connection(id).localConsentedAt != nil || model.connection(id).localFolder != nil {
                        Button("로컬 기록 연결 해제", role: .destructive) {
                            localDisconnectTarget = connectionID
                            localDisconnectName = model.connection(id).accountName
                            confirmLocalDisconnect = true
                        }.disabled(model.busy || model.settingsCorrupt || model.terminating)
                    }
                    SectionNoticeView(section: .local)
                    Text("선택하면 기존 로컬 기록 연결을 교체합니다. 이 Mac의 기록이며 로그인한 원격 계정의 총량이 아닙니다. 웹 연결 없이도 사용할 수 있고, 원본 대화·인증정보는 저장하거나 전송하지 않습니다.").font(.subheadline).foregroundStyle(.subdued)
                }.padding(.top, 10)
                }.font(.callout)
                if !localExpanded { SectionNoticeView(section: .local) }
            }
        }.padding(24).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
        .tint(id.accent)
        .onChange(of: model.sectionNotice) {
            if let notice = model.sectionNotice { AccessibilityNotification.Announcement(notice.text).post() }
        }
        .onAppear {
            guard !initialized else { return }
            let connection = model.connection(id)
            executable = connection.executable
            codexHome = connection.codexHome
            organization = connection.claudeOrganization ?? ""
            legacyEnabled = false
            loginExpanded = !connection.enabled && !model.isLocalOnlyDraft
            initialized = true
        }
        .task(id: EditorFocusRequest(reveal: model.editorReveal, ready: initialized && canFocus && !model.busy)) {
            await applyReveal()
        }
        .confirmationDialog("이 계정의 로그인과 별도로 동의한 로컬 기록 표시를 삭제할까요? 다른 계정, CLI 로그인과 원본 기록은 유지됩니다.", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("이 계정 삭제", role: .destructive) {
                guard let accountID = disconnectTarget else { return }
                Task { await model.disconnect(accountID) }
            }
            Button("취소", role: .cancel) {}
        }
        .confirmationDialog("\(localDisconnectName)의 로컬 기록 연결을 해제할까요?", isPresented: $confirmLocalDisconnect, titleVisibility: .visible) {
            Button("로컬 기록 연결 해제", role: .destructive) {
                guard let accountID = localDisconnectTarget else { return }
                Task { await model.disconnectLocal(accountID) }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("이 계정의 로컬 읽기 동의와 표시만 제거합니다. 원격 로그인·한도, 계정 이름, 메뉴 고정, 원본 파일과 다른 계정은 유지됩니다. 같은 폴더를 읽도록 동의한 다른 계정의 집계는 남을 수 있습니다. 로컬 전용 계정도 삭제하지 않습니다.")
        }
    }
    private var directLogin: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(id == .perplexity ? String(localized: "AI Limit 전용 웹 로그인") : String(localized: "브라우저에서 계정 연결")).font(.headline)
            Text("다른 앱의 로그인 파일·Keychain·브라우저 쿠키 저장소를 읽지 않습니다. 새로 승인한 토큰은 AI Limit 전용 Keychain에 저장하며, 실제 사용량 조회에 성공해야 연결을 교체합니다.").font(.subheadline).foregroundStyle(.subdued)
            Text("비공식 인증 클라이언트 / 내부 API를 사용합니다. 승인 권한은 사용량 읽기보다 넓을 수 있고, 업체 정책·접근 제한에 따라 중단될 수 있습니다.").font(.subheadline).foregroundStyle(.subdued)
            if id == .codex {
                Text("추가할 OpenAI 계정을 브라우저에서 선택하세요. 기존 계정으로 자동 로그인되면 OpenAI에서 로그아웃한 뒤 다른 계정으로 다시 진행하세요. 이미 저장한 AI Limit 연결은 유지됩니다.").font(.subheadline).foregroundStyle(.subdued)
            }
            Toggle("위 서비스별 제약과 비공식 연동 위험을 이해하고 로그인·사용량 조회에 동의합니다.", isOn: $oauthConsent).font(.subheadline).disabled(model.busy)
                .focused($keyboardFocus, equals: .directConsent)
                .accessibilityFocused($accessibilityFocus, equals: .directConsent)
                .id(anchor("direct"))
            HStack {
                Button(model.connection(id).enabled ? String(localized: "\(id.title) 재로그인") : String(localized: "\(id.title) 로그인")) { model.startDirectLogin(id) }.buttonStyle(.borderedProminent).disabled(!oauthConsent || model.busy || model.settingsCorrupt)
            }
            loginStatus
            if model.connection(id).enabled {
                Label(model.connection(id).directAuthentication == true ? String(localized: "직접 로그인 연결 사용 중") : String(localized: "기존 연결 유지 중 · 직접 로그인 성공 후 교체됩니다."), systemImage: "link").font(.subheadline)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(id.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
    @ViewBuilder private var loginStatus: some View {
        if let code = model.oauthUserCode {
            Text(code).font(.title.monospaced()).textSelection(.enabled).accessibilityLabel(Text("인증 코드 \(code)"))
            if let url = model.oauthVerificationURL { Link("브라우저에서 코드 입력", destination: url) }
            Text("이 창에서 요청한 코드만 승인하세요. 로그인 화면에 표시되는 클라이언트 이름은 AI Limit와 다를 수 있습니다.").font(.subheadline)
        }
        if let progress = model.oauthProgress {
            HStack {
                ProgressView().controlSize(.small)
                Text(progress).font(.callout)
                Button("인증 취소") { model.cancelOAuth() }.disabled(!model.canCancelOAuth)
            }
        }
        SectionNoticeView(section: .login)
    }
    private var directInstructions: String {
        switch id {
        case .codex: String(localized: "OpenAI 계정으로 브라우저에서 로그인하고 Codex 구독 한도·리셋·제공된 크레딧을 직접 조회합니다. Codex 설치가 필요하지 않습니다. ChatGPT 일반 채팅 한도와는 다릅니다.")
        case .claude: String(localized: "Claude 계정의 5시간·주간·모델별 사용량을 조회합니다. 주의: Anthropic은 타사 앱의 Claude.ai 로그인 제공을 명시적으로 제한합니다. 이 비공식 연결은 공식 허가가 아니며 접근 차단 위험이 있습니다. 웹 세션에서만 제공되는 추가 결제 정보는 OAuth 조회와 다를 수 있습니다.")
        case .antigravity: "" // Never shown: there is no direct login.
        case .copilot: String(localized: "브라우저에 인증 코드를 입력하여 Copilot 계정의 제공된 잔여 한도·크레딧·리셋 정보를 조회합니다. gh 설치나 GitHub App 등록이 필요하지 않습니다. 공개 개인 청구 보고서가 아닌 비공식 Copilot quota API를 사용합니다.")
        case .kiro: String(localized: "AWS Builder ID 기기 인증으로 로그인하고 Kiro 크레딧·한도·보너스·리셋을 조회합니다. kiro-cli 설치나 개발자 앱 등록은 필요하지 않습니다. Google/GitHub 소셜 전용 계정은 이 Builder ID 연결과 별개입니다.")
        case .cursor: String(localized: "Cursor 브라우저 로그인 승인을 받아 현재 청구 기간의 포함 사용량·한도·사용률을 직접 조회합니다. Cursor 에디터 설치나 Cookie 복사가 필요하지 않습니다.")
        case .grok: String(localized: "xAI 기기 인증으로 로그인하고 Grok Build / 통합 크레딧 사용률·기간·제공된 추가 사용금액을 조회합니다. Grok CLI 설치는 필요하지 않습니다. 모든 Grok 웹 채팅·모델별 메시지 제한과 같지는 않습니다.")
        case .windsurf: String(localized: "Devin 브라우저 로그인 후 같은 세션으로 Codeium 계열 일간·주간 잔여율을 조회합니다. Devin Desktop(이전 Windsurf)을 설치할 필요는 없습니다. 기존 Windsurf 계정의 이전·조직 상태에 따라 이 인증 경로를 사용할 수 없으며, Devin 클라우드 작업 잔액 조회가 아닙니다.")
        case .perplexity: String(localized: "AI Limit의 격리된 웹 창에서 직접 로그인하여 크레딧 잔액·사용액·갱신일을 조회합니다. OAuth가 아닌 웹 세션 인증입니다. Google/Apple의 내장 브라우저 제한, 기업 SSO 또는 Cloudflare로 연결이 거부될 수 있습니다. 크레딧은 검색 횟수·토큰과 다릅니다.")
        }
    }
    /// The agy installer uses a hidden folder that the file dialog does not list.
    private var executableDirectory: URL? {
        if let executable { return executable.deletingLastPathComponent() }
        return id == .antigravity ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin") : nil
    }
    private func anchor(_ section: String) -> String { "\(connectionID)-\(section)" }
    @MainActor private func applyReveal() async {
        guard initialized, canFocus, !model.busy,
              let request = model.editorReveal, request.connectionID == connectionID else { return }
        let target: FocusTarget
        let sectionAnchor: String
        switch request.section {
        case .login:
            let connection = model.connection(id)
            if !id.supportsDirectLogin || (connection.enabled && connection.directAuthentication != true) {
                legacyEnabled = true
                target = id.isCLI ? .executable : .secret
                sectionAnchor = "legacy"
            } else {
                loginExpanded = true
                target = .directConsent
                sectionAnchor = "direct"
            }
        case .local(let source):
            localExpanded = true
            target = source == .omp ? .omp : .native
            sectionAnchor = source == .omp ? "omp" : "native"
        }
        // Let disclosure contents enter the hierarchy before scrolling or focusing.
        await Task.yield()
        guard !Task.isCancelled, model.editorReveal?.id == request.id else { return }
        scrollProxy.scrollTo(anchor(sectionAnchor), anchor: .center)
        await Task.yield()
        guard !Task.isCancelled, model.editorReveal?.id == request.id,
              model.connection(id).id == connectionID else { return }
        keyboardFocus = target
        accessibilityFocus = target
        model.consumeEditorReveal(request.id)
    }

    private var secretPlaceholder: String {
        switch id {
        case .claude: String(localized: "sessionKey 값 또는 sessionKey를 포함한 Cookie header")
        case .cursor: String(localized: "usage-summary 요청의 Cookie header")
        case .windsurf: String(localized: "정확히 네 devin 필드의 JSON")
        case .perplexity: "authjs / next-auth session Cookie header"
        case .grok: String(localized: "Grok CLI의 key bearer 값만")
        case .codex, .antigravity, .copilot, .kiro: String(localized: "CLI 연결에는 세션 입력이 필요하지 않습니다")
        }
    }

    private var legacyInstructions: String {
        switch id {
        case .codex:
            String(localized: "Codex CLI를 설치하고 Terminal에서 개인 구독 계정으로 로그인한 뒤 codex 실행 파일을 선택하세요. API 키 로그인은 개인 구독 한도 조회에 사용할 수 없습니다. 별도 로그인 저장소를 쓰는 경우에만 CODEX_HOME 폴더를 선택하세요. 앱은 로그인 명령을 실행하지 않고 app-server의 계정·한도만 읽습니다.")
        case .claude:
            String(localized: "claude.ai/settings/usage에서 본인 계정으로 로그인한 뒤 개발자 도구 Network의 usage 요청에서 sessionKey 값 또는 이를 포함한 Cookie header를 복사하세요. API 키와 Claude Code OAuth(sk-ant-oat) 토큰은 입력하지 마세요. 여러 조직이 있으면 연결 테스트 후 원하는 조직을 직접 선택하세요. 이 비공식 방식도 Anthropic의 타사 세션 중개 허가를 의미하지 않습니다.")
        case .antigravity:
            String(localized: "Antigravity CLI agy 1.5.22 이상을 설치하고 Terminal에서 직접 로그인한 뒤 agy 실행 파일을 선택하세요(보통 ~/.local/bin/agy). 앱은 agy usage만 실행하며 Google 토큰을 읽거나 Google 서버에 직접 요청하지 않습니다. agy에 로그인된 계정의 한도를 표시하고, 자동 조회는 최소 10분 간격입니다. Gemini 웹앱 사용량이 아닙니다.")
        case .cursor:
            String(localized: "cursor.com/dashboard에서 본인 계정으로 로그인한 뒤 개발자 도구 Network의 usage-summary 요청에서 Cookie header 전체를 복사하세요. 이름=값 형태의 Cookie를 입력하며 토큰 값만 입력하지 마세요. Cursor 직접 로그인 승인과는 별도의 수동 세션 방식입니다.")
        case .copilot:
            String(localized: "GitHub CLI를 설치하고 Terminal에서 gh auth login --hostname github.com으로 본인 계정에 로그인한 뒤 gh 실행 파일을 선택하세요. 앱은 github.com의 Copilot 사용량을 gh api로 조회할 뿐 CLI 로그인을 실행하거나 gh auth token으로 토큰을 추출하지 않습니다.")
        case .windsurf:
            String(localized: "windsurf.com에 본인 계정으로 로그인한 뒤 개발자 도구 Application/Storage에서 devin_session_token, devin_auth1_token, devin_account_id, devin_primary_org_id를 직접 복사하세요. 정확히 이 네 필드만 가진 JSON으로 입력하고 모든 값은 비어 있지 않은 문자열이어야 합니다. 여러 줄은 ‘입력 내용 보기’를 켜서 입력할 수 있습니다. Cookie header나 파일 전체는 입력하지 마세요.")
        case .perplexity:
            String(localized: "www.perplexity.ai/account/usage의 본인 사용량 요청을 개발자 도구 Network에서 찾아 Cookie header를 복사하세요. __Secure-authjs.session-token, authjs.session-token, __Secure-next-auth.session-token, next-auth.session-token 중 지원되는 family가 필요합니다. .0, .1 등의 조각은 0부터 누락 없이 모두 포함하세요. 이름 없는 bare token은 받지 않으며 여러 family 중 첫 완전한 family만 사용합니다.")
        case .grok:
            String(localized: "직접 grok login을 완료한 뒤 본인의 ~/.grok/auth.json에서 https://auth.x.ai::<client-id> 항목의 key bearer 값만 복사하세요. 파일 전체, refresh_token, xai- API 키, Cookie는 입력하지 마세요. 앱은 이 파일을 읽거나 갱신하지 않으며 만료되면 사용자가 로그인 후 새 값을 넣어야 합니다.")
        case .kiro:
            String(localized: "Kiro CLI를 설치하고 직접 로그인한 뒤 kiro-cli 실행 파일을 선택하세요. 앱은 chat --no-interactive /usage만 실행하며 로그인 파일이나 credential DB를 읽지 않습니다. 별도의 직접 AWS Builder ID 기기 인증과 혼동하지 마세요.")
        }
    }
}

private struct SectionNoticeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    let section: SectionNotice.Section
    var body: some View {
        if let notice = model.sectionNotice, notice.section == section {
            Label(notice.text, systemImage: symbol(notice.kind)).font(.callout.weight(notice.kind == .failure ? .medium : .regular))
                .foregroundStyle(notice.kind == .failure ? QuotaLevel.exhausted.color(colorScheme) : .primary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
    private func symbol(_ kind: SectionNotice.Kind) -> String {
        switch kind {
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        }
    }
}

private struct AccountActions: View {
    @EnvironmentObject var model: AppModel
    let state: ProviderState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let backoff = state.retryAfter.map { $0 > context.date } ?? false
            VStack(alignment: .leading, spacing: 8) {
                if backoff, let retry = state.retryAfter {
                    Text("다음 조회 가능: \(retry.formatted(date: .abbreviated, time: .standard))")
                        .font(.subheadline).foregroundStyle(.subdued)
                }
                HStack {
                    switch state.status {
                    case .needsAuthentication:
                        Button(authenticationActionTitle) { reveal(.login) }
                            .disabled(!canReveal)
                    case .failed:
                        Button("연결 설정") { reveal(.login) }.disabled(!canReveal)
                    case .unavailable:
                        Link("서비스 열기", destination: state.provider.dashboard)
                        Button("연결 설정") { reveal(.login) }.disabled(!canReveal)
                    case .loading, .ready:
                        EmptyView()
                    case .disconnected:
                        Button("구독 한도 연결") { reveal(.login) }.disabled(!canReveal)
                        if state.provider == .codex || state.provider == .claude {
                            Button("로컬 기록 설정") {
                                let source = model.settings.connections.first { $0.id == state.connectionID }?.localSource ?? .native
                                reveal(.local(source))
                            }.disabled(!canReveal)
                        }
                    }
                    if collects {
                        let accountID = state.connectionID
                        Button { Task { await model.refreshAccount(accountID) } } label: { Label("새로고침", systemImage: "arrow.clockwise") }
                            .keyboardShortcut("r").help("이 계정 새로고침 (⌘R)")
                            .disabled(backoff || state.status == .loading || model.busy || model.settingsCorrupt || model.terminating)
                    }
                }.buttonStyle(.bordered)
            }
        }
    }

    /// Whether refreshing would read anything: a connected login or permitted local logs.
    private var collects: Bool {
        model.settings.connections.first { $0.id == state.connectionID }.map { $0.enabled || $0.localConsentedAt != nil } ?? false
    }
    private var canReveal: Bool { model.canChangeAccount && !model.settingsCorrupt && !model.terminating }
    private var authenticationActionTitle: String {
        let connection = model.settings.connections.first { $0.id == state.connectionID }
        if connection?.directAuthentication == true { return String(localized: "다시 로그인 안내") }
        return state.provider.isCLI ? String(localized: "CLI 로그인 확인 안내") : String(localized: "세션 교체 입력")
    }
    private func reveal(_ section: EditorSection) {
        let accountID = state.connectionID
        model.revealEditor(accountID: accountID, section: section)
    }
}

private struct LocalSetupSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var provider: ProviderID?
    @State private var source: LocalTokenSource = .native
    @State private var accountID = ""
    @State private var confirmDiscard = false
    @State private var selectionError: String?

    private var accounts: [Connection] {
        model.settings.connections.filter { $0.provider == provider }
    }
    private var canContinue: Bool {
        provider != nil && model.canChangeAccount && !model.settingsCorrupt && !model.terminating
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("로컬 기록 연결").font(.title2.bold())
            Text("서비스와 출처, 대상 계정을 선택하세요. 여기서는 선택만 하며 로그인·폴더 읽기는 시작하지 않습니다.")
                .font(.callout).foregroundStyle(.subdued)
            Picker("서비스", selection: $provider) {
                Text("서비스 선택").tag(Optional<ProviderID>.none)
                Text("Codex").tag(Optional(ProviderID.codex))
                Text("Claude").tag(Optional(ProviderID.claude))
            }.onChange(of: provider) { accountID = ""; selectionError = nil }
            Picker("기록 출처", selection: $source) {
                Text("서비스 기본 기록").tag(LocalTokenSource.native)
                Text("OMP 기록").tag(LocalTokenSource.omp)
            }
            Text(sourceDescription).font(.subheadline).foregroundStyle(.subdued)
                .fixedSize(horizontal: false, vertical: true)
            Picker("대상 계정", selection: $accountID) {
                Text("새 로컬 전용 계정").tag("")
                ForEach(accounts) { account in Text(account.accountName).tag(account.id) }
            }.disabled(provider == nil)
            Text("한 계정에는 로컬 출처 하나만 연결합니다. 기존 출처 교체도 다음 화면에서 폴더 선택·읽기 동의를 해야 적용됩니다.")
                .font(.subheadline).foregroundStyle(.subdued)
            if let selectionError { Text(selectionError).font(.subheadline).foregroundStyle(.orange) }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("설정으로 계속") {
                    let sameAccount = !accountID.isEmpty && accountID == model.selectedConnectionID
                    if model.hasUnsavedAccountName && !sameAccount { confirmDiscard = true }
                    else { finish() }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canContinue)
            }
        }.padding(24).frame(width: 490)
            .confirmationDialog("미저장 계정 이름을 어떻게 할까요?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("변경 버리고 이동", role: .destructive) { finish() }
                Button("계속 편집", role: .cancel) { dismiss() }
            } message: {
                Text("현재 입력한 계정 이름은 자동 저장하지 않습니다. 계속 편집하면 원래 계정과 입력 내용을 유지합니다.")
            }
    }
    private var sourceDescription: String {
        if source == .omp {
            return String(localized: "OMP의 선택 서비스 기록만 집계합니다. 주·월 토큰과 환산액에 사용할 수 있으며 다른 공급자의 기록은 섞지 않습니다.")
        }
        if provider == .codex {
            return String(localized: "Codex 기본 기록은 최근 로컬 세션의 누적 카운터입니다. 전체 계정 총량이 아니며 주·월 집계에서는 제외합니다. 주·월 집계에는 OMP 기록을 선택하세요.")
        }
        if provider == .claude {
            return String(localized: "Claude 기본 기록은 이 Mac에 남은 assistant 기록을 집계합니다. 삭제되거나 누락된 기록은 알 수 없으며 원격 계정 총량이 아닙니다.")
        }
        return String(localized: "Codex 기본 기록은 최근 세션 누적이며 주·월 집계에서 제외합니다. OMP 기록은 주·월 집계에 사용할 수 있습니다.")
    }
    private func finish() {
        guard canContinue, let provider else { return }
        if !model.finishLocalSetup(provider: provider, accountID: accountID.isEmpty ? nil : accountID, source: source) {
            selectionError = String(localized: "선택한 계정으로 이동할 수 없습니다. 계정과 진행 중 작업을 확인하세요.")
        }
    }
}

private struct WidgetHelpSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("위젯 추가 및 공유 안내").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(model.widgetSharingStatusText, systemImage: "externaldrive.badge.checkmark")
                        .font(.headline).accessibilityLabel(Text("공유 저장 상태: \(model.widgetSharingStatusText)"))
                    Text("이 상태는 파일 저장 결과입니다. 위젯 설치·등록·화면 표시 성공을 뜻하지 않습니다.")
                    Divider()
                    Text("위젯 추가 방법").font(.headline)
                    Text("1. AI Limit 앱을 한 번 실행합니다.\n2. 데스크톱을 보조 클릭하고 ‘위젯 편집’을 엽니다.\n3. AI Limit를 찾아 원하는 크기를 추가합니다.\n4. 추가한 위젯을 편집하여 표시할 계정을 선택합니다.")
                    Divider()
                    Text("공유와 갱신의 제한").font(.headline)
                    Text("개발 빌드에서는 앱과 위젯을 동일한 Apple Team과 App Group으로 올바르게 서명해야 합니다. 위젯은 앱 내부 fallback 파일을 읽지 않습니다. 앱 내부에서만 저장되는 경우 Xcode의 Team·App Group 및 저장 권한을 확인하세요.")
                    Text("앱을 종료하면 백그라운드 수집도 중단됩니다. WidgetKit의 실제 갱신 시점은 시스템 예산에 따르므로 매분·즉시·정확히 15분마다 갱신된다고 보장하지 않습니다. 갱신 요청과 화면 반영은 다릅니다.")
                }.font(.callout).foregroundStyle(.subdued)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 520, height: 510)
    }
}
