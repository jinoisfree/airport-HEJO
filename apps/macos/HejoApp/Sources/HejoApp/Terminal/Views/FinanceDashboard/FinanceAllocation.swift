import SwiftUI

struct FinanceAllocation {
    static let buckets: [(key: String, title: String, color: Color)] = [
        ("allowance", "용돈", Color(red: 0.46, green: 0.73, blue: 1)),
        ("living", "생활비", Color(red: 1, green: 0.76, blue: 0.27)),
        ("fixed", "고정비", Color(red: 0.29, green: 0.84, blue: 0.73)),
        ("investment", "투자예산", Color(red: 0.71, green: 0.59, blue: 1))
    ]

    struct Part {
        let key: String
        let title: String
        let color: Color
        let start: Double
        let share: Double
        let limit: Decimal
        let used: Decimal

        var progress: Double {
            guard limit > 0 else { return 0 }
            return min(1, max(0, NSDecimalNumber(decimal: used / limit).doubleValue))
        }
    }

    let fields: [String: String]
    let parts: [Part]
    let remaining: Decimal

    static func difference(_ fields: [String: String]) -> Decimal? {
        func amount(_ key: String) -> Decimal? {
            guard let raw = fields[key], raw.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(raw) else { return nil }
            return Decimal(value)
        }
        guard var diff = amount("salary"), diff > 0 else { return nil }
        for bucket in buckets {
            guard let value = amount(bucket.key) else { return nil }
            diff -= value
        }
        return diff
    }

    init?(_ fields: [String: String]) {
        guard Self.difference(fields) == 0, let salary = Int(fields["salary"] ?? "") else { return nil }
        var parts: [Part] = []
        var start = 0.0
        var remaining = Decimal(salary)
        for bucket in Self.buckets {
            guard let limit = Int(fields[bucket.key] ?? ""),
                  let used = Int(fields[bucket.key + "_used"] ?? "0") else { return nil }
            let share = Double(limit) / Double(salary)
            parts.append(Part(key: bucket.key, title: bucket.title, color: bucket.color,
                              start: start, share: share, limit: Decimal(limit), used: Decimal(used)))
            start += share
            remaining -= Decimal(used)
        }
        self.fields = fields
        self.parts = parts
        self.remaining = remaining
    }

    func command(month: String) -> [String: String] {
        var cmd = ["action": "allocation", "month": month]
        for key in ["salary"] + Self.buckets.map(\.key) { cmd[key] = fields[key] }
        return cmd
    }

    static func netFlow(_ row: [String: String]?) -> Decimal? {
        guard let inflow = Int(row?["inflow"] ?? ""), let outflow = Int(row?["outflow"] ?? "") else { return nil }
        return Decimal(inflow) - Decimal(outflow)
    }
}
