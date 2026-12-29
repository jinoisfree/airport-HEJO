// 시크릿 대화 표시: 두 창의 대화 머리와 목록, 지우기 확인 글, 예약 결과를 받을 대화 목록, 답 평가 숨김.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite("시크릿 대화 표시", .serialized, .oneWindow) @MainActor
struct SecretTopicMarkTests {
    private static let longTitle = String(repeating: "아주 긴 시크릿 대화 제목 ", count: 12)
    private static let bulkNote = "시크릿 대화는 Hermes 기록까지 지워요."

    private static func secret(_ topic: String) -> String { topic.dropLast() + #","secret":true}"# }

    private func topic(_ title: String, secret: Bool, status: String = "DEPARTED") throws -> Topic {
        let json = Fixture.topic("topic_a", title: title, no: 1, status: status)
        return try JSONDecoder().decode(Topic.self, from: Data((secret ? Self.secret(json) : json).utf8))
    }

    /// 창에 띄워 `condition`이 참이 될 때까지 읽은 접근성 요소.
    private func nodes(
        _ view: some View, size: CGSize, until condition: ([StudioViewLabels.Node]) -> Bool
    ) async -> [StudioViewLabels.Node] {
        keepTestLoopRunning()
        let window = RowInteraction.show(
            view.environment(\.palette, TerminalPalette.make(isDark: true)).memoryPhotos(), size: size)
        defer { RowInteraction.close(window) }
        var found: [StudioViewLabels.Node] = []
        _ = await waitUntil {
            found = StudioViewLabels.nodes(window)
            return condition(found)
        }
        return found
    }

    /// 그림의 한 구역에서 뱃지 글자색(호박색) 화소 수.
    private func amber(_ view: some View, size: CGSize, x: Range<Int>, y: Range<Int>) throws -> Int {
        let image = try #require(HeaderProbe.render(view, width: size.width, height: size.height))
        return y.reduce(0) { total, row in
            total + x.filter { RGBAImage.close(image.rgb($0, row), 0xFFC53D, tolerance: 60) }.count
        }
    }

    // MARK: 규칙(AC-7.3)

    @Test("시크릿 주제만 '시크릿'이 붙고 일반 주제와 고객 주제의 글은 그대로다")
    func badgeRule() throws {
        let marked = try topic("이름", secret: true), plain = try topic("이름", secret: false)
        #expect(CustomerOriginText.badge(for: marked) == "시크릿")
        #expect(CustomerOriginText.line("HJ001", topic: marked) == "HJ001 · 시크릿")
        #expect(CustomerOriginText.accessibilityLabel("HJ001", topic: marked) == "HJ001, 시크릿")
        #expect(CustomerOriginText.badge(for: plain) == nil)
        #expect(CustomerOriginText.line("HJ001", topic: plain) == "HJ001")
        #expect(CustomerOriginText.accessibilityLabel("HJ001", topic: plain) == "HJ001")
        #expect(CustomerOriginText.badge(for: HeaderSample.topic(source: "instagram")) == "인스타")
    }

    // MARK: 전체 터미널(AC-7.3)

    @Test("주제 줄은 시크릿을 읽어 주고, 제목이 길어도 뱃지가 가려지거나 밀려나지 않는다")
    func departureRow() throws {
        func row(_ title: String, secret: Bool) throws -> DepartureRow {
            DepartureRow(topic: try topic(title, secret: secret), isSelected: false, visible: false)
        }
        #expect(try row("이름", secret: true).rowLabel == "HJ001 이름 DEPARTED, 시크릿, 완료")
        #expect(try row("이름", secret: false).rowLabel == "HJ001 이름 DEPARTED, 완료")
        let asking = DepartureRow(topic: try topic("이름", secret: true), isSelected: false, status: .paging, visible: false)
        #expect(asking.rowLabel == "HJ001 이름 PAGING, 시크릿, 내 응답 필요")

        let size = CGSize(width: CenterMetrics.boardRowMinimum, height: 40)
        #expect(ViewProbe.reportedSize(of: try row(Self.longTitle, secret: true), proposedWidth: size.width, height: 40) == size)
        // 주제 칸만 본다(편명 칸과 상태 글자판은 뺀다).
        func badge(_ title: String, secret: Bool) throws -> Int {
            try amber(try row(title, secret: secret).background(TerminalPalette.boardBackground), size: size, x: 78..<240, y: 0..<40)
        }
        let short = try badge("이름", secret: true), long = try badge(Self.longTitle, secret: true)
        #expect(short > 20 && abs(short - long) <= short / 4, "짧은 제목 \(short), 긴 제목 \(long)")
        #expect(try badge(Self.longTitle, secret: false) == 0)
    }

    @Test("대화 머리 탑승권은 시크릿을 읽어 주고, 제목이 길어도 뱃지가 가려지거나 밀려나지 않는다")
    func boardingPass() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        func header(_ title: String, secret: Bool) throws -> BoardingPassHeader {
            ChatBoardingPass(topic: try topic(title, secret: secret), project: h.model.selectedProject, model: h.model).header
        }
        let content = try header("이름", secret: true).content(ticketWidth: 424)
        #expect(content.originBadge == "시크릿")
        #expect(content.accessibilityLabel == "탑승권 HJ001, 이름, DEPARTED, 시크릿")
        #expect(try header("이름", secret: false).content(ticketWidth: 424).accessibilityLabel == "탑승권 HJ001, 이름, DEPARTED")

        let size = CGSize(width: 448, height: BoardingPassMetrics.headerHeight)
        #expect(ViewProbe.reportedSize(of: try header(Self.longTitle, secret: true), proposedWidth: 448).width == 448)
        // 편명 줄만 본다(아래 줄의 화살표와 GATE 칸은 뺀다).
        func badge(_ title: String, secret: Bool) throws -> Int {
            try amber(try header(title, secret: secret), size: size, x: 26..<360, y: 20..<39)
        }
        let short = try badge("이름", secret: true), long = try badge(Self.longTitle, secret: true)
        #expect(short > 20 && abs(short - long) <= short / 4, "짧은 제목 \(short), 긴 제목 \(long)")
        #expect(try badge(Self.longTitle, secret: false) == 0)
    }

    // MARK: 관제실 작은 창(AC-7.3)

    /// 관제실에 제목이 같은 시크릿 주제(HJ002)와 일반 주제(HJ001)가 있는 작은 창.
    private func lightHarness() async throws -> TerminalHarness {
        let project = ControlRoomScene.projectID
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([
                Self.secret(Fixture.topic("hidden", project: project, title: Self.longTitle, no: 2, recipient: "default")),
                Fixture.topic("plain", project: project, title: Self.longTitle, no: 1, recipient: "default"),
            ], counts: #"{"all":2,"active":0,"done":2}"#)))
            for id in ["hidden", "plain"] { server.plugin("GET", "/topics/\(id)/messages", .ok(Fixture.page([]))) }
        }
        h.model.installPresentation(settings: PetSettings(defaults: h.settings))
        h.model.presentation.onSwitch = { _ in true }
        #expect(h.model.switchTerminalMode())
        try #require(await waitUntil { h.model.lightTopicSummary.complete })
        return h
    }

    @Test("작은 창의 대화 머리는 편명 뒤에 '· 시크릿'을 보이고 가장 좁은 창에서도 잘리지 않는다")
    func lightHeader() async throws {
        let h = try await lightHarness()
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        let width = LightWindowLayout.minimumSize.width - 24
        for (id, line) in [("hidden", "HJ002 · 시크릿"), ("plain", "HJ001")] {
            #expect(model.selectLightTopic(id, from: .topics))
            try #require(await waitUntil { model.selectedTopic?.id == id })
            let topic = try #require(model.selectedTopic)
            let header = ChatBoardingPass(topic: topic, project: model.selectedProject, model: model)
                .environment(\.isLightTerminal, true)
            #expect(ViewProbe.naturalWidth(of: header) <= width)
            let found = await nodes(header, size: CGSize(width: width, height: 60)) { $0.contains { $0.label == line } }
            #expect(found.contains { $0.label == line }, "\(found.map(\.label))")
        }
    }

    @Test("작은 창의 목록은 상태 뒤에 '· 시크릿'을 그리고 읽어 준다")
    func lightList() async throws {
        keepTestLoopRunning()
        let h = try await lightHarness()
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        /// 편명 줄의 글이 끝나는 자리(pt).
        func lineEnd(_ query: String, label: String) async throws -> CGFloat {
            let list = LightTopicList(model: model, kind: .topics, query: .constant(query)) {}
            let window = RowInteraction.show(
                list.environment(\.palette, TerminalPalette.make(isDark: true)), size: CGSize(width: 306, height: 160))
            defer { RowInteraction.close(window) }
            var row: AXNode?
            let shown = await waitUntil {
                row = RowInteraction.nodes(window).first { $0.label == label }
                return row != nil
            }
            #expect(shown, "\(StudioViewLabels.collect(window))")
            let view = try #require(window.contentView)
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try #require(bitmap.cgImage.flatMap(RGBAImage.init))
            let scale = CGFloat(image.width) / view.bounds.width
            let bottom = window.convertPoint(fromScreen: try #require(row).frame.origin).y
            var end = 0
            for y in stride(from: bottom + 6, to: bottom + 20, by: 1 / scale) {
                let line = image.height - 1 - Int(y * scale)
                // 글이 없는 오른쪽 자리의 바탕과 다른 화소가 글이다.
                let ground = image.rgb(Int(250 * scale), line)
                for x in 0..<Int(250 * scale) where !RGBAImage.close(image.rgb(x, line), ground, tolerance: 40) { end = max(end, x) }
            }
            return CGFloat(end) / scale
        }
        let title = try #require(model.lightTopicSummary.topics.first).title
        let marked = try await lineEnd("HJ002", label: "\(title), HJ002, DEPARTED, 시크릿")
        let plain = try await lineEnd("HJ001", label: "\(title), HJ001, DEPARTED")
        #expect(plain > 60 && marked > plain + 30, "시크릿 \(marked), 일반 \(plain)")
    }

    // MARK: 지우기 확인 글(AC-7.4)

    @Test("여러 주제와 프로젝트를 지우는 확인 글은 시크릿 대화의 Hermes 기록까지 지운다고 알린다")
    func bulkAndProjectDeletion() async throws {
        let h = await TerminalHarness.make()
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        for (overlay, start) in [
            (TerminalOverlay.confirmDeleteTopics(2), "고른 주제 2개와 그 대화·첨부를 완전히 지워요."),
            (.confirmDeleteProject("proj_b"), "'가계부 자동화' 프로젝트와 그 주제·대화를 지워요. 되돌릴 수 없어요."),
        ] {
            await model.perform(.showOverlay(overlay))
            let found = await nodes(OverlayHost(model: model), size: CGSize(width: 500, height: 420)) {
                $0.contains { $0.label.hasPrefix(start) }
            }
            let message = try #require(found.first { $0.label.hasPrefix(start) }, "\(found.map(\.label))").label
            #expect(message.contains(Self.bulkNote), "\(message)")
        }
        #expect(h.server.writes.isEmpty)
    }

    // MARK: 예약과 답 평가

    @Test("예약 결과를 받을 대화와 결과물을 붙일 대화의 목록에는 시크릿 주제가 없다")
    func scheduleTopics() async throws {
        let project = ControlRoomScene.projectID
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            server.plugin("GET", "/projects/\(project)/topics", .ok(Fixture.page([
                Self.secret(Fixture.topic("head_secret", project: project, title: "시크릿 대화", no: 4)),
                Fixture.topic("head_plain", project: project, title: "오늘 할 일", no: 3),
            ])))
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([
                Fixture.topic("topic_a", title: "헤드라인 후보", no: 1),
                Self.secret(Fixture.topic("topic_b", title: "시크릿 대화", no: 2)),
            ])))
        }
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        try #require(await waitUntil { model.headProject != nil })
        for ids in [await model.schedules.host.topics().map(\.id), await model.artifactTopicChoices().map(\.id)] {
            #expect(ids.contains("head_plain") && ids.contains("topic_a"))
            #expect(!ids.contains("head_secret") && !ids.contains("topic_b"))
        }
    }

    @Test("시크릿 주제의 답에는 복사만 있고 평가 버튼이 없다. 일반 주제의 답에는 둘 다 있다", arguments: [true, false])
    func ratingButtons(secret: Bool) async throws {
        let json = Fixture.topic("topic_a", title: "이름", no: 1)
        let shown = secret ? Self.secret(json) : json
        let h = await TerminalHarness.make { server in
            server.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page([shown])))
            server.plugin("GET", "/topics/topic_a", .ok(shown))
        }
        let model = h.model
        defer { model.shutdown(); h.cleanup() }
        #expect(model.selectedTopic?.secret == secret)
        let found = await nodes(ChatView(model: model), size: CGSize(width: 448, height: 700)) {
            $0.contains { $0.identifier == "message.copy" }
        }
        #expect(found.contains { $0.identifier == "message.copy" })
        #expect(found.contains { $0.identifier.hasPrefix("message.rating.") } != secret)
    }
}
