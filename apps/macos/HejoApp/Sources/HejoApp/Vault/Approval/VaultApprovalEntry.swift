import SwiftUI

/// 서버가 사용자 재인증을 검증할 수 있을 때까지 금고 창만 연다.
/// 일반 승인 카드의 대기 항목이나 채팅 본문을 전달받지 않는다.
struct VaultApprovalEntry: View {
    let openVault: @MainActor () -> Void
    @Local private var showingLimits = false
    @Environment(\.palette) private var palette

    init(model: TerminalModel) {
        self.init(openVault: model.openVault)
    }

    init(openVault: @escaping @MainActor () -> Void) {
        self.openVault = openVault
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button(action: openVault) {
                    Label("HEJO Vault 열기", systemImage: "lock.shield")
                }
                .accessibilityIdentifier("chat.vault.open")
                .accessibilityHint("직접 관리할 금고 창을 엽니다. 직원 요청을 승인하지 않습니다.")
                Button {
                    showingLimits.toggle()
                } label: {
                    Label("직원 금고 요청 승인 불가", systemImage: "info.circle")
                        .foregroundStyle(palette.cardSubtle)
                }
                .accessibilityIdentifier("chat.vault.limits")
                .accessibilityHint("금고 승인 제한과 결제 승인 방법, 잠금 해제 범위를 확인합니다.")
                .popover(isPresented: $showingLimits) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("HEJO Vault 사용 범위").font(.headline)
                        Text("서버가 요청별로 사용자 재인증을 확인할 수 없어 직원의 금고 요청을 승인할 수 없습니다. 금고 창에서 직원을 선택해 직접 관리하세요.")
                        Text("Hermes 결제는 요청한 직원의 대화에서 일반 승인 카드를 확인하세요. 금고를 열거나 채팅에 답해도 결제는 승인되지 않습니다.")
                        Text("Hermes의 브라우저 도구는 별도 확인 없이 로그인 목록을 조회하고 입력할 수 있습니다. 잠금을 풀면 같은 프로필의 다른 세션도 금고를 사용할 수 있습니다.")
                    }
                    .font(.body)
                    .foregroundStyle(.primary)
                    .frame(width: 300)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding()
                }
            }
            Text("비밀번호와 카드 정보는 채팅에 쓰지 말고 금고 창에서만 입력하세요.")
                .foregroundStyle(palette.cardSubtle)
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }
}
