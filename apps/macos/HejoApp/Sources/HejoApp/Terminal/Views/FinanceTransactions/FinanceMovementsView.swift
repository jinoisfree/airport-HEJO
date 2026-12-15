import SwiftUI
import HejoCore

struct DepositTransferMenu: View {
    let model: FinanceModel
    let deposit: MovementDraft.Row
    let accounts: [MovementDraft.Row]
    @Local private var selection: DepositIncome.Transfer? = nil

    var body: some View {
        if let income = DepositIncome(deposit), !income.excluded {
            let choices = income.transfers(accounts: accounts)
            Menu("본인 이체") {
                Text("출금 계좌 선택")
                ForEach(choices, id: \.command) { choice in
                    Button(choice.source) { selection = choice }
                }
            }
            .fixedSize()
            .disabled(choices.isEmpty || model.busy)
            .help(choices.isEmpty ? "다른 은행 계좌를 먼저 등록하세요" : "출금 계좌 선택")
            .alert("본인 이체로 기록할까요?", isPresented: Binding(
                get: { selection != nil }, set: { if !$0 { selection = nil } }
            ), presenting: selection) { choice in
                Button("이체로 기록") { Task { await model.run(choice.command) } }
                Button("취소", role: .cancel) {}
            } message: { choice in
                Text("\(FinanceInboxLinks.summary(deposit, accounts))\n\(choice.source)에서 같은 시각에 같은 금액이 출금된 것으로 기록하고 이 입금을 수입에서 제외합니다. 받은편지함의 전체 자금 이동에서 연결을 해제할 수 있습니다.")
            }
        }
    }
}

struct FinanceMovementsView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var editor: Editor? = nil
    @Local private var deleting: MovementDraft.Row? = nil

    private struct Editor: Identifiable {
        let id = UUID()
        let row: MovementDraft.Row
    }

    var body: some View {
        let rows = model.items("movement").filter { LedgerDate.stamp($0).hasPrefix(model.month) }
        let accounts = model.items("account")
        let active = MovementDraft.activeAccounts(accounts)
        VStack(spacing: 10) {
            HStack {
                Text("\(model.month) · \(rows.count)건").monospacedDigit()
                Spacer()
                Button("자금 이동 추가") { model.showAddTransaction = true }
                    .buttonStyle(.borderedProminent).disabled(active.isEmpty || model.busy)
            }
            if rows.isEmpty {
                ContentUnavailableView(active.isEmpty ? "계좌 · 카드 관리에서 계좌를 등록하거나 복원하세요" : "이 달에 자금 이동이 없습니다",
                                       systemImage: "arrow.left.arrow.right")
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(rows, id: \.self) { item in
                        movement(item, accounts: accounts)
                    }
                }
            }
        }
        .sheet(item: $editor) { FinanceMovementEditor(model: model, row: $0.row) }
        .alert("자금 이동을 삭제할까요?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button("삭제", role: .destructive) {
                Task { await model.run(["action": "movement_delete", "id": item["id"] ?? ""]) }
            }
            Button("닫기", role: .cancel) {}
        } message: { item in
            Text("\(LedgerDate.stamp(item)) · \(detail(item, accounts: accounts)) · \(amount(item, accounts: accounts))\n삭제하면 잔액을 다시 계산합니다. 복구할 수 없습니다.")
        }
    }

    private func movement(_ row: MovementDraft.Row, accounts: [MovementDraft.Row]) -> some View {
        let kind = MovementKind(rawValue: row["kind"] ?? "")
        let suppressed = row["suppressed"] == "true"
        let archived = accounts.contains { account in
            account["archived"] == "true" && ["account_id", "peer_id", "points_id"].contains {
                row[$0] == account["id"]
            }
        }
        return HStack(spacing: 10) {
            Text(String(LedgerDate.stamp(row).dropFirst(5))).font(.caption.monospaced())
            VStack(alignment: .leading, spacing: 3) {
                Text([kind?.title ?? row["kind"], row["merchant"]].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: " · ")).bold()
                Text(detail(row, accounts: accounts)).font(.caption).foregroundStyle(palette.dim)
            }
            Spacer()
            Text(amount(row, accounts: accounts)).monospacedDigit().strikethrough(suppressed)
            if kind == .deposit, row["income_kind"] == "refund", !suppressed,
               (row["link_id"] ?? "").isEmpty, let id = row["id"] {
                Menu("환급금") {
                    Button("분류 취소") {
                        Task { await model.run(["action": "income", "id": id, "income_kind": "unclassified"]) }
                    }
                }.fixedSize()
            } else if let income = DepositIncome(row) {
                if income.excluded {
                    Text("수입 제외").font(.caption).foregroundStyle(palette.dim)
                } else {
                    Picker("수입 분류", selection: Binding(
                        get: { income.kind },
                        set: { selection in
                            guard let request = income.request(selection) else { return }
                            Task { await model.run(request) }
                        }
                    )) {
                        ForEach(DepositIncome.Kind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize().disabled(model.busy)
                    DepositTransferMenu(model: model, deposit: row, accounts: accounts)
                }
            }
            if kind == .purchase && !suppressed && !archived {
                Button("환불") {
                    editor = Editor(row: ["kind": "refund", "original_id": row["id"] ?? "",
                        "account_id": row["account_id"] ?? "", "merchant": row["merchant"] ?? "",
                        "amount": row["amount"] ?? "", "occurred_at": Date.now.ISO8601Format()])
                }
            }
            if MovementDraft.editable(row) {
                Button("수정") { editor = Editor(row: row) }
                    .disabled(archived).help(archived ? "보관한 금융수단을 먼저 복원하세요" : "거래 수정")
                Button("삭제…", role: .destructive) { deleting = row }
            }
            FinanceAskMenu(kind: .movement, id: row["id"],
                           label: "자금 이동 · \(LedgerDate.stamp(row).prefix(10)) · \(kind?.title ?? row["kind"] ?? "") \(amount(row, accounts: accounts))")
        }
        .padding(10).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private func detail(_ row: MovementDraft.Row, accounts: [MovementDraft.Row]) -> String {
        var parts = ["account_id", "peer_id"].compactMap { key in
            accounts.first { $0["id"] == row[key] }?["name"]
        }
        if let months = row["installments"], months != "1" { parts.append("\(months)개월") }
        if let bucket = FinanceBucket(rawValue: row["bucket"] ?? ""), bucket != .unassigned {
            parts.append(bucket.movementTitle)
        }
        if row["eligible"] == "false" { parts.append("실적 제외") }
        if let points = row["points_amount"], points != "0" {
            let name = accounts.first { $0["id"] == row["points_id"] }?["name"] ?? "포인트"
            parts.append("\(name) \(points)P")
        }
        if !(row["link_id"] ?? "").isEmpty {
            parts.append(row["suppressed"] == "true" ? "연결 · 중복 제외" : "연결")
        } else if !(row["inbox_id"] ?? "").isEmpty { parts.append("수신") }
        return parts.joined(separator: " · ")
    }

    private func amount(_ row: MovementDraft.Row, accounts: [MovementDraft.Row]) -> String {
        let points = accounts.first { $0["id"] == row["account_id"] }?["kind"] == "points"
        let value = row[row["kind"] == "adjustment" ? "delta" : "amount"] ?? ""
        return (Int(value)?.formatted() ?? value) + (points ? "P" : "원")
    }
}
