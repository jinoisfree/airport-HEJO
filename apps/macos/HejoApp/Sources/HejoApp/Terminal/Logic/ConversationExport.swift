// HEJO v1 10단계 추가(갈래 D). 대화 복사(H9)가 클립보드에 넣는 일반 글을 만든다. 순수 함수라 시험한다.
import Foundation
import HejoCore

enum ConversationExport {
    static let userName = "나"
    static let failedMark = "(실패)"
    static let cancelledMark = "(중지됨)"

    /// 만든 글과 그 안에 넣은 메시지 수(안내문 '대화 N개를 복사했어요'의 N).
    struct Output: Equatable {
        var text: String
        var count: Int
    }

    /// 주제의 전체 기록을 시간순 글로 만든다.
    ///
    /// ```
    /// HJ001 flowave → 제목
    ///
    /// [2026-01-01 09:00] 나: 처음 질문
    /// [2026-01-01 09:01] Atlas: 답 본문 (실패)
    /// [2026-01-01 09:02] Atlas: 본문
    /// [첨부: 파일이름]
    /// ```
    /// - 순서는 `seq` 오름차순(같으면 받은 순서). 같은 id가 겹쳐 오면 한 번만 넣는다.
    /// - 스트리밍 중인 조각(`state == .streaming`)과 활동(`activities`)은 넣지 않는다.
    /// - 카드 메시지는 `card.markdown`(비면 `text`), 실패·중지된 답은 본문 뒤에 `(실패)`·`(중지됨)`.
    /// - 첨부 이름은 `attachmentNames`가 준다. 계약의 `Message`에는 첨부 목록이 없어 앱은 기본값(없음)을 쓴다.
    /// - 시각은 `timeZone`(기본 기기 시간대)의 `YYYY-MM-DD HH:mm`.
    static func make(
        topic: Topic, projectName: String?, messages: [Message], members: [Member],
        timeZone: TimeZone = .current, attachmentNames: (Message) -> [String] = { _ in [] }
    ) -> Output {
        let project = (projectName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let head = project.isEmpty ? "\(topic.flightCode) → \(topic.title)" : "\(topic.flightCode) \(project) → \(topic.title)"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var seen = Set<String>()
        let ordered = messages.enumerated()
            .sorted { ($0.element.seq, $0.offset) < ($1.element.seq, $1.offset) }
            .map(\.element)
            .filter { $0.state != .streaming && seen.insert($0.id).inserted }

        let lines = ordered.map { message -> String in
            let time = Timestamp.date(from: message.createdAt).map(formatter.string(from:)) ?? message.createdAt
            var body = bodyText(of: message)
            if let mark = stateMark(message.state) { body = body.isEmpty ? mark : body + " " + mark }
            var line = "[\(time)] \(name(of: message, members: members)): \(body)"
            for file in attachmentNames(message) { line += "\n[첨부: \(file)]" }
            return line
        }
        return Output(text: ([head, ""] + lines).joined(separator: "\n"), count: ordered.count)
    }

    static func name(of message: Message, members: [Member]) -> String {
        switch message.authorKind {
        case .user: return userName
        case .agent:
            guard let profile = message.authorProfile, !profile.isEmpty else { return "직원" }
            return members.first { $0.profile == profile }?.displayNameOrProfile ?? profile
        }
    }

    /// 카드 메시지는 `markdown`(비면 `text`).
    static func bodyText(of message: Message) -> String {
        if let markdown = message.card?.markdown, !markdown.isEmpty { return markdown }
        return message.text
    }

    private static func stateMark(_ state: MessageState) -> String? {
        switch state {
        case .failed: return failedMark
        case .cancelled: return cancelledMark
        case .completed, .streaming: return nil
        }
    }

    /// 안내문(약 2초 보인다).
    static func doneText(count: Int) -> String { "대화 \(count)개를 복사했어요" }
}
