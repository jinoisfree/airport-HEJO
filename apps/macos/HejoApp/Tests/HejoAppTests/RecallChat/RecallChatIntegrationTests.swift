import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct RecallChatIntegrationTests {
    private func file(_ suffix: String = "json") throws -> URL {
        let root = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(root) }
        let url = URL(fileURLWithPath: String(cString: root))
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
        try Data("[]".utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    private func scene(summary: RecallImportSummary? = nil) async throws -> TerminalHarness {
        let source = RecallSource(id: "demo", kind: "claude_app", device: "test", state: "ready",
                                  count: 4, lastSuccess: Fixture.ts, model: true, backup: false)
        let state = RecallResponse(revision: 3, storage: "ready", sources: [source])
        let json = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        let result = RecallResponse(revision: 3, storage: "ready", sources: [source], importSummary: summary)
        let resultJSON = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        let harness = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("POST", "/head/recall") { request in
                .ok(request.json["op"] == .string("ingest") ? resultJSON : json)
            }
        }
        let model = harness.model
        model.recallIntentInference = { _ in nil }
        #expect(await model.enterHead())
        #expect(await waitUntil { model.selectedTopic?.id == ControlRoomScene.topicID && model.composerRecipient.canSend })
        return harness
    }

    @Test(arguments: ["json", "ZIP"])
    func routesBeforeUpload(_ suffix: String) async throws {
        // 이전 서버의 통계 없는 응답과 새 ZIP 응답을 모두 통과시킨다.
        let summary = suffix == "ZIP" ? RecallImportSummary(
            conversations: 1, messages: 2, skippedConversations: 3, blankBlocks: 5, unsupportedBlocks: 6) : nil
        let h = try await scene(summary: summary)
        defer { h.cleanup() }
        let model = h.model
        let url = try file(suffix)
        defer { try? FileManager.default.removeItem(at: url) }
        await model.attach(urls: [url])
        let session = try #require(model.recallChat)
        model.setDraftText("앞으로 나랑 이야기할 때 이 내용도 참고해")
        #expect(await model.sendDraft())
        guard case .review(let sources) = session.phase else {
            Issue.record("승인 화면에 도달하지 않음")
            return
        }
        let source = try #require(sources.first)
        #expect(h.server.sent("POST", "/head/recall").count == 1)
        await model.approveRecallChat(session, source: source)
        await model.approveRecallChat(session, source: source)
        #expect(session.phase == .result(source, summary: summary))
        #expect(model.draft.text.isEmpty)
        let requests = h.server.sent("POST", "/head/recall")
        let ingest = requests.filter { $0.json["op"] == .string("ingest") }
        #expect(ingest.count == 1)
        #expect(ingest.first?.json["format"] == .string(suffix.lowercased()))
        #expect(!h.server.writes.contains { $0.pluginPath.hasSuffix("/attachments") || $0.pluginPath.hasSuffix("/messages") })
        #expect(!h.server.writes.contains { $0.bodyText.contains(url.lastPathComponent) })
    }

    @Test func noSilentFallback() async throws {
        let h = try await scene()
        defer { h.cleanup() }
        let model = h.model
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        await model.attach(urls: [url, url])
        #expect(model.recallChat == nil)
        for text in ["기억하지 마", "이거 요약만 해줘", "이거야"] {
            await model.attach(urls: [url])
            model.setDraftText(text)
            #expect(await model.sendDraft())
            #expect(model.recallChat != nil)
            model.cancelRecallChat()
        }
        #expect(!h.server.writes.contains { $0.pluginPath.hasSuffix("/attachments") ||
            $0.pluginPath.hasSuffix("/messages") || $0.pluginPath == "/head/recall" })
    }

    @Test func localInferenceOnlySelectsTheReviewScreen() async throws {
        let h = try await scene()
        defer { h.cleanup() }
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = h.model
        var predictions = 0
        model.recallIntentInference = { input in
            predictions += 1
            #expect(!input.contains(url.lastPathComponent))
            #expect(input.contains("이어가자"))
            return "SAVE"
        }
        await model.attach(urls: [url])
        model.setDraftText("그때 하던 대로 다음번에도 여기서 이어가자")
        #expect(await model.sendDraft())
        #expect(predictions == 1)
        guard case .review = model.recallChat?.phase else { Issue.record("승인 누락"); return }
        #expect(h.server.sent("POST", "/head/recall").map { $0.json["op"] } == [.string("status")])
        model.setDraftText("아니, 저장하지 마")
        #expect(await model.sendDraft())
        #expect(predictions == 1)
        #expect(h.server.sent("POST", "/head/recall").count == 1)
    }

    @Test func registrationRequiresSeparateConsent() async throws {
        let h = try await scene()
        defer { h.cleanup() }
        let model = h.model
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        let state = RecallResponse(revision: 0, storage: "ready")
        let json = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        h.server.plugin("POST", "/head/recall", .ok(json))
        await model.attach(urls: [url])
        model.setDraftText("앞으로 기억해")
        #expect(await model.sendDraft())
        let session = try #require(model.recallChat)
        #expect(session.mayRegister)
        #expect(h.server.sent("POST", "/head/recall").count == 1)
        await model.reviewRecallChat(session, register: true)
        let requests = h.server.sent("POST", "/head/recall")
        #expect(requests.count == 2)
        #expect(requests.last?.json["op"] == .string("configure"))
        #expect(requests.last?.json["model"] == .bool(false))
        #expect(requests.last?.json["backup"] == .bool(false))
        #expect(requests.last?.json["data"] == nil)
    }

    @Test func staleChoiceCannotImport() async throws {
        let h = try await scene()
        defer { h.cleanup() }
        let model = h.model
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        await model.attach(urls: [url])
        model.setDraftText("클로드기억 기억해")
        #expect(await model.sendDraft())
        let session = try #require(model.recallChat)
        guard case .review(let sources) = session.phase else { Issue.record("승인 누락"); return }
        let source = try #require(sources.first)
        model.setDraftText("취소할게")
        await model.approveRecallChat(session, source: source)
        model.selectProject("proj_a")
        await model.approveRecallChat(session, source: source)
        #expect(model.recallChat == nil)
        #expect(h.server.sent("POST", "/head/recall").count == 1)
    }

    @Test func ordinaryUploadRequiresExplicitChoiceInHeadChat() async throws {
        let h = try await scene()
        defer { h.cleanup() }
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        let path = "/topics/" + ControlRoomScene.topicID + "/attachments"
        let model = h.model
        await model.attach(urls: [url])
        model.setDraftText("요약해줘")
        #expect(await model.sendDraft())
        #expect(h.server.sent("POST", path).isEmpty)
        let session = try #require(model.recallChat)
        await model.useOrdinaryAttachment(session)
        #expect(h.server.sent("POST", path).count == 1)
        #expect(h.server.sent("POST", "/head/recall").isEmpty)
    }

    @Test func regularProjectKeepsExistingAttachmentBehavior() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        await h.model.attach(urls: [url])
        #expect(h.model.recallChat == nil)
        #expect(h.server.sent("POST", "/topics/topic_a/attachments").count == 1)
        #expect(h.server.sent("POST", "/head/recall").isEmpty)
    }

    @Test(arguments: [true, false])
    func backgroundKeepsImportUntilFinished(_ success: Bool) async throws {
        let h = try await scene()
        defer { h.cleanup() }
        let m = h.model
        m.overlay = .newTopic
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        await m.attachURLsToTopicStart([url])
        let session = try #require(m.recallChat)
        m.tapOverlayBackground()
        try #require(m.overlay == .newTopic && m.recallChat === session)
        m.setTopicStartText("이걸 기억해 줘")
        _ = await m.sendTopicStart()
        let source = try #require(session.phase.choices.first)
        m.tapOverlayBackground()
        try #require(m.overlay == .newTopic && m.recallChat === session)
        session.phase = .busy
        m.tapOverlayBackground()
        #expect(m.overlay == .newTopic && m.recallChat === session)
        session.phase = success ? .result(source) : .failure("실패")
        m.tapOverlayBackground()
        #expect(m.overlay == nil && m.recallChat == nil)
        #expect(!h.server.writes.contains { $0.pluginPath.hasSuffix("/topics/start") })
    }

    @Test func newTopicDoesNotSendFileAsMessage() async throws {
        let h = try await scene()
        defer { h.cleanup() }
        let model = h.model
        model.overlay = .newTopic
        let url = try file()
        defer { try? FileManager.default.removeItem(at: url) }
        await model.attachURLsToTopicStart([url])
        model.setTopicStartText("이걸 기억해 줘")
        #expect(await model.sendTopicStart() == nil)
        let session = try #require(model.recallChat)
        guard case .review = session.phase else { Issue.record("승인 누락"); return }
        #expect(!h.server.writes.contains { $0.pluginPath.hasSuffix("/topics/start") })
        model.overlay = nil
        #expect(model.recallChat == nil)
    }
}
