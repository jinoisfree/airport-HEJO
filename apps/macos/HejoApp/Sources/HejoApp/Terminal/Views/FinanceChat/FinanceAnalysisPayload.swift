import CoreFoundation
import Foundation

/// 화면에 표시하지 못하는 항목이 하나라도 있으면 전송을 제안하지 않는다.
struct FinanceAnalysisPayload {
    struct Period: Identifiable {
        let id: String
        var items: [Item] = []
    }

    struct Item {
        let label: String
        let amount: String

        init?(_ label: String, _ raw: String, count: Bool = false) {
            guard let number = Int(raw), String(number) == raw, !count || number >= 0 else { return nil }
            self.label = label
            amount = number.formatted(.number.locale(Locale(identifier: "ko_KR"))) + (count ? "장" : "원")
        }
    }

    let summary: String
    let periods: [Period]
    let json: String

    private static let metrics = [
        "assets": "현재 자산", "debt": "부채", "net": "순자산", "inflow": "은행 입금", "outflow": "은행 출금",
        "salary": "급여", "other_income": "기타 수입", "income": "수입 합계", "unclassified": "미분류 입금",
        "due": "카드 결제 예정액", "spending": "순소비", "budget": "월 예산", "budget_used": "월 예산 사용액",
        "benefit_count": "실적 기준을 설정한 카드", "benefit_remaining": "실적 부족액 합계",
        "allowance": "용돈 예산", "allowance_used": "용돈 사용액", "living": "생활비 예산",
        "living_used": "생활비 사용액", "fixed": "고정비 예산", "fixed_used": "고정비 사용액",
        "investment": "투자 예산", "investment_used": "투자 사용액"
    ]

    init?(_ payload: String) {
        let titles = ["summary": "요약", "comparison": "월별 비교", "categories": "분류별 합계",
                      "cashflow": "은행 입출금", "merchants": "가맹점별 합계",
                      "transactions": "거래 내역", "recurring": "반복 결제"]
        guard payload.utf8.count <= 16 * 1024,
              let data = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              Set(data.keys) == ["intent", "months", "transactions", "truncated"],
              let intent = data["intent"] as? String, let title = titles[intent],
              let months = data["months"] as? [[String: Any]], (1...3).contains(months.count),
              let transactions = data["transactions"] as? [[String: String]], transactions.count <= 60,
              let flag = data["truncated"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
              !flag.boolValue || transactions.count == 60,
              let formatted = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
        else { return nil }
        let details = ["cashflow", "transactions", "recurring"].contains(intent)
        guard details || transactions.isEmpty else { return nil }
        var periods = [Period]()
        for var fields in months {
            guard let month = fields.removeValue(forKey: "month") as? String,
                  month.wholeMatch(of: /[0-9]{4}-(0[1-9]|1[0-2])/) != nil,
                  !month.hasPrefix("0000"), !periods.contains(where: { $0.id == month }) else { return nil }
            var period = Period(id: month)
            switch intent {
            case "summary", "comparison":
                for key in fields.keys.sorted() {
                    guard let label = Self.metrics[key], let value = fields[key] as? String,
                          let item = Item(label, value, count: key == "benefit_count") else { return nil }
                    period.items.append(item)
                }
            case "merchants", "categories":
                let key = intent == "merchants" ? "merchant_totals" : "category_totals"
                guard fields.count == 1, let totals = fields[key] as? [String: String] else { return nil }
                for (name, value) in totals.sorted(by: { $0.key < $1.key }) {
                    guard Self.validLabel(name), let item = Item(name, value) else { return nil }
                    period.items.append(item)
                }
            default:
                guard fields.isEmpty else { return nil }
            }
            periods.append(period)
        }
        for row in transactions {
            let bank = intent == "cashflow"
            let names = [row["category"], row["merchant"]].compactMap { $0 }
            guard Set(row.keys).isSubset(of: ["date", "kind", "amount", "category", "merchant"]),
                  (!bank || names.isEmpty), names.allSatisfy(Self.validLabel),
                  let date = row["date"], Self.validDate(date),
                  let index = periods.firstIndex(where: { date.hasPrefix($0.id) }),
                  let kind = row["kind"], ["inflow", "outflow"].contains(kind),
                  let amount = row["amount"], !amount.hasPrefix("-") else { return nil }
            let direction = kind == "inflow" ? (bank ? "입금" : "취소·환불") : (bank ? "출금" : "지출")
            let label = ([date, direction] + names).joined(separator: " · ")
            guard let item = Item(label, amount) else { return nil }
            periods[index].items.append(item)
        }
        self.periods = periods
        summary = "\(title) · \(periods.count)개월" + (details ? " · 거래 \(transactions.count)건" : "")
            + (flag.boolValue ? " (일부 생략)" : "")
        json = String(decoding: formatted, as: UTF8.self)
    }

    private static func validDate(_ date: String) -> Bool {
        guard let parts = date.wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})/) else { return false }
        return DateComponents(calendar: Calendar(identifier: .gregorian), year: Int(parts.1),
                              month: Int(parts.2), day: Int(parts.3)).isValidDate
    }

    // 가맹점과 분류의 허용 목록은 서버에서 관리한다.
    private static func validLabel(_ name: String) -> Bool {
        name.wholeMatch(of: #/[가-힣A-Za-z0-9]+( [가-힣A-Za-z0-9]+)*/#) != nil
    }
}
