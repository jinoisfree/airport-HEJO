import SwiftUI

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
        VStack(spacing: 10) {
            HStack {
                Text("\(model.month) · \(rows.count)건").monospacedDigit()
                Spacer()
                Button("자금 이동 추가") { editor = Editor(row: [:]) }
                    .buttonStyle(.borderedProminent).disabled(accounts.isEmpty)
            }
            if rows.isEmpty {
                ContentUnavailableView(accounts.isEmpty ? "금융기관에서 계좌를 먼저 등록하세요" : "이 달에 자금 이동이 없습니다",
                                       systemImage: "arrow.left.arrow.right")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(rows, id: \.self) { item in
                            movement(item, accounts: accounts)
                        }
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
        return HStack(spacing: 10) {
            Text(String(LedgerDate.stamp(row).dropFirst(5))).font(.caption.monospaced())
            VStack(alignment: .leading, spacing: 3) {
                Text([kind?.title ?? row["kind"], row["merchant"]].compactMap { $0 }
                    .filter { !$0.isEmpty }.joined(separator: " · ")).bold()
                Text(detail(row, accounts: accounts)).font(.caption).foregroundStyle(palette.dim)
            }
            Spacer()
            Text(amount(row, accounts: accounts)).monospacedDigit().strikethrough(suppressed)
            if let income = DepositIncome(row) {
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
                }
            }
            if kind == .purchase && !suppressed {
                Button("환불") {
                    editor = Editor(row: ["kind": "refund", "original_id": row["id"] ?? "",
                        "account_id": row["account_id"] ?? "", "merchant": row["merchant"] ?? "",
                        "amount": row["amount"] ?? "", "occurred_at": Date.now.ISO8601Format()])
                }
            }
            if MovementDraft.editable(row) {
                Button("수정") { editor = Editor(row: row) }
                Button("삭제…", role: .destructive) { deleting = row }
            }
        }
        .padding(10).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private func detail(_ row: MovementDraft.Row, accounts: [MovementDraft.Row]) -> String {
        var parts = ["account_id", "peer_id"].compactMap { key in
            accounts.first { $0["id"] == row[key] }?["name"]
        }
        if let months = row["installments"], months != "1" { parts.append("\(months)개월") }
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
