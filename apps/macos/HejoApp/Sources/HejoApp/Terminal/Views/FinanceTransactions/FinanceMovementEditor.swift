import SwiftUI

struct FinanceMovementEditor: View {
    let model: FinanceModel
    @Local private var draft: MovementDraft
    @Local private var failed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    init(model: FinanceModel, row: MovementDraft.Row) {
        self.model = model
        let bank = row["type"] == "inbox" && FinanceInboxView.Entry(row: row).isBank
        _draft = Local(wrappedValue: MovementDraft(row: row, month: model.month, bank: bank))
    }

    private var accounts: [MovementDraft.Row] { model.items("account") }
    private var source: String? { accounts.first { $0["id"] == draft.account }?["kind"] }

    var body: some View {
        let request = draft.request(accounts: accounts)
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.editing ? "자금 이동 수정" : "자금 이동 추가").font(.headline)
            Form {
                Picker("유형", selection: $draft.kind) {
                    ForEach(draft.kinds, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: draft.kind) {
                    draft.account = ""
                    draft.peer = ""
                    draft.original = ""
                    draft.months = "1"
                    draft.used = ""
                    draft.points = ""
                }
                DatePicker("한국 시각", selection: $draft.instant)
                    .environment(\.timeZone, LedgerDate.zone).disabled(draft.isInbox)
                accountPicker(draft.kind.destination == nil ? "계좌" : "출금 은행",
                              $draft.account, kinds: draft.kind.sources)
                    .onChange(of: draft.account) { previous, _ in
                        if draft.peer == draft.account { draft.peer = "" }
                        draft.original = ""
                        if previous.isEmpty && draft.isInbox { return }
                        draft.months = "1"
                        draft.points = ""
                        draft.used = ""
                    }
                if let destination = draft.kind.destination {
                    accountPicker("대상", $draft.peer, kinds: [destination], excluding: draft.account)
                }
                if draft.kind == .refund { purchases }
                TextField("가맹점 · 선택", text: $draft.merchant)
                TextField(amountLabel, text: $draft.amount)
                    .disabled(draft.isInbox && !(draft.row["amount"] ?? "").isEmpty)
                if draft.kind == .purchase {
                    if source == "credit" {
                        TextField("할부 개월", text: $draft.months, prompt: Text("일시불은 1"))
                    }
                    accountPicker("함께 쓴 포인트", $draft.points, kinds: ["points"], empty: "사용 안 함")
                        .onChange(of: draft.points) { previous, _ in
                            if !previous.isEmpty { draft.used = "" }
                        }
                    if !draft.points.isEmpty { TextField("사용 포인트", text: $draft.used) }
                } else if draft.kind == .refund {
                    TextField("반환 포인트", text: $draft.used, prompt: Text("전액 환불 시 잔여 포인트 자동 반환"))
                }
            }
            Text("금액과 포인트는 쉼표 없이 양의 정수로 입력하세요. 계좌는 금융기관에서 등록할 수 있습니다.")
                .font(.caption).foregroundStyle(palette.dim)
            if failed, let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("저장") {
                    guard let request else { return }
                    Task {
                        if await model.run(request) != nil { dismiss() }
                        else { failed = true }
                    }
                }.keyboardShortcut(.defaultAction).disabled(request == nil)
            }
        }
        .padding(22).frame(width: 510)
        .background(palette.room).foregroundStyle(palette.ink).disabled(model.busy)
        .interactiveDismissDisabled(model.busy)
    }

    private var amountLabel: String {
        if draft.kind == .purchase { return "포인트 제외 결제액(원)" }
        if draft.kind == .refund { return "환불액(원)" }
        return draft.kind.sources == ["points"] ? "포인트" : "금액(원)"
    }

    private var purchases: some View {
        Picker("원거래", selection: $draft.original) {
            Text("구매 선택").tag("")
            ForEach(model.items("movement").filter {
                $0["kind"] == "purchase" && $0["account_id"] == draft.account &&
                $0["suppressed"] != "true" && $0["id"] != draft.row["id"]
            }, id: \.self) { row in
                Text("\(LedgerDate.stamp(row)) · \(row["merchant"] ?? "") · \(payment(row))")
                    .tag(row["id"] ?? "")
            }
        }
    }

    private func accountPicker(_ label: String, _ selection: Binding<String>, kinds: [String],
                               excluding: String = "", empty: String = "선택") -> some View {
        Picker(label, selection: selection) {
            Text(empty).tag("")
            ForEach(accounts.filter { kinds.contains($0["kind"] ?? "") && $0["id"] != excluding },
                    id: \.self) { account in
                Text(account["name"] ?? "").tag(account["id"] ?? "")
            }
        }
    }
}
