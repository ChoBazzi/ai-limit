import SwiftUI
import AppKit

struct AppSettingsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("알림과 자동 실행").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                Text("한도 알림").font(.headline)
                Toggle("임박·소진 — 10% 이하로 남거나 모두 쓰면", isOn: Binding(get: { model.settings.alertWarnings }, set: { model.setAlerts(warnings: $0) }))
                Toggle("리셋·회복 — 임박·소진한 한도를 다시 쓸 수 있으면", isOn: Binding(get: { model.settings.alertRecoveries }, set: { model.setAlerts(recoveries: $0) }))
                if model.alertsBlocked {
                    notice("macOS에서 AI Limit 알림이 꺼져 있습니다.", action: "알림 설정 열기") { model.openAlertSettings() }
                }
                Text("모든 계정에 적용하며 한 단계마다 한 번만 알립니다. 켤 때 이미 임박·소진한 한도는 알리지 않습니다. 알림에는 계정 이름과 남은 비율이 표시됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(model.settingsCorrupt || model.terminating || model.updatingAlerts)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("자동 실행").font(.headline)
                Toggle("로그인할 때 AI Limit 실행", isOn: Binding(get: { model.loginItemStatus != .off }, set: { model.setLaunchAtLogin($0) }))
                if model.loginItemStatus == .needsApproval {
                    notice("시스템 설정의 로그인 항목에서 AI Limit을 허용해야 실행됩니다.", action: "로그인 항목 열기") { model.openLoginItemSettings() }
                }
                Text("현재 위치의 앱을 등록합니다. 앱을 옮기거나 다시 설치했다면 껐다가 다시 켜세요.")
                    .font(.caption).foregroundStyle(.secondary)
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
    private func notice(_ text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Button(action, action: perform)
        }.font(.callout)
    }
}
