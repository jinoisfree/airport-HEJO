public struct TopicSubtasks: Codable, Equatable, Sendable {
    public let revision: String
    public let items: [Item]

    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public enum State: String, Codable, Sendable { case waiting, working, blocked, done, unknown }
        public enum Phase: String, Codable, Sendable { case building, reviewing, fixing }

        public let id: String
        public let title: String
        public let state: State
        public let phase: Phase?
        public let model: String?
        public let reasoning: String?
        public let startedAt: String?
        public let instructedAt: String?
        public let instructionID: String?

        enum CodingKeys: String, CodingKey {
            case id, title, state, phase, model, reasoning
            case startedAt = "started_at"
            case instructedAt = "instructed_at"
            case instructionID = "instruction_id"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            state = (try? c.decode(State.self, forKey: .state)) ?? .unknown
            phase = try? c.decode(Phase.self, forKey: .phase)
            model = try? c.decode(String.self, forKey: .model)
            reasoning = try? c.decode(String.self, forKey: .reasoning)
            startedAt = try? c.decode(String.self, forKey: .startedAt)
            instructedAt = try? c.decode(String.self, forKey: .instructedAt)
            let number = try? c.decode(String.self, forKey: .instructionID)
            instructionID = number?.isEmpty == false ? number : nil
        }
    }

    enum CodingKeys: CodingKey { case revision, items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decode(String.self, forKey: .revision)
        var seen = Set<String>()
        items = try c.decode([Lenient<Item>].self, forKey: .items).compactMap(\.value)
            .filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }
}
