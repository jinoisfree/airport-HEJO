import CryptoKit
import Foundation
import OSAKit

struct RecallMailAccount: Identifiable, Sendable {
    let id: String
    let name: String
}

/// Mail은 신뢰할 수 있는 발신 인증 결과와 요청 번호를 제공하지 않는다.
/// 후보는 절대 작업 상태가 되지 않는다. 서로 다른 편지를 시각으로 연결하지 않는다.
struct RecallMailCandidate: Sendable {
    enum Kind: Sendable {
        case start, ready

        static let subjects: [String: Self] = [
            "데이터 내보내기가 진행 중입니다": .start,
            "데이터가 다운로드 준비되었습니다": .ready,
            "데이터 다운로드 준비되었습니다": .ready,
            "Your Claude data export has started": .start,
            "Your Claude data export is ready": .ready
        ]

        var message: String {
            switch self {
            case .start: "내보내기 시작 메일 후보가 있어요. 발신 인증과 요청은 미확인이에요."
            case .ready: "준비 메일 후보가 있어요. 발신 인증과 요청은 미확인이에요. 본인이 요청한 자료인지 직접 확인한 뒤 SSD 수신 폴더에 내려받거나 ‘새 내보내기 선택’을 이용하세요."
            }
        }
    }

    static let lifetime: TimeInterval = 24 * 60 * 60
    static let domains = ["anthropic.com", "mail.anthropic.com", "claude.com"]
    let account: String
    let kind: Kind
    let digest: SHA256.Digest
    let sent: Date
    let received: Date
    var digestHex: String { digest.map { String(format: "%02x", $0) }.joined() }

    init?(account: String, sender: String, subject: String, messageID: String, sent: Date, received: Date) {
        let parts = sender.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...64).contains(parts[0].utf8.count),
              parts[0].first != ".", parts[0].last != ".", !parts[0].contains(".."),
              parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._+-".contains($0)) }),
              Self.domains.contains(parts[1].lowercased()), let kind = Kind.subjects[subject],
              !messageID.isEmpty, messageID.utf8.count <= 998,
              messageID.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        self.account = account
        self.kind = kind
        self.digest = SHA256.hash(data: Data(messageID.utf8))
        self.sent = sent
        self.received = received
    }
}

struct RecallMailWatch {
    let account: String
    let since: Date
    var deadline: Date { since.addingTimeInterval(RecallMailCandidate.lifetime) }
    private var seen: [SHA256.Digest: (kind: RecallMailCandidate.Kind, sent: Date)] = [:]
    private(set) var latest: RecallMailCandidate?

    init(account: String, since: Date) {
        self.account = account
        self.since = since
    }

    mutating func update(_ candidates: [RecallMailCandidate], now: Date) -> RecallMailCandidate.Kind? {
        guard since <= now, now < deadline else {
            latest = nil
            return nil
        }
        // 같은 ID로 다른 알림을 보낸 경우 행 순서에 관계없이 둘 다 제외한다.
        var fresh: [RecallMailCandidate] = []
        var conflicts = Set<SHA256.Digest>()
        for item in candidates {
            guard item.account == account, since <= item.sent, item.sent <= item.received,
                  item.received <= now else { continue }
            if let previous = seen[item.digest] {
                if previous.kind != item.kind || previous.sent != item.sent {
                    conflicts.insert(item.digest)
                    if latest?.digest == item.digest { latest = nil }
                }
                continue
            }
            seen[item.digest] = (item.kind, item.sent)
            fresh.append(item)
        }
        var notice: RecallMailCandidate.Kind?
        for item in fresh.sorted(by: { $0.sent < $1.sent }) {
            guard !conflicts.contains(item.digest), latest.map({ item.sent >= $0.sent }) ?? true else { continue }
            latest = item
            notice = item.kind
        }
        return notice
    }
}

protocol RecallMailReading: Sendable {
    func accounts() async throws -> [RecallMailAccount]
    func candidates(account: String, mailbox: String, since: Date) async throws -> [RecallMailCandidate]
}

actor RecallMailReader: RecallMailReading {
    private func rows(_ source: String) throws -> [NSAppleEventDescriptor] {
        try Task.checkCancellation()
        let script = OSAScript(source: """
        with timeout of 10 seconds
            tell application id "com.apple.mail"
                set outputRows to {}
                \(source)
                return outputRows
            end tell
        end timeout
        """)
        guard let list = script.executeAndReturnError(nil), list.descriptorType == typeAEList else {
            throw CocoaError(.fileReadNoPermission)
        }
        return (0..<list.numberOfItems).compactMap { list.atIndex($0 + 1) }
    }

    func accounts() throws -> [RecallMailAccount] {
        try rows("""
        repeat with a in (every account whose enabled is true)
            set end of outputRows to {id of a, name of a}
        end repeat
        """).compactMap { row in
            guard let id = row.atIndex(1)?.stringValue, Self.validID(id),
                  let name = row.atIndex(2)?.stringValue else { return nil }
            return RecallMailAccount(id: id, name: name)
        }
    }

    static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
        }
    }

    static func mailboxLiteral(_ name: String) -> String? {
        guard (1...255).contains(name.utf8.count),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0) || " ._-[]()/".unicodeScalars.contains($0)
              }) else { return nil }
        return "\"\(name)\""
    }

    func candidates(account: String, mailbox: String, since: Date) throws -> [RecallMailCandidate] {
        guard Self.validID(account), let literal = Self.mailboxLiteral(mailbox) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let seconds = max(0, min(Int(Date().timeIntervalSince(since)), Int(RecallMailCandidate.lifetime)))
        let subjects = RecallMailCandidate.Kind.subjects.keys.map { "subject is \"\($0)\"" }.joined(separator: " or ")
        let domains = RecallMailCandidate.domains.map { "sender contains \"@\($0)\"" }.joined(separator: " or ")
        return try rows("""
        set selectedAccount to first account whose id is "\(account)" and enabled is true
        set selectedBox to mailbox \(literal) of selectedAccount
        set cutoff to (current date) - \(seconds + 1)
        set matchesFound to (every message of selectedBox whose date received ≥ cutoff and (\(domains)) and (\(subjects)))
        repeat with m in matchesFound
            set addr to extract address from (sender of m)
            if message id of m is not missing value then
                set end of outputRows to {addr, subject of m, message id of m, date sent of m, date received of m}
            end if
        end repeat
        """).compactMap { row in
            guard let sender = row.atIndex(1)?.stringValue, let subject = row.atIndex(2)?.stringValue,
                  let id = row.atIndex(3)?.stringValue, let sent = row.atIndex(4)?.dateValue,
                  let received = row.atIndex(5)?.dateValue else { return nil }
            return RecallMailCandidate(account: account, sender: sender, subject: subject,
                                       messageID: id, sent: sent, received: received)
        }
    }
}
