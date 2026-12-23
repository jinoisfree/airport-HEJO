// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 같은 시도의 재시도가 같은 `client_message_id`를 쓰게 한다(멱등 전송).
/// 보낼 내용(본문·받는 직원·첨부)이 같으면 같은 값을, 하나라도 달라지면 새 UUID를 준다. 성공하면 비운다.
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
    var deliveries: [Delivery] = []
    var deliveryMode: SendMode?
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
    mutating func edit(_ newText: String, history: [String]) {
        if let offset = historyOffset, !(history.indices.contains(history.count - offset) && history[history.count - offset] == newText) {
            historyOffset = nil
            stashed = ""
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
            historyOffset = offset - 1
            text = history[history.count - (offset - 1)]
        }
        return true
    }

    /// 전송 요청 이후 새로 입력한 글과 추가한 첨부는 다음 전송을 위해 남긴다.
    mutating func didSend(_ snapshot: TopicDraft) {
        if text == snapshot.text { text = "" }
        let sent = Set(snapshot.attachments.map(\.id))
        attachments.removeAll { sent.contains($0.id) }
        historyOffset = nil
        stashed = ""
        tracker.reset()
    }

    /// 보내지 못한 초안을 되돌린다. 그 사이 쓴 글이 있으면 그 앞에 붙인다.
    mutating func restore(_ snapshot: TopicDraft) {
        text = snapshot.text
        attachments = snapshot.attachments
        tracker = snapshot.tracker
    }

    /// 이 주제에서 사용자가 보낸 지난 메시지(오래된 것부터, 연속 중복 제외, 최대 `historyMax`).
    static func history(from messages: [Message]) -> [String] {
        var result: [String] = []
        for message in messages where message.authorKind == .user {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, result.last != text { result.append(text) }
        }
        return Array(result.suffix(historyMax))
    }
}
