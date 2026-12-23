import HejoCore
import SwiftUI

struct VaultApprovalEntry: View {
    /// 채팅 안(`requestsOnly`)은 요청 알림·카드·결과만, 라이트 팝오버(`full`)는 금고 열기·승인 요청 버튼과 안내문까지 그린다.
    enum Style { case requestsOnly, full }
    /// 화면에 그리는 줄. 위에서부터 이 순서다.
    enum Row { case actions, consents, result, pending, guide }
    private let style: Style
    private let model: TerminalModel?
    let openVault: @MainActor () -> Void
    @Local private var showingLimits = false
    private let state: VaultApprovalState
    @Environment(\.palette) private var palette

    init(model: TerminalModel, style: Style = .requestsOnly) {
        self.style = style
        self.model = model
        state = model.vaultApproval
        self.openVault = model.openVault
    }

    init(openVault: @escaping @MainActor () -> Void, style: Style = .requestsOnly) {
        self.style = style
        model = nil
        state = VaultApprovalState()
        self.openVault = openVault
    }

    /// 지금 보일 줄. 승인 창이 열려 있는 동안에는 요청·카드·결과를 창이 대신 보인다.
    static func rows(style: Style, state: VaultApprovalState, hasHead: Bool, showingPanel: Bool) -> Set<Row> {
        var rows: Set<Row> = style == .full ? [.actions, .guide] : []
        guard !showingPanel else { return rows }
        if hasHead, state.items.contains(where: { $0.consent != nil }) { rows.insert(.consents) }
        if hasHead, state.consentOutcome != nil { rows.insert(.result) }
        if state.items.contains(where: { $0.consent == nil }) { rows.insert(.pending) }
        return rows
    }

    var body: some View {
        let rows = Self.rows(style: style, state: state, hasHead: model?.pluginClient != nil && model?.head != nil,
                             showingPanel: showingLimits)
        // 채팅 안에서는 줄마다 아래 여백을 갖는다. 보일 줄이 없으면 높이가 0이고, 승인 창을 붙인 이 바탕 뷰만 남는다.
        VStack(alignment: .leading, spacing: style == .full ? 4 : 0) {
            if rows.contains(.actions) { actions }
            // 카드 입력 허용은 헤드 채팅에 바로 카드로 띄운다. 다른 금고 요청은 아래 줄에서 패널로 연다.
            if rows.contains(.consents), let model, let client = model.pluginClient, let head = model.head?.profile {
                ForEach(state.items.filter { $0.consent != nil }) { item in
                    VaultConsentCard(item: item, client: client, head: head, state: state,
                                     displayName: { StaffNames.displayName(of: $0, model: model) })
                        .id(item.id)
                        .padding(.bottom, rowGap)
                }
            }
            if rows.contains(.result), let model, let head = model.head?.profile, let result = state.consentOutcome {
                let requester = VaultApprovalRequest.consentRequester(
                    profile: result.profile, head: head, displayName: StaffNames.displayName(of: result.profile, model: model))
                Label("카드 입력 허용 · \(requester) · \(result.text)",
                      systemImage: "creditcard")
                    .accessibilityIdentifier("chat.vault.consent.result")
                    .padding(.bottom, rowGap)
            }
            if rows.contains(.pending) { pending }
            if rows.contains(.guide) { Text(VaultApprovalGuide.text).foregroundStyle(palette.cardSubtle) }
        }
        .vaultApprovalSheet(isPresented: $showingLimits, model: model, state: state)
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.bottom, style == .full ? 6 : 0)
    }

    private var rowGap: CGFloat { style == .full ? 0 : 6 }

    private var actions: some View {
        HStack(spacing: 10) {
            Button(action: openVault) {
                Label("금고 열기", systemImage: "lock.shield")
            }
            .accessibilityIdentifier("chat.vault.open")
            .accessibilityHint("설정의 금고 탭을 엽니다. 직원 요청을 승인하지 않습니다.")
            Button {
                showingLimits.toggle()
            } label: {
                Label("직원 금고 · 승인 요청", systemImage: "lock.circle")
                    .foregroundStyle(palette.cardSubtle)
            }
            .accessibilityIdentifier("chat.vault.limits")
            .accessibilityHint("직원 금고를 직접 관리하거나 승인 요청을 확인합니다.")
        }
    }

    private var pending: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = Int(context.date.timeIntervalSince1970)
            if let item = state.items.first(where: { $0.expires > now && $0.consent == nil }) {
                HStack {
                    Label("\(item.profile) · \(VaultManager(rawValue: item.manager)?.title ?? item.manager) \(item.title) 요청",
                          systemImage: "lock.shield").bold()
                    Text("요청 만료까지 \(VaultApprovalRequest.remainingText(item.expires - now))").monospacedDigit()
                    Spacer()
                    Button("요청 확인 (\(state.pendingCount))") { showingLimits = true }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("chat.vault.pending")
                }
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .padding(.bottom, rowGap)
            }
        }
    }
}
