import SwiftUI

struct FinanceInboxView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var source = ""
    @Local private var unreadOnly = false
    @Local private var editor: Entry? = nil
    @Local private var movement: Entry? = nil
    @Local private var deleting: Entry? = nil
    @Local private var confirming: Duplicate? = nil

    struct Duplicate {
        let command: [String: String]
        let summary: String
        var restoring: Bool { command["action"] == "unduplicate" }
    }

    struct Entry: Identifiable {
        let row: [String: String]
        var id: String { row["id"] ?? "" }
        var read: Bool { row["read"] == "true" }
        var pending: Bool { row["status"] == "review" || row["status"] == "failed" }
        func postedDeposit(in movements: [String: MovementDraft.Row]) -> MovementDraft.Row? {
            guard row["status"] == "posted", let transaction = row["transaction_id"], !transaction.isEmpty,
                  let movement = movements[transaction], movement["kind"] == "deposit",
                  movement["inbox_id"] == id else { return nil }
            return movement
        }
        private var name: String { (row["source"] ?? "").filter { !$0.isWhitespace }.lowercased() }
        var isBank: Bool {
            name.hasSuffix("은행") || ["kb스타뱅킹", "스타뱅킹", "카카오뱅크", "토스", "토스뱅크", "케이뱅크"].contains(name)
        }
        var origin: String {
            let source = row["source"] ?? ""
            guard isBank else { return source }
            let bank = row["bank"] ?? ""
            return "출처 \(source) · 실제 은행 \(bank.isEmpty ? "미확인" : bank)"
        }
        var kind: String? {
            if isBank {
                switch row["direction"] {
                case "deposit": return "입금"
                case "withdraw": return "출금"
                default: return nil
                }
            }
            guard let kind = row["kind"] else { return nil }
            switch kind {
            case "approve": return "승인"
            case "cancel": return "취소"
            default: return MovementKind(rawValue: kind)?.title
            }
        }
        var amountText: String? {
            guard let amount = row["amount"] else { return nil }
            if row["funding"] == "points" { return (Int(amount)?.formatted() ?? amount) + "P" }
            return row["currency"] == nil ? "\(amount) (통화 미확인)" : payment(row)
        }
        @MainActor func duplicates(candidates: [[String: String]], movements: [String: [String: String]],
                        accounts: [[String: String]]) -> [Duplicate] {
            guard !id.isEmpty else { return [] }
            if row["status"] == "duplicate", let peer = row["duplicate_id"], !peer.isEmpty {
                return [Duplicate(command: ["action": "unduplicate", "id": id], summary: "중복 대상 ID  \(peer)")]
            }
            guard canAssign else { return [] }
            return candidates.compactMap { candidate in
                guard candidate["id"] == id, let peer = candidate["peer_id"], !peer.isEmpty,
                      let movement = movements[peer] else { return nil }
                return Duplicate(command: ["action": "duplicate", "id": id, "peer_id": peer],
                                 summary: FinanceInboxLinks.summary(movement, accounts) + " · ID \(peer)")
            }
        }
        var canProcess: Bool { pending && !isBank && !["네이버페이", "카카오페이", "npay", "kakaopay"].contains(name) }
        var canAssign: Bool {
            row["status"] == "review" && (row["transaction_id"] ?? "").isEmpty &&
                (row["currency"] ?? "KRW") == "KRW" && !id.isEmpty
        }
        var reason: String {
            let text = row["reason"] ?? ""
            let notice = "자동 합산 제외"
            guard pending, isBank, !text.contains(notice) else { return text }
            return text.isEmpty ? notice : "\(text) · \(notice)"
        }
        var status: String {
            switch row["status"] {
            case "posted": "기장 완료"
            case "duplicate": "중복 처리됨"
            case "review": "보류"
            case "failed": "처리 실패"
            case "test": "수신 시험"
            default: "상태 미확인"
            }
        }
    }

    var body: some View {
        let rows = model.items("inbox")
        let accounts = model.items("account")
        let candidates = Dictionary(grouping: model.items("duplicate_candidate")) { $0["id"] ?? "" }
        let movements = Dictionary(grouping: model.items("movement")) { $0["id"] ?? "" }.compactMapValues(\.first)
        let sources = Set(rows.compactMap { $0["source"] } + [source]).filter { !$0.isEmpty }.sorted()
        let entries = rows.map { Entry(row: $0) }.filter {
            (source.isEmpty || $0.row["source"] == source) && (!unreadOnly || !$0.read)
        }
        VStack(spacing: 12) {
            HStack {
                Picker("출처", selection: $source) {
                    Text("전체").tag("")
                    ForEach(sources, id: \.self) { Text($0).tag($0) }
                }.frame(maxWidth: 240)
                Toggle("안 읽은 항목만", isOn: $unreadOnly)
                Spacer()
                Text("전체 기간 · \(entries.count)건").foregroundStyle(palette.dim)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    FinanceInboxLinks(model: model)
                    if entries.isEmpty {
                        ContentUnavailableView(rows.isEmpty ? "받은 알림이 없습니다" : "조건에 맞는 알림이 없습니다",
                                               systemImage: "tray")
                    } else {
                        ForEach(entries) { entry in
                            card(entry, accounts: accounts, deposit: entry.postedDeposit(in: movements), duplicates: entry.duplicates(
                                candidates: candidates[entry.id] ?? [], movements: movements, accounts: accounts))
                        }
                    }
                }
            }
        }
        .sheet(item: $editor) { FinanceEditView(model: model, row: $0.row) }
        .sheet(item: $movement) { FinanceMovementEditor(model: model, row: $0.row) }
        .alert(confirming?.restoring == true ? "보류로 되돌릴까요?" : "이미 기장한 거래와 같은 알림인가요?",
               isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { choice in
            Button(choice.restoring ? "중복 해제" : "중복 처리") {
                Task { await model.run(choice.command) }
            }
            Button("취소", role: .cancel) {}
        } message: { choice in
            Text("\(choice.summary)\n잔액은 바뀌지 않습니다.")
        }
        .alert("수신 내용을 삭제할까요?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { entry in
            Button("삭제", role: .destructive) {
                Task { await model.run(["action": "dismiss", "id": entry.id]) }
            }
            Button("취소", role: .cancel) {}
        } message: { entry in
            Text("\(entry.row["source"] ?? "") · \(LedgerDate.stamp(entry.row))\n삭제한 내용은 복구할 수 없습니다. 이미 기장한 거래는 유지됩니다.")
        }
    }

    private func card(_ entry: Entry, accounts: [[String: String]], deposit: MovementDraft.Row?,
                      duplicates: [Duplicate]) -> some View {
        let item = entry.row
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: entry.read ? "envelope.open" : "envelope.fill")
                    .accessibilityLabel(entry.read ? "읽음" : "안 읽음")
                Text(entry.origin).fontWeight(entry.read ? .regular : .bold)
                Text(entry.status).font(.caption).fixedSize()
                Spacer()
                Text(LedgerDate.stamp(item)).font(.caption.monospaced()).foregroundStyle(palette.dim)
            }.lineLimit(1)
            let reason = entry.reason
            if !reason.isEmpty {
                Text(reason).font(.callout)
            }
            HStack {
                if let kind = entry.kind { Text(kind) }
                Text(item["merchant"] ?? "").lineLimit(1)
                if let amount = entry.amountText { Text(amount).monospacedDigit() }
                Spacer()
                Button(entry.read ? "안 읽음으로" : "읽음으로") {
                    Task { await model.run(["action": "read", "id": entry.id, "read": String(!entry.read)]) }
                }
                if entry.canProcess && ((item["currency"] ?? "KRW") != "KRW" ||
                    !accounts.contains(where: { $0["source"] == item["source"] })) {
                    Button("재처리") {
                        Task { await model.run(["action": "retry", "id": entry.id]) }
                    }
                    Button("수동 확정…") { editor = entry }.buttonStyle(.borderedProminent)
                }
                if entry.canAssign && !accounts.isEmpty {
                    Button("계좌 지정…") { movement = entry }
                }
                if let deposit {
                    DepositTransferMenu(model: model, deposit: deposit, accounts: accounts)
                }
                Button("삭제…", role: .destructive) { deleting = entry }
                FinanceAskMenu(kind: .inbox, id: entry.id,
                               label: "받은편지함 · \(LedgerDate.stamp(item).prefix(10)) · \(entry.origin)")
            }
            ForEach(duplicates, id: \.command) { choice in
                HStack {
                    Text(choice.restoring ? choice.summary : "중복 후보 · \(choice.summary)").font(.caption)
                    Spacer()
                    Button(choice.restoring ? "중복 해제…" : "중복 처리…") { confirming = choice }
                }
            }
            DisclosureGroup("상세 정보") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("출처  \(item["source"] ?? "")")
                    if let merchant = item["merchant"] { Text("가맹점  \(merchant)") }
                    if let card = item["card"] { Text("카드  \(card)") }
                    if let months = item["installments"], !months.isEmpty {
                        Text(months == "1" ? "일시불" : "할부  \(months)개월")
                    }
                    if let original = item["original_id"], !original.isEmpty { Text("원거래 ID  \(original)") }
                    if let transaction = item["transaction_id"], !transaction.isEmpty { Text("거래 ID  \(transaction)") }
                    Text("수신 ID  \(entry.id)")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }.font(.caption).foregroundStyle(palette.dim)
        }
        .padding(12).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
    }
}
