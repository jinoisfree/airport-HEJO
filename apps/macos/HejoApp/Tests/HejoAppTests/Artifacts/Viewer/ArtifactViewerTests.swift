// 열어 보기 화면: 실제 창에 띄워 접근성 식별자로 찾은 단추를 누르고, 모델에 간 호출과 화면의 글을 본다.
import AppKit
import ApplicationServices
import HejoCore
import PDFKit
import SwiftUI
import Testing
import WebKit

@testable import HejoApp

/// 대화 자리에 넣는 것. 누른 횟수는 이 뷰만 안다(화면이 없어졌다 다시 만들어지면 0이 된다).
private struct ChatStub: View {
    @Local private var count = 0

    var body: some View {
        Button("대화 \(count)") { count += 1 }.accessibilityIdentifier("stub.chat")
    }
}

/// 화면 하나를 창에 띄운 시험 자리.
@MainActor
private final class Rig {
    let model: ArtifactFixtureModel
    let state = ArtifactScreenState()
    let board = NSPasteboard(name: NSPasteboard.Name("hejo.test.viewer." + UUID().uuidString))
    let window: NSWindow

    init(_ model: ArtifactFixtureModel, width: CGFloat = 1192, dark: Bool = true, prepare: (ArtifactScreenState) -> Void = { _ in }) {
        self.model = model
        prepare(state)
        let view = ArtifactViewer(model: model, state: state, pasteboard: board) { ChatStub() }
            .frame(width: width, height: 680)
            .environment(\.palette, TerminalPalette.make(isDark: dark))
            .environment(\.hejoReduceMotion, true)
        window = RowInteraction.show(view, size: CGSize(width: width, height: 680))
    }

    func close() {
        RowInteraction.close(window)
        board.releaseGlobally()
    }

    func node(_ identifier: String) -> AXNode? { RowInteraction.find(window, identifier: identifier).first }

    func isEnabled(_ identifier: String) -> Bool? {
        guard let node = node(identifier) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node.element, kAXEnabledAttribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    func shows(_ text: String) -> Bool { RowInteraction.nodes(window).contains { $0.text?.contains(text) == true } }

    func waits(for text: String) async -> Bool { await waitUntil(timeout: .seconds(5)) { self.shows(text) } }

    func press(_ identifier: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try #require(await waitUntil(timeout: .seconds(5)) { self.node(identifier) != nil }, "\(identifier) 없음", sourceLocation: sourceLocation)
        await RowInteraction.click(window, try #require(node(identifier)))
    }

    func called(_ call: String) async -> Bool { await waitUntil(timeout: .seconds(5)) { self.model.calls.contains(call) } }

    func views<V: NSView>(_ type: V.Type) -> [V] {
        func search(_ view: NSView) -> [V] { ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap(search) }
        return window.contentView.map(search) ?? []
    }
}

@MainActor
private func jeju(version: Int = 3, topic: Bool = true, trashed: String? = nil) -> ArtifactFixtureModel {
    var artifact = ArtifactFixtureModel.artifact("art_jeju", "제주 3박 4일 일정표", .document, version: version, collections: ["acol_1"], trashed: trashed)
    if !topic { artifact.topicID = nil }
    return .viewing(artifact, content: ArtifactFixtureModel.document)
}

@MainActor
private func file(_ name: String, mime: String, data: Data? = nil, preview: ArtifactFilePreview? = nil) -> ArtifactFixtureModel {
    let info = ArtifactFile(name: name, mime: mime, size: 2_000_000)
    let model = ArtifactFixtureModel.viewing(ArtifactFixtureModel.artifact("art_file", "숙소 이용 안내", .file, file: info), content: "")
    model.opened?.latest.filePreview = preview
    model.shownVersion?.filePreview = preview
    if let data { model.files[1] = (info, data) }
    return model
}

struct ArtifactViewerLogicTests {
    @Test func 폭에_맞게_두_칸을_나눈다() {
        // 창 1280에서 왼쪽 메뉴와 여백을 뺀 폭: 1192 = 728 + 16 + 448
        let usual = ArtifactViewerLayout(width: 1192, wide: false, sideInFront: false)
        #expect(usual.stage == 728 && usual.side == 448 && usual.showsStage && usual.showsSide)
        let wide = ArtifactViewerLayout(width: 1192, wide: true, sideInFront: true)
        #expect(wide.stage == 1192 && wide.showsStage && !wide.showsSide)
        #expect(!ArtifactViewerLayout(width: 900, wide: false, sideInFront: false).isFolded)
        let folded = ArtifactViewerLayout(width: 899, wide: false, sideInFront: false)
        #expect(folded.stage == 899 && folded.showsStage && !folded.showsSide)
        let front = ArtifactViewerLayout(width: 620, wide: true, sideInFront: true)
        #expect(front.side == 620 && front.showsSide && !front.showsStage)
    }

    @Test func 이름에_맞는_조사를_붙인다() {
        #expect(["미라", "노바", "김철", "수진", "Nova", "Jin", "직원 2", "직원 3", ""].map(ArtifactViewerText.subject)
            == ["미라가", "노바가", "김철이", "수진이", "Nova가", "Jin이", "직원 2가", "직원 3이", ""])
    }

    @Test func 판의_한_줄_설명() {
        func note(_ version: Int, _ origin: ArtifactOrigin, _ note: String) -> String {
            ArtifactViewerText.note(ArtifactVersion(version: version, origin: origin, note: note, messageID: nil, size: 1, createdAt: ""))
        }
        #expect(note(4, .user, "") == "직접 고침")
        #expect(note(5, .revert, "2판으로 되돌림") == "2판으로 되돌림")
        #expect(note(2, .agent, "비 올 때 계획 추가") == "비 올 때 계획 추가")
        #expect(note(1, .agent, "") == "처음 만듦")
    }

    @Test @MainActor func 매일_새로_만들기를_막는_까닭() {
        let open = ArtifactFixtureModel.detail(ArtifactFixtureModel.artifact("a", "가", .document), content: "가")
        #expect(ArtifactViewerText.dailyLock(open, reviseLock: nil) == nil)
        var gone = open
        gone.artifact.topicID = nil
        #expect(ArtifactViewerText.dailyLock(gone, reviseLock: nil)?.contains("대화") == true)
        gone.artifact.daily = true
        #expect(ArtifactViewerText.dailyLock(gone, reviseLock: nil) == nil, "켜져 있으면 끌 수 있다")
        var file = open
        file.artifact.kind = .file
        #expect(ArtifactViewerText.dailyLock(file, reviseLock: nil)?.contains("파일") == true)
        var left = open
        left.reviseBlock = .notMember
        #expect(ArtifactViewerText.dailyLock(left, reviseLock: "직원이 빠졌어요") == "직원이 빠졌어요")
    }

    @Test func 그림의_크기() {
        // 종이 안쪽 폭 624. 작은 사진은 키우지 않고, 큰 사진은 줄이고, SVG는 폭에 맞춘다.
        #expect(ArtifactPicture.size(CGSize(width: 100, height: 50), paper: 624, zoom: 200, isVector: false) == CGSize(width: 200, height: 100))
        #expect(ArtifactPicture.size(CGSize(width: 1248, height: 100), paper: 624, zoom: 100, isVector: false) == CGSize(width: 624, height: 50))
        #expect(ArtifactPicture.size(CGSize(width: 312, height: 100), paper: 624, zoom: 50, isVector: true) == CGSize(width: 312, height: 100))
        #expect(ArtifactPicture.size(CGSize(width: 1, height: 10_000), paper: 624, zoom: 100, isVector: true).height == 4_000)
    }

    @Test func SVG만_그림으로_읽는다() {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100"><script>throw 1</script><rect width="200" height="100"/></svg>"#
        #expect(ArtifactPicture.svg(svg)?.size == CGSize(width: 200, height: 100))
        #expect(ArtifactPicture.svg("<svg><rect") == nil)
        #expect(ArtifactPicture.svg("<p>글</p>") == nil)
    }
}

@MainActor
@Suite(.serialized, .oneWindow)
struct ArtifactViewerTests {
    // MARK: 무대

    @Test func 머리와_바닥줄의_단추가_모델과_화면_상태를_바꾼다() async throws {
        let rig = Rig(jeju())
        defer { rig.close() }
        #expect(await rig.waits(for: "제주 3박 4일 일정표"))
        #expect(rig.shows("HJ041, 여행, 미라"))
        #expect(rig.isEnabled("artifact.step.previous") == false, "목록의 첫째다")
        try await rig.press("artifact.step.next")
        #expect(await rig.called("step 1"))
        try await rig.press("artifact.zoom.in")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.state.zoom == 110 })
        try await rig.press("artifact.zoom.out")
        try await rig.press("artifact.zoom.out")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.state.zoom == 90 })
        rig.state.zoom = 200
        #expect(await waitUntil(timeout: .seconds(5)) { rig.isEnabled("artifact.zoom.in") == false })
        try await rig.press("artifact.viewer.back")
        #expect(await rig.called("close"))
    }

    @Test func 예전_판을_보면_띠에서_최신으로_가거나_되돌린다() async throws {
        let rig = Rig(jeju())
        defer { rig.close() }
        try await rig.press("artifact.version.previous")
        #expect(await rig.called("show 2"))
        #expect(await rig.waits(for: "예전 2판을 보고 있어요."))
        #expect(rig.node("artifact.edit.begin") == nil, "최신 판만 고친다")
        try await rig.press("artifact.band.revert")
        #expect(await rig.called("revert 2"))
        try await rig.press("artifact.band.latest")
        #expect(await rig.called("show 3"))
        #expect(await waitUntil(timeout: .seconds(5)) { rig.node("artifact.edit.begin") != nil })
    }

    @Test func 판이_하나면_판_이동이_없고_파일은_고치기가_없다() async throws {
        let one = Rig(jeju(version: 1))
        #expect(await waitUntil(timeout: .seconds(5)) { one.node("artifact.edit.begin") != nil })
        #expect(one.node("artifact.version.current") == nil)
        one.close()
        let sheet = Rig(file("a.xlsx", mime: "x", preview: .rows([["항목"], ["청소"]])))
        defer { sheet.close() }
        #expect(await sheet.waits(for: "Excel, "))
        #expect(sheet.node("artifact.edit.begin") == nil && sheet.node("artifact.code.toggle") == nil)
    }

    @Test func 웹페이지는_화면과_코드를_오간다() async throws {
        let rig = Rig(.viewing(ArtifactFixtureModel.artifact("art_web", "지출 흐름", .web), content: "<!doctype html><p>지출</p>"))
        defer { rig.close() }
        #expect(await rig.waits(for: "격리된 화면, 외부 접속 없음"))
        try await rig.press("artifact.code.toggle")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.state.showsCode })
        #expect(await waitUntil(timeout: .seconds(5)) { rig.views(WKWebView.self).isEmpty })
    }

    @Test func 직원이_고치는_중이면_띠와_멈추기가_보인다() async throws {
        let model = jeju()
        model.working = ArtifactFixtureModel.request("msg_1", "제주", .working, mode: .revise, artifactID: "art_jeju", profile: "mira")
        let rig = Rig(model)
        defer { rig.close() }
        #expect(await rig.waits(for: "미라가 4판을 만들고 있어요. 지금 판은 계속 볼 수 있어요."))
        #expect(rig.isEnabled("artifact.edit.begin") == false)
        try await rig.press("artifact.band.stop")
        #expect(await rig.called("stopRevising"))
    }

    @Test func 지운_것은_되살리기만_된다() async throws {
        let rig = Rig(jeju(trashed: "2026-12-22T00:00:00Z")) { $0.side = .versions }
        defer { rig.close() }
        #expect(await rig.waits(for: "지운 결과물이에요"))
        #expect(rig.node("artifact.edit.begin") == nil)
        #expect(rig.node("artifact.versions.compare.2") != nil && rig.node("artifact.versions.revert.2") == nil)
        try await rig.press("artifact.band.restore")
        #expect(await rig.called("restore art_jeju"))
    }

    // MARK: 비교

    @Test func 판_기록에서_앞_판과_비교하고_끝낸다() async throws {
        let rig = Rig(jeju()) { $0.side = .versions }
        defer { rig.close() }
        #expect(await rig.waits(for: "3판 (최신)"))
        #expect(rig.node("artifact.versions.compare.1") == nil && rig.node("artifact.versions.revert.3") == nil)
        try await rig.press("artifact.versions.compare.2")
        #expect(await rig.called("show 2"))
        #expect(await waitUntil(timeout: .seconds(5)) { rig.state.comparing == 2 })
        #expect(await rig.waits(for: "1판과 비교 중"))
        // 시험 자료는 모든 판의 내용이 같다.
        #expect(await rig.waits(for: "추가 0"))
        #expect(await rig.waits(for: "삭제 0"))
        try await rig.press("artifact.band.endCompare")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.state.comparing == nil })
        try await rig.press("artifact.versions.revert.1")
        #expect(await rig.called("revert 1"))
    }

    @Test func 앞_판을_못_읽으면_다시_시도한다() async throws {
        let model = jeju()
        let old = model.contents.removeValue(forKey: 2)
        let rig = Rig(model) { $0.comparing = 3 }
        defer { rig.close() }
        #expect(await rig.waits(for: "앞 판을 읽지 못했어요"))
        model.contents[2] = old
        try await rig.press("artifact.compare.retry")
        #expect(await rig.waits(for: "추가 0"))
    }

    // MARK: 고치기

    @Test func 충돌하면_쓰던_글을_두고_복사하게_한다() async throws {
        let model = jeju()
        model.saveResult = .conflict(latest: 5)
        let rig = Rig(model)
        defer { rig.close() }
        try await rig.press("artifact.edit.begin")
        #expect(await rig.called("beginEditing"))
        #expect(await rig.waits(for: "4판으로 저장"))
        #expect(rig.isEnabled("artifact.step.next") == false)
        model.editing?.text = "내가 고친 글"
        try await rig.press("artifact.edit.save")
        #expect(await rig.waits(for: "그 사이 5판이 생겼어요. 쓰던 글을 복사해 두고 최신 판에서 다시 고쳐 주세요."))
        #expect(model.editing?.text == "내가 고친 글")
        #expect(rig.isEnabled("artifact.edit.save") == false)
        try await rig.press("artifact.band.copyDraft")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.board.string(forType: .string) == "내가 고친 글" })
        try await rig.press("artifact.edit.cancel")
        #expect(await rig.waits(for: "쓰던 글을 버릴까요?"))
        #expect(rig.node("artifact.edit.save") == nil, "확인하는 동안 뒤쪽은 읽히지 않는다")
        try await rig.press("artifact.leave.keep")
        #expect(await rig.called("resolveLeave false"))
        #expect(model.editing?.text == "내가 고친 글")
        try await rig.press("artifact.edit.cancel")
        try await rig.press("artifact.leave.discard")
        #expect(await rig.called("resolveLeave true"))
        #expect(await waitUntil(timeout: .seconds(5)) { rig.node("artifact.edit.begin") != nil })
    }

    @Test func 실패하면_까닭을_알리고_다시_저장할_수_있다() async throws {
        let model = jeju()
        model.saveResult = .failed("연결이 끊겼어요.")
        let rig = Rig(model)
        defer { rig.close() }
        try await rig.press("artifact.edit.begin")
        try await rig.press("artifact.edit.save")
        #expect(await rig.waits(for: "연결이 끊겼어요. 쓰던 글은 그대로 있어요."))
        model.saveResult = .saved
        try await rig.press("artifact.edit.save")
        #expect(await waitUntil(timeout: .seconds(5)) { model.editing == nil })
        #expect(model.calls.filter { $0 == "saveEdit" }.count == 2)
    }

    @Test func 한도를_넘으면_넘은_수를_보이고_저장하지_않는다() async throws {
        let model = jeju()
        model.beginEditing()
        model.editing?.text = String(repeating: "가", count: 101_234)
        let rig = Rig(model)
        defer { rig.close() }
        #expect(await rig.waits(for: "\(1_234.formatted())자 넘었어요."))
        #expect(rig.isEnabled("artifact.edit.save") == false)
        #expect(model.editing.map { ArtifactLimits.count($0.text) } == 101_234)
    }

    @Test func 두_번_눌러도_한_번만_저장한다() async {
        let model = jeju()
        model.beginEditing()
        model.saveResult = .busy
        let session = ArtifactViewerSession()
        session.save(model: model)
        session.save(model: model)
        #expect(await waitUntil(timeout: .seconds(5)) { !session.isSaving })
        #expect(model.calls.filter { $0 == "saveEdit" }.count == 1)
        #expect(session.saveIssue == .busy)
    }

    // MARK: 오른쪽

    @Test func 탭과_넓게_보기를_오가도_대화_화면이_남는다() async throws {
        let rig = Rig(jeju())
        defer { rig.close() }
        try await rig.press("stub.chat")
        #expect(await rig.waits(for: "대화 1"))
        try await rig.press("artifact.side.info")
        #expect(await rig.waits(for: "HJ041 대화 열기"))
        #expect(rig.node("stub.chat") == nil, "숨은 대화는 읽히지 않는다")
        try await rig.press("artifact.wide.toggle")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.state.wide && rig.node("artifact.info.topic") == nil })
        try await rig.press("artifact.wide.toggle")
        try await rig.press("artifact.side.chat")
        #expect(await rig.waits(for: "대화 1"))
        try await rig.press("artifact.version.current")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.state.side == .versions })
    }

    @Test func 대화가_지워졌으면_그_사실을_보인다() async throws {
        let rig = Rig(jeju(topic: false))
        defer { rig.close() }
        #expect(await rig.waits(for: "이 대화는 지워졌어요"))
        #expect(rig.node("stub.chat") == nil)
        try await rig.press("artifact.side.info")
        #expect(await rig.waits(for: "대화가 지워져서 새로 만들 수 없어요."))
        #expect(rig.node("artifact.info.topic") == nil)
    }

    @Test func 정보에서_대화로_가고_스위치를_바꾼다() async throws {
        let rig = Rig(jeju()) { $0.side = .info }
        defer { rig.close() }
        #expect(await rig.waits(for: "제주 여행"))
        try await rig.press("artifact.info.topic")
        #expect(await rig.called("goToTopic top_HJ041"))
        let switches = rig.views(NSSwitch.self).sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        try #require(switches.count == 2)
        for item in switches { item.performClick(nil) }
        #expect(await rig.called("daily art_jeju true"))
        #expect(await rig.called("pin art_jeju"))
    }

    // MARK: 파일과 그림

    @Test func 파일_화면에는_웹_보기가_없다() async throws {
        let picture = NSImage(size: NSSize(width: 20, height: 10), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        let page = try #require(PDFPage(image: picture))
        let link = PDFAnnotation(bounds: CGRect(x: 0, y: 0, width: 20, height: 10), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com/")
        page.addAnnotation(link)
        let document = PDFDocument()
        document.insert(page, at: 0)
        let pdf = try #require(document.dataRepresentation())
        let png = try #require(picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        // 확인할 링크가 정말 들어 있는 자료인지 먼저 본다.
        #expect(PDFDocument(data: pdf)?.page(at: 0)?.annotations.first?.url != nil)

        let cases: [(ArtifactFixtureModel, @MainActor (Rig) -> Bool)] = [
            (file("a.pdf", mime: "application/pdf", data: pdf), { $0.views(PDFView.self).first?.document?.pageCount == 1 }),
            (file("a.png", mime: "image/png", data: png), { $0.node("artifact.picture") != nil }),
            (file("a.xlsx", mime: "x", preview: .rows([["항목", "값"], ["청소", "3"]])), { $0.shows("Excel, ") }),
            (file("a.docx", mime: "x", preview: .paragraphs(["첫 문단", "둘째 문단"])), { $0.shows("Word, ") }),
            (file("a.docx", mime: "x"), { $0.shows("미리 볼 수 없는 파일이에요") }),
            (file("a.pdf", mime: "application/pdf", data: Data("PDF가 아님".utf8)), { $0.shows("미리 볼 수 없는 파일이에요") }),
        ]
        for (model, isReady) in cases {
            let rig = Rig(model)
            #expect(await waitUntil(timeout: .seconds(5)) { isReady(rig) }, "\(model.shownVersion?.file?.name ?? "")")
            #expect(rig.views(WKWebView.self).isEmpty)
            if let view = rig.views(PDFView.self).first {
                let annotations = view.document?.page(at: 0)?.annotations ?? []
                #expect(annotations.allSatisfy { $0.url == nil && $0.action == nil && $0.isReadOnly }, "바깥 링크가 남았다")
                rig.state.zoom = 150
                #expect(await waitUntil(timeout: .seconds(5)) { abs(view.scaleFactor - 1.5) < 0.001 })
                rig.state.zoom = 50
                #expect(await waitUntil(timeout: .seconds(5)) { abs(view.scaleFactor - 0.5) < 0.001 })
            }
            rig.close()
        }
    }

    @Test func 파일을_못_읽으면_다시_시도한다() async throws {
        let model = file("a.png", mime: "image/png")
        let rig = Rig(model)
        defer { rig.close() }
        #expect(await rig.waits(for: "파일을 읽지 못했어요"))
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { NSColor.blue.setFill(); $0.fill(); return true }
        model.files[1] = (ArtifactFile(name: "a.png", mime: "image/png", size: 1), try #require(image.tiffRepresentation))
        try await rig.press("artifact.file.retry")
        #expect(await waitUntil(timeout: .seconds(5)) { rig.node("artifact.picture") != nil })
    }

    @Test func 그림은_확대되고_웹_보기를_쓰지_않는다() async throws {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 312 100"><rect width="312" height="100"/></svg>"#
        let rig = Rig(.viewing(ArtifactFixtureModel.artifact("art_room", "거실 배치도", .image), content: svg))
        defer { rig.close() }
        // 무대 728 안의 종이 폭은 양쪽 24를 뺀 680, 안쪽 여백 48씩을 빼면 584다.
        #expect(await waitUntil(timeout: .seconds(5)) { abs((rig.node("artifact.picture")?.frame.width ?? 0) - 584) < 1 })
        rig.state.zoom = 50
        #expect(await waitUntil(timeout: .seconds(5)) { abs((rig.node("artifact.picture")?.frame.width ?? 0) - 292) < 1 })
        #expect(rig.views(WKWebView.self).isEmpty)
    }

    // MARK: 여는 중과 좁은 창

    @Test func 여는_중과_못_연_모습() async throws {
        let model = ArtifactFixtureModel()
        model.openingID = "art_jeju"
        let rig = Rig(model)
        defer { rig.close() }
        #expect(await rig.waits(for: "여는 중이에요"))
        model.openingID = nil
        model.openError = "연결이 끊겼어요."
        #expect(await rig.waits(for: "결과물을 열지 못했어요"))
        try await rig.press("artifact.open.retry")
        #expect(await rig.called("open art_jeju"))
        try await rig.press("artifact.open.back")
        #expect(await rig.called("close"))
    }

    @Test(arguments: [(1192.0, true), (1192.0, false), (900.0, true), (620.0, false)])
    func 긴_제목과_좁은_폭에서_단추가_넘치거나_겹치지_않는다(width: Double, dark: Bool) async throws {
        let title = String(repeating: "아주 긴 제목 ", count: 20)
        let model = ArtifactFixtureModel.viewing(ArtifactFixtureModel.artifact("art_jeju", title, .document, version: 12), content: "글")
        model.items = [model.opened!.artifact]
        let rig = Rig(model, width: width, dark: dark)
        defer { rig.close() }
        let header = ["artifact.viewer.back", "artifact.viewer.title", "artifact.version.previous", "artifact.version.current",
                      "artifact.version.next", "artifact.edit.begin", "artifact.export.menu", "artifact.more.menu"]
        let footer = ["artifact.zoom.out", "artifact.zoom.value", "artifact.zoom.in", "artifact.step.previous", "artifact.step.next", "artifact.wide.toggle"]
        #expect(await waitUntil(timeout: .seconds(5)) { rig.node("artifact.wide.toggle") != nil })
        // 접히면 한 칸만 보이므로 무대가 창 전체다.
        let edge = rig.window.frame.minX + (width < 900 ? width : width - 448 - 16)
        for row in [header, footer] {
            var end = rig.window.frame.minX
            for identifier in row {
                let frame = try #require(rig.node(identifier)?.frame, "\(identifier) 없음")
                #expect(frame.width > 0 && frame.minX >= end - 0.5, "\(identifier)이 앞 것과 겹친다")
                end = frame.maxX
            }
            #expect(end <= edge, "무대를 넘었다")
        }
        #expect(try #require(rig.node("artifact.viewer.title")).frame.width >= 60)
        if width < 900 {
            #expect(rig.node("artifact.side.chat") == nil)
            try await rig.press("artifact.wide.toggle")
            #expect(await waitUntil(timeout: .seconds(5)) { rig.node("stub.chat") != nil && rig.node("artifact.viewer.back") == nil })
            try await rig.press("artifact.side.back")
            #expect(await waitUntil(timeout: .seconds(5)) { rig.node("artifact.viewer.back") != nil })
        }
    }
}
