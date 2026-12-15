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
    case allocation, benefit, question, connection
    case questionCount = "question_count"
    case importRow = "import"
}

public enum FinanceBucket: String, Sendable, CaseIterable {
    case allowance, living, fixed, investment
    case unassigned = ""
}

public enum FinanceAnswer: String, Sendable, CaseIterable {
    case salary, other, refund, transfer
}

public enum FinanceImportFormat: String, Sendable {
    case csv, xlsx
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
                 closeDay: String? = nil, dueDay: String? = nil,
                 threshold: String? = nil, weekendEarly: Bool? = nil)
    case accountArchive(id: String)
    case accountRestore(id: String)
    case accountDelete(id: String)
    case movement(accountID: String, kind: FinanceMovementKind, amount: String, occurredAt: String,
                  id: String? = nil, peerID: String? = nil, merchant: String? = nil,
                  installments: String? = nil, originalID: String? = nil, pointsID: String? = nil,
                  pointsAmount: String? = nil, inboxID: String? = nil,
                  bucket: FinanceBucket? = nil, eligible: Bool? = nil)
    case movementDelete(id: String)
    case link(id: String, peerID: String)
    case unlink(id: String)
    case depositTransfer(id: String, account: String)
    case duplicate(id: String, peerID: String)
    case unduplicate(id: String)
    case income(id: String, kind: FinanceIncomeKind)
    case reconcile(accountID: String, actual: String, expected: String)
    case allocation(month: String, salary: String, allowance: String, living: String,
                    fixed: String, investment: String)
    case allocationCopy(month: String)
    case questionCount
    case answer(id: String, answer: FinanceAnswer, accountID: String? = nil)
    case importPreview(accountID: String, format: FinanceImportFormat, content: String)
    case importApply(accountID: String, format: FinanceImportFormat, content: String, indices: [Int])
    /// 금융 총괄이 도구로 장부를 바꾼 기록(새 것부터).
    case changes
    /// 그 변경이 건드린 자료만 바뀌기 전 값으로 되돌린다. 그 뒤에 바뀐 내용이 있으면 `invalid_request`.
    case changeUndo(id: String)

    public var fields: [String: String] {
        let values: [String: String?]
        switch self {
        case let .snapshot(month):
            values = ["action": "snapshot", "month": month]
        case let .account(name, kind, opening, openedAt, id, source, linked, close, due, threshold, early):
            values = [
                "action": "account", "name": name, "kind": kind.rawValue, "opening": opening,
                "opened_at": openedAt, "id": id, "source": source, "linked_id": linked,
                "close_day": close, "due_day": due,
                "threshold": threshold, "weekend_early": early.map(String.init),
            ]
        case let .accountArchive(id):
            values = ["action": "account_archive", "id": id]
        case let .accountRestore(id):
            values = ["action": "account_restore", "id": id]
        case let .accountDelete(id):
            values = ["action": "account_delete", "id": id]
        case let .movement(account, kind, amount, time, id, peer, merchant, installments,
                           original, points, pointsAmount, inbox, bucket, eligible):
            values = [
                "action": "movement", "account_id": account, "kind": kind.rawValue, "amount": amount,
                "occurred_at": time, "id": id, "peer_id": peer, "merchant": merchant,
                "installments": installments, "original_id": original, "points_id": points,
                "points_amount": pointsAmount, "inbox_id": inbox,
                "bucket": bucket?.rawValue, "eligible": eligible.map(String.init),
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
        case let .allocation(month, salary, allowance, living, fixed, investment):
            values = ["action": "allocation", "month": month, "salary": salary,
                      "allowance": allowance, "living": living, "fixed": fixed, "investment": investment]
        case let .allocationCopy(month):
            values = ["action": "allocation_copy", "month": month]
        case .questionCount:
            values = ["action": "question_count"]
        case let .answer(id, answer, account):
            values = ["action": "answer", "id": id, "answer": answer.rawValue, "account_id": account]
        case let .importPreview(account, format, content):
            values = ["action": "import_preview", "account_id": account,
                      "format": format.rawValue, "content": content]
        case let .importApply(account, format, content, indices):
            values = ["action": "import_apply", "account_id": account,
                      "format": format.rawValue, "content": content,
                      "indices": indices.map(String.init).joined(separator: ",")]
        case .changes:
            values = ["action": "changes"]
        case let .changeUndo(id):
            values = ["action": "change_undo", "id": id]
        }
        return values.compactMapValues { $0 }
    }
}
