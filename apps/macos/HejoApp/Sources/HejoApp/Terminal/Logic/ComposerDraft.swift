// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 같은 시도의 재시도가 같은 `client_message_id`를 쓰게 한다(멱등 전송).
/// 보낼 내용(본문·받는 직원·첨부)이 같으면 같은 값을, 하나라도 달라지면 새 UUID를 준다. 보내는 방식은 보지 않는다.
/// 입력창은 보내는 순간 비우고 실패하면 초안과 함께 되돌린다.
struct SubmissionTracker: Equatable, Sendable {
    private(set) var fingerprint: String?
    private(set) var clientMessageID: String?

    static func fingerprint(text: String, to: [String]?, attachments: [String]?, artifact: ArtifactContext? = nil) -> String {
        [text, (to ?? []).joined(separator: ","), (attachments ?? []).joined(separator: ","),
         artifact.map { String(describing: $0) } ?? ""]
            .joined(separator: "\u{1F}")
    }

    mutating func id(for fingerprint: String, make: () -> String) -> String {
        if self.fingerprint == fingerprint, let clientMessageID { return clientMessageID }
        let fresh = make()
        self.fingerprint = fingerprint
        clientMessageID = fresh
        return fresh
    }

    mutating func reset() {
        fingerprint = nil
        clientMessageID = nil
    }
}

/// 한 주제의 입력창 상태(I7·I8·I10). **메모리에만** 둔다: 디스크·UserDefaults·로그에 저장하지 않는다.
struct TopicDraft: Equatable, Sendable {
    static let historyMax = 50

    var text = ""
    var attachments: [AttachmentChip] = []
    var tracker = SubmissionTracker()
    /// 마지막으로 보낸 메시지의 전달들(상태 표시용). 끝난 전달은 지운다.
    var deliveries: [Delivery] = [] {
        didSet {
            if !unconfirmedDeliveryIDs.isEmpty {
                unconfirmedDeliveryIDs.formIntersection(deliveries.lazy.filter { $0.state == .queued || $0.state == .running }.map(\.id))
            }
        }
    }
    var deliveryMode: SendMode?
    private(set) var unconfirmedDeliveryIDs: Set<String> = []

    mutating func markDeliveriesUnconfirmed(_ deliveries: [Delivery]) {
        unconfirmedDeliveryIDs.formUnion(deliveries.lazy.filter { $0.state == .queued || $0.state == .running }.map(\.id))
    }

    mutating func confirmDeliveryStarted(_ deliveryID: String, recipient: String) -> Bool {
        guard let index = deliveries.firstIndex(where: { $0.id == deliveryID && $0.recipientProfile == recipient }),
              deliveries[index].state == .queued || deliveries[index].state == .running else { return false }
        let wasUnconfirmed = unconfirmedDeliveryIDs.remove(deliveryID) != nil
        if deliveries[index].state == .running { return wasUnconfirmed }
        deliveries[index].state = .running
        return true
    }

    /// 지난 메시지를 불러와 보는 중이면 끝에서부터의 위치(1 = 가장 최근). 아니면 `nil`.
    private(set) var historyOffset: Int?
    private var stashed = ""

    var isBrowsingHistory: Bool { historyOffset != nil }
    var hasUploading: Bool { attachments.contains { $0.isUploading } }
    var hasFailedAttachment: Bool { attachments.contains { $0.isFailed } }
    var uploadedAttachmentIDs: [String] { attachments.compactMap(\.uploadedID) }
    var attachmentTextHint: String? {
        guard !attachments.isEmpty, !hasUploading, !hasFailedAttachment,
              text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return "파일과 함께 보낼 메시지를 입력해 주세요."
    }

    /// 아무것도 담지 않았다(저장소에서 치워도 된다).
    var isEmpty: Bool { text.isEmpty && attachments.isEmpty && deliveries.isEmpty }

    /// 사용자가 글을 고쳤다. 불러온 지난 메시지에서 벗어나면 히스토리 보기를 끝낸다.
    /// 현재 페이지와 전송 중인 글의 이력은 보기를 이어갈지 판정할 때만 만든다.
    mutating func edit(_ newText: String, history: @autoclosure () -> [String]) {
        if let offset = historyOffset {
            let sent = history()
            let index = sent.count - offset
            if !sent.indices.contains(index) || sent[index] != newText {
                historyOffset = nil
                stashed = ""
            }
        }
        text = newText
    }

    /// 한 칸 오래된 메시지(처음이면 가장 최근). 불러올 것이 없으면 `false`.
    mutating func historyOlder(_ history: [String]) -> Bool {
        guard !history.isEmpty else { return false }
        let next: Int
        if let offset = historyOffset { next = min(offset + 1, history.count) } else { stashed = text; next = 1 }
        historyOffset = next
        text = history[history.count - next]
        return true
    }

    /// 한 칸 최근 메시지. 가장 최근을 지나면 보던 글로 돌아간다.
    mutating func historyNewer(_ history: [String]) -> Bool {
        guard let offset = historyOffset else { return false }
        if offset <= 1 || history.isEmpty {
            historyOffset = nil
            text = stashed
            stashed = ""
        } else {
            // 대화 페이지를 다시 읽어 지난 글이 줄었다면 남은 범위에서 이어 본다.
            let next = min(offset - 1, history.count)
            historyOffset = next
            text = history[history.count - next]
        }
        return true
    }

    /// 보내는 순간(응답을 기다리기 전)에 부른다. 보낸 글과 첨부, 재시도 id를 비우고 전달 상태는 둔다.
    /// `snapshot`과 다른 글이나 첨부는 다음 전송을 위해 남긴다. 보내지 못하면 `restore`로 되돌린다.
    mutating func didSend(_ snapshot: TopicDraft) {
        if text == snapshot.text { text = "" }
        let sent = Set(snapshot.attachments.map(\.id))
        attachments.removeAll { sent.contains($0.id) }
        historyOffset = nil
        stashed = ""
        tracker.reset()
    }

    /// 보내지 못한 초안을 되돌린다. 그 사이 쓴 글과 첨부는 되돌린 것 뒤에 잇는다. 여러 건은 뒤에 친 것부터 부른다.
    /// `tracker`도 되돌려, 고치지 않고 다시 보내면 같은 id를 쓴다(내용이 달라지면 지문이 달라 새 id가 된다).
    mutating func restore(_ snapshot: TopicDraft) {
        // 지난 메시지를 보는 중이면 화면의 글은 불러온 것이고 쓰던 글은 따로 있다. 보기를 끝내지 않으면 되돌린 글이 사라진다.
        let written = isBrowsingHistory ? stashed : text
        historyOffset = nil
        stashed = ""
        if written == snapshot.text || written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = snapshot.text
        } else if snapshot.text.isEmpty {
            text = written
        } else {
            text = snapshot.text + "\n" + written
        }
        let restored = Set(snapshot.attachments.map(\.id))
        attachments = snapshot.attachments + attachments.filter { !restored.contains($0.id) }
        tracker = snapshot.tracker
    }

    /// 되돌린 글이 사실은 서버에 저장돼 있었다: 그 글과 첨부만 뺀다. 뒤에 이은 글은 두고, 되돌린 글을 고쳤으면 `false`를 돌려주고 그대로 둔다.
    mutating func removeStored(_ snapshot: TopicDraft) -> Bool {
        let written = isBrowsingHistory ? stashed : text
        let rest: String
        if written == snapshot.text {
            rest = ""
        } else if written.hasPrefix(snapshot.text + "\n") {
            rest = String(String.UnicodeScalarView(written.unicodeScalars.dropFirst(snapshot.text.unicodeScalars.count + 1)))
        } else {
            return false
        }
        if isBrowsingHistory { stashed = rest } else { text = rest }
        let stored = Set(snapshot.attachments.map(\.id))
        attachments.removeAll { stored.contains($0.id) }
        tracker.reset()
        return true
    }

    /// 이 주제에서 사용자가 보낸 지난 메시지(오래된 것부터, 연속 중복 제외, 최대 `historyMax`).
    static func history(from messages: [Message]) -> [String] {
        var result: [String] = []
        // 고르기 요약은 서버가 자동으로 남긴 글이라 입력창에서 다시 보낼 수 없다.
        for message in messages where message.authorKind == .user && !message.choiceReply {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, result.last != text { result.append(text) }
        }
        return Array(result.suffix(historyMax))
    }
}
