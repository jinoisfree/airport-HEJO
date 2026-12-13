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

struct FinanceBillingView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette

    var body: some View {
        let accounts = model.items("account")
        let entries = FinanceBillingEntry.schedule(
            dues: model.items("due"), accounts: accounts, movements: model.items("movement")
        )
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let summary = model.items("asset_summary").first {
                    HStack {
                        Text("\(model.month) 예상 결제액").font(.headline)
                        Spacer()
                        Text(won(summary["due"])).font(.title2.bold()).monospacedDigit()
                    }
                    .foregroundStyle(palette.cardInk)
                    .padding(14).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                }
                if !accounts.contains(where: { $0["kind"] == "credit" }) {
                    Text("금융기관에서 신용카드를 등록하면 결제 일정을 확인할 수 있습니다.")
                        .foregroundStyle(palette.dim)
                } else if entries.isEmpty {
                    Text("이달에 남은 결제 예정 내역이 없습니다.").foregroundStyle(palette.dim)
                } else {
                    ForEach(entries) { entry in
                        HStack(spacing: 16) {
                            Text(entry.due["date"] ?? "—").monospacedDigit()
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.card).font(.headline)
                                Text(entry.detail).foregroundStyle(palette.dim)
                            }
                            Spacer()
                            Text(won(entry.due["amount"])).monospacedDigit()
                        }
                        Divider()
                    }
                }
            }
            .padding(4)
        }
    }

    private func won(_ raw: String?) -> String {
        guard let raw, let amount = Decimal(string: raw) else { return "—" }
        return amount.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원"
    }
}
