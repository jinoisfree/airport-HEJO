import SwiftUI

struct FinanceInboxLink {
    typealias Row = [String: String]
    let first: Row
    let second: Row
    let reason: String?
    let command: Row

    var unlinkNotice: String {
        guard reason == nil, [first, second].contains(where: { !($0["generated_from"] ?? "").isEmpty })
        else { return "" }
        return "\n본인 이체로 생성한 출금만 삭제하고 입금의 원래 수입 분류를 복원합니다. 이 출금과 중복 처리한 알림이 있다면 먼저 중복을 해제하세요."
    }

    static func pairs(movements: [Row], candidates: [Row]) -> [Self] {
        let byID = Dictionary(grouping: movements) { $0["id"] ?? "" }
        let proposals: [Self] = candidates.compactMap { candidate in
            guard let id = candidate["id"], let peer = candidate["peer_id"], id != peer,
                  let first = byID[id]?.first, let second = byID[peer]?.first,
                  (first["link_id"] ?? "").isEmpty, (second["link_id"] ?? "").isEmpty else { return nil }
            return Self(first: first, second: second, reason: candidate["reason"] ?? "연결 후보",
                        command: ["action": "link", "id": id, "peer_id": peer])
        }
        // 양쪽 이동에 link_id가 있으므로 각 쌍은 한 번만 표시한다.
        let linked: [Self] = movements.compactMap { first in
            guard let id = first["id"], let peer = first["link_id"], id < peer,
                  let second = byID[peer]?.first, second["link_id"] == id else { return nil }
            return Self(first: first, second: second, reason: nil,
                        command: ["action": "unlink", "id": id])
        }
        return proposals + linked
    }
}

struct FinanceInboxLinks: View {
    let model: FinanceModel
    @Local private var selection: FinanceInboxLink? = nil

    var body: some View {
        let pairs = FinanceInboxLink.pairs(movements: model.items("movement"), candidates: model.items("candidate"))
        let accounts = model.items("account")
        if !pairs.isEmpty {
            DisclosureGroup("전체 자금 이동 · 연결 후보 \(pairs.filter { $0.reason != nil }.count)건 및 연결 내역") {
                ForEach(pairs, id: \.command) { pair in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pair.reason ?? "연결됨").font(.caption).foregroundStyle(.secondary)
                            Text(Self.summary(pair.first, accounts))
                            Text(Self.summary(pair.second, accounts))
                        }
                        Spacer()
                        Button(pair.reason == nil ? "연결 해제…" : "연결…") { selection = pair }
                    }
                }
            }
            .padding(8)
            .alert(selection?.reason == nil ? "연결을 해제할까요?" : "같은 자금 이동으로 연결할까요?",
                   isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }),
                   presenting: selection) { pair in
                Button(pair.reason == nil ? "연결 해제" : "연결") {
                    Task { await model.run(pair.command) }
                }
                Button("취소", role: .cancel) {}
            } message: { pair in
                Text("\(Self.summary(pair.first, accounts))\n\(Self.summary(pair.second, accounts))\(pair.unlinkNotice)")
            }
        }
    }

    static func summary(_ row: [String: String], _ accounts: [[String: String]]) -> String {
        let name = accounts.first { $0["id"] == row["account_id"] }?["name"]
        let peer = accounts.first { $0["id"] == row["peer_id"] }?["name"]
        let kind = MovementKind(rawValue: row["kind"] ?? "")?.title ?? row["kind"]
        return [LedgerDate.stamp(row), name, kind, peer, row["merchant"], payment(row)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
