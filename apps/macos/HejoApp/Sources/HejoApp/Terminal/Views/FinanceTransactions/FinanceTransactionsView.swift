import Foundation
import SwiftUI

enum LedgerDate {
    static let zone = TimeZone(secondsFromGMT: 9 * 3600)!
    static let local = Date.ISO8601FormatStyle(timeZone: zone)

    static func parse(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ??
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    static func stamp(_ row: [String: String]) -> String {
        guard let date = parse(row["occurred_at"] ?? "") else { return "시각 미확인" }
        return String(date.formatted(local).prefix(16)).replacingOccurrences(of: "T", with: " ")
    }
}

func payment(_ row: [String: String]) -> String {
    let code = row["currency"] ?? "KRW"
    let amount = row["amount"] ?? ""
    if code == "KRW" || code == "JPY" {
        return (Int(amount)?.formatted() ?? amount) + " " + code
    }
    let padded = String(repeating: "0", count: max(0, 3 - amount.count)) + amount
    return "\(padded.dropLast(2)).\(padded.suffix(2)) \(code)"
}

struct FinanceTransactionsView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("자금 이동").font(.headline)
                FinanceMovementsView(model: model)
            }.padding(14).background(palette.room, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 10) {
                Text("카드 거래 · 외화").font(.headline)
                CardTransactionsView(model: model)
            }.padding(14).background(palette.room, in: RoundedRectangle(cornerRadius: 12))
        }
        .onChange(of: model.showAddTransaction, initial: true) { _, requested in
            guard requested else { return }
            adding = true
            model.showAddTransaction = false
        }
        .sheet(isPresented: $adding) { FinanceMovementEditor(model: model, row: [:]) }
    }
}

private struct CardTransactionsView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var query = ""
    @Local private var date = ""
    @Local private var card = ""
    @Local private var category = ""
    @Local private var editor: Editor? = nil
    @Local private var deleting: [String: String]? = nil
    @Local private var rules = false

    private struct Editor: Identifiable {
        let id = UUID()
        let row: [String: String]
    }

    var body: some View {
        let rows = model.items("transaction")
        let filtered = rows.filter { row in
            (date.isEmpty || LedgerDate.stamp(row).hasPrefix(date)) &&
            (card.isEmpty || row["card"] == card) &&
            (category.isEmpty || row["category"] == category) &&
            (query.isEmpty || ["merchant", "memo", "amount", "id"].contains {
                row[$0]?.localizedCaseInsensitiveContains(query) == true
            })
        }
        VStack(spacing: 10) {
            HStack {
                TextField("가맹점, 메모, 금액 또는 ID 검색", text: $query)
                Text("\(filtered.count)건").foregroundStyle(palette.dim)
                Button("분류 규칙") { rules = true }
                Button("카드 거래 추가") { editor = Editor(row: [:]) }.buttonStyle(.borderedProminent)
            }
            HStack {
                filter("모든 날짜", rows.map { String(LedgerDate.stamp($0).prefix(10)) }, $date)
                filter("모든 카드", rows.compactMap { $0["card"] }, $card)
                filter("모든 분류", rows.compactMap { $0["category"] }, $category)
                Button("초기화") {
                    query = ""
                    date = ""
                    card = ""
                    category = ""
                }
            }
            if filtered.isEmpty {
                ContentUnavailableView(rows.isEmpty ? "이 달에 거래가 없습니다" : "조건에 맞는 거래가 없습니다",
                                       systemImage: "list.bullet.rectangle")
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(filtered, id: \.self) { item in transaction(item) }
                }
            }
        }
        .sheet(item: $editor) { FinanceEditView(model: model, row: $0.row) }
        .sheet(isPresented: $rules) { FinanceRulesView(model: model) }
        .alert("이 거래를 삭제할까요?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { item in
            Button("삭제", role: .destructive) {
                Task { await model.run(["action": "delete", "id": item["id"] ?? ""]) }
            }
            Button("닫기", role: .cancel) {}
        } message: { item in
            Text("\(LedgerDate.stamp(item)) · \(item["merchant"] ?? "") · \(payment(item))\n삭제하면 복구할 수 없습니다.")
        }
    }

    private func filter(_ title: String, _ values: [String], _ selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text(title).tag("")
            ForEach(Set(values + [selection.wrappedValue]).filter { !$0.isEmpty }.sorted(), id: \.self) {
                Text($0).tag($0)
            }
        }.labelsHidden()
    }

    private func transaction(_ item: [String: String]) -> some View {
        let cancel = item["kind"] == "cancel"
        let months = item["installments"] ?? "1"
        return HStack(spacing: 12) {
            Text(String(LedgerDate.stamp(item).dropFirst(5))).font(.caption.monospaced())
            VStack(alignment: .leading, spacing: 4) {
                Text(item["merchant"] ?? "").bold()
                Text([item["card"], item["category"], months == "1" ? "일시불" : "\(months)개월", item["memo"]]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(palette.dim)
            }.lineLimit(1)
            Spacer()
            Text((cancel ? "취소 −" : "") + payment(item)).monospacedDigit().fixedSize()
            Button("수정") { editor = Editor(row: item) }
            Menu {
                if !cancel {
                    Button("취소 거래 추가") {
                        var draft = item
                        draft["type"] = nil
                        draft["kind"] = "cancel"
                        draft["original_id"] = item["id"]
                        draft["occurred_at"] = Date.now.ISO8601Format()
                        draft["memo"] = ""
                        editor = Editor(row: draft)
                    }
                }
                FinanceAskButton(kind: .transaction, id: item["id"],
                                 label: "거래 · \(LedgerDate.stamp(item).prefix(10)) · \(item["merchant"] ?? "")")
                Button("삭제…", role: .destructive) { deleting = item }
            } label: { Image(systemName: "ellipsis") }.fixedSize()
        }
        .padding(10).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct FinanceEditView: View {
    let model: FinanceModel
    let row: [String: String]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Local private var fields: [String: String]
    @Local private var instant: Date
    @Local private var failed = false

    init(model: FinanceModel, row: [String: String]) {
        self.model = model
        self.row = row
        var draft = ["kind": "approve", "currency": "KRW", "installments": "1"]
        for key in ["merchant", "amount", "category", "memo", "original_id", "rate", "card", "kind", "currency", "installments"] {
            if let value = row[key], !value.isEmpty { draft[key] = value }
        }
        _fields = Local(wrappedValue: draft)
        let firstDay = LedgerDate.parse(model.month + "-01T12:00:00+09:00")
        let now = Date.now
        let defaultDate = now.formatted(LedgerDate.local).hasPrefix(model.month) ? now : (firstDay ?? now)
        _instant = Local(wrappedValue: LedgerDate.parse(row["occurred_at"] ?? "") ?? defaultDate)
    }

    private func field(_ key: String) -> Binding<String> {
        Binding(get: { fields[key] ?? "" }, set: { fields[key] = $0 })
    }

    private var isCancel: Bool { fields["kind"] == "cancel" }
    private var currency: String { fields["currency"] ?? "KRW" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row["type"] == "transaction" ? "거래 수정" : "거래 추가").font(.headline)
            Form {
                Picker("거래 유형", selection: field("kind")) {
                    Text("승인").tag("approve")
                    Text("취소").tag("cancel")
                }.pickerStyle(.segmented)
                DatePicker("한국 시각", selection: $instant).environment(\.timeZone, LedgerDate.zone)
                if isCancel { original }
                TextField("가맹점", text: field("merchant"))
                TextField("카드 별칭", text: field("card"))
                Picker("통화", selection: field("currency")) {
                    ForEach(["KRW", "JPY", "USD", "EUR", "GBP", "CNY"], id: \.self) { Text($0).tag($0) }
                }
                TextField(isCancel ? "취소액" : "승인 총액", text: field("amount"))
                Text(currency == "KRW" || currency == "JPY" ? "원 또는 엔 단위로 양의 정수를 입력하세요." :
                    "최소 단위로 입력하세요. 예를 들어 12.50 \(currency)는 1250입니다.")
                    .font(.caption).foregroundStyle(palette.dim)
                if currency != "KRW" {
                    TextField("환율", text: field("rate"), prompt: Text("외화 1단위당 원화 가격 · 선택"))
                }
                TextField("할부 개월", text: field("installments"), prompt: Text("일시불은 1"))
                TextField("분류", text: field("category"))
                TextField("메모", text: field("memo"))
            }
            if row["type"] == "transaction", let id = row["id"] {
                Text("거래 ID  \(id)").font(.caption.monospaced()).textSelection(.enabled)
            }
            if failed, let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("저장") { save() }.keyboardShortcut(.defaultAction)
                    .disabled((Int(fields["amount"] ?? "") ?? 0) <= 0 ||
                              (Int(fields["installments"] ?? "") ?? 0) <= 0 ||
                              (fields["merchant"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22).frame(width: 500)
        .background(palette.room).foregroundStyle(palette.ink).disabled(model.busy)
        .interactiveDismissDisabled(model.busy)
    }

    private var original: some View {
        HStack {
            TextField("원거래 ID", text: field("original_id"), prompt: Text("비우면 서버에서 자동 연결"))
            Menu("월 승인 목록") {
                ForEach(model.items("transaction").filter { $0["kind"] == "approve" && $0["id"] != row["id"] },
                        id: \.self) { item in
                    Button("\(LedgerDate.stamp(item)) · \(item["merchant"] ?? "") · \(item["card"] ?? "") · \(payment(item))") {
                        fields["original_id"] = item["id"]
                        for key in ["merchant", "card", "currency", "rate", "category", "installments"] {
                            fields[key] = item[key]
                        }
                    }
                }
            }.fixedSize()
        }
    }

    private func save() {
        var request = fields
        request["action"] = "save"
        if row["type"] == "transaction" { request["id"] = row["id"] }
        if row["type"] == "inbox" { request["inbox_id"] = row["id"] }
        if let timestamp = row["occurred_at"], LedgerDate.parse(timestamp) == instant {
            request["occurred_at"] = timestamp
        } else {
            request["occurred_at"] = instant.ISO8601Format()
        }
        if !isCancel { request["original_id"] = "" }
        if currency == "KRW" { request["rate"] = "" }
        Task {
            if await model.run(request) != nil { dismiss() }
            else { failed = true }
        }
    }
}

private struct FinanceRulesView: View {
    let model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Local private var merchant = ""
    @Local private var category = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("새 거래 자동 분류").font(.headline)
            Text("같은 가맹점의 규칙을 저장하면 기존 규칙을 바꿉니다.").foregroundStyle(palette.dim)
            HStack {
                TextField("가맹점", text: $merchant)
                TextField("분류", text: $category)
                Button("규칙 저장") {
                    Task {
                        if await model.run(["action": "rule", "merchant": merchant, "category": category]) != nil {
                            merchant = ""
                            category = ""
                        }
                    }
                }.disabled(merchant.isEmpty || category.isEmpty)
            }
            ScrollView {
                ForEach(model.items("rule"), id: \.self) { rule in
                    HStack {
                        Text(rule["merchant"] ?? "")
                        Spacer()
                        Text(rule["category"] ?? "")
                        Button("해제") {
                            Task { await model.run(["action": "unrule", "merchant": rule["merchant"] ?? ""]) }
                        }
                    }
                }
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(20).frame(width: 480, height: 360)
        .background(palette.room).foregroundStyle(palette.ink).disabled(model.busy)
    }
}
