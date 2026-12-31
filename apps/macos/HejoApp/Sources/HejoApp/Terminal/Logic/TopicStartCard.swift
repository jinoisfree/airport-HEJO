// hejo-v1-2 REQ-HV12-03: `+ New Topic`의 "무엇을 할까요?" 질문창 상태(순수 값). 화면(`TopicStartCardView`)은 이 값을 그리기만 하고,
// 시험은 이 값(글·첨부 목록·안내 글·보내는 중·잠김·단추)을 읽는다. 첨부 바이트는 **메모리에만** 있다(디스크·설정 저장소·로그에 쓰지 않는다).
import Foundation
import HejoCore

/// 질문창 문구.
enum TopicStartText {
    static let title = "무엇을 할까요?"
    static let cancel = "취소"
    static let send = "보내기"
    static let retry = "다시 보내기"
    static let close = "닫기"
    static let unknownResult = "결과를 확인하지 못했어요"
    static let expired = "시간이 지나 다시 보낼 수 없어요. 안내판에서 주제가 만들어졌는지 확인해 주세요"
    static let noProject = "프로젝트를 먼저 골라 주세요"
    static let otherProject = "다른 프로젝트에서 쓰던 글이라 여기서는 보내지 않아요. 글을 복사해 그 프로젝트에서 새 주제를 열어 주세요."
    static let inputLabel = "할 일 입력"
    static let inputIdentifier = "topicstart.input"
    static let secret = "시크릿 모드"
    static let secretGuide = "이미 아는 기억은 쓰지만 이 대화는 새로 기억하지 않아요. 대화와 웹 검색만 되고, 파일과 사진은 붙일 수 없어요."
    static let secretFiles = "시크릿 대화에는 파일과 사진을 붙일 수 없어요."
    /// `secret`을 모르는 옛 서버가 거절했을 때.
    static let secretUnsupported = "서버의 HEJO를 업데이트하면 쓸 수 있어요. 글은 보내지 않았어요."

    /// 입력칸 자리표시(받는 직원 미리 보기).
    static func placeholder(_ recipient: RecipientDisplay) -> String {
        switch recipient {
        case .mentioned, .lastResponder, .lead: return "\(recipient.title)에게 맡길 일이나 질문 · @직원"
        case .unknownMention, .none: return recipient.placeholder
        }
    }
}

/// 질문창에 붙인 파일 하나(보낼 때까지 메모리에만 있다).
struct TopicStartFile: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var mime: String
    var data: Data
    var kind: AttachmentKind { AttachmentRules.kind(forMime: mime) }
}

/// 질문창 단추.
enum TopicStartButton: Equatable, Sendable {
    case cancel, send, retry, close

    var title: String {
        switch self {
        case .cancel: return TopicStartText.cancel
        case .send: return TopicStartText.send
        case .retry: return TopicStartText.retry
        case .close: return TopicStartText.close
        }
    }
}

struct TopicStartCard: Equatable, Sendable {
    /// `다시 보내기`가 요청을 보내는 기한: 그 `client_message_id`로 처음 보낸 때부터 1시간(서버 기록 24시간보다 충분히 짧다, AC-06b).
    static let startRetryWindow: TimeInterval = 3600

    enum Phase: Equatable, Sendable {
        /// 글을 쓰고 고치는 중(확정된 거절 뒤도 여기).
        case editing
        /// 요청이 오가는 중. `retry`면 결과 모름 뒤의 `다시 보내기`.
        case sending(retry: Bool)
        /// 결과를 모른다(서버에 만들어졌을 수 있다). 글·첨부는 잠기고 `다시 보내기`·`취소`.
        case unknownResult
        /// `다시 보내기` 기한이 지났다. `닫기`만.
        case expired
    }

    /// 한 번 보낸 요청(결과 모름 뒤 `다시 보내기`가 그대로 다시 보낸다).
    struct Request: Equatable, Sendable {
        var projectID: String
        var text: String
        var to: [String]?
        var files: [TopicStartFile]
        var clientMessageID: String
        var secret: Bool
        var settings: [String: TopicStartSettings]
    }

    /// 카드를 연 프로젝트와, 관제실이면 그때의 헤드. 다시 이어진 뒤 다른 곳이 골라져 있으면 쓰던 글을 보내지 않는다.
    let projectID: String?
    let head: String?
    var settings: [String: TopicStartSettings] = [:]
    var text = ""
    private(set) var attachments: [TopicStartFile] = []
    /// 시크릿 대화로 시작한다. 새 카드에서는 늘 꺼져 있다.
    private(set) var secret = false
    /// 카드에 보이는 안내 한 줄(확정된 거절의 이유, 첨부를 받지 않은 이유, 결과 모름·기한 지남 안내).
    var notice: String?
    private(set) var phase: Phase = .editing
    /// 이 시도의 멱등 키. 카드를 열 때 만들고, 확정된 거절 뒤의 다음 시도에만 새로 만든다(AC-06).
    private(set) var clientMessageID: String
    /// 이 키로 처음 보낸 때(앱의 시계).
    private(set) var firstSentAt: Date?
    private(set) var sentRequest: Request?

    init(clientMessageID: String, projectID: String? = nil, head: String? = nil) {
        self.clientMessageID = clientMessageID
        self.projectID = projectID
        self.head = head
    }

    // MARK: 읽기

    var isSending: Bool { if case .sending = phase { return true } else { return false } }
    /// 결과를 모르거나 기한이 지나 글·첨부를 고칠 수 없다(글은 골라서 복사할 수 있다).
    var isLocked: Bool { phase == .unknownResult || phase == .expired }
    /// 입력칸·첨부를 고칠 수 있다.
    var isEditable: Bool { phase == .editing }
    /// 글이나 첨부가 있다.
    var hasContent: Bool { !text.isEmpty || !attachments.isEmpty }
    /// 보낼 글(앞뒤 공백을 뗀 값).
    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 글이 보낼 수 있는 모양인가: 공백뿐이 아니고 `SEND_TEXT_MAX_CHARS`(20,000, 코드포인트) 이하.
    var hasSendableText: Bool {
        let body = trimmedText
        return !body.isEmpty && body.unicodeScalars.count <= ContractConstants.sendTextMaxChars
    }

    /// 지금 보이는 단추(순서대로).
    var buttons: [TopicStartButton] {
        switch phase {
        case .editing: return [.cancel, .send]
        case .sending(let retry): return retry ? [.cancel, .retry] : [.cancel, .send]
        case .unknownResult: return [.cancel, .retry]
        case .expired: return [.close]
        }
    }

    // MARK: 고치기

    mutating func edit(_ newText: String) {
        guard isEditable else { return }
        text = newText
    }

    /// 시크릿 모드를 바꾼다. 붙인 파일은 그대로 두고, 앞선 안내는 지운다.
    mutating func setSecret(_ on: Bool) {
        guard isEditable else { return }
        secret = on
        notice = nil
    }

    /// 파일 하나를 받을 수 있는지 본다. 개수(이미지 10, 전체 20)·하나의 크기는 채팅 입력창 규칙(`AttachmentRules.check`) 그대로이고,
    /// 질문창은 한 요청에 바이트를 함께 싣기 때문에 합계 16 MiB(`ATTACHMENT_MAX_BYTES`)도 본다.
    func check(_ file: PendingFile) -> AttachmentRejection? {
        let chips = attachments.map {
            AttachmentChip(id: $0.id, name: $0.name, mime: $0.mime, size: $0.data.count, kind: $0.kind, state: .uploading)
        }
        if let rejection = AttachmentRules.check(name: file.name, mime: file.mime, size: file.data.count, existing: chips) {
            return rejection
        }
        let total = attachments.reduce(0) { $0 + $1.data.count }
        if total + file.data.count > ContractConstants.attachmentMaxBytes { return .totalTooLarge(name: file.name) }
        return nil
    }

    /// 받을 수 있는 파일은 붙이고, 받지 않은 것은 마지막 이유를 `notice`에 남긴다.
    mutating func add(_ files: [PendingFile], makeID: () -> String) {
        guard isEditable else { return }
        for file in files {
            if let rejection = check(file) {
                notice = rejection.text
                continue
            }
            attachments.append(TopicStartFile(id: makeID(), name: file.name, mime: file.mime, data: file.data))
        }
    }

    mutating func removeAttachment(id: String) {
        guard isEditable else { return }
        attachments.removeAll { $0.id == id }
    }

    // MARK: 보내기·결과

    /// 첫 보내기: 요청을 만들고 보내는 중으로 바꾼다. 이 키로 처음 보내는 것이면 시각을 적는다.
    mutating func beginSend(projectID: String, to: [String]?, primary: String? = nil, now: Date) -> Request? {
        guard isEditable, hasSendableText else { return nil }
        let recipients = Set(to ?? [primary].compactMap { $0 })
        let request = Request(
            projectID: projectID, text: trimmedText, to: to, files: attachments, clientMessageID: clientMessageID, secret: secret,
            settings: settings.filter { recipients.contains($0.key) })
        if firstSentAt == nil { firstSentAt = now }
        sentRequest = request
        notice = nil
        phase = .sending(retry: false)
        return request
    }

    /// `다시 보내기`. 기한 안이면 같은 요청을 돌려주고 보내는 중으로 바꾼다. 기한이 지났으면 `nil`이고 카드는 `닫기`만 남는다.
    mutating func beginRetry(now: Date) -> Request? {
        guard phase == .unknownResult, let request = sentRequest, let first = firstSentAt else { return nil }
        guard now.timeIntervalSince(first) < Self.startRetryWindow else {
            phase = .expired
            notice = TopicStartText.expired
            return nil
        }
        phase = .sending(retry: true)
        return request
    }

    /// 확정된 거절: 글·첨부를 그대로 두고 이유를 보이며 고칠 수 있게 한다. 다음 시도는 새 키를 쓴다.
    mutating func rejected(reason: String, newClientMessageID: String) {
        phase = .editing
        notice = reason
        clientMessageID = newClientMessageID
        firstSentAt = nil
        sentRequest = nil
    }

    /// 결과 모름: 글·첨부를 잠그고 같은 키를 유지한다.
    mutating func resultUnknown() {
        phase = .unknownResult
        notice = TopicStartText.unknownResult
    }
}
