import SwiftUI
import AppKit
import AILimitCore

struct AppSettingsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("앱 설정").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                Picker("자동 갱신 주기", selection: $model.settings.refreshMinutes) {
                    ForEach(ConnectionSettings.refreshIntervals, id: \.self) { Text("\($0)분").tag($0) }
                }.font(.headline).pickerStyle(.segmented).onChange(of: model.settings.refreshMinutes) { model.persistPreferences() }
                Text("저전력 모드에서는 10분 이상 간격으로 조회하고, 오프라인에서는 연결될 때까지 기다립니다.")
                    .font(.subheadline).foregroundStyle(.subdued)
            }.disabled(model.settingsCorrupt || model.terminating)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("한도 알림").font(.headline)
                Toggle("임박·소진 — 10% 이하로 남거나 모두 쓰면", isOn: Binding(get: { model.settings.alertWarnings }, set: { model.setAlerts(warnings: $0) }))
                Toggle("리셋·회복 — 임박·소진한 한도를 다시 쓸 수 있으면", isOn: Binding(get: { model.settings.alertRecoveries }, set: { model.setAlerts(recoveries: $0) }))
                if model.alertsBlocked {
                    notice(String(localized: "macOS에서 AI Limit 알림이 꺼져 있습니다."), action: String(localized: "알림 설정 열기")) { model.openAlertSettings() }
                }
                Text("모든 계정에 적용하며 한 단계마다 한 번만 알립니다. 켤 때 이미 임박·소진한 한도는 알리지 않습니다. 알림에는 계정 이름과 남은 비율이 표시됩니다.")
                    .font(.subheadline).foregroundStyle(.subdued)
            }.disabled(model.settingsCorrupt || model.terminating || model.updatingAlerts)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("자동 실행").font(.headline)
                Toggle("로그인할 때 AI Limit 실행", isOn: Binding(get: { model.loginItemStatus != .off }, set: { model.setLaunchAtLogin($0) }))
                if model.loginItemStatus == .needsApproval {
                    notice(String(localized: "시스템 설정의 로그인 항목에서 AI Limit을 허용해야 실행됩니다."), action: String(localized: "로그인 항목 열기")) { model.openLoginItemSettings() }
                }
                Text("현재 위치의 앱을 등록합니다. 앱을 옮기거나 다시 설치했다면 껐다가 다시 켜세요.")
                    .font(.subheadline).foregroundStyle(.subdued)
            }.disabled(model.terminating)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("버전과 진단").font(.headline)
                HStack(spacing: 10) {
                    Text("AI Limit \(AppModel.version)").monospacedDigit()
                    updateStatus
                    Spacer()
                    Button("업데이트 확인") { Task { await model.checkForUpdate() } }.disabled(model.updateStatus == .checking)
                    Button("진단 기록 내보내기…") { model.exportDiagnostics() }
                }
                Text("업데이트는 누를 때만 GitHub에서 확인하며 설치하지 않습니다. 진단 기록에는 앱을 켠 뒤의 요청 주소·상태 코드·응답 항목 이름만 담고, 토큰·계정 이름·사용량 값은 담지 않습니다.")
                    .font(.subheadline).foregroundStyle(.subdued)
            }.disabled(model.terminating)
            if let message = model.appSettingsMessage {
                Label(message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            Spacer(minLength: 0)
            HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 520)
            .task { await model.refreshAppSettingsStatus() }
            // Returning from System Settings may have changed either permission.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await model.refreshAppSettingsStatus() }
            }
    }
    @ViewBuilder private var updateStatus: some View {
        switch model.updateStatus {
        case .idle: EmptyView()
        case .checking: ProgressView().controlSize(.small)
        case .unpublished: Text("공개된 버전 없음").foregroundStyle(.subdued)
        case .current: Text("최신 버전").foregroundStyle(.subdued)
        case .available(let release): Link("\(release.version) 받기", destination: release.page)
        case .failed: Text("확인 실패").foregroundStyle(.orange)
        }
    }
    private func notice(_ text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Button(action, action: perform)
        }.font(.callout)
    }
}
