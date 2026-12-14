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

    @Local private var editing = false
    @Local private var copying = false
    @Local private var draft: DashboardRow = [:]

    var body: some View {
        let row = model.items("allocation").first { $0["month"] == model.month }
        let plan = row.flatMap(FinanceAllocation.init)
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    allocation(plan).frame(minWidth: 540)
                    flow(plan).frame(width: 238)
                }
                VStack(spacing: 14) {
                    allocation(plan)
                    flow(plan)
                }
            }
            DisclosureGroup("월 총예산 · 통화별 지출 · 수입 상세") {
                details
            }
        }
        .alert("지난달 배분 복사", isPresented: $copying) {
            Button("취소", role: .cancel) {}
            Button("복사") {
                let fields = ["action": "allocation_copy", "month": model.month]
                Task { await model.run(fields) }
            }
        } message: {
            Text("지난달 실수령액과 네 항목의 배정액으로 \(model.month) 배분을 덮어씁니다. 사용 내역은 유지됩니다.")
        }
        .sheet(isPresented: $editing) { editor }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .monospacedDigit()
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.room, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(palette.line2))
    }

    private func allocation(_ plan: FinanceAllocation?) -> some View {
        panel {
            HStack {
                Label("\(model.month) 월급 배분", systemImage: "wallet.pass").font(.headline)
                Spacer()
                Button("지난달 복사") { copying = true }
                Button("배분 설정") {
                    draft = plan?.fields ?? [:]
                    editing = true
                }
            }.disabled(model.busy)
            Divider()
            if let plan {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        donut(plan)
                        legend(plan).frame(minWidth: 280)
                    }
                    VStack { donut(plan); legend(plan) }
                }
                if let unassigned = plan.fields["unassigned"], unassigned != "0" {
                    Text("배분에 반영되지 않은 미지정 소비 \(money(unassigned, "KRW"))")
                        .font(.caption).foregroundStyle(palette.dim)
                }
            } else {
                Text("월 실수령액과 항목별 예산을 설정하세요.").foregroundStyle(palette.dim)
            }
        }
    }

    private func donut(_ plan: FinanceAllocation) -> some View {
        ZStack {
            Circle().stroke(palette.line, style: StrokeStyle(lineWidth: 3, dash: [1, 8]))
            ForEach(plan.parts, id: \.key) { part in
                let gap = min(part.share / 4, 1.5 / 360)
                Circle().trim(from: part.start + gap, to: part.start + part.share - gap)
                    .stroke(part.color, lineWidth: 17)
                    .padding(16).rotationEffect(.degrees(-90))
            }
            VStack(spacing: 5) {
                Text("월 실수령액").foregroundStyle(palette.dim)
                Text(money(plan.fields["salary"], "KRW")).font(.title3.bold())
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text("100% 배분").foregroundStyle(palette.ok)
            }.frame(width: 118)
        }
        .frame(width: 178, height: 178)
        .accessibilityElement(children: .combine)
    }

    private func legend(_ plan: FinanceAllocation) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("항목 · 비중")
                Spacer()
                Text("사용·투자 / 배정액")
            }.font(.caption).foregroundStyle(palette.dim)
            ForEach(plan.parts, id: \.key) { part in
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 5) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.title).bold()
                        Text(part.share, format: .percent.precision(.fractionLength(0...1))).foregroundStyle(part.color)
                        Spacer(minLength: 0)
                        Text(money(part.used.description, "KRW")).bold()
                        Text("/ " + money(part.limit.description, "KRW")).foregroundStyle(palette.dim)
                    }.lineLimit(1).minimumScaleFactor(0.65)
                    ProgressView(value: part.progress).progressViewStyle(.linear).tint(part.color)
                        .accessibilityHidden(true)
                    if part.used > part.limit {
                        Text(money((part.used - part.limit).description, "KRW") + " 초과")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private func flow(_ plan: FinanceAllocation?) -> some View {
        let row = model.items("asset_summary").first { $0["month"] == model.month }
        let net = FinanceAllocation.netFlow(row)
        return panel {
            Label("\(model.month) 현금흐름", systemImage: "chart.bar").font(.headline)
            flowLine("순소비", row?["spending"], palette.ink)
            flowLine("입금", row?["inflow"], palette.ink)
            flowLine("출금", row?["outflow"], palette.ink)
            flowLine("순현금흐름", net?.description, palette.ok)
            flowLine("남은 예산", plan?.remaining.description, palette.accent)
        }
    }

    private func flowLine(_ name: String, _ raw: String?, _ color: Color) -> some View {
        Group {
            Divider()
            HStack {
                Text(name).foregroundStyle(palette.dim)
                Spacer()
                Text(money(raw, "KRW")).font(.headline)
                    .foregroundStyle(raw?.hasPrefix("-") == true ? Color.red : color)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
        }
    }

    private func field(_ key: String) -> Binding<String> {
        Binding(get: { draft[key] ?? "" }, set: { draft[key] = $0 })
    }

    private var editor: some View {
        let plan = FinanceAllocation(draft)
        return VStack(alignment: .leading, spacing: 14) {
            Text("\(model.month) 월급 배분 설정").font(.title2.bold())
            Form {
                TextField("월 실수령액", text: field("salary"))
                ForEach(FinanceAllocation.buckets, id: \.key) { bucket in
                    TextField(bucket.title, text: field(bucket.key))
                }
            }
            if let diff = FinanceAllocation.difference(draft) {
                Text(diff == 0 ? "100% 배분 완료" : money(abs(diff).description, "KRW") + (diff > 0 ? " 미배분" : " 초과"))
            } else {
                Text("실수령액은 1원 이상, 각 항목은 0원 이상으로 숫자만 입력하세요.")
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("취소") { editing = false }.keyboardShortcut(.cancelAction)
                Button("저장") {
                    guard let plan else { return }
                    let command = plan.command(month: model.month)
                    Task { if await model.run(command) != nil { editing = false } }
                }.keyboardShortcut(.defaultAction).disabled(plan == nil)
            }
        }.padding(24).frame(width: 410).disabled(model.busy)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let assets = FinanceAssetSummary(rows: model.items("asset_summary"), month: model.month) {
                HStack(spacing: 12) {
                    ForEach(assets.income, id: \.title) { item in metric(item.title, item.value) }
                }
                Text("수입 합계에는 급여와 기타 수입만 포함됩니다.").font(.caption).foregroundStyle(palette.dim)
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
        }
        .padding(4)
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

}
