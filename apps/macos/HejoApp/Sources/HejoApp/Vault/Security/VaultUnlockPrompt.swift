import AppKit
import SwiftUI

struct VaultUnlockInput {
    var password = ""
    private(set) var finished = false

    var canConfirm: Bool {
        !finished && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func consume() -> String? {
        guard canConfirm else { return nil }
        defer { discard() }
        return password
    }

    mutating func discard() {
        password = ""
        finished = true
    }
}

struct VaultUnlockPrompt: View {
    let profile: String
    let manager: String
    let onConfirm: (String) -> Void
    let onCancel: () -> Void
    @Local private var input = VaultUnlockInput()
    private var workspace: NotificationCenter { NSWorkspace.shared.notificationCenter }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let target = VaultManager(rawValue: manager), !profile.isEmpty {
                Label("\(target.title) 잠금 해제", systemImage: "lock.shield").font(.title2.bold())
                Text(target.unlockWarning(profile: profile))
                Text("Mac 확인과 관리자 인증은 별개입니다. 로그인과 추가 인증은 \(target.title) 공식 화면에서 직접 진행하세요.")
                Text("입력한 비밀번호는 이 직원의 Hermes 서버로 전송됩니다. 잠금 해제 기간은 관리자의 만료 정책을 따르며 작업 종료 시 자동으로 잠기지 않습니다.")
                    .foregroundStyle(.secondary)
                SecureField("마스터 비밀번호", text: $input.password)
                    .textFieldStyle(.roundedBorder)
                    .disabled(input.finished)
            } else {
                Text("직원과 관리자를 확인할 수 없습니다.")
            }
            HStack {
                Spacer()
                Button("취소", action: cancel).keyboardShortcut(.cancelAction)
                Button("잠금 해제") {
                    if let password = input.consume() { onConfirm(password) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!input.canConfirm || VaultManager(rawValue: manager) == nil || profile.isEmpty)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 450).privacySensitive()
        .interactiveDismissDisabled()
        .onChange(of: profile) { cancel() }
        .onChange(of: manager) { cancel() }
        .onReceive(workspace.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in cancel() }
        .onReceive(workspace.publisher(for: NSWorkspace.willSleepNotification)) { _ in cancel() }
        .onReceive(workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in cancel() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { _ in cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in cancel() }
        .onDisappear { input.discard() }
    }

    private func cancel() {
        guard !input.finished else { return }
        input.discard()
        onCancel()
    }
}
