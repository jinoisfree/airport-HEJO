import HejoCore
import Observation

/// 선택값은 메시지 목록에서만 읽는다. 저장 실패 시 이전 선택을 그대로 유지한다.
@MainActor @Observable
final class AnswerRatingModel {
    private(set) var saving = false
    private(set) var failed = false

    static func canRate(_ message: Message) -> Bool {
        !message.replyPart && message.authorKind == .agent && message.state != .streaming
    }

    func toggle(_ choice: AnswerRating, for message: Message, in model: TerminalModel) async {
        guard !saving, Self.canRate(message), message.topicID == model.selectedTopicID,
              let client = model.pluginClient else { return }
        saving = true
        failed = false
        defer { saving = false }
        do {
            let saved = try await client.setMessageRating(
                id: message.id, rating: message.rating == choice ? nil : choice)
            guard client.connectionID == model.pluginClient?.connectionID,
                  message.topicID == model.selectedTopicID else { return }
            await model.messagesLoader?.modify(id: message.id) { $0.rating = saved }
        } catch {
            failed = true
        }
    }
}
