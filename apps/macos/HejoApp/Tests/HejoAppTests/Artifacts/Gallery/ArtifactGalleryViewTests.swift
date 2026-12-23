// 목록 화면을 실제 창에 띄우고 접근성 트리로 문구와 단추를 찾아 마우스와 키로 조작한다.
import AppKit
import HejoCore
import Observation
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
private final class GalleryRig {
    let model: ArtifactFixtureModel
    let state = ArtifactScreenState()
    let window: NSWindow

    init(_ model: ArtifactFixtureModel = ArtifactFixtureModel(), width: CGFloat = 940, height: CGFloat = 700, dark: Bool = true,
         board: Bool = false, beltPlayed: Bool = true) {
        self.model = model
        state.board = board
        state.beltPlayed = beltPlayed
        let palette = TerminalPalette.make(isDark: dark)
        let view = ArtifactGallery(model: model, state: state, now: ArtifactFixtureModel.now)
            // 창 제목 자리에서는 누르기가 단추에 닿지 않는다. 앱에서도 이 자리는 위쪽 막대다.
            .padding(.top, 40)
            .background(palette.background)
            .environment(\.palette, palette)
            .environment(\.hejoReduceMotion, true)
            .environment(\.colorScheme, dark ? .dark : .light)
        NSApplication.shared.finishLaunching()
        window = TerminalPanel(contentRect: NSRect(x: 60, y: 60, width: width, height: height), styleMask: TerminalWindowPolicy.styleMask,
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        window.contentView = hosting
        window.setContentSize(NSSize(width: width, height: height))
        keepTestLoopRunning()
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
    }

    func close() { RowInteraction.close(window) }

    func node(_ identifier: String) -> AXNode? { RowInteraction.find(window, identifier: identifier).first }

    func shows(_ text: String) -> Bool { RowInteraction.nodes(window).contains { $0.text == text } }

    /// 단추가 나타나기를 기다렸다가 누른다.
    func click(_ identifier: String) async throws {
        try #require(await waitUntil(timeout: .seconds(8)) { (node(identifier)?.frame.width ?? 0) > 0 }, "\(identifier)가 화면에 없다")
        await RowInteraction.click(window, try #require(node(identifier)))
    }

    func waitCall(_ call: String) async -> Bool { await waitUntil(timeout: .seconds(8)) { model.calls.contains(call) } }

    func key(_ code: UInt16, _ characters: String) async {
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code)!
        window.sendEvent(event)
        try? await Task.sleep(for: .milliseconds(80))
    }
}

@Suite("아티팩트 목록 화면", .serialized, .oneWindow)
@MainActor
struct ArtifactGalleryViewTests {
    private typealias Fixture = ArtifactFixtureModel

    private static func model(_ change: (ArtifactFixtureModel) -> Void) -> ArtifactFixtureModel {
        let model = ArtifactFixtureModel()
        change(model)
        return model
    }

    private static func bare(_ phase: ArtifactPhase, _ query: ArtifactQuery = ArtifactQuery()) -> ArtifactFixtureModel {
        model { $0.phase = phase; $0.items = []; $0.query = query; $0.calls = [] }
    }

    private static let belt = ArtifactBelt(
        unread: [Fixture.artifact("art_new", "냉장고 정리표", .table, version: 1, opened: 0, flight: "HJ042", profile: "nova", preview: Fixture.table)],
        requests: [
            Fixture.request("msg_work", "주간 식단표", .working), Fixture.request("msg_fail", "여행 경비", .failed),
            Fixture.request("msg_none", "청소 순서", .empty),
        ])

    // MARK: 상태별 문구

    @Test func 상태마다_다른_문구를_보인다() async throws {
        let cases: [(ArtifactFixtureModel, String)] = [
            (Self.bare(.loading), "결과물을 불러오는 중이에요"),
            (Self.bare(.unsupported), "이 서버는 아직 아티팩트를 몰라요. HEJO 플러그인을 업데이트하면 보여요."),
            (Self.bare(.failed("서버가 응답하지 않아요")), "서버가 응답하지 않아요"),
            (Self.bare(.offline), "연결이 끊겨 새 결과물을 받지 못해요. 이미 불러온 것은 볼 수 있어요."),
            (Self.bare(.ready), "대화에서 만든 결과물이 여기로 나옵니다"),
            (Self.bare(.ready, ArtifactQuery(search: "보일러")), "조건에 맞는 결과물이 없어요"),
            (Self.bare(.ready, ArtifactQuery(scope: .trash)), "지운 결과물이 없어요"),
            (Self.bare(.ready, ArtifactQuery(scope: .trash)), "지운 결과물은 30일 뒤 완전히 사라져요."),
        ]
        let all = Set(cases.map(\.1))
        for (model, text) in cases {
            let rig = GalleryRig(model)
            defer { rig.close() }
            #expect(await waitUntil(timeout: .seconds(8)) { rig.shows(text) }, "보이지 않는 문구: \(text)")
            let others = all.filter { $0 != text && rig.shows($0) }
            #expect(others.isEmpty || model.query.scope == .trash, "\(text)와 함께 보이는 문구: \(others)")
        }
    }

    @Test func 빈_화면의_단추가_제_일을_한다() async throws {
        let empty = GalleryRig(Self.bare(.ready))
        try await empty.click("artifact.empty.create")
        #expect(await waitUntil(timeout: .seconds(8)) { empty.state.dialog == .create })
        empty.close()

        let filtered = GalleryRig(Self.bare(.ready, ArtifactQuery(projectID: "prj_2", kind: .web, search: "없음", sort: .title)))
        try await filtered.click("artifact.empty.reset")
        #expect(await waitUntil(timeout: .seconds(8)) { filtered.model.query == ArtifactQuery(sort: .title) })
        filtered.close()

        let failed = GalleryRig(Self.bare(.failed("")))
        #expect(failed.model.calls.isEmpty)
        try await failed.click("artifact.empty.retry")
        #expect(await failed.waitCall("refresh"))
        failed.close()
    }

    @Test func 끊기면_띠와_이미_읽은_카드를_함께_보인다() async throws {
        let rig = GalleryRig(Self.model { $0.phase = .offline; $0.belt = Self.belt })
        defer { rig.close() }
        #expect(await waitUntil(timeout: .seconds(8)) { rig.node("artifact.card.open.art_jeju") != nil })
        try await rig.click("artifact.bag.retry.msg_fail")
        try await rig.click("artifact.notice.reconnect")
        #expect(await rig.waitCall("reconnect"))
        #expect(rig.model.calls == ["reconnect"], "끊겼을 때 다시 시도는 눌리지 않는다")
    }

    // MARK: 벨트

    @Test func 벨트의_가방과_단추() async throws {
        let rig = GalleryRig(Self.model { $0.belt = Self.belt }, width: 1200)
        defer { rig.close() }
        #expect(await waitUntil(timeout: .seconds(8)) { rig.shows("새 결과물 1개, 만드는 중 1개, 실패 1개, 결과물 없음 1개") })
        for text in ["노바, 만드는 중", "만들다 멈췄어요", "결과물이 없어요", "주간 식단표"] { #expect(rig.shows(text), "없는 글: \(text)") }
        try await rig.click("artifact.bag.open.art_new")
        #expect(await rig.waitCall("open art_new"))
        try await rig.click("artifact.bag.retry.msg_fail")
        #expect(await rig.waitCall("retry dlv_msg_fail"))
        try await rig.click("artifact.bag.topic.msg_none")
        #expect(await rig.waitCall("goToTopic top_HJ042"))
        try await rig.click("artifact.belt.acknowledge")
        #expect(await rig.waitCall("acknowledgeAll"))

        try await rig.click("artifact.belt.toggle")
        #expect(await waitUntil(timeout: .seconds(8)) { rig.node("artifact.bag.open.art_new") == nil })
        #expect(!rig.state.beltExpanded)
        #expect(rig.shows("새 결과물 1개, 만드는 중 1개, 실패 1개, 결과물 없음 1개"), "접어도 개수 줄은 남는다")
    }

    @Test func 고치는_중인_부탁은_그렇게_보인다() async throws {
        let rig = GalleryRig(Self.model {
            $0.belt = ArtifactBelt(requests: [Fixture.request("msg_fix", "일정표", .working, mode: .revise, artifactID: "art_jeju", profile: "mira")])
        })
        defer { rig.close() }
        #expect(await waitUntil(timeout: .seconds(8)) { rig.shows("미라, 고치는 중") })
        #expect(rig.node("artifact.belt.acknowledge") == nil, "비울 것이 없으면 단추도 없다")
    }

    /// 움직임은 한 번이고, 거르기를 오간 것은 도착이 아니며, 새 짐이 오면 다시 움직인다.
    @Test func 벨트는_새_짐이_올_때만_다시_움직인다() async throws {
        let rig = GalleryRig(Self.model { $0.belt = Self.belt }, beltPlayed: false)
        defer { rig.close() }
        try #require(await waitUntil(timeout: .seconds(8)) { rig.state.beltPlayed })

        final class Flag: @unchecked Sendable { var raised = false }
        let replayed = Flag()
        withObservationTracking { _ = rig.state.beltPlayed } onChange: { replayed.raised = true }
        rig.model.belt = ArtifactBelt()
        #expect(await waitUntil(timeout: .seconds(8)) { rig.node("artifact.belt.toggle") == nil })
        rig.model.belt = Self.belt
        #expect(await waitUntil(timeout: .seconds(8)) { rig.node("artifact.bag.open.art_new") != nil })
        #expect(!replayed.raised)

        rig.model.belt.unread.append(Fixture.artifact("art_more", "새 표", .table, opened: 0))
        #expect(await waitUntil(timeout: .seconds(8)) { replayed.raised && rig.state.beltPlayed })
        #expect(await waitUntil(timeout: .seconds(8)) { rig.node("artifact.bag.open.art_more") != nil })
    }

    // MARK: 카드와 줄

    @Test func 카드를_누르면_열고_고정하고_고른다() async throws {
        let rig = GalleryRig()
        defer { rig.close() }
        try await rig.click("artifact.card.open.art_laptop")
        #expect(await rig.waitCall("open art_laptop"))
        try await rig.click("artifact.card.pin.art_laptop")
        #expect(await rig.waitCall("pin art_laptop"))
        try await rig.click("artifact.card.pin.art_jeju")
        #expect(await rig.waitCall("unpin art_jeju"))

        rig.model.calls = []
        rig.model.selection = []
        #expect(await waitUntil(timeout: .seconds(8)) { rig.node("artifact.card.pin.art_jeju") == nil })
        try await rig.click("artifact.card.open.art_spend")
        #expect(await waitUntil(timeout: .seconds(8)) { rig.model.selection == ["art_spend"] })
        #expect(await waitUntil(timeout: .seconds(8)) { rig.node("artifact.card.open.art_spend")?.isSelected == true })
        try await rig.click("artifact.card.open.art_spend")
        #expect(await waitUntil(timeout: .seconds(8)) { rig.model.selection == [] })
        #expect(rig.model.calls.isEmpty, "고르는 중에는 열지 않는다")
    }

    @Test func 지운_카드는_되살린다() async throws {
        let rig = GalleryRig(Self.model {
            $0.query = ArtifactQuery(scope: .trash)
            $0.items = [Fixture.artifact("art_gone", "옛 계획", .document, preview: Fixture.document, trashed: "2026-12-22T08:00:00Z")]
        })
        defer { rig.close() }
        try await rig.click("artifact.card.restore.art_gone")
        #expect(await rig.waitCall("restore art_gone"))
        #expect(rig.node("artifact.card.pin.art_gone") == nil)
    }

    @Test func 안내판의_줄을_누르면_열고_고른다() async throws {
        let rig = GalleryRig(board: true)
        defer { rig.close() }
        try await rig.click("artifact.row.open.art_room")
        #expect(await rig.waitCall("open art_room"))
        #expect(rig.node("artifact.card.open.art_room") == nil)
        rig.model.selection = ["art_jeju"]
        try await rig.click("artifact.row.open.art_room")
        #expect(await waitUntil(timeout: .seconds(8)) { rig.model.selection == ["art_jeju", "art_room"] })
    }

    /// 다섯 카드가 한 줄에 넷씩 놓인다(폭 932). 이름순이면 묶음 머리가 없다.
    @Test(arguments: [false, true])
    func 방향키로_옮기고_Enter로_연다(board: Bool) async throws {
        let rig = GalleryRig(Self.model { $0.query.sort = .title }, board: board)
        defer { rig.close() }
        let first = board ? "artifact.row.open.art_jeju" : "artifact.card.open.art_jeju"
        try #require(await waitUntil(timeout: .seconds(8)) { rig.node(first) != nil })
        let enter = "\r", down = String(UnicodeScalar(NSDownArrowFunctionKey)!), up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        await rig.key(48, "\t")
        await rig.key(36, enter)
        #expect(await rig.waitCall("open art_jeju"), "Tab으로 초점이 오면 첫 것에 있다")
        await rig.key(125, down)
        await rig.key(36, enter)
        #expect(await rig.waitCall(board ? "open art_laptop" : "open art_guide"))
        await rig.key(126, up)
        await rig.key(36, enter)
        #expect(await waitUntil(timeout: .seconds(8)) { rig.model.calls.filter { $0 == "open art_jeju" }.count == 2 })
    }

    // MARK: 많은 것

    @Test func 끝에_가까우면_한_번만_더_읽는다() async throws {
        let rig = GalleryRig(Self.model { $0.hasMore = true })
        defer { rig.close() }
        #expect(await rig.waitCall("loadMore"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(rig.model.calls == ["loadMore"])
        rig.model.items.append(Fixture.artifact("art_next", "다음 쪽", .document, updated: "2026-10-02T03:00:00Z"))
        #expect(await waitUntil(timeout: .seconds(8)) { rig.model.calls == ["loadMore", "loadMore"] }, "늘었는데 아직 끝이 가까우면 또 읽는다")
    }

    @Test(arguments: [false, true])
    func 오백_개여도_보이는_것만_그린다(board: Bool) async throws {
        let rig = GalleryRig(Self.model { model in
            model.items = (0..<500).map { Fixture.artifact("art_\($0)", "결과물 \($0)", .document, preview: Fixture.document) }
            model.hasMore = true
        }, board: board)
        defer { rig.close() }
        let prefix = board ? "artifact.row.open." : "artifact.card.open."
        let count = { RowInteraction.nodes(rig.window).filter { $0.identifier?.hasPrefix(prefix) == true }.count }
        #expect(await waitUntil(timeout: .seconds(8)) { count() > 0 })
        #expect(count() < 100)
        #expect(!rig.model.calls.contains("loadMore"), "끝이 멀면 더 읽지 않는다")
    }

    // MARK: 모양

    @Test(arguments: [CGFloat(620), 1280], [false, true])
    func 긴_제목도_폭을_넘지_않는다(width: CGFloat, dark: Bool) async throws {
        let long = String(repeating: "아주 긴 결과물 제목 ", count: 12)
        let model = Self.model {
            $0.items = $0.items.map { item in
                var item = item
                item.title = long
                item.projectName = long
                item.match = long
                return item
            }
            $0.query.search = "결과물"
            $0.belt = Self.belt
            $0.belt.requests[0].title = long
        }
        for board in [false, true] {
            let rig = GalleryRig(model, width: width, dark: dark, board: board)
            defer { rig.close() }
            let prefix = board ? "artifact.row." : "artifact.card."
            #expect(await waitUntil(timeout: .seconds(8)) { RowInteraction.nodes(rig.window).contains { $0.identifier?.hasPrefix(prefix) == true } })
            let frame = rig.window.frame
            let nodes = RowInteraction.nodes(rig.window).filter { $0.identifier?.hasPrefix(prefix) == true || $0.identifier?.hasPrefix("artifact.belt") == true }
            for node in nodes {
                #expect(node.frame.minX >= frame.minX - 0.5 && node.frame.maxX <= frame.maxX + 0.5, "\(node.identifier ?? "") \(node.frame) 창 \(frame)")
            }
            let faces = nodes.filter { $0.identifier?.hasPrefix(prefix + "open") == true }.map(\.frame)
            for (index, one) in faces.enumerated() {
                for other in faces.dropFirst(index + 1) { #expect(!one.insetBy(dx: 1, dy: 1).intersects(other.insetBy(dx: 1, dy: 1))) }
            }
        }
    }

    @Test func 그림은_내용을_읽어_그리고_웹_보기는_넣지_않는다() async throws {
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 60" width="100" height="60"><rect width="100" height="60" fill="#ff0000"/></svg>"##
        let rig = GalleryRig(Self.model {
            $0.contents[1] = ArtifactContent(artifactID: "art_room", version: 1, kind: .image, content: svg, createdAt: "2026-12-19T03:00:00Z")
        })
        defer { rig.close() }
        let view = try #require(rig.window.contentView)
        func redPixels() -> Int {
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
            view.cacheDisplay(in: view.bounds, to: image)
            var count = 0
            for x in stride(from: 0, to: image.pixelsWide, by: 8) {
                for y in stride(from: 0, to: image.pixelsHigh, by: 8) {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.redComponent > 0.85, color.greenComponent < 0.25, color.blueComponent < 0.25 { count += 1 }
                }
            }
            return count
        }
        #expect(await waitUntil(timeout: .seconds(20)) { redPixels() > 50 })
        func classes(_ view: NSView) -> [String] { [String(describing: type(of: view))] + view.subviews.flatMap(classes) }
        #expect(!classes(view).contains { $0.contains("WKWebView") })
    }
}
