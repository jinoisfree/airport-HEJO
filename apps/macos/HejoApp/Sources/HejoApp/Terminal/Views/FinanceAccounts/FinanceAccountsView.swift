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
    var threshold: String
    var weekendEarly: Bool
    var actual = ""

    init(_ row: [String: String] = [:], comparing: Bool = false) {
        original = row
        self.comparing = comparing
        name = row["name"] ?? ""
        kind = row["kind"] ?? "bank"
        source = row["source"] ?? ""
        opening = row["opening"] ?? "0"
        linked = row["linked_id"] ?? ""
        closeDay = Int(row["close_day"] ?? "") ?? 31
        dueDay = Int(row["due_day"] ?? "") ?? 15
        threshold = row["threshold"] ?? "0"
        weekendEarly = row["weekend_early"] == "true"
    }

    var unit: String { kind == "points" ? "P" : "원" }
    var balanceLabel: String { kind == "credit" ? "미결제액" : "잔액" }
    var canLink: Bool { ["credit", "debit", "wallet"].contains(kind) }
    var bankSources: [String] { kind == "bank" ? ["토스뱅크", "신한은행", "KB국민은행", "카카오뱅크"] : [] }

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
        guard original["archived"] != "true" else { return nil }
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
            guard threshold.first != "-", let target = amount(threshold) else { return nil }
            if target != 0 || original["threshold"] != nil { fields["threshold"] = String(target) }
            if weekendEarly || original["weekend_early"] != nil { fields["weekend_early"] = String(weekendEarly) }
        }
        return fields
    }
}

struct FinanceAccountsView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var editing: FinanceAccountDraft? = nil
    @Local private var removal: AccountRemoval? = nil
    private var accounts: [[String: String]] { model.items("account") }
    private var active: [[String: String]] { accounts.filter { $0["archived"] != "true" } }
    private var banks: [[String: String]] { active.filter { $0["kind"] == "bank" } }
    private let labels = ["bank": "은행 계좌", "credit": "신용카드", "debit": "체크카드", "wallet": "페이머니", "points": "포인트"]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), alignment: .top)], spacing: 14) {
                section("은행 계좌", "building.columns", ["bank"])
                section("카드", "creditcard", ["credit", "debit"])
                section("페이 · 포인트", "wallet.pass", ["wallet", "points"])
                VStack(alignment: .leading, spacing: 10) {
                    Label("알림 연결", systemImage: "iphone").font(.headline)
                    Text("단축어 출처와 최근 수신 상태를 확인하세요.").foregroundStyle(palette.dim)
                    Button("연결 관리") { model.section = FinancePage.connections.rawValue }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 12))
            }
            if accounts.count != active.count {
                section("보관함", "archivebox", []).padding(.top, 10)
            }
        }
        .sheet(item: $editing) { draft in
            AccountEditor(model: model, banks: banks, labels: labels, draft: draft)
        }
        .alert(item: $removal) { request in
            Alert(title: Text("\(request.name) · \(request.delete ? "영구 삭제" : "보관")"),
                  message: Text(request.delete ? "사용하지 않은 금융수단을 삭제합니다. 복원할 수 없습니다."
                                : "거래와 잔액은 유지하고 새 거래와 자동 연결에서 제외합니다."),
                  primaryButton: .destructive(Text(request.delete ? "삭제" : "보관")) {
                      Task { await model.run(request.command) }
                  }, secondaryButton: .cancel(Text("취소")))
        }
    }

    private func section(_ title: String, _ icon: String, _ kinds: [String]) -> some View {
        let rows = kinds.isEmpty ? accounts.filter { $0["archived"] == "true" }
            : active.filter { kinds.contains($0["kind"] ?? "") }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(.headline)
                Text("\(rows.count)").foregroundStyle(palette.dim)
                Spacer()
                if let kind = kinds.first {
                    Button("＋ 추가") { editing = FinanceAccountDraft(["kind": kind]) }
                }
            }
            if rows.isEmpty {
                Text("등록된 항목이 없습니다.").foregroundStyle(palette.dim).padding(.vertical, 12)
            }
            ForEach(rows, id: \.self) { row in
                Divider()
                accountRow(row)
            }
            if kinds == ["bank"], !rows.isEmpty {
                let balances = rows.compactMap { Decimal(string: $0["balance"] ?? "") }
                if balances.count == rows.count {
                    Divider()
                    HStack {
                        Text("계좌 잔액 합계")
                        Spacer()
                        Text("\(balances.reduce(Decimal.zero, +).formatted())원").bold().monospacedDigit()
                    }
                }
            }
        }.padding(14).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func accountRow(_ row: [String: String]) -> some View {
        let account = FinanceAccountDraft(row)
        let key = row["id"] ?? ""
        let archived = row["archived"] == "true"
        let linked = accounts.filter { $0["linked_id"] == key }
        HStack {
            Text(account.name).bold()
            Spacer()
            if account.kind != "debit" {
                Text("\(account.balanceLabel) \(Int(row["balance"] ?? "")?.formatted() ?? "—")\(account.unit)")
                    .monospacedDigit()
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            Text([labels[account.kind] ?? account.kind, account.source].filter { !$0.isEmpty }.joined(separator: " · "))
            if account.canLink {
                let bank = banks.first { $0["id"] == account.linked }
                Text("연결 은행 · \(bank?["name"] ?? "미지정")")
            }
            if account.kind == "credit" {
                Text("\(account.closeDay)일 마감 · 익월 \(account.dueDay)일 납부\(account.weekendEarly ? " · 주말은 직전 금요일" : "")")
                if let benefit = model.items("benefit").first(where: { $0["account_id"] == key && $0["month"] == model.month }),
                   let actual = Int(benefit["actual"] ?? ""), let target = Int(benefit["threshold"] ?? ""), target > 0 {
                    Text("인정 실적 \(actual.formatted())원 / 기준 \(target.formatted())원")
                    ProgressView(value: Double(min(target, max(0, actual))), total: Double(target)).tint(palette.accent)
                } else {
                    Text(account.threshold == "0" ? "월 실적 기준 없음" : "월 실적 기준 \(account.threshold)원")
                }
            }
            if !linked.isEmpty {
                Text("보관하려면 먼저 연결을 변경하세요 · \(linked.compactMap { $0["name"] }.joined(separator: ", "))")
            }
        }.font(.callout).foregroundStyle(palette.dim)
        HStack {
            if archived {
                Button("복원") { Task { await model.run(["action": "account_restore", "id": key]) } }
            } else {
                if account.kind != "debit" {
                    Button("대조…") { editing = FinanceAccountDraft(row, comparing: true) }
                }
                Button("수정…") { editing = account }
                Button("보관…") { removal = AccountRemoval(id: key, name: account.name, delete: false) }
                    .disabled(!linked.isEmpty)
            }
            Spacer()
            if linked.isEmpty, AccountRemoval.canDelete(row, movements: model.items("movement")) {
                Button("삭제…", role: .destructive) { removal = AccountRemoval(id: key, name: account.name, delete: true) }
            }
        }.controlSize(.small)
    }
}

struct AccountRemoval: Identifiable {
    let id: String
    let name: String
    let delete: Bool
    var command: [String: String] { ["action": delete ? "account_delete" : "account_archive", "id": id] }

    static func canDelete(_ row: [String: String], movements: [[String: String]]) -> Bool {
        guard let key = row["id"], !key.isEmpty, row["opening"] == "0",
              row["kind"] == "debit" || row["balance"] == "0" else { return false }
        return !movements.contains { move in
            move["account_id"] == key || move["peer_id"] == key || move["points_id"] == key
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
                Toggle("결제일이 주말이면 직전 금요일 납부", isOn: $draft.weekendEarly)
                TextField("월 실적 기준 (원, 0은 미설정)", text: $draft.threshold)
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
