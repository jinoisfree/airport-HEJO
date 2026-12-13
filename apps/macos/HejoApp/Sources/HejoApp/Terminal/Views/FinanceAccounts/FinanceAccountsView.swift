import SwiftUI

struct FinanceAccountDraft: Identifiable {
    let id = UUID()
    let original: [String: String]
    let comparing: Bool
    var name: String
    var kind: String
    var source: String
    var opening: String
    var openedAt = Date()
    var linked: String
    var closeDay: Int
    var dueDay: Int
    var actual = ""

    init(_ row: [String: String] = [:], comparing: Bool = false) {
        original = row
        self.comparing = comparing
        name = row["name"] ?? ""
        kind = row["kind"] ?? "bank"
        source = row["source"] ?? ""
        opening = row["opening"] ?? "0"
        linked = row["linked_id"] ?? ""
        closeDay = Int(row["close_day"] ?? "") ?? 1
        dueDay = Int(row["due_day"] ?? "") ?? 1
    }

    var unit: String { kind == "points" ? "P" : "원" }
    var balanceLabel: String { kind == "credit" ? "미결제액" : "잔액" }
    var canLink: Bool { ["credit", "debit", "wallet"].contains(kind) }
    var bankSources: [String] { kind == "bank" ? ["토스뱅크", "신한은행", "KB국민은행"] : [] }

    private func amount(_ value: String) -> Int? {
        guard let number = Int(value), value.range(of: #"^-?[0-9]{1,18}$"#, options: .regularExpression) != nil,
              number >= 0 || kind == "bank" else { return nil }
        return number
    }

    var difference: Int? {
        guard let actual = amount(actual), let balance = Int(original["balance"] ?? "") else { return nil }
        let change = actual.subtractingReportingOverflow(balance)
        return change.overflow ? nil : change.partialValue
    }

    var command: [String: String]? {
        if comparing {
            guard kind != "debit", let key = original["id"], let expected = original["balance"],
                  let difference, difference != 0 else { return nil }
            return ["action": "reconcile", "account_id": key, "expected": expected, "actual": actual]
        }
        let alias = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty, kind != "debit" || !linked.isEmpty else { return nil }
        var fields = ["action": "account", "name": alias,
                      "source": source.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let key = original["id"] {
            fields["id"] = key
        } else {
            guard let initial = amount(kind == "debit" ? "0" : opening) else { return nil }
            fields["opening"] = String(initial)
            fields["kind"] = kind
            fields["opened_at"] = openedAt.ISO8601Format()
        }
        if canLink { fields["linked_id"] = linked }
        if kind == "credit" {
            guard (1...31).contains(closeDay), (1...31).contains(dueDay) else { return nil }
            fields["close_day"] = String(closeDay)
            fields["due_day"] = String(dueDay)
        }
        return fields
    }
}

struct FinanceAccountsView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var editing: FinanceAccountDraft? = nil
    private var accounts: [[String: String]] { model.items("account") }
    private var banks: [[String: String]] { accounts.filter { $0["kind"] == "bank" } }
    private let labels = ["bank": "은행", "credit": "신용카드", "debit": "체크카드", "wallet": "페이머니", "points": "포인트"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("현재 잔액과 미결제액").font(.headline)
                Spacer()
                Button("계좌 등록…") { editing = FinanceAccountDraft() }
            }
            if accounts.isEmpty {
                Text("은행 계좌를 먼저 등록하면 체크카드와 연결할 수 있습니다.").foregroundStyle(palette.dim)
            }
            ScrollView {
                ForEach(accounts, id: \.self) { row in
                    let account = FinanceAccountDraft(row)
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(labels[account.kind] ?? account.kind) · \(account.name)").font(.headline)
                            if !account.source.isEmpty {
                                Text(account.kind == "bank" ? "계좌 출처 \(account.source)" : "단축어 출처 \(account.source)")
                            }
                            if let bank = banks.first(where: { $0["id"] == account.linked }) {
                                Text("연결 은행 \(bank["name"] ?? "")")
                            }
                            if account.kind == "credit" {
                                Text("매월 \(account.closeDay)일 마감 · 다음 달 \(account.dueDay)일 납부")
                            }
                        }.lineLimit(1)
                        Spacer()
                        if account.kind != "debit" {
                            Text("\(account.balanceLabel) \(row["balance"] ?? "—")\(account.unit)").monospacedDigit()
                            Button("대조…") { editing = FinanceAccountDraft(row, comparing: true) }
                        } else {
                            Text("연결 은행에서 대조").foregroundStyle(palette.dim)
                        }
                        Button("편집…") { editing = account }
                    }
                    .padding(12).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }.padding(4)
        .sheet(item: $editing) { draft in
            AccountEditor(model: model, banks: banks, labels: labels, draft: draft)
        }
    }
}

private struct AccountEditor: View {
    let model: FinanceModel
    let banks: [[String: String]]
    let labels: [String: String]
    @Local var draft: FinanceAccountDraft
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if draft.comparing {
                Text("\(draft.name) · \(draft.balanceLabel) 대조").font(.headline)
                Text("장부 \(draft.original["balance"] ?? "")\(draft.unit)")
                TextField("실제 \(draft.balanceLabel) (\(draft.unit))", text: $draft.actual)
                if let delta = draft.difference {
                    Text(delta == 0 ? "장부와 일치합니다." : "조정 이력에 \(delta > 0 ? "+" : "")\(delta)\(draft.unit)을 기록합니다.")
                } else {
                    Text("현재 확인한 금액을 정수로 입력하세요.")
                }
            } else {
                accountForm
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.comparing ? "차액 조정" : "저장") {
                    guard let fields = draft.command else { return }
                    Task { if await model.run(fields) != nil { dismiss() } }
                }.disabled(draft.command == nil)
            }
        }
        .disabled(model.busy)
        .padding(22).frame(width: 460).background(palette.room).foregroundStyle(palette.ink)
    }

    @ViewBuilder private var accountForm: some View {
        let isNew = draft.original["id"] == nil
        Text(isNew ? "계좌 등록" : "계좌 편집").font(.headline)
        Text("실제 계좌번호나 카드번호는 입력하지 마세요. 연결 변경은 기존 거래에 영향을 주지 않습니다.")
            .foregroundStyle(palette.dim)
        Form {
            Picker("종류", selection: $draft.kind) {
                ForEach(["bank", "credit", "debit", "wallet", "points"], id: \.self) { key in
                    Text(labels[key] ?? key).tag(key)
                }
            }.disabled(!isNew)
            TextField("별칭", text: $draft.name)
            if draft.kind == "bank" {
                HStack {
                    TextField("계좌 출처 (선택)", text: $draft.source)
                    Menu("은행 선택") {
                        ForEach(draft.bankSources, id: \.self) { bank in
                            Button(bank) { draft.source = bank }
                        }
                    }.fixedSize()
                }
            } else {
                TextField("단축어 출처 (선택)", text: $draft.source)
            }
            if isNew {
                DatePicker("기준 시각", selection: $draft.openedAt, displayedComponents: [.date, .hourAndMinute])
                if draft.kind != "debit" {
                    TextField("기초 \(draft.balanceLabel) (\(draft.unit))", text: $draft.opening)
                }
            }
            if draft.canLink {
                Picker("연결 은행", selection: $draft.linked) {
                    Text(draft.kind == "debit" ? "은행 선택 필수" : "연결 안 함").tag("")
                    ForEach(banks, id: \.self) { bank in
                        Text(bank["name"] ?? "").tag(bank["id"] ?? "")
                    }
                }
            }
            if draft.kind == "credit" {
                Stepper("매월 \(draft.closeDay)일 마감", value: $draft.closeDay, in: 1...31)
                Stepper("다음 달 \(draft.dueDay)일 납부", value: $draft.dueDay, in: 1...31)
            }
        }
        if draft.kind == "bank" {
            Text("계좌 출처에는 실제 은행명을 선택하거나 입력하세요. 같은 출처의 계좌가 여럿이면 자동으로 반영되지 않습니다.\n단축어에서 신한 SOL뱅크의 출처는 ‘신한은행’, 토스 앱의 출처는 ‘토스’로 설정하세요. 토스 알림은 실제 은행명이 확인될 때만 입출금 내용 앞에 은행명을 붙이세요.")
                .font(.callout).foregroundStyle(palette.dim).fixedSize(horizontal: false, vertical: true)
        }
        if draft.kind == "debit" && banks.isEmpty {
            Text("체크카드를 연결할 은행 계좌를 먼저 등록하세요.")
        }
    }
}
