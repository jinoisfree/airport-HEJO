import Foundation
import HejoCore

extension FinanceBucket {
    var movementTitle: String {
        switch self {
        case .unassigned: "미지정"
        case .allowance: "용돈"
        case .living: "생활비"
        case .fixed: "고정비"
        case .investment: "투자예산"
        }
    }
}

enum MovementKind: String, CaseIterable {
    case purchase, refund, deposit, withdraw, transfer, topup, payment, earn, redeem, expire, adjustment

    var title: String {
        switch self {
        case .purchase: "구매"
        case .refund: "환불"
        case .deposit: "입금"
        case .withdraw: "출금"
        case .transfer: "본인 이체"
        case .topup: "페이 충전"
        case .payment: "카드대금 납부"
        case .earn: "포인트 적립"
        case .redeem: "포인트 사용"
        case .expire: "포인트 소멸"
        case .adjustment: "잔액 조정"
        }
    }

    var buckets: [FinanceBucket] {
        switch self {
        case .purchase, .withdraw: [.unassigned, .allowance, .living, .fixed]
        case .transfer: [.unassigned, .investment]
        default: [.unassigned]
        }
    }

    var destination: String? {
        switch self {
        case .transfer: "bank"
        case .topup: "wallet"
        case .payment: "credit"
        default: nil
        }
    }

    var sources: [String] {
        switch self {
        case .purchase, .refund: ["bank", "credit", "debit", "wallet"]
        case .earn, .redeem, .expire: ["points"]
        case .adjustment: []
        default: ["bank"]
        }
    }

    static func choices(bank: Bool, row: MovementDraft.Row) -> [Self] {
        guard bank else { return allCases.filter { $0 != .adjustment } }
        let outgoing: [Self] = [.withdraw, .transfer, .topup, .payment]
        if let direction = row["direction"] {
            if direction == "deposit" { return [.deposit] }
            if direction == "withdraw" { return outgoing }
        } else if let reason = row["reason"] {
            if reason.hasPrefix("입금") { return [.deposit] }
            if reason.hasPrefix("출금") { return outgoing }
        }
        return [.deposit] + outgoing
    }
}

struct DepositIncome {
    enum Kind: String, CaseIterable {
        case salary, other, unclassified

        var title: String {
            switch self {
            case .salary: "급여"
            case .other: "기타 수입"
            case .unclassified: "미분류"
            }
        }
    }

    let id: String
    let kind: Kind
    let excluded: Bool
    let accountID: String?

    init?(_ row: MovementDraft.Row) {
        guard row["type"] == "movement", row["kind"] == "deposit",
              let id = row["id"], !id.isEmpty,
              let kind = Kind(rawValue: row["income_kind"] ?? "unclassified") else { return nil }
        self.id = id
        self.kind = kind
        accountID = row["account_id"]
        excluded = !(row["link_id"] ?? "").isEmpty || row["suppressed"] == "true"
    }

    func request(_ selection: Kind) -> MovementDraft.Row? {
        guard !excluded, selection != kind else { return nil }
        return ["action": "income", "id": id, "income_kind": selection.rawValue]
    }

    struct Transfer {
        let source: String
        let command: MovementDraft.Row
    }

    func transfers(accounts: [MovementDraft.Row]) -> [Transfer] {
        guard !excluded, let accountID, !accountID.isEmpty else { return [] }
        let active = MovementDraft.activeAccounts(accounts)
        guard active.contains(where: { $0["id"] == accountID && $0["kind"] == "bank" }) else { return [] }
        return active.compactMap { account in
            guard account["kind"] == "bank", let source = account["id"],
                  !source.isEmpty, source != accountID else { return nil }
            return Transfer(source: account["name"] ?? source,
                            command: ["action": "deposit_transfer", "id": id, "account_id": source])
        }
    }
}

struct MovementDraft {
    typealias Row = [String: String]
    let row: Row
    let kinds: [MovementKind]
    var kind: MovementKind
    var instant: Date
    var account: String
    var peer: String
    var amount: String
    var merchant: String
    var months: String
    var points: String
    var used: String
    var original: String
    var bucket: FinanceBucket
    var eligible: Bool

    static func activeAccounts(_ accounts: [Row]) -> [Row] {
        accounts.filter { $0["archived"] != "true" }
    }

    init(row: Row, month: String, bank: Bool = false) {
        self.row = row
        let choices = MovementKind.choices(bank: bank, row: row)
        kinds = choices
        let existing = row["kind"] == "cancel" ? MovementKind.refund : MovementKind(rawValue: row["kind"] ?? "")
        kind = existing.flatMap { choices.contains($0) ? $0 : nil } ?? choices[0]
        let now = Date.now
        let first = LedgerDate.parse(month + "-01T12:00:00+09:00")
        instant = LedgerDate.parse(row["occurred_at"] ?? "") ??
            (now.formatted(LedgerDate.local).hasPrefix(month) ? now : first ?? now)
        account = row["account_id"] ?? ""
        peer = kind.destination == nil ? "" : row["peer_id"] ?? ""
        amount = row["amount"] ?? ""
        merchant = row["merchant"] ?? ""
        months = row["installments"] ?? "1"
        points = row["points_id"] ?? ""
        used = row["points_amount"] == "0" ? "" : row["points_amount"] ?? ""
        original = row["original_id"] ?? ""
        bucket = FinanceBucket(rawValue: row["bucket"] ?? "") ?? .unassigned
        eligible = row["eligible"] != "false"
    }

    var isInbox: Bool { row["type"] == "inbox" }
    var editing: Bool { row["type"] == "movement" }

    static func editable(_ row: Row) -> Bool {
        row["type"] == "movement" && (row["link_id"] ?? "").isEmpty &&
            (row["inbox_id"] ?? "").isEmpty && row["kind"] != "adjustment"
    }

    private func positive(_ input: String) -> Bool {
        input.utf8.count <= 18 && input.utf8.allSatisfy { (48...57).contains($0) } && (Int(input) ?? 0) > 0
    }

    func request(accounts allAccounts: [Row]) -> Row? {
        let accounts = Self.activeAccounts(allAccounts)
        guard kinds.contains(kind), kind.buckets.contains(bucket), positive(amount),
              let source = accounts.first(where: { $0["id"] == account })?["kind"],
              kind.sources.contains(source) else { return nil }
        var fields = ["action": "movement", "kind": kind.rawValue, "account_id": account,
                      "merchant": merchant, "amount": amount, "peer_id": "", "original_id": "",
                      "installments": "1", "points_id": "", "points_amount": "0",
                      "bucket": bucket.rawValue, "eligible": "true"]
        if editing {
            guard Self.editable(row), let id = row["id"], !id.isEmpty else { return nil }
            fields["id"] = id
        }
        if isInbox {
            guard row["status"] == "review", (row["transaction_id"] ?? "").isEmpty,
                  let id = row["id"], !id.isEmpty,
                  (row["amount"] ?? "").isEmpty || row["amount"] == amount,
                  (row["currency"] ?? "KRW") == "KRW" else { return nil }
            fields["inbox_id"] = id
        }
        if let timestamp = row["occurred_at"], LedgerDate.parse(timestamp) == instant {
            fields["occurred_at"] = timestamp
        } else {
            guard !isInbox else { return nil }
            fields["occurred_at"] = instant.ISO8601Format()
        }
        if let destination = kind.destination {
            guard peer != account, accounts.contains(where: { $0["id"] == peer && $0["kind"] == destination })
            else { return nil }
            fields["peer_id"] = peer
        }
        if kind == .purchase && source == "credit" {
            guard positive(months), let count = Int(months), count <= 120 else { return nil }
            fields["installments"] = months
            fields["eligible"] = String(eligible)
        }
        if kind == .refund {
            guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            fields["original_id"] = original
        }
        if kind == .purchase || kind == .refund {
            if !used.isEmpty {
                guard positive(used) else { return nil }
                fields["points_amount"] = used
                if kind == .purchase {
                    guard accounts.contains(where: { $0["id"] == points && $0["kind"] == "points" })
                    else { return nil }
                    fields["points_id"] = points
                }
            } else if kind == .purchase && !points.isEmpty { return nil }
        }
        return fields
    }
}
