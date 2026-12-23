import HejoCore

/// 주제와 대기 항목을 비행기 입력, 상태 단어, 맡은 직원으로 옮긴다.
enum TopicWaiting {
    static func input(for topic: Topic, hasPending: Bool, answerSeq: Int) -> WaitingInput { WaitingInput() }

    static func status(for topic: Topic, hasPending: Bool) -> TopicStatus { topic.boardStatus }

    /// 맡은 직원의 프로필 이름(맡긴 순서, 중복 없음). 직접 하는 일은 빈 목록이다.
    static func profiles(for topic: Topic) -> [String] { [] }
}
