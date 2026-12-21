extension PluginClient {
    public func headUsage() async throws -> HeadUsage {
        try await core.getJSON(HeadUsage.self, path: "/head/usage")
    }

    public func headSkills() async throws -> [HeadSkill] {
        struct Skills: Decodable { let items: [HeadSkill] }
        return try await core.getJSON(Skills.self, path: "/head/skills").items
    }

    public func ratingSummary() async throws -> RatingSummary {
        try await core.getJSON(RatingSummary.self, path: "/ratings/summary")
    }

    public func ratingFeedback() async throws -> Bool {
        try await core.getJSON(Feedback.self, path: "/ratings/feedback").enabled
    }

    public func setRatingFeedback(enabled: Bool) async throws -> Bool {
        try await core.sendJSON(
            Feedback.self, method: "PUT", path: "/ratings/feedback", body: Feedback(enabled: enabled)).enabled
    }

    public func setMessageRating(id: String, rating: AnswerRating?) async throws -> AnswerRating? {
        try await core.sendJSON(
            RatingValue.self, method: "PUT", path: "/messages/\(pathSegment(id))/rating",
            body: RatingValue(rating: rating)).rating
    }
}

private struct Feedback: Codable { let enabled: Bool }

// 조회용 Message와 달리 PUT은 취소할 때도 rating 키가 필수다.
private struct RatingValue: Codable {
    let rating: AnswerRating?
    enum CodingKeys: String, CodingKey { case rating }

    init(rating: AnswerRating?) {
        self.rating = rating
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rating = try values.decode(AnswerRating?.self, forKey: .rating)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(rating, forKey: .rating)
    }
}
