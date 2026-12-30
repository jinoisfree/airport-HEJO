extension PluginClient {
    /// 한 번만 요청한다. 충돌하거나 결과가 불분명하면 호출자가 같은 대화를 다시 읽는다.
    public func answerChoiceCard(topicID: String, id: String, optionID: String) async throws -> ChoiceCardResult {
        let result = try await core.sendJSON(
            ChoiceCardResult.self, method: "POST",
            path: "/topics/\(pathSegment(topicID))/choice-cards/\(pathSegment(id))/respond",
            body: ["option_id": optionID])
        guard result.topic.id == topicID, result.card.id == id,
              result.card.state == .answered, result.card.selectedID == optionID else {
            throw HejoError.unexpected("요청한 카드와 선택 결과가 일치하지 않습니다.")
        }
        return result
    }
}
