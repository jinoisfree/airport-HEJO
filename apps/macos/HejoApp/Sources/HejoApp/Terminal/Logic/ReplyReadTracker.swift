import HejoCore

/// 세션 동안 주제별로 받은 답과 화면에 표시한 답의 마지막 순번, 안 읽은 답의 작성자만 기억한다.
/// 주제가 속한 프로젝트 id도 사본으로 두어 프로젝트 단위 안 읽음을 답한다(원본은 서버의 `Topic.projectID`).
struct ReplyReadTracker: Equatable {
    private var latestReply: [String: Int] = [:]
    private var readThrough: [String: Int] = [:]
    /// 주제별 안 읽은 답의 순번과 작성자.
    private var unreadAuthorOf: [String: [Int: String]] = [:]
    private var projectOf: [String: String] = [:]
    /// 주제별로 끝난 답의 마지막 순번과, 가장 나중에 끝난 직원 글이 답이었는지. 읽음과 무관하다.
    /// 순번은 글이 시작될 때 정해지고 쓰는 중에 글이 끼어들면 뒤로 옮겨지므로, 여럿이 함께 답하면 끝난 순서와 다르다.
    private var finished: [String: Finished] = [:]
    private struct Finished: Equatable { var answer = 0, endedWithAnswer = true }

    /// 프로젝트를 모르면(nil) 안 읽음은 주제 기준으로만 기록하고 이미 아는 프로젝트 값은 유지한다.
    /// `quiet`(통화 중인 주제)면 끝난 것만 기록하고 안 읽음은 남기지 않는다.
    mutating func observe(_ message: Message, projectID: String?, quiet: Bool = false) {
        guard !message.replyPart, message.authorKind == .agent, message.deliveryID != nil else { return }
        let isAnswer = message.state == .completed && !SilentReply.isSilent(message)
        var last = finished[message.topicID] ?? Finished()
        last.endedWithAnswer = isAnswer
        if isAnswer { last.answer = max(last.answer, message.seq) }
        finished[message.topicID] = last
        guard isAnswer, !quiet else { return }
        latestReply[message.topicID] = max(latestReply[message.topicID] ?? 0, message.seq)
        if message.seq > readThrough[message.topicID] ?? 0, let author = message.authorProfile {
            unreadAuthorOf[message.topicID, default: [:]][message.seq] = author
        }
        if let projectID { projectOf[message.topicID] = projectID }
    }

    /// 주제의 프로젝트를 알게 되거나 바뀌면 마지막 값으로 덮어쓴다.
    mutating func noteProject(topicID: String, projectID: String) {
        projectOf[topicID] = projectID
    }

    mutating func markRead(topicID: String, through seq: Int) {
        // 페이지가 완료 이벤트보다 먼저 표시되어도 재수신으로 읽음이 되돌아가지 않는다.
        let through = max(readThrough[topicID] ?? 0, seq)
        readThrough[topicID] = through
        unreadAuthorOf[topicID] = unreadAuthorOf[topicID]?.filter { $0.key > through }
    }

    func hasUnreadReply(_ topicID: String) -> Bool {
        (latestReply[topicID] ?? 0) > (readThrough[topicID] ?? 0)
    }

    /// 그 프로젝트에 속한다고 알려진 주제 중 안 읽은 답이 하나라도 있는가.
    func hasUnreadReply(projectID: String) -> Bool {
        projectOf.contains { $0.value == projectID && hasUnreadReply($0.key) }
    }

    /// 그 주제에서 끝난 답의 마지막 순번. 이 세션에 받은 답이 없으면 0이다(읽음과 무관하다).
    func latestAnswerSeq(topicID: String) -> Int { finished[topicID]?.answer ?? 0 }

    /// 그 주제에서 가장 나중에 끝난 직원 글이 답인가(중단·실패한 글이면 거짓).
    func endedWithAnswer(topicID: String) -> Bool { finished[topicID]?.endedWithAnswer ?? true }

    /// 그 프로젝트에서 안 읽은 답을 쓴 직원.
    func unreadAuthors(projectID: String) -> Set<String> {
        Set(unreadAuthorOf.filter { projectOf[$0.key] == projectID }.flatMap(\.value.values))
    }

    mutating func remove(topicID: String) {
        latestReply[topicID] = nil
        readThrough[topicID] = nil
        unreadAuthorOf[topicID] = nil
        projectOf[topicID] = nil
        finished[topicID] = nil
    }
}
