import SwiftUI

struct FinanceBillingEntry: Identifiable {
    typealias Row = [String: String]
    let due: Row
    var id: Row { due }
    let card: String
    let detail: String

    static func schedule(dues: [Row], accounts: [Row], movements: [Row]) -> [Self] {
        let cards = Dictionary(grouping: accounts) { $0["id"] }
        let transactions = Dictionary(grouping: movements) { $0["id"] }
        return dues.map { due in
            let card = cards[due["account_id"]]?.first?["name"] ?? "신용카드"
            let movement = transactions[due["movement_id"]]?.first
            let detail: String
            if due["movement_id"] == "" {
                detail = "기초 미결제액"
            } else if movement?["kind"] == "adjustment" {
                detail = "잔액 조정"
            } else {
                let merchant = movement?["merchant"] ?? ""
                let index = due["installment"] ?? "—"
                let count = movement?["installments"]
                let term = count == "1" ? "일시불" : "\(index)/\(count ?? "—")회차"
                detail = merchant.isEmpty ? term : "\(merchant) · \(term)"
            }
            return Self(due: due, card: card, detail: detail)
        }
    }
}

struct FinanceCardBenefit: Identifiable {
    typealias Row = [String: String]
    let id: String
    let name: String
    let threshold: Int?
    let actual: Int?
    let remaining: Int?

    static func cards(accounts: [Row], benefits: [Row], month: String) -> [Self] {
        let monthly = Dictionary(grouping: benefits.filter { $0["month"] == month }) { $0["account_id"] }
        return accounts.compactMap { account in
            guard account["kind"] == "credit", account["archived"] != "true",
                  let id = account["id"] else { return nil }
            let row = monthly[id]?.first
            return Self(id: id, name: account["name"] ?? "신용카드",
                        threshold: Int(row?["threshold"] ?? account["threshold"] ?? "0"),
                        actual: row?["actual"].flatMap(Int.init),
                        remaining: row?["remaining"].flatMap(Int.init))
        }
    }

    var percent: Decimal? {
        guard let threshold, threshold > 0, let actual else { return nil }
        var value = Decimal(actual) * 100 / Decimal(threshold)
        var result = Decimal()
        NSDecimalRound(&result, &value, 0, .down)
        return result
    }

    var progress: CGFloat {
        CGFloat(NSDecimalNumber(decimal: min(100, max(0, percent ?? 0))).doubleValue / 100)
    }
}

struct FinanceBillingView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette

    var body: some View {
        let accounts = model.items("account")
        let entries = FinanceBillingEntry.schedule(
            dues: model.items("due"), accounts: accounts, movements: model.items("movement")
        )
        let cards = FinanceCardBenefit.cards(
            accounts: accounts, benefits: model.items("benefit"), month: model.month
        )
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                benefits(cards).frame(minWidth: 310)
                schedule(entries).frame(minWidth: 360)
            }
            VStack(spacing: 14) {
                benefits(cards)
                schedule(entries)
            }
        }
        .monospacedDigit()
    }

    private func benefits(_ cards: [FinanceCardBenefit]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("카드 혜택 실적", systemImage: "creditcard").font(.headline)
                Spacer()
                Button("관리") { model.section = FinancePage.accounts.rawValue }
            }
            if cards.isEmpty {
                Text("관리에서 신용카드를 추가하세요.").foregroundStyle(palette.dim)
            }
            ForEach(cards) { card in
                let color = card.remaining == 0 ? palette.ok : palette.accent
                HStack(spacing: 14) {
                    ZStack {
                        Circle().stroke(palette.line2, lineWidth: 5)
                        Circle().trim(from: 0, to: card.progress)
                            .stroke(color, lineWidth: 5).rotationEffect(.degrees(-90))
                        Text(verbatim: card.percent.map { "\($0)%" } ?? "—")
                            .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.6).padding(4)
                    }.frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(card.name).font(.headline)
                            Spacer()
                            if card.threshold == 0 {
                                Text("기준 없음").foregroundStyle(palette.dim)
                            } else if let remaining = card.remaining, card.percent != nil {
                                Text(remaining == 0 ? "달성" : "\(won(String(remaining))) 부족")
                                    .foregroundStyle(color)
                            } else {
                                Text("실적 미확인").foregroundStyle(palette.dim)
                            }
                        }
                        if let threshold = card.threshold, threshold > 0 {
                            Text("\(won(card.actual.map(String.init))) / \(won(String(threshold)))")
                                .font(.caption).foregroundStyle(palette.dim)
                        }
                    }
                }.accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .background(palette.room, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(palette.line2))
    }

    private func schedule(_ entries: [FinanceBillingEntry]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("결제 일정", systemImage: "clock").font(.headline)
                Spacer()
                if let summary = model.items("asset_summary").first(where: { $0["month"] == model.month }) {
                    Text("\(entries.count)건 · \(won(summary["due"]))").foregroundStyle(palette.dim)
                }
            }
            if entries.isEmpty {
                Text("이달에 남은 결제 예정 내역이 없습니다.").foregroundStyle(palette.dim)
            }
            ForEach(entries) { entry in
                Divider()
                HStack(spacing: 12) {
                    Text(entry.due["date"] ?? "—").font(.caption)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.card).font(.headline)
                        Text(entry.detail).foregroundStyle(palette.dim)
                    }
                    Spacer()
                    Text(won(entry.due["amount"]))
                }
            }
        }
        .padding(16)
        .background(palette.room, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(palette.line2))
    }

    private func won(_ raw: String?) -> String {
        guard let raw, let amount = Decimal(string: raw) else { return "—" }
        return amount.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원"
    }
}
