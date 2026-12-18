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
            case .ready: "준비 메일 후보가 있어요. 발신 인증과 요청은 미확인이에요. 직접 확인하고 내려받은 뒤 관제실에서 ‘새 내보내기 선택’을 누르세요."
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
        guard parts.count == 2, !parts[0].isEmpty, Self.domains.contains(parts[1].lowercased()),
              !sender.contains(where: { $0.isWhitespace }), let kind = Kind.subjects[subject],
              !messageID.isEmpty, messageID.utf8.count <= 998,
              !messageID.contains(where: { $0.isWhitespace }) else { return nil }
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
    private var seen = Set<SHA256.Digest>()
    private(set) var latest: RecallMailCandidate?

    init(account: String, since: Date) {
        self.account = account
        self.since = since
    }

    mutating func update(_ candidates: [RecallMailCandidate], now: Date) -> RecallMailCandidate.Kind? {
        let cutoff = now.addingTimeInterval(-RecallMailCandidate.lifetime)
        if let latest, latest.sent <= cutoff { self.latest = nil }
        var notice: RecallMailCandidate.Kind?
        for item in candidates.sorted(by: { $0.sent < $1.sent }) {
            guard item.account == account, item.received >= since, item.received <= now,
                  item.sent <= item.received, item.sent > cutoff,
                  latest.map({ item.sent >= $0.sent }) ?? true,
                  seen.insert(item.digest).inserted else { continue }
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
