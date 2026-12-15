import SwiftUI

struct FinanceOverviewData {
    typealias Row = [String: String]
    let month: String
    let allocation: Row?
    let accounts: [Row]
    let dues: [Row]

    init(rows: [Row], month: String) {
        self.month = month
        allocation = rows.first { $0["type"] == "allocation" && $0["month"] == month }
        accounts = rows.filter { $0["type"] == "account" }
        dues = rows.filter { $0["type"] == "due" && $0["date"]?.hasPrefix(month + "-") == true }
            .sorted { ($0["date"] ?? "") < ($1["date"] ?? "") }
    }

    var remaining: Decimal? {
        guard let allocation, let living = amount(allocation["living"]), let allowance = amount(allocation["allowance"]),
              let spent = amount(allocation["living_used"]), let used = amount(allocation["allowance_used"]) else { return nil }
        return living + allowance - spent - used
    }

    // 같은 은행 계좌로 청구되는 모든 카드의 남은 회차를 합친다.
    var projections: [(name: String, balance: Decimal)] {
        var charges: [String: Decimal] = [:]
        for due in dues {
            guard let card = accounts.first(where: { $0["kind"] == "credit" && $0["id"] == due["account_id"] }),
                  let bank = card["linked_id"], !bank.isEmpty, let value = amount(due["amount"]) else { continue }
            charges[bank, default: 0] += value
        }
        return accounts.compactMap { row in
            guard row["kind"] == "bank", let id = row["id"], let charge = charges[id],
                  let balance = amount(row["balance"]), let name = row["name"] else { return nil }
            return (name, balance - charge)
        }.sorted { $0.balance < $1.balance }
    }
}

private func amount(_ raw: String?) -> Decimal? {
    guard let raw, let value = Int(raw) else { return nil }
    return Decimal(value)
}

private func won(_ value: Decimal?) -> String {
    guard let value else { return "—" }
    return value.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원"
}

private struct OverviewCard<Content: View>: View {
    let title: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(title).font(.headline)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.dim)
                }
                content()
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(15)
            .background(palette.room, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(palette.line2))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FinanceOverview: View {
    let model: FinanceModel
    let openBilling: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let data = FinanceOverviewData(rows: model.rows, month: model.month)
        let summary = FinanceAssetSummary(rows: model.items("asset_summary"), month: model.month)
        GeometryReader { bounds in
            let cards = bounds.size.width < 580
                ? AnyLayout(VStackLayout(spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            ScrollView {
                VStack(spacing: 14) {
                    cards {
                        OverviewCard(title: "남은 생활비 · 용돈", action: { model.section = FinancePage.ledger.rawValue }) {
                            if let remaining = data.remaining {
                                Text(won(remaining)).font(.title3.bold()).foregroundStyle(remaining < 0 ? .red : palette.ok)
                            } else { Text("배분 설정") }
                            Text("고정비 · 투자 · 미지정 제외").font(.caption).foregroundStyle(palette.dim)
                        }
                        OverviewCard(title: "결제 후 예상 잔액", action: openBilling) {
                            if let bank = data.projections.first {
                                Text(won(bank.balance)).font(.title3.bold()).foregroundStyle(bank.balance < 0 ? .red : palette.ink)
                                Text("\(bank.name) · 연결 카드 기준").font(.caption).foregroundStyle(palette.dim)
                            } else {
                                Text(data.dues.isEmpty ? "예정 없음" : "결제계좌 확인")
                            }
                        }
                        OverviewCard(title: "데이터 연결", action: { model.section = FinancePage.connections.rawValue }) {
                            let sources = model.items("connection")
                            let review = sources.filter { $0["status"] == "review" }.count
                            Text(sources.isEmpty ? "수신 내역 없음" : "\(review)건 확인 필요")
                                .font(.title3.bold()).foregroundStyle(palette.accent)
                            Text("출처 \(sources.count)곳").font(.caption).foregroundStyle(palette.dim)
                        }
                    }
                    cards {
                        OverviewCard(title: "현재 순자산", action: { model.section = FinancePage.assets.rawValue }) {
                            if let current = summary?.current, let net = current.first {
                                Text(net.value).font(.title.bold()).foregroundStyle(palette.accent)
                                ForEach(current.dropFirst(), id: \.title) { item in
                                    LabeledContent(item.title, value: item.value)
                                }
                            } else { Text("계좌를 등록하면 현재 자산을 볼 수 있어요.") }
                        }
                        OverviewCard(title: "월간 현금흐름", action: { model.section = FinancePage.ledger.rawValue }) {
                            if let summary {
                                ForEach(summary.monthly, id: \.title) { item in
                                    LabeledContent(item.title, value: item.value)
                                }
                            } else { Text("이달 집계가 없어요.") }
                        }
                    }
                    cards {
                        OverviewCard(title: "다가오는 결제", action: openBilling) {
                            if data.dues.isEmpty { Text("선택한 달에 예정된 결제가 없어요.") }
                            ForEach(Array(data.dues.prefix(3).enumerated()), id: \.offset) { _, row in
                                let card = data.accounts.first { $0["id"] == row["account_id"] }
                                HStack {
                                    Text(String((row["date"] ?? "").suffix(5))).foregroundStyle(palette.dim)
                                    Text(card?["name"] ?? "카드").lineLimit(1)
                                    Spacer()
                                    Text(won(amount(row["amount"])))
                                }
                            }
                        }
                        FinanceInvestmentGoal(model: model)
                    }
                    if FinanceComposition.home.contains(.briefing) {
                        VStack(alignment: .leading, spacing: 12) {
                            FinanceMoaView(model: model)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FinanceInvestmentGoal: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette

    var body: some View {
        OverviewCard(title: "이달 투자 이체 목표", action: { model.section = FinancePage.ledger.rawValue }) {
            let row = model.items("allocation").first { $0["month"] == model.month }
            if let target = amount(row?["investment"]), target > 0, let used = amount(row?["investment_used"]) {
                LabeledContent("이체 / 배분", value: "\(won(used)) / \(won(target))")
                ProgressView(value: min(1, max(0, NSDecimalNumber(decimal: used / target).doubleValue)))
                    .tint(palette.accent)
            } else { Text("가계부에서 투자 예산을 배분하세요.").foregroundStyle(palette.dim) }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct FinanceAssets: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let summary = FinanceAssetSummary(rows: model.items("asset_summary"), month: model.month) {
                    OverviewCard(title: "현재 자산 구성", action: { model.section = FinancePage.accounts.rawValue }) {
                        ForEach(summary.current, id: \.title) { item in
                            LabeledContent(item.title, value: item.value)
                        }
                    }
                }
                HStack {
                    Text("계좌 · 카드").font(.headline)
                    Spacer()
                    Button("관리") { model.section = FinancePage.accounts.rawValue }
                }
                if model.items("account").isEmpty { Text("등록한 계좌가 없습니다.").foregroundStyle(palette.dim) }
                ForEach(model.items("account"), id: \.self) { row in
                    HStack {
                        let credit = row["kind"] == "credit"
                        Label(row["name"] ?? "", systemImage: credit ? "creditcard" : "building.columns")
                        if row["archived"] == "true" { Text("보관").foregroundStyle(palette.dim) }
                        Spacer()
                        if credit { Text("미결제액").foregroundStyle(palette.dim) }
                        if row["kind"] == "points" {
                            Text((row["balance"] ?? "—") + "P")
                        } else if row["kind"] == "debit" {
                            Text("연결 계좌 사용").foregroundStyle(palette.dim)
                        } else { Text(won(amount(row["balance"]))) }
                    }
                    Divider()
                }
            }.padding(4)
        }
    }
}
