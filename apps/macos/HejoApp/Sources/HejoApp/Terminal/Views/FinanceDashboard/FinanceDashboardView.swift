import SwiftUI

private typealias DashboardRow = [String: String]

struct FinanceAssetSummary {
    let current: [(title: String, value: String)]
    let monthly: [(title: String, value: String)]
    let income: [(title: String, value: String)]

    init?(rows: [[String: String]], month: String) {
        guard let row = rows.first(where: { $0["month"] == month }) else { return nil }
        func amount(_ field: String, unit: String = "원") -> String {
            guard let raw = row[field], let value = Int(raw) else { return "—" }
            return value.formatted(.number.locale(Locale(identifier: "ko_KR"))) + unit
        }
        current = [
            ("순자산", amount("net")), ("은행·페이머니", amount("assets")),
            ("부채", amount("debt")), ("포인트", amount("points", unit: "P"))
        ]
        monthly = [
            ("은행 입금", amount("inflow")), ("은행 출금", amount("outflow")),
            ("순소비", amount("spending")), ("카드 결제 예정", amount("due"))
        ]
        income = [
            ("급여", amount("salary")), ("기타 수입", amount("other_income")),
            ("수입 합계", amount("income")), ("미분류 입금", amount("unclassified"))
        ]
    }
}

struct FinanceDashboardView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var budgetDraft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let assets = FinanceAssetSummary(rows: model.items("asset_summary"), month: model.month) {
                    Text("현재 자산").font(.headline)
                    HStack(spacing: 12) {
                        ForEach(assets.current, id: \.title) { item in
                            metric(item.title, item.value)
                        }
                    }
                    Text("\(model.month) 현금 흐름과 소비").font(.headline)
                    HStack(spacing: 12) {
                        ForEach(assets.monthly, id: \.title) { item in
                            metric(item.title, item.value)
                        }
                    }
                    Text("\(model.month) 수입").font(.headline)
                    HStack(spacing: 12) {
                        ForEach(assets.income, id: \.title) { item in
                            metric(item.title, item.value)
                        }
                    }
                    Text("수입 합계에는 급여와 기타 수입만 포함됩니다.")
                        .font(.caption).foregroundStyle(palette.dim)
                }
                ForEach(model.items("summary"), id: \.self) { row in
                    if let currency = row["currency"] {
                        summary(row, currency)
                        if currency == "KRW" { budget(row) }
                        HStack(alignment: .top, spacing: 12) {
                            breakdown("분류별 지출", "category", currency)
                            breakdown("카드별 지출", "card", currency)
                        }
                    }
                }
                recent
            }
            .padding(4)
        }
    }

    private func money(_ raw: String?, _ currency: String) -> String {
        guard let raw, let minor = Decimal(string: raw) else { return "—" }
        let digits = ["KRW", "JPY"].contains(currency) ? 0 : 2
        let amount = digits == 0 ? minor : minor / 100
        let value = amount.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "ko_KR")))
        return currency == "KRW" ? "\(value)원" : "\(value) \(currency)"
    }

    private func summary(_ row: DashboardRow, _ currency: String) -> some View {
        HStack(spacing: 12) {
            metric("월 지출 · \(currency)", money(row["total"], currency))
            metric("오늘", money(row["today"], currency))
            metric("지난달", money(row["previous"], currency))
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(palette.cardSubtle)
            Text(value).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        .foregroundStyle(palette.cardInk)
    }

    private func budget(_ row: DashboardRow) -> some View {
        let saved = row["budget"] ?? "0"
        let valid = !budgetDraft.isEmpty && budgetDraft.utf8.allSatisfy { (48...57).contains($0) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("월 예산").font(.headline)
                Text(saved == "0" ? "미설정" : money(saved, "KRW")).monospacedDigit()
                Spacer()
                Text("0원으로 해제").font(.caption).foregroundStyle(palette.dim)
                TextField("월 예산(원)", text: $budgetDraft).frame(width: 130)
                Button("예산 저장") {
                    let fields = ["action": "budget", "month": model.month, "amount": budgetDraft]
                    Task { await model.run(fields) }
                }
                .disabled(!valid || budgetDraft == saved)
            }
            if !valid {
                Text("원 단위로 숫자만 입력하세요.").font(.caption).foregroundStyle(.red)
            }
            if let limit = Decimal(string: saved), limit > 0,
               let total = Decimal(string: row["total"] ?? "") {
                let over = total > limit
                HStack {
                    ProgressView(value: min(1, max(0, NSDecimalNumber(decimal: total / limit).doubleValue)))
                        .progressViewStyle(.linear).tint(over ? Color.red : palette.ok)
                        .accessibilityLabel("예산 사용률")
                    Text(money(abs(limit - total).description, "KRW") + (over ? " 초과" : " 남음"))
                        .foregroundStyle(over ? Color.red : palette.ink).monospacedDigit()
                }
            }
        }
        .onChange(of: saved, initial: true) { _, value in budgetDraft = value }
    }

    private func breakdown(_ title: String, _ type: String, _ currency: String) -> some View {
        let rows = model.items(type).filter { $0["currency"] == currency }
        let values = rows.compactMap { row -> (name: String, total: Decimal)? in
            guard let name = row["name"], let total = Decimal(string: row["total"] ?? "") else { return nil }
            return (name, total)
        }.sorted { $0.total > $1.total }
        let peak = values.map { abs($0.total) }.max() ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if values.isEmpty { Text("지출 내역이 없습니다.").foregroundStyle(palette.dim) }
            ForEach(values, id: \.name) { item in
                VStack(spacing: 4) {
                    HStack {
                        Text(item.name).lineLimit(1).help(item.name)
                        Spacer()
                        Text(money(item.total.description, currency)).monospacedDigit()
                    }
                    ProgressView(value: peak > 0 ? NSDecimalNumber(decimal: abs(item.total) / peak).doubleValue : 0)
                        .progressViewStyle(.linear)
                        .tint(item.total < 0 ? palette.ok : palette.accent)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(palette.line.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
    }

    private var recent: some View {
        let entries = model.items("transaction").map { row -> (row: DashboardRow, date: Date?) in
            let raw = row["occurred_at"] ?? ""
            let date = (try? Date(raw, strategy: .iso8601))
                ?? (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            return (row, date)
        }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return VStack(alignment: .leading, spacing: 9) {
            Text("최근 거래").font(.headline)
            if entries.isEmpty { Text("거래 탭에서 첫 거래를 추가하세요.").foregroundStyle(palette.dim) }
            ForEach(entries.prefix(5), id: \.row) { entry in
                let row = entry.row
                let cancel = row["kind"] == "cancel"
                HStack {
                    if let date = entry.date {
                        Text(date, format: .dateTime.month().day().hour().minute())
                            .environment(\.timeZone, TimeZone(secondsFromGMT: 32400)!)
                    } else {
                        Text(row["occurred_at"] ?? "—")
                    }
                    Text(row["merchant"] ?? "—").fontWeight(.medium)
                    Text(row["card"] ?? "").foregroundStyle(palette.dim)
                    Spacer()
                    Text(cancel ? "취소" : "승인").foregroundStyle(cancel ? palette.ok : palette.dim)
                    Text(money(row["amount"], row["currency"] ?? "")).monospacedDigit()
                }.lineLimit(1)
            }
        }
    }
}
