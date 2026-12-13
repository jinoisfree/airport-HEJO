/// 계약 17절. 금액과 스위치도 서버가 보낸 문자열 그대로 유지한다.
public struct FinanceResponse: Codable, Sendable {
    public let rows: [[String: String]]

    /// 기존 거래와 알 수 없는 행은 rows에 그대로 두고 자산과 알림 행을 분류한다.
    public var assetRows: [FinanceRowType: [[String: String]]] {
        var result: [FinanceRowType: [[String: String]]] = [:]
        for row in rows {
            guard let type = row["type"], let key = FinanceRowType(rawValue: type) else { continue }
            result[key, default: []].append(row)
        }
        return result
    }
}

public enum FinanceRowType: String, Sendable {
    case account, movement, candidate, due, inbox
    case duplicateCandidate = "duplicate_candidate"
    case assetSummary = "asset_summary"
}

public enum FinanceAccountKind: String, Sendable, CaseIterable {
    case bank, credit, debit, wallet, points
}

public enum FinanceMovementKind: String, Sendable, CaseIterable {
    case deposit, withdraw, purchase, refund, transfer, topup, payment, earn, redeem, expire
}

public enum FinanceIncomeKind: String, Sendable, CaseIterable {
    case salary, other, unclassified
}

public enum FinanceCommand: Sendable {
    case snapshot(month: String? = nil)
    case account(name: String, kind: FinanceAccountKind, opening: String, openedAt: String,
                 id: String? = nil, source: String? = nil, linkedID: String? = nil,
                 closeDay: String? = nil, dueDay: String? = nil)
    case movement(accountID: String, kind: FinanceMovementKind, amount: String, occurredAt: String,
                  id: String? = nil, peerID: String? = nil, merchant: String? = nil,
                  installments: String? = nil, originalID: String? = nil, pointsID: String? = nil,
                  pointsAmount: String? = nil, inboxID: String? = nil)
    case movementDelete(id: String)
    case link(id: String, peerID: String)
    case unlink(id: String)
    case depositTransfer(id: String, account: String)
    case duplicate(id: String, peerID: String)
    case unduplicate(id: String)
    case income(id: String, kind: FinanceIncomeKind)
    case reconcile(accountID: String, actual: String, expected: String)

    public var fields: [String: String] {
        let values: [String: String?]
        switch self {
        case let .snapshot(month):
            values = ["action": "snapshot", "month": month]
        case let .account(name, kind, opening, openedAt, id, source, linked, close, due):
            values = [
                "action": "account", "name": name, "kind": kind.rawValue, "opening": opening,
                "opened_at": openedAt, "id": id, "source": source, "linked_id": linked,
                "close_day": close, "due_day": due,
            ]
        case let .movement(account, kind, amount, time, id, peer, merchant, installments,
                           original, points, pointsAmount, inbox):
            values = [
                "action": "movement", "account_id": account, "kind": kind.rawValue, "amount": amount,
                "occurred_at": time, "id": id, "peer_id": peer, "merchant": merchant,
                "installments": installments, "original_id": original, "points_id": points,
                "points_amount": pointsAmount, "inbox_id": inbox,
            ]
        case let .movementDelete(id):
            values = ["action": "movement_delete", "id": id]
        case let .link(id, peer):
            values = ["action": "link", "id": id, "peer_id": peer]
        case let .unlink(id):
            values = ["action": "unlink", "id": id]
        case let .depositTransfer(id, account):
            values = ["action": "deposit_transfer", "id": id, "account_id": account]
        case let .duplicate(id, peer):
            values = ["action": "duplicate", "id": id, "peer_id": peer]
        case let .unduplicate(id):
            values = ["action": "unduplicate", "id": id]
        case let .income(id, kind):
            values = ["action": "income", "id": id, "income_kind": kind.rawValue]
        case let .reconcile(account, actual, expected):
            values = ["action": "reconcile", "account_id": account, "actual": actual, "expected": expected]
        }
        return values.compactMapValues { $0 }
    }
}
