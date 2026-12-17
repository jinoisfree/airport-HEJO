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
        HStack(spacing: 10) {
            Button(action: openVault) {
                Label("HEJO Vault 열기", systemImage: "lock.shield")
            }
            .accessibilityIdentifier("chat.vault.open")
            Button {
                showingLimits.toggle()
            } label: {
                Label("금고 요청 승인 불가", systemImage: "info.circle")
                    .foregroundStyle(palette.cardSubtle)
            }
            .accessibilityHint("금고 승인과 잠금 해제 범위 안내")
            .popover(isPresented: $showingLimits) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("HEJO Vault 사용 범위").font(.headline)
                    Text("서버에서 사용자 재인증을 확인할 수 없어 직원의 금고 요청을 승인할 수 없습니다. 금고를 열어 직접 작업하세요.")
                    Text("채팅에 비밀번호나 카드 정보를 입력하지 마세요. Hermes 결제 요청은 해당 직원의 일반 승인 카드에서 확인하세요.")
                    Text("Hermes의 브라우저 도구는 별도 확인 없이 로그인 목록을 조회하고 입력할 수 있습니다. 잠금을 풀면 같은 프로필의 다른 세션도 금고를 사용할 수 있습니다.")
                }
                .font(.body)
                .lineLimit(nil)
                .foregroundStyle(.primary)
                .frame(width: 300)
                .fixedSize(horizontal: false, vertical: true)
                .padding()
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }
}
