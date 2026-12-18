import AppKit
import SwiftUI

/// 서버 소유자가 터미널에서 시작한 등록과 확인만 처리한다.
struct VaultRegistrationView: View {
    let key: VaultDeviceKey
    let enrolling: Bool
    @Local private var replacement = false
    @Local private var state = VaultRegistrationState()
    @Local private var clipboard = VaultResponseCopy()
    @Local private var signing: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(enrolling ? "등록 전 기기 소유 확인" : "등록 확인").bold()
            Picker("확인할 내용", selection: $replacement) {
                Text(enrolling ? "새로 등록" : "현재 기기").tag(false)
                Text(enrolling ? "분실 기기 교체" : "교체 후 확인").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(signing != nil)
            .onChange(of: replacement) { _, _ in reset() }
            Text("서버의 HEJO 저장소에서 서버 프로필의 HERMES_HOME을 지정하고 실행하세요.")
            let command = enrolling ? (replacement ? "replace" : "register")
                                    : (replacement ? "verify-replacement" : "verify")
            Text(verbatim: "plugin/.venv/bin/python -I scripts/vault/device \(command)")
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if enrolling {
                Text("서버 소유자가 이 Mac의 공개키와 지문을 직접 대조한 뒤 아래에서 서명하세요. 폐기된 키는 다시 등록할 수 없습니다.")
                if replacement {
                    Text("교체하면 이전 기기의 승인이 폐기됩니다. 분실 기기 지문을 먼저 확인하세요.")
                }
                Text("터미널에서 성공을 확인한 뒤 기기와 요청을 다시 조회하세요.")
            } else {
                Text(replacement
                     ? "보관한 이전 지문과 이 Mac의 지문을 차례로 대조하세요. 이전 키가 폐기됐는지와 새 서명이 유효한지는 터미널에서 확인합니다."
                     : "이 Mac의 지문과 터미널에서 확인할 기기가 일치하는지 대조하세요.")
                Text("확인만 수행합니다. 기기를 변경하거나 잠금을 승인하거나 금고 자료를 복원하지 않습니다.")
                    .foregroundStyle(.secondary)
            }
            Text("터미널에서 코드를 발급한 뒤 60초 안에 서명 응답까지 제출하세요.")
                .font(.callout).bold()
            if let response = state.proof {
                HStack {
                    Button(state.copied == true ? "응답 복사됨" : "서명 응답 복사") {
                        state.copyResponse(to: clipboard)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("vault.registration.copyResponse")
                    Button("응답 지우기") { reset() }
                }
                Text(state.copied == false ? "복사하지 못했습니다. 다시 복사해 주세요."
                     : "같은 Mac의 발급 터미널에 붙여넣고 Enter를 누르세요. 입력 내용은 보이지 않습니다.")
                Text("이 창을 닫거나 응답이 만료되면 복사한 응답도 지워집니다. 대화에 공유하지 마세요.")
                    .font(.caption)
                DisclosureGroup("다른 기기의 터미널에 직접 입력할 응답 보기") {
                    Text(verbatim: response)
                        .font(.system(.caption, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                        .privacySensitive()
                }
            } else {
                TextField("터미널 확인 코드 (64자리)", text: $state.code)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .privacySensitive()
                    .disabled(state.busy)
                if let status = state.status {
                    Text(status).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if state.busy {
                    ProgressView("본인 인증 중").controlSize(.small)
                } else {
                    Button("이 Mac에서 확인 코드 서명") {
                        guard signing == nil else { return }
                        signing = Task { @MainActor in
                            await state.sign(key: key, enrolling: enrolling)
                            if !Task.isCancelled { signing = nil }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.canSign)
                }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in reset() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in reset() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in reset() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        signing?.cancel()
        signing = nil
        state.reset()
    }
}
