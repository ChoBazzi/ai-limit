import SwiftUI
import AppKit
import AILimitShared

@main
struct AILimitApp: App {
    @StateObject private var model: AppModel
    @NSApplicationDelegateAdaptor(AILimitAppDelegate.self) private var appDelegate
    init() {
        let model = _appDelegate.wrappedValue.model
        _model = StateObject(wrappedValue: model)
    }
    var body: some Scene {
        MenuBarExtra {
            MenuPanel().environmentObject(model).preferredColorScheme(model.colorScheme)
        } label: {
            let reading = model.menuReading
            HStack(spacing: 4) {
                if let mark = reading.provider.flatMap({ ProviderIcon.menuBarImage($0, size: 16) }) {
                    Image(nsImage: mark).renderingMode(.original)
                } else {
                    Image(systemName: "gauge.with.dots.needle.67percent").renderingMode(.template)
                }
                if let title = reading.title { Text(title).monospacedDigit() }
            }
            .accessibilityLabel(reading.summary.isEmpty ? "AI Limit" : "AI Limit, " + reading.summary)
        }.menuBarExtraStyle(.window)
        Window("AI Limit · 연결과 사용량", id: "settings") {
            SettingsView().environmentObject(model).preferredColorScheme(model.colorScheme)
                .onOpenURL { url in
                    model.showingWidgetHelp = false
                    model.showingLocalSetup = false
                    model.showingAppSettings = false
                    model.handle(url)
                    Task { await model.coordinator.refresh(trigger: .activation) }
                }
                .onAppear {
                    guard !model.showingWidgetHelp, !model.showingLocalSetup else { return }
                    Task { await model.coordinator.refresh(trigger: .activation) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                    guard !model.showingWidgetHelp, !model.showingLocalSetup else { return }
                    Task { await model.coordinator.refresh(trigger: .activation) }
                }
        }.defaultSize(width: 1080, height: 760).windowResizability(.contentMinSize)
    }
}

@MainActor
final class AILimitAppDelegate: NSObject, NSApplicationDelegate {
    // Own the model before any window/menu appears, including background launches.
    let model = AppModel()
    private var terminating = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        model.attachApplication(NSApplication.shared)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        Task {
            await model.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct MenuPanel: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat?
    @State private var contentBottom: CGFloat = 0

    var body: some View {
        let accounts = UsageFormat.byUrgency(model.snapshot.orderedProviders(), at: model.menuDate)
        let columns = accounts.count > 1 ? 2 : 1
        // Leave room for the header, totals and footer on small displays.
        let maximum = min(590, (NSScreen.main?.visibleFrame.height ?? 900) - 230)
        let height = min(contentHeight ?? maximum, maximum)
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "gauge.with.dots.needle.67percent").symbolRenderingMode(.hierarchical).foregroundStyle(.indigo).font(.title2)
                VStack(alignment: .leading, spacing: 2) { Text("AI Limit").font(.headline); Text("계정별 남은 한도").font(.subheadline).foregroundStyle(.subdued) }
                Spacer()
                Button { Task { await model.coordinator.refresh() } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).keyboardShortcut("r").help("전체 새로고침 (⌘R)").accessibilityLabel("전체 새로고침")
                Button { model.showOverview = true; openSettings() } label: { Image(systemName: "square.grid.2x2") }.buttonStyle(.plain).help("사용량 대시보드").accessibilityLabel("사용량 대시보드").disabled(!model.canChangeAccount)
            }.padding(12)
            Divider()
            ScrollView {
                VStack(spacing: 8) {
                    if model.snapshot.providers.isEmpty {
                        Image(systemName: "link.badge.plus").font(.system(size: 32)).foregroundStyle(.subdued).padding(.top, 24)
                        Text("나의 AI, 한눈에").font(.title3.bold())
                        Text("개인 구독의 남은 한도를 연결하세요.\n동의 전에는 계정이나 기록을 읽지 않습니다.").multilineTextAlignment(.center).foregroundStyle(.subdued)
                        Button("서비스 연결") { model.showOverview = true; openSettings() }.buttonStyle(.borderedProminent).tint(.indigo).padding(.bottom, 24)
                    }
                    Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(0..<((accounts.count + columns - 1) / columns), id: \.self) { row in
                            GridRow {
                                ForEach(0..<columns, id: \.self) { column in
                                    let index = row * columns + column
                                    if index < accounts.count {
                                        let state = accounts[index]
                                        Button { model.navigate(to: .account(state.connectionID)); openSettings() } label: {
                                            MenuAccountCard(state: state).frame(width: columns == 1 ? 420 : 356, alignment: .leading)
                                        }.buttonStyle(.plain).accessibilityElement(children: .combine)
                                            .accessibilityHint("이 계정의 사용량 상세와 연결 관리 열기").disabled(!model.canChangeAccount)
                                    }
                                }
                            }
                        }
                    }
                    if let warning = model.sharingMessage { Label(warning, systemImage: "exclamationmark.shield").font(.subheadline).foregroundStyle(.subdued) }
                }.padding(10).frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { contentBottom = $0 }
            }.frame(height: height)
                .overlay(alignment: .bottom) {
                    if accounts.count > columns, contentBottom - height > 16 {
                        Label("아래에 계정이 더 있습니다", systemImage: "chevron.down").font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 6).background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25))).padding(.bottom, 8).allowsHitTesting(false)
                    }
                }
            UsageOverviewView(overview: model.snapshot.usageOverview,
                              hasLocalSource: model.settings.connections.contains { $0.localConsentedAt != nil && $0.localFolder != nil },
                              compact: true) {
                model.openLocalSetup(); openSettings()
            }.disabled(!model.canChangeAccount || model.settingsCorrupt)
                .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            HStack {
                Text(model.isOnline ? String(localized: "읽기 전용 · \(String(model.refreshMinutes))분 주기") : String(localized: "오프라인")).font(.subheadline).foregroundStyle(.subdued)
                Spacer()
                Button("위젯 안내") { model.showingLocalSetup = false; model.showingAppSettings = false; model.showingWidgetHelp = true; openSettings() }.buttonStyle(.plain)
                Button("종료") { NSApp.terminate(nil) }.buttonStyle(.plain)
            }.padding(10)
        }.frame(width: columns == 1 ? 440 : 740)
            .task { await model.coordinator.refresh(trigger: .activation) }
    }
    private func openSettings() {
        dismiss()
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }
}
