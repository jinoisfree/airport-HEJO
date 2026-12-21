// 받은 답 복사 아이콘의 "방금 복사함" 표시 상태(메모리 값, 행 뷰와 수명이 같다).
// 복사 자체는 기존 `TerminalModel.copyMessage(id:)` 하나가 맡고, 여기서는 메시지 ID만 넘긴다.
import HejoCore
import Observation

@MainActor @Observable
final class MessageCopyFeedback {
    /// 체크 표시를 유지하는 시간(초).
    static let holdSeconds: Double = 1.5
    private(set) var copied = false
    /// 마지막 누름을 구분하는 번호. 앞선 누름의 만료는 이 번호가 바뀌었으면 무시한다.
    private var generation = 0

    /// 그 메시지를 복사하고(모델에 있을 때만) copied 를 켠 뒤 hold 뒤에 끈다.
    /// hold 가 끝나기 전에 다시 부르면 마지막 호출 기준으로 다시 센다.
    func copy(_ message: Message, in model: TerminalModel, hold: Duration = .seconds(holdSeconds)) async {
        // `TerminalModel.copyMessage`와 같은 조건: 지금 주제의 목록에 그 ID가 있을 때만 실제로 복사된다.
        let copies = model.messages.items.contains { $0.id == message.id && $0.topicID == model.selectedTopicID }
        // 조건이 맞지 않아도 그대로 불러 기존 안내("복사할 메시지를 찾지 못했어요.")가 뜨게 한다.
        await model.perform(.copyMessage(messageID: message.id))
        guard copies else { return }
        generation &+= 1
        let mine = generation
        copied = true
        try? await Task.sleep(for: hold)
        guard generation == mine else { return }
        copied = false
    }
}
