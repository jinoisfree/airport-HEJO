// 아티팩트 화면이 실제 터미널 모델·채팅·삭제 확인창에 붙은 자리(작업 계획 T-11). 모의 서버만 쓴다.
import AppKit
import HejoCore
import SwiftUI
import Testing
import WebKit

@testable import HejoApp

/// 아티팩트 경로를 흉내 내는 응답. `topic_a`의 문서 하나(2판)와 웹페이지·그림 하나씩.
enum ArtifactRoutes {
    static let mark = "HEJO-ARTIFACT-MARK-7F3A91"
    static let web = "<!DOCTYPE html><html><body><h1>\(mark)</h1></body></html>"
    static let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"40\" height=\"20\" fill=\"#335577\"/><!--\(mark)--></svg>"

    static func artifact(_ id: String, _ kind: ArtifactKind, version: Int = 1, opened: Int = 0, preview: String = mark, topic: String? = "topic_a") -> Artifact {
        Artifact(id: id, topicID: topic, projectID: "proj_a", projectName: "랜딩 페이지", flightCode: "HJ001", profile: "nova", slug: id,
                 kind: kind, title: "결과물 \(id)", version: version, openedVersion: opened, preview: preview,
                 createdAt: Fixture.ts, updatedAt: Fixture.ts)
    }

    static func content(_ artifact: Artifact, _ version: Int) -> ArtifactContent {
        let text = switch artifact.kind {
        case .web: web
        case .image: svg
        default: "# \(version)판 \(mark)"
        }
        return ArtifactContent(artifactID: artifact.id, version: version, kind: artifact.kind, content: text, createdAt: Fixture.ts)
    }

    static func detail(_ artifact: Artifact, block: ArtifactReviseBlock? = nil) -> ArtifactDetail {
        ArtifactDetail(
            artifact: artifact,
            versions: (1...artifact.version).reversed().map {
                ArtifactVersion(version: $0, origin: .agent, note: "", messageID: nil, size: 10, createdAt: Fixture.ts)
            },
            latest: content(artifact, artifact.version), reviseBlock: block)
    }

    static func json(_ value: some Encodable) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }

    static func page(_ items: [Artifact], unread: Int? = nil, total: Int? = nil) -> String {
        json(ArtifactPage(items: items, page: .init(limit: 40), total: total ?? items.count,
                          counts: ArtifactCounts(all: items.count, unread: unread ?? items.filter(\.isUnread).count)))
    }

    static let standard = [artifact("doc", .document, version: 2), artifact("web", .web), artifact("svg", .image)]

    static func install(_ server: MockHejoServer, _ items: [Artifact] = standard, block: ArtifactReviseBlock? = nil) {
        server.plugin("GET", "/artifacts") { request in
            .ok(page(request.query["view"] == "unread" ? items.filter(\.isUnread) : items, unread: items.filter(\.isUnread).count))
        }
        for item in items {
            server.plugin("GET", "/artifacts/\(item.id)", .ok(json(detail(item, block: block))))
            for version in 1...item.version {
                server.plugin("GET", "/artifacts/\(item.id)/versions/\(version)", .ok(json(content(item, version))))
            }
        }
        server.plugin("POST", "/artifacts/batch") { request in
            struct Body: Codable { let ids: [String] }
            return .ok(json(try! JSONDecoder().decode(Body.self, from: request.body)))
        }
        server.plugin("GET", "/topics/topic_a", .ok(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1)))
        server.plugin("GET", "/topics/topic_b", .ok(Fixture.topic("topic_b", title: "견적 정리", no: 2)))
    }

    static func sentReply(_ topic: String) -> MockReply {
        .created(Fixture.sendResult(
            message: Fixture.message("msg_new", topic: topic, seq: 9, user: true, text: "더 짧게"),
            deliveries: [Fixture.delivery("dlv_new", message: "msg_new", profile: "nova", state: "queued")]))
    }
}

/// 창에 올린 뷰. 닫을 때까지 창을 붙잡는다.
@MainActor
final class HostedPanel {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(_ view: some View, size: CGSize = CGSize(width: 1320, height: 820)) {
        host = NSHostingView(rootView: AnyView(
            view.environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, true)))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    func count<T: NSView>(_ type: T.Type) -> Int {
        func walk(_ view: NSView) -> Int { (view is T ? 1 : 0) + view.subviews.reduce(0) { $0 + walk($1) } }
        host.layoutSubtreeIfNeeded()
        return walk(host)
    }

    /// 보이지 않는 시험 창은 스스로 다시 그리지 않는다. 바뀐 값을 화면에 옮긴다.
    func draw() { host.layoutSubtreeIfNeeded() }

    func close() {
        window.contentView = nil
        window.close()
    }
}

@MainActor
@Suite(.serialized, .oneWindow)
struct ArtifactIntegrationTests {
    typealias Routes = ArtifactRoutes

    private func body(_ request: MockRequest) throws -> [String: JSONValue] {
        try JSONDecoder().decode([String: JSONValue].self, from: request.body)
    }

    // MARK: 메뉴

    @Test func badgeCountsUnreadAndDisappearsAtZero() {
        func labels(_ count: Int) -> Set<String> {
            var rail = TerminalNavigationRail(selection: .chat) { _ in }
            rail.unreadArtifacts = count
            let host = ViewProbe.host(rail.frame(height: 400), width: 64)
            func buttons(_ view: NSView) -> [NavigationButton] {
                (view as? NavigationButton).map { [$0] } ?? view.subviews.flatMap(buttons)
            }
            let button = buttons(host).first { $0.accessibilityIdentifier() == "nav.artifacts" }
            return Set([button?.accessibilityValue() as? String].compactMap { $0 }.filter { !$0.isEmpty })
        }
        #expect(labels(3) == ["새 결과물 3개"])
        #expect(labels(0).isEmpty)
    }

    @Test func badgeIsReadOnConnectAndLeavingRestoresTheConversation() async throws {
        let harness = await TerminalHarness.make { Routes.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.artifacts.counts.unread == 3 })
        model.selectTopic("topic_b")
        model.openArtifacts()
        #expect(model.navigation.showingArtifacts)
        await model.artifacts.open("doc", version: nil)
        #expect(model.selectedTopicID == "topic_a")
        model.leaveArtifacts()
        #expect(!model.navigation.showingArtifacts)
        #expect(await waitUntil { model.selectedTopicID == "topic_b" })
    }

    @Test func oldServerLeavesTheRestOfTheAppAlone() async {
        let harness = await TerminalHarness.make { $0.plugin("GET", "/artifacts", .json(404, #"{"detail":"Not Found"}"#)) }
        defer { harness.cleanup() }
        harness.model.openArtifacts()
        #expect(await waitUntil { harness.model.artifacts.phase == .unsupported })
        #expect(harness.model.artifacts.counts.unread == 0 && harness.model.phase.isConnected)
    }

    // MARK: 채팅 연결

    @Test func chipOpensThatVersion() async {
        let harness = await TerminalHarness.make { Routes.install($0) }
        defer { harness.cleanup() }
        harness.model.openArtifact("doc", version: 1)
        #expect(await waitUntil { harness.model.artifacts.shownVersion?.version == 1 })
        #expect(harness.model.artifacts.opened?.artifact.version == 2 && harness.model.navigation.showingArtifacts)
    }

    @Test func onlyMessagesFromTheArtifactScreenCarryContext() async throws {
        let harness = await TerminalHarness.make {
            Routes.install($0)
            $0.plugin("POST", "/topics/topic_a/messages", Routes.sentReply("topic_a"))
        }
        defer { harness.cleanup() }
        let model = harness.model
        await harness.loadComposer()
        model.setDraftText("그냥 질문")
        #expect(await model.sendDraft())

        model.openArtifacts()
        model.artifacts.isVisible = true
        await model.artifacts.open("doc", version: 1)
        model.artifacts.quote = "고른 글"
        model.setDraftText("더 짧게")
        #expect(await model.sendDraft())

        model.artifacts.isVisible = false
        model.leaveArtifacts()
        model.setDraftText("다시 그냥 질문")
        #expect(await model.sendDraft())

        let sent = try harness.server.sent("POST", "/topics/topic_a/messages").map(body)
        #expect(sent.map { $0["artifact_context"] != nil } == [false, true, false])
        #expect(sent[1]["artifact_context"] == .object([
            // 예전 1판을 보고 있어도 최신 2판을 고친다.
            "mode": .string("revise"), "artifact_id": .string("doc"), "version": .number(2), "quote": .string("고른 글"),
        ]))
        #expect(sent[1]["to"] == .array([.string("nova")]))  // 대화의 기본 직원(atlas)이 아니라 만든 직원
        #expect(model.artifacts.quote == nil)
    }

    // 응답 전에 이어 보낸 글에는 앞 글의 고른 부분이 붙지 않는다. 보내지 못하면 고른 부분도 되돌린다.
    @Test func pickedTextGoesWithOneMessageAndReturnsOnFailure() async throws {
        let harness = await TerminalHarness.make {
            Routes.install($0)
            $0.plugin("POST", "/topics/topic_a/messages", Routes.sentReply("topic_a"))
        }
        defer { harness.cleanup() }
        let model = harness.model
        await harness.loadComposer()
        model.openArtifacts()
        model.artifacts.isVisible = true
        await model.artifacts.open("doc")
        func quotes() throws -> [JSONValue?] {
            try harness.server.sent("POST", "/topics/topic_a/messages").map(body).map {
                if case .object(let context)? = $0["artifact_context"] { context["quote"] } else { nil }
            }
        }

        let gate = harness.server.gate("POST", "/topics/topic_a/messages")
        model.artifacts.quote = "고른 글"
        model.setDraftText("더 짧게")
        let first = Task { await model.sendDraft() }
        try #require(await waitUntil { model.draft.text.isEmpty })
        #expect(model.artifacts.quote == nil)
        model.setDraftText("제목도 바꿔")
        let second = Task { await model.sendDraft() }
        try #require(await waitUntil { model.draft.text.isEmpty })
        gate.open()
        #expect(await first.value)
        #expect(await second.value)
        #expect(try quotes() == [.string("고른 글"), nil])

        harness.server.plugin("POST", "/topics/topic_a/messages", .error(500, code: "internal_error"))
        model.artifacts.quote = "다시 고른 글"
        model.setDraftText("여기 고쳐")
        #expect(await model.sendDraft() == false)
        #expect(model.artifacts.quote == "다시 고른 글" && model.draft.text == "여기 고쳐")

        // 사실은 저장된 글이었다: 글과 함께 되돌린 고른 부분도 거둔다.
        guard case .string(let id)? = harness.server.sent("POST", "/topics/topic_a/messages").last?.json["client_message_id"] else {
            Issue.record("보낸 글의 id가 없다")
            return
        }
        let message = Fixture.message("msg_late", topic: "topic_a", seq: 90, user: true, text: "여기 고쳐")
        harness.server.emit("message.created", id: "e-late", data: #"{"topic_id":"topic_a","message":\#(message),"deliveries":[],"client_message_id":"\#(id)"}"#)
        #expect(await waitUntil { model.draft.text.isEmpty })
        #expect(model.artifacts.quote == nil)
    }

    // MARK: 대화 칸

    private static let two = [Routes.artifact("doc", .document, version: 2), Routes.artifact("other", .document, topic: "topic_b")]

    @Test func lateTopicDoesNotReplaceTheOneOpenedAfterIt() async {
        let harness = await TerminalHarness.make { Routes.install($0, Self.two) }
        defer { harness.cleanup() }
        let model = harness.model
        model.selectTopic("topic_b")
        let gate = harness.server.gate("GET", "/topics/topic_a")
        model.openArtifacts()
        let first = Task { await model.artifacts.open("doc", version: nil) }
        #expect(await waitUntil { !harness.server.sent("GET", "/topics/topic_a").isEmpty && model.artifacts.opened?.artifact.id == "doc" })
        #expect(!model.showsArtifactTopic)
        await model.artifacts.open("other", version: nil)
        gate.open()
        await first.value
        #expect(model.selectedTopicID == "topic_b" && model.showsArtifactTopic)
    }

    @Test func messageIsNotSentToAnotherConversation() async {
        let harness = await TerminalHarness.make {
            Routes.install($0)
            $0.plugin("POST", "/topics/topic_b/messages", Routes.sentReply("topic_b"))
        }
        defer { harness.cleanup() }
        let model = harness.model
        await harness.loadComposer()
        model.openArtifacts()
        model.artifacts.isVisible = true
        await model.artifacts.open("doc", version: nil)
        model.selectTopic("topic_b")
        model.setDraftText("더 짧게")
        #expect(await model.sendDraft() == false)
        #expect(harness.server.sent("POST", "/topics/topic_b/messages").isEmpty)
        #expect(model.draft.text == "더 짧게")
    }

    // 라이트 모드에서는 열어 둔 결과물이 보이지 않는다. 헤드에게 보내는 글을 막지 않는다.
    @Test func openArtifactDoesNotBlockLightChat() async throws {
        let topic = ControlRoomScene.topicID
        let harness = await TerminalHarness.make {
            ControlRoomScene.install($0)
            Routes.install($0)
            $0.plugin("POST", "/topics/\(topic)/messages", Routes.sentReply(topic))
        }
        defer { harness.cleanup() }
        let model = harness.model
        model.installPresentation(settings: PetSettings(defaults: harness.settings))
        model.presentation.onSwitch = { _ in true }
        model.openArtifacts()
        await model.artifacts.open("doc", version: nil)
        try #require(model.artifacts.opened != nil)
        try #require(model.switchTerminalMode())
        try #require(await waitUntil { model.lightReady && model.selectedTopicID == topic })
        #expect(model.navigation.showingArtifacts && !model.showsArtifactTopic)
        model.setDraftText("안녕")
        #expect(await model.sendDraft())
        #expect(harness.server.sent("POST", "/topics/\(topic)/messages").count == 1)
    }

    @Test func studioDialogTellsNothingLeftFromUnknown() async throws {
        let harness = await TerminalHarness.make { Routes.install($0) }
        defer { harness.cleanup() }
        let plugin = try #require(harness.model.pluginClient)
        harness.server.plugin("GET", "/artifacts", .ok(Routes.page([])))
        #expect(await SettingsStudioSessionClient(resolve: { plugin }).keptArtifactsText(topicID: "topic_a") == nil)
        #expect(await SettingsStudioSessionClient(resolve: { nil }).keptArtifactsText(topicID: "topic_a") == TerminalModel.keptArtifactsUnknown)
    }

    @Test func panelFollowsTheArtifactAndOffersRetry() async throws {
        let harness = await TerminalHarness.make {
            Routes.install($0)
            $0.plugin("GET", "/topics/topic_a", .error(500, code: "internal"))
        }
        defer { harness.cleanup() }
        let model = harness.model
        model.selectTopic("topic_b")
        model.openArtifacts()
        let panel = HostedPanel(ArtifactsPanel(terminal: model).memoryPhotos())
        defer { panel.close() }
        await model.artifacts.open("doc", version: nil)
        #expect(await waitUntil { model.artifactTopicFailed })
        #expect(!model.showsArtifactTopic)
        harness.server.plugin("GET", "/topics/topic_a", .ok(Fixture.topic("topic_a", title: "헤드라인 후보", no: 1)))
        #expect(await model.showArtifactTopic("topic_a"))
        #expect(model.showsArtifactTopic && !model.artifactTopicFailed)
        panel.draw()
        // 다른 까닭으로 고른 대화가 바뀌어도 화면이 다시 맞춘다.
        model.selectTopic("topic_b")
        #expect(await waitUntil { panel.draw(); return model.selectedTopicID == "topic_a" })
        // 다시 연결하면 고른 대화가 처음으로 돌아간다. 그래도 맞춘다.
        await model.connectAndLoad()
        #expect(await waitUntil { panel.draw(); return model.showsArtifactTopic })
    }

    @Test func nextAttentionLeavesTheArtifactScreen() async {
        let harness = await TerminalHarness.make {
            Routes.install($0)
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([Fixture.approval("pnd_1", topic: "topic_b")])))
        }
        defer { harness.cleanup() }
        let model = harness.model
        model.openArtifacts()
        await model.artifacts.open("doc", version: nil)
        #expect(await waitUntil { !AttentionNavigator.targets(from: model.pending).isEmpty })
        model.jumpToNextAttention()
        #expect(!model.navigation.showingArtifacts && model.artifactReturn == nil)
    }

    // 오른쪽 대화의 편명 칩. 화면에 남으면 결과물의 대화로 도로 돌아간다.
    @Test func flightChipLeavesTheArtifactScreen() async {
        let harness = await TerminalHarness.make { Routes.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        model.openArtifacts()
        await model.artifacts.open("doc", version: nil)
        #expect(await model.showArtifactTopic("topic_a"))
        await model.perform(.selectTopic("topic_a"))
        #expect(model.navigation.showingArtifacts)
        await model.perform(.selectTopic("topic_b"))
        #expect(!model.navigation.showingArtifacts && model.artifactReturn == nil && model.selectedTopicID == "topic_b")
    }

    // MARK: 연결

    @Test func signInScreenIsNotHiddenBehindArtifacts() async {
        let harness = await TerminalHarness.make(credential: nil, ready: false) {
            $0.route("GET", "/api/auth/providers", .ok(#"{"providers":[{"name":"example-password","display_name":"Example Password","supports_password":true}]}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { if case .authRequired = model.phase { true } else { false } })
        #expect(model.needsLogin)
    }

    @Test func changingTheAddressWarnsOnceAboutUnsavedText() async {
        let harness = await TerminalHarness.make { Routes.install($0) }
        defer { harness.cleanup() }
        let model = harness.model
        await model.artifacts.open("doc", version: nil)
        model.artifacts.beginEditing()
        model.artifacts.editing?.text = "고친 글"
        #expect(await model.changeAddress("http://127.0.0.1:9120")?.contains("고치던 글") == true)
        #expect(model.artifacts.editing?.text == "고친 글" && model.phase.isConnected)
        #expect(await model.changeAddress("http://127.0.0.1:9120")?.contains("고치던 글") != true)
    }

    @Test func failedUploadIsNotReportedAsAttached() async {
        let harness = await TerminalHarness.make {
            Routes.install($0)
            $0.plugin("POST", "/topics/topic_b/attachments", .error(500, code: "internal"))
        }
        defer { harness.cleanup() }
        let file = PendingFile(name: "a.md", mime: "text/markdown", data: Data("글".utf8))
        let topic = ArtifactTopicChoice(id: "topic_b", projectID: "proj_a", flightCode: "HJ002", title: "견적 정리", projectName: "")
        #expect(await harness.model.attachArtifact(file, to: .topic(topic)) == false)
        #expect(harness.model.selectedTopicID == "topic_b")
    }

    @Test func sameTextWithAnotherContextIsAnotherMessage() {
        let context = ArtifactContext.revise(artifactID: "doc", version: 2, quote: nil)
        func print(_ artifact: ArtifactContext?) -> String {
            SubmissionTracker.fingerprint(text: "더 짧게", to: nil, attachments: nil, artifact: artifact)
        }
        #expect(Set([print(nil), print(context), print(.revise(artifactID: "doc", version: 3, quote: nil))]).count == 3)
        #expect(print(context) == print(context))
    }

    @Test(arguments: [ArtifactReviseBlock.trashed, .topicArchived, .notMember, .topicDeleted])
    func blockedArtifactCannotBeRevised(_ block: ArtifactReviseBlock) async {
        let harness = await TerminalHarness.make { Routes.install($0, block: block) }
        defer { harness.cleanup() }
        let model = harness.model
        model.openArtifacts()
        model.artifacts.isVisible = true
        await model.artifacts.open("doc", version: nil)
        #expect(model.artifacts.reviseLock?.isEmpty == false)
        #expect(model.artifacts.outgoing(topicID: "topic_a") == nil)
    }

    @Test func createSendsOneRequestEvenWhenRepeated() async throws {
        let harness = await TerminalHarness.make {
            Routes.install($0)
            $0.plugin("POST", "/projects/proj_a/topics/start", .failure(.timedOut))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await model.startArtifactTopic(projectID: "proj_a", profile: "nova", text: "표 만들어줘") != nil)
        #expect(await model.startArtifactTopic(projectID: "proj_a", profile: "nova", text: "표 만들어줘") != nil)
        #expect(await model.startArtifactTopic(projectID: "proj_a", profile: "nova", text: "다른 부탁") != nil)
        let sent = try harness.server.sent("POST", "/projects/proj_a/topics/start").map(body)
        #expect(sent.count == 3 && sent[0]["client_message_id"] == sent[1]["client_message_id"])
        #expect(sent[0]["client_message_id"] != sent[2]["client_message_id"])
        #expect(sent[0]["artifact_context"] == .object(["mode": .string("create")]) && sent[0]["to"] == .array([.string("nova")]))
    }

    // MARK: 삭제 확인창

    @Test func deletionNoteCountsPinnedOnes() async {
        let harness = await TerminalHarness.make { server in
            server.plugin("GET", "/artifacts") { .ok(Routes.page([], unread: 0, total: $0.query["project_id"] == nil ? 2 : 5)) }
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await model.keptArtifactsText(projectID: "proj_a") == "고정한 아티팩트 5개는 남아요.")
        #expect(await model.keptArtifactsText(topicIDs: ["topic_a"]) == "고정한 아티팩트 2개는 남아요.")
        // 100개씩 나눠 묻고 더한다
        #expect(await model.keptArtifactsText(topicIDs: (0..<101).map { "t\($0)" }) == "고정한 아티팩트 4개는 남아요.")
        let asked = harness.server.sent("GET", "/artifacts").filter { $0.query["view"] == "pinned" }
        #expect(asked.count == 4 && asked.allSatisfy { $0.query["limit"] == "1" })
        #expect(asked.last?.query["topic_id"] == "t100")

        harness.server.plugin("GET", "/artifacts", .ok(Routes.page([])))
        #expect(await model.keptArtifactsText(projectID: "proj_a") == nil)
        harness.server.plugin("GET", "/artifacts", .json(404, #"{"detail":"Not Found"}"#))
        #expect(await model.keptArtifactsText(projectID: "proj_a") == nil)
        harness.server.plugin("GET", "/artifacts", .error(500, code: "internal"))
        #expect(await model.keptArtifactsText(projectID: "proj_a") == TerminalModel.keptArtifactsUnknown)
        #expect(TerminalModel.keptArtifactsUnknown == "고정한 아티팩트는 남아요. 개수는 확인하지 못했어요.")
    }

    @Test func slowCountDoesNotHoldTheConfirmation() async {
        let harness = await TerminalHarness.make()
        defer { harness.cleanup() }
        let gate = harness.server.gate("GET", "/artifacts")
        defer { gate.open() }
        #expect(await harness.model.keptArtifactsText(projectID: "proj_a") == TerminalModel.keptArtifactsUnknown)
    }

    @Test func singleTopicConfirmationShowsTheLine() async throws {
        let harness = await TerminalHarness.make { $0.plugin("GET", "/artifacts", .ok(Routes.page([], total: 1))) }
        defer { harness.cleanup() }
        let topic = try #require(harness.model.topics.items.first { $0.id == "topic_b" })
        let target = try #require(harness.model.deletionTarget(for: topic))
        let note = await target.note?()
        #expect(TopicDeleteConfirmation(target, note: note).message.hasSuffix("고정한 아티팩트 1개는 남아요."))
        #expect(!TopicDeleteConfirmation(target).message.contains("아티팩트"))
    }

    // MARK: 디스크와 웹 보기

    /// 앱이 쓸 수 있는 폴더에서 표식이 든 파일. 시험 뒤에 바뀐 파일만 본다.
    private func files(containing mark: String, since: Date) -> [String] {
        let manager = FileManager.default
        var roots = [manager.temporaryDirectory]
        for folder in [FileManager.SearchPathDirectory.cachesDirectory, .applicationSupportDirectory] {
            guard let base = manager.urls(for: folder, in: .userDomainMask).first else { continue }
            // 시험 프로세스와 웹 보기가 쓰는 자리만 본다. 다른 앱의 폴더는 읽지 않는다.
            let names = [Bundle.main.bundleIdentifier, ProcessInfo.processInfo.processName, "HejoApp", "hejo", "com.apple.WebKit.WebContent"]
            roots += Set(names.compactMap { $0 }).map { base.appendingPathComponent($0) }
        }
        if let library = manager.urls(for: .libraryDirectory, in: .userDomainMask).first {
            roots.append(library.appendingPathComponent("WebKit/\(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)"))
        }
        let needle = Data(mark.utf8)
        var found: [String] = []
        for root in roots {
            guard let walker = manager.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]) else { continue }
            for case let url as URL in walker {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true, (values.contentModificationDate ?? .distantPast) >= since, (values.fileSize ?? 0) < 32_000_000,
                      let data = try? Data(contentsOf: url), data.range(of: needle) != nil else { continue }
                found.append(url.lastPathComponent)
            }
        }
        return found
    }

    @Test func contentNeverReachesDiskAndChatHasNoWebView() async throws {
        let since = Date().addingTimeInterval(-1)
        // 다른 시험과 겹치지 않는 표식을 이 시험에서만 쓴다.
        let mark = ArtifactRoutes.mark
        let answer = "만들었어요\\n\\n```html\\n<!DOCTYPE html><html><body>\(mark)</body></html>\\n```\\n"
        let harness = await TerminalHarness.make { server in
            Routes.install(server)
            server.plugin("GET", "/topics/topic_a/messages") { _ in
                var reply = Fixture.message("msg_a1", seq: 2, text: answer)
                reply.removeLast()
                reply += #","artifacts":[{"artifact_id":"web","version":1,"slug":"html-1","kind":"web","title":"\#(mark)"}]}"#
                return .ok(Fixture.page([Fixture.message("msg_u1", seq: 1, user: true, text: "만들어줘"), reply]))
            }
        }
        defer { harness.cleanup() }
        let model = harness.model

        let chat = HostedPanel(ChatView(model: model).memoryPhotos(), size: CGSize(width: 480, height: 700))
        #expect(await waitUntil { model.messages.items.count == 2 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(chat.count(WKWebView.self) == 0)
        chat.close()

        model.openArtifacts()
        let panel = HostedPanel(ArtifactsPanel(terminal: model).memoryPhotos())
        #expect(await waitUntil { model.artifacts.phase == .ready })
        await model.artifacts.open("svg", version: nil)
        try await Task.sleep(for: .milliseconds(300))
        await model.artifacts.open("web", version: nil)
        #expect(await waitUntil { panel.count(WKWebView.self) == 1 })
        try await Task.sleep(for: .seconds(1))
        panel.close()
        model.artifacts.clearOpened()
        model.leaveArtifacts()

        #expect(files(containing: mark, since: since) == [])
        #expect(!UserDefaults.standard.dictionaryRepresentation().description.contains(mark))
        #expect(!harness.settings.dictionaryRepresentation().description.contains(mark))
        for path in ["/artifacts", "/artifacts/web", "/artifacts/svg"] {
            let request = URLRequest(url: URL(string: "http://127.0.0.1:9119\(MockHejoServer.mount)\(path)")!)
            #expect(URLCache.shared.cachedResponse(for: request) == nil)
        }

        // 대조군: 일부러 남긴 표식은 찾아낸다.
        let planted = FileManager.default.temporaryDirectory.appendingPathComponent("artifact-control-\(UUID().uuidString).txt")
        try Data(mark.utf8).write(to: planted)
        defer { try? FileManager.default.removeItem(at: planted) }
        #expect(files(containing: mark, since: since) == [planted.lastPathComponent])
    }
}
