import SwiftUI

struct FinanceDepositQuestion: Identifiable {
    typealias Row = [String: String]
    struct Choice {
        let label: String
        let command: Row
    }

    let id: String
    let destination: String
    let amount: String
    let stamp: String
    let transfers: [Choice]
    let external: [Choice]

    init?(_ row: Row, accounts: [Row]) {
        guard row["type"] == "question", let key = row["id"], !key.isEmpty,
              let target = row["account_id"], !target.isEmpty,
              let raw = row["amount"], let value = Int(raw), value > 0 else { return nil }
        id = key
        destination = accounts.first { $0["id"] == target }?["name"] ?? target
        amount = value.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원"
        stamp = LedgerDate.stamp(row)
        let banks = MovementDraft.activeAccounts(accounts).filter { $0["kind"] == "bank" }
        transfers = banks.contains { $0["id"] == target } ? banks.compactMap { bank in
            guard let source = bank["id"], !source.isEmpty, source != target else { return nil }
            return Choice(label: bank["name"] ?? source, command: [
                "action": "answer", "id": key, "answer": "transfer", "account_id": source
            ])
        } : []
        external = [("급여", "salary"), ("기타 수입", "other"), ("환급금", "refund")].map { label, kind in
            Choice(label: label, command: ["action": "answer", "id": key, "answer": kind])
        }
    }
}

struct FinanceMoaView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette

    var body: some View {
        let data = FinanceOverviewData(rows: model.rows, month: model.month)
        let questions = model.items("question").compactMap { FinanceDepositQuestion($0, accounts: data.accounts) }
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "cat.fill").font(.title).foregroundStyle(.orange)
                Text("모아").font(.title3.bold())
                Text("· 금융 담당").foregroundStyle(palette.dim)
                Spacer()
            }.padding()
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.loaded {
                        Text("답변 대기 \(questions.count)건").font(.subheadline.bold())
                        ForEach(questions) { question in
                            MoaQuestionCard(model: model, question: question)
                        }
                        Text("모아의 브리핑").font(.headline).padding(.top, 6)
                        if let first = data.dues.first, let date = first["date"] {
                            link("결제 예정 \(data.dues.count)건", "\(date) · \(payment(first))", .ledger)
                        }
                        if let remaining = data.remaining {
                            link("\(model.month) 생활비 · 용돈 잔액", "\(remaining.formatted())원", .ledger)
                        }
                        ForEach(model.items("benefit"), id: \.self) { row in
                            if row["month"] == model.month, let raw = row["remaining"], let value = Int(raw),
                               let name = data.accounts.first(where: { $0["id"] == row["account_id"] })?["name"] {
                                link("\(name) 실적", value > 0 ? "\(value.formatted())원 부족" : "기준 충족", .ledger)
                            }
                        }
                        let pending = model.items("inbox").filter { FinanceInboxView.Entry(row: $0).pending }
                        link("받은편지함", "확인할 알림 \(pending.count)건 · 연결 내역", .inbox)
                    }
                }.padding(14)
            }
            Divider()
            Label("금융 질문은 일반 채팅에 보내지 않아요.", systemImage: "lock")
                .font(.caption).foregroundStyle(palette.dim).padding(12)
        }.frame(width: 294).background(palette.room)
    }

    private func link(_ title: String, _ detail: String, _ page: FinancePage) -> some View {
        Button { model.section = page.rawValue } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.caption).foregroundStyle(palette.dim)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption)
            }.padding(12).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }
}

private struct MoaQuestionCard: View {
    let model: FinanceModel
    let question: FinanceDepositQuestion
    @Local private var selection: FinanceDepositQuestion.Choice? = nil
    @Local private var later = false
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.stamp).font(.caption).foregroundStyle(palette.dim)
            Text("\(question.destination) 입금")
            Text(question.amount).font(.title2.bold()).monospacedDigit()
            if !later {
                Text("어디에서 들어온 돈인가요?")
                if !question.transfers.isEmpty {
                    Text("내 계좌에서 이체").font(.caption.bold())
                    ForEach(question.transfers, id: \.command) { choice in
                        Button { selection = choice } label: {
                            HStack {
                                Image(systemName: "building.columns")
                                Text(choice.label)
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                        }
                    }
                }
                Text("외부 입금").font(.caption.bold())
                HStack {
                    ForEach(question.external, id: \.command) { choice in
                        Button(choice.label) { selection = choice }
                    }
                }.controlSize(.small)
            }
            Button(later ? "다시 확인하기" : "나중에 확인") { later.toggle() }
                .buttonStyle(.plain).foregroundStyle(palette.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 12))
        .alert("입금 분류를 확정할까요?", isPresented: Binding(
            get: { selection != nil }, set: { if !$0 { selection = nil } }
        ), presenting: selection) { choice in
            Button("확정") { Task { await model.run(choice.command) } }
            Button("취소", role: .cancel) {}
        } message: { choice in
            let summary = "\(question.destination) · \(question.amount)\n"
            switch choice.command["answer"] {
            case "transfer": Text(summary + "\(choice.label)에서 같은 시각에 출금을 기록하고 수입에서 제외합니다.")
            case "refund": Text(summary + "환급금으로 기록하고 수입에서 제외합니다.")
            default: Text(summary + "\(choice.label)으로 기록합니다.")
            }
        }
    }
}
