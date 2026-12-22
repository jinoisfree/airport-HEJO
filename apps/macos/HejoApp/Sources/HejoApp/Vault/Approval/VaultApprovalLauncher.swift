import SwiftUI

/// 설정 > 금고에서 승인 창을 열 수 있는 조건. 채팅의 요청 알림 줄이 보이는 조건과 같다(넓히지 않는다).
enum VaultApprovalAccess {
    static let unavailable = "헤드 대화를 연 상태에서 쓸 수 있어요"

    static func isAllowed(connected: Bool, headAssigned: Bool, headSelected: Bool, readOnly: Bool) -> Bool {
        connected && headAssigned && headSelected && !readOnly
    }

    @MainActor static func isAllowed(_ model: TerminalModel) -> Bool {
        isAllowed(connected: model.phase.isConnected && model.pluginClient != nil, headAssigned: model.head?.isAssigned == true,
                  headSelected: model.isHeadSelected, readOnly: model.isHeadSpaceReadOnly)
    }
}

/// 설정 > 금고 탭 머리의 안내문과 **승인 요청 · 기기 관리** 버튼. 채팅의 **요청 확인**과 같은 승인 창을 연다.
struct VaultApprovalLauncher: View {
    let model: TerminalModel

    var body: some View {
        // 연결·헤드가 바뀌어 승인 상태가 교체되면 채팅과 같이 창까지 새로 만든다.
        VaultApprovalLauncherContent(model: model, state: model.vaultApproval)
            .id(ObjectIdentifier(model.vaultApproval))
            .id(model.avatars.generation)
    }
}

private struct VaultApprovalLauncherContent: View {
    let model: TerminalModel
    let state: VaultApprovalState
    @Local private var showing = false

    var body: some View {
        let allowed = VaultApprovalAccess.isAllowed(model)
        VaultApprovalGuide(allowed: allowed) { showing = true }
            .vaultApprovalSheet(isPresented: $showing, model: model, state: state)
            .onChange(of: allowed) { _, allowed in if !allowed { showing = false } }
    }
}

/// 안내문과 버튼의 모양. 터미널에 잇기 전에는 버튼이 꺼진 채로 보인다.
struct VaultApprovalGuide: View {
    static let text = "비밀번호와 카드 정보는 채팅에 쓰지 말고 금고의 보호된 입력란에만 입력하세요."
    let allowed: Bool
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(Self.text)
                .foregroundStyle(palette.dim)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                Button("승인 요청 · 기기 관리", action: open)
                    .buttonStyle(.bordered)
                    .disabled(!allowed)
                    .accessibilityIdentifier("settings.vault.approvals")
                    .accessibilityHint("직원 금고를 직접 관리하거나 승인 요청을 확인합니다.")
                if !allowed {
                    Text(VaultApprovalAccess.unavailable).font(.caption).foregroundStyle(palette.dim)
                }
            }
            .fixedSize()
        }
        .font(.callout)
    }
}
