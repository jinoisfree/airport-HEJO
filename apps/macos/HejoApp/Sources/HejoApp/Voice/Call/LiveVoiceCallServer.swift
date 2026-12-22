// 통화가 쓰는 서버 요청의 실제 구현. 통화 확인과 세션은 요금 관문(`VoiceSessionGate`)만 거친다.
import HejoCore

struct LiveVoiceCallServer: VoiceCallServer {
    /// 통화 시작 때 보는 최근 글의 수.
    static let recentLimit = 30

    private let plugin: PluginClient
    private let gate: VoiceSessionGate

    init(plugin: PluginClient, hermes: HermesClient) {
        self.plugin = plugin
        gate = VoiceSessionGate(plugin: plugin, hermes: hermes)
    }

    func settings() async throws -> HeadVoice { try await plugin.headVoice() }

    func enable() async throws -> HeadVoice { try await plugin.setHeadVoice() }

    func check(head: String) async throws -> HeadVoice { try await gate.check(head: head) }

    func openSession(head: String, sdp: String, history: [VoiceHistoryItem]) async throws -> VoiceSessionAnswer {
        try await gate.open(head: head, sdp: sdp, history: history)
    }

    func topic(id: String) async throws -> Topic { try await plugin.topic(id: id) }

    func createVoiceTopic(projectID: String, title: String) async throws -> Topic {
        try await plugin.createTopic(projectID: projectID, title: title)
    }

    func recentMessages(topicID: String) async throws -> [Message] {
        try await plugin.messages(topicID: topicID, limit: Self.recentLimit).items.sorted { $0.seq < $1.seq }
    }

    func send(
        topicID: String, head: String, text: String, clientMessageID: String, voice: VoiceSend, mode: SendMode?
    ) async throws -> SendResult {
        try await plugin.sendMessage(
            topicID: topicID, text: text, to: [head], clientMessageID: clientMessageID, mode: mode, voice: voice)
    }

    func interrupt(topicID: String, head: String) async throws {
        _ = try await plugin.interrupt(topicID: topicID, profiles: [head])
    }
}
