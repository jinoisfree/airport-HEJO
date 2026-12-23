// 채팅 행의 실제 조작 보존(작업 449b53df 인계서 5.2절 T-5).
// 행을 가볍게 그리도록 바꾸어도 화면에 뜬 평가 단추의 식별자·라벨·도움말·누르기·취소와,
// 본문 블록(목록·인용·안내 상자·표 칸) 안 글의 링크·칩(누를 수 있는 링크 요소와 그 주소), 글자 선택이 그대로인지 실제 창에서 본다.
// 이 프로세스의 접근성 트리를 읽어 요소와 화면 좌표를 찾고(게으른 목록 안 행은 `NSAccessibility` 프로토콜로는 보이지 않아
// 기존 시험처럼 AX 읽기 API를 쓴다), 단추 누르기는 합성 마우스 이벤트로 한다.
// `AXUIElementPerformAction`으로 자기 프로세스를 누르면 실행기가 멈추므로 쓰지 않는다.
// 요소를 찾지 못하면 건너뛰지 않고 실패한다.
import AppKit
import ApplicationServices
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 이 프로세스 접근성 트리의 한 요소(읽기 전용. 누르기는 합성 마우스 이벤트로 한다).
@MainActor
struct AXNode {
    let element: AXUIElement

    private func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    var identifier: String? { attribute(kAXIdentifierAttribute as String) as? String }
    var label: String? { attribute(kAXDescriptionAttribute as String) as? String }
    var help: String? { attribute(kAXHelpAttribute as String) as? String }
    var value: String? { attribute(kAXValueAttribute as String) as? String }
    var title: String? { attribute(kAXTitleAttribute as String) as? String }
    var role: String? { attribute(kAXRoleAttribute as String) as? String }
    var selectedText: String? { attribute(kAXSelectedTextAttribute as String) as? String }
    var isSelected: Bool { (attribute(kAXSelectedAttribute as String) as? Bool) ?? false }
    var children: [AXNode] { ((attribute(kAXChildrenAttribute as String) as? [AXUIElement]) ?? []).map(AXNode.init) }

    /// 화면 좌표의 틀(AppKit 좌표: 원점이 주 화면 왼쪽 아래).
    var frame: CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = attribute(kAXPositionAttribute as String), let extent = attribute(kAXSizeAttribute as String),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size)
        else { return .zero }
        let top = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: origin.x, y: top - origin.y - size.height, width: size.width, height: size.height)
    }

    /// 이 요소와 그 아래 모든 요소.
    func all(depth: Int = 0) -> [AXNode] {
        guard depth < 80 else { return [self] }
        return [self] + children.flatMap { $0.all(depth: depth + 1) }
    }

    /// 글자 값·라벨·제목 중 있는 것.
    var text: String? { value ?? label ?? title }
}

@MainActor
enum RowInteraction {
    static func show<V: View>(_ view: V, size: CGSize) -> NSWindow {
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: size.width, height: size.height), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    static func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
    }

    /// 이 창의 접근성 요소 전부(병렬 시험이 연 다른 창은 제목으로 걸러 낸다).
    static func nodes(_ window: NSWindow) -> [AXNode] {
        AXNode(element: AXUIElementCreateApplication(getpid())).children
            .filter { $0.title == window.title }
            .flatMap { $0.all() }
    }

    static func find(_ window: NSWindow, identifier: String) -> [AXNode] {
        nodes(window).filter { $0.identifier == identifier }
    }

    /// 화면 좌표 한 점을 실제 마우스처럼 누른다(누름·뗌을 창에 차례로 보낸다).
    static func click(_ window: NSWindow, screenPoint: CGPoint) async {
        let point = window.convertPoint(fromScreen: screenPoint)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    static func click(_ window: NSWindow, _ node: AXNode) async {
        let frame = node.frame
        await click(window, screenPoint: CGPoint(x: frame.midX, y: frame.midY))
    }
}

@MainActor
@Suite("채팅 행 실제 조작 보존", .serialized, .oneWindow)
struct ChatRowInteractionTests {
    private static let ratingPath = "/messages/msg_a1/rating"

    // MARK: 평가 단추

    @Test("화면에 뜬 평가 단추 셋이 식별자·라벨·도움말을 갖고 누르면 저장, 다시 누르면 취소한다")
    func ratingButtonsOnScreen() async throws {
        let h = await TerminalHarness.make { server in
            server.plugin("PUT", Self.ratingPath) { .ok($0.bodyText) }
        }
        defer { h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.messages.items.last?.id == "msg_a1" })
        let window = RowInteraction.show(TerminalRootView(model: model).memoryPhotos(), size: CGSize(width: 1280, height: 768))
        defer { RowInteraction.close(window) }

        let expected = [("good", "좋았다"), ("neutral", "보통이다"), ("bad", "별로다")]
        try #require(await waitUntil(timeout: .seconds(10)) {
            expected.allSatisfy { RowInteraction.find(window, identifier: "message.rating.\($0.0)").count == 1 }
        }, "평가 단추 셋이 접근성 트리에 하나씩 있어야 한다")
        #expect(RowInteraction.find(window, identifier: "message.copy").count == 1, "머리줄의 복사 단추")
        for (id, title) in expected {
            let node = try #require(RowInteraction.find(window, identifier: "message.rating.\(id)").first)
            #expect(node.label == "답 평가 \(title)")
            #expect(node.help == title)
            #expect(!node.isSelected)
            #expect(node.frame.width >= 22 && node.frame.height >= 22)
        }

        // 누르기: 저장 요청 1번, 선택 상태.
        let good = try #require(RowInteraction.find(window, identifier: "message.rating.good").first)
        await RowInteraction.click(window, good)
        #expect(await waitUntil(timeout: .seconds(10)) { model.messages.items.last?.rating == .good })
        #expect(h.server.sent("PUT", Self.ratingPath).map { $0.json["rating"] } == [.string("good")])
        #expect(await waitUntil(timeout: .seconds(10)) {
            RowInteraction.find(window, identifier: "message.rating.good").first?.help == "좋았다 평가 취소"
        })
        #expect(RowInteraction.find(window, identifier: "message.rating.good").first?.isSelected == true)
        #expect(RowInteraction.find(window, identifier: "message.rating.bad").first?.isSelected == false)

        // 다시 누르기: 취소 요청 1번, 선택 해제.
        let selected = try #require(RowInteraction.find(window, identifier: "message.rating.good").first)
        await RowInteraction.click(window, selected)
        #expect(await waitUntil(timeout: .seconds(10)) { model.messages.items.last?.rating == nil })
        #expect(h.server.sent("PUT", Self.ratingPath).map { $0.json["rating"] } == [.string("good"), .null])
        #expect(await waitUntil(timeout: .seconds(10)) {
            RowInteraction.find(window, identifier: "message.rating.good").first?.help == "좋았다"
        })
        #expect(RowInteraction.find(window, identifier: "message.rating.good").first?.isSelected == false)
    }

    // MARK: 본문 블록 안 글

    /// 본문 블록 자리 넷. `wrap`은 글 한 줄을 그 자리의 글로 넣은 마크다운을 만든다.
    private static let places: [(name: String, wrap: (String) -> String)] = [
        ("목록 항목", { "- \($0)" }),
        ("인용 줄", { "> \($0)" }),
        ("안내 상자 줄", { "> [!참고]\n> \($0)" }),
        ("표 칸", { "| 머리 |\n| --- |\n| \($0) |" }),
    ]

    private static let line = "앞글 [링크글](https://example.com/x) @mira HJ001 선택낱말"

    private static func showBody(_ source: String) -> NSWindow {
        let view = FormattedMessageText(
            source: source, style: MessageTextStyle(scheme: .dark, openURL: { _ in }), onMention: { _ in }, onFlight: { _ in })
            .padding(20)
            .frame(width: 480, height: 300, alignment: .topLeading)
            .environment(\.palette, TerminalPalette.make(isDark: true))
        return RowInteraction.show(view, size: CGSize(width: 480, height: 300))
    }

    /// 화면의 링크 요소(`AXLink`). 라벨은 보이는 글, 식별자는 눌렀을 때 열리는 주소다.
    private static func links(_ window: NSWindow) -> [AXNode] {
        RowInteraction.nodes(window).filter { $0.role == "AXLink" }
    }

    // 시험 실행기의 창은 키 창이 되지 못해 글 안 링크에 합성 클릭이 전달되지 않는다(전달을 강제하면 실행기가 결과 없이 끝난다).
    // 그래서 누를 수 있는 링크 요소가 화면에 있고 그 주소가 맞는지를 본다. 주소에서 열기·직원·편명으로 가는 길은
    // `MarkdownChipTests`(라우터)와 아래 원문 검사가 본다.
    @Test("목록·인용·안내 상자·표 칸 안의 링크와 칩이 누를 수 있는 링크 요소로 하나씩 있고 주소가 맞다")
    func linksAndChipsInBlocksAreLinkElements() async throws {
        let expected: [(label: String, url: String)] = [
            ("링크글", "https://example.com/x"),
            ("@mira", MarkdownLinkRouter.url(for: .mention("mira")).absoluteString),
            ("HJ001", MarkdownLinkRouter.url(for: .flight("HJ001")).absoluteString),
        ]
        #expect(expected.map(\.url) == ["https://example.com/x", "hejo-chip://mention?v=mira", "hejo-chip://flight?v=HJ001"])
        for place in Self.places {
            let window = Self.showBody(place.wrap(Self.line))
            defer { RowInteraction.close(window) }
            try #require(await waitUntil(timeout: .seconds(10)) { Self.links(window).count >= expected.count },
                         "\(place.name): 링크 요소가 접근성 트리에 없다")
            let found = Self.links(window)
            #expect(found.count == expected.count, "\(place.name): 링크 요소 \(found.count)개")
            for item in expected {
                let matches = found.filter { $0.label == item.label }
                #expect(matches.count == 1, "\(place.name): '\(item.label)' 링크 요소 \(matches.count)개")
                #expect(matches.first?.identifier == item.url, "\(place.name): '\(item.label)'의 주소")
                let frame = matches.first?.frame ?? .zero
                #expect(frame.width > 0 && frame.height > 0 && window.frame.contains(frame), "\(place.name): '\(item.label)'의 자리 \(frame)")
            }
        }
    }

    @Test("링크 주소는 본문 보기의 주소 열기 환경값에서 라우터로 넘어간다")
    func linkPressesAreRoutedThroughTheRouter() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/HejoApp/Terminal/Markdown/FormattedMessageText.swift"), encoding: .utf8)
        #expect(source.contains("MarkdownLinkRouter(onMention: onMention, onFlight: onFlight, open: style.openURL)"))
        #expect(source.contains(".environment(\\.openURL, OpenURLAction"))
        #expect(source.contains("router.handle(url)"))
        // 라우터: 웹 주소는 열고, 칩 주소는 직원·편명으로 넘긴다.
        var opened: [String] = [], mentions: [String] = [], flights: [String] = []
        let router = MarkdownLinkRouter(onMention: { mentions.append($0) }, onFlight: { flights.append($0) }, open: { opened.append($0.absoluteString) })
        #expect(router.handle(try #require(URL(string: "https://example.com/x"))))
        #expect(router.handle(MarkdownLinkRouter.url(for: .mention("mira"))))
        #expect(router.handle(MarkdownLinkRouter.url(for: .flight("HJ001"))))
        #expect(opened == ["https://example.com/x"] && mentions == ["mira"] && flights == ["HJ001"])
    }

    @Test("목록·인용·안내 상자·표 칸 안의 글은 선택할 수 있고 선택한 낱말이 그대로 읽힌다")
    func wordsInBlocksSelect() async throws {
        for place in Self.places {
            let window = Self.showBody(place.wrap(Self.line))
            defer { RowInteraction.close(window) }
            func target() -> AXNode? {
                RowInteraction.nodes(window).first { node in
                    guard node.role == "AXStaticText", (node.value ?? "").contains("선택낱말") else { return false }
                    var settable: DarwinBoolean = false
                    AXUIElementIsAttributeSettable(node.element, kAXSelectedTextRangeAttribute as CFString, &settable)
                    return settable.boolValue
                }
            }
            try #require(await waitUntil(timeout: .seconds(10)) { target() != nil }, "\(place.name): 선택할 수 있는 글이 접근성 트리에 없다")
            let node = try #require(target())
            let value = try #require(node.value)
            let word = try #require(value.range(of: "선택낱말"))
            var range = CFRange(location: value.distance(from: value.startIndex, to: word.lowerBound), length: 4)
            let selection = try #require(AXValueCreate(.cfRange, &range))
            #expect(AXUIElementSetAttributeValue(node.element, kAXSelectedTextRangeAttribute as CFString, selection) == .success, "\(place.name)")
            #expect(await waitUntil(timeout: .seconds(5)) { node.selectedText == "선택낱말" },
                    "\(place.name): 선택된 글 '\(node.selectedText ?? "없음")'")
        }
    }
}
