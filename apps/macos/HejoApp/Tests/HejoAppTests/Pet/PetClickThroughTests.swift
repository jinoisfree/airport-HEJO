// 펫 주변 클릭 통과 시험(REQ-PCT-01, AC-01~03). 펫 패널은 숨은 말풍선 자리까지 감싼 투명 사각형이라, 투명한 곳의 클릭은 아래 창으로 지나가야 한다.
// 진짜 `PetController`의 펫 패널을 띄우고 macOS 창 서버가 고르는 클릭 대상 창(`NSWindow.windowNumber(at:belowWindowWithWindowNumber:)`)으로 판정한다.
// 패널의 `ignoresMouseEvents`는 한 번이라도 대입하면(`false` 포함) 투명 부분의 자동 통과가 꺼진다. 이 시험도 대입하지 않는다.
// 터미널은 창을 띄우지 않는 가짜이고 설정은 임시 `UserDefaults`다. 화면이 없거나 잠겨 있을 때만 창 서버를 쓰는 시험을 건너뛴다.
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

// MARK: 모의 부품

/// 실제 창을 띄우지 않는 터미널(펫 자리를 덮지 않는다).
@MainActor private final class ClickHost: PetTerminalHost {
    var isVisible = false
    var frame = CGRect(x: 100, y: 100, width: 1280, height: 800)
    var onCloseRequested: (() -> Void)?
    func show(makeKey: Bool) { isVisible = true }
    func hide() { isVisible = false }
}

@MainActor private final class ClickSource: PetStateSource { var petSnapshot = PetSnapshot() }

@MainActor private final class ClickActions: PetActions {
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool { false }
    func answer(pendingID: String, qid: String, choice: String) async -> Bool { false }
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool { false }
}

/// 화면 가운데(시스템 확인창이 있으면 그 옆)에 띄운 진짜 펫 패널. 관제실 칸은 늘 보이는 것으로 둔다(터미널을 열면 펫이 숨는다).
@MainActor private final class ClickRig {
    let controller: PetController
    private let removeDefaults: () -> Void

    init(reducedMotion: Bool, bubbleAlwaysShown: Bool = false) throws {
        _ = NSApplication.shared
        let (defaults, _, cleanup) = TestDefaults.make("pet-click-through")
        removeDefaults = cleanup
        let settings = PetSettings(defaults: defaults)
        settings.bubbleAlwaysShown = bubbleAlwaysShown
        controller = try PetController(host: ClickHost(), source: ClickSource(), actions: ClickActions(), settings: settings,
                                       atlas: sharedPetAtlas, threeTap: ThreeTapController(settings: settings, live: false))
        controller.reducedMotion = { reducedMotion }
        controller.controlRoomVisible = { true }
        // 60Hz 갱신이 실제 마우스 자리로 말풍선을 띄우지 않게 한다.
        controller.pet.animationsAllowed = false
        controller.pet.pointerLocation = { CGPoint(x: -100_000, y: -100_000) }
        let visible = NSScreen.main?.visibleFrame ?? PetDisplay.nearest(to: .zero, in: []).visible
        let size = PetLayout(scale: controller.pet.petScale).spriteSize
        func place(_ ratio: CGFloat) {
            controller.placePet(at: CGPoint(x: (visible.minX + visible.width * ratio - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded()))
        }
        // 권한 확인창이 가운데에 떠 있으면 옆자리를 쓴다. 비킬 자리가 없으면 가운데에 두고 판정이 실패로 알린다.
        let prompts = Self.systemPromptFrames()
        let clear = [0.5, 0.2, 0.8].first { ratio in
            place(ratio)
            return !prompts.contains { $0.intersects(controller.panel.frame) }
        }
        if clear == nil { place(0.5) }
    }

    /// 화면에 떠 있는 macOS 확인창(권한 요청 등)의 자리. 이 창은 높이가 더 낮아도 클릭을 먼저 받아서 `raise()`로 이길 수 없다.
    private static func systemPromptFrames() -> [CGRect] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return windows.filter { $0[kCGWindowOwnerName as String] as? String == "UserNotificationCenter" }.compactMap { window in
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        }
    }

    func cleanUp() { controller.tearDown(); removeDefaults() }

    var pet: PetView { controller.pet }
    var panel: PetPanel { controller.panel }

    // MARK: 점 고르기(지역 좌표)

    /// 불투명한 펫 몸통 점.
    func bodyPoint() throws -> CGPoint {
        let body = PetLayout.visibleSprite(in: pet.spriteRect)
        let offsets: [(x: CGFloat, y: CGFloat)] = [(0, 0), (0, 20), (0, -20), (-20, 0), (20, 0)]
        let point = offsets.map { CGPoint(x: body.midX + $0.x, y: body.midY + $0.y) }.first { pet.spriteContains($0) }
        return try #require(point, "펫 몸통에서 불투명한 점을 찾지 못했다")
    }

    /// 말풍선 자리 안의 점(가운데와 네 귀퉁이 쪽).
    var bubblePoints: [CGPoint] {
        let bubble = pet.placement?.bubbleRect ?? .zero
        let ratios: [(x: CGFloat, y: CGFloat)] = [(0.5, 0.5), (0.2, 0.3), (0.8, 0.3), (0.2, 0.7), (0.8, 0.7)]
        return ratios.map { CGPoint(x: bubble.minX + bubble.width * $0.x, y: bubble.minY + bubble.height * $0.y) }
    }

    func onScreen(_ point: CGPoint) -> CGPoint { panel.convertPoint(toScreen: point) }

    // MARK: 창 서버 판정

    /// 이 화면 점을 누르면 클릭을 받을 창이 펫 패널인가.
    func hitsPanel(_ screenPoint: CGPoint) -> Bool {
        NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == panel.windowNumber
    }

    /// 다른 창이 펫을 덮어 결과가 달라지지 않게 패널을 맨 위로 올린다(시스템 확인창은 `init`에서 비켜 둔다). 배치·여닫기가 높이를 다시 정하므로 판정 직전마다 부른다.
    func raise() { if panel.level != .screenSaver { panel.level = .screenSaver } }

    /// 조건을 기다린다. 기다리는 동안 메인 스레드를 양보해 함께 도는 시험을 막지 않는다. 한도를 넘으면 `false`.
    @discardableResult
    func spin(until condition: () -> Bool = { false }, timeout: TimeInterval) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// 여닫기와 페이드가 끝나 패널이 목표 불투명도가 될 때까지 기다린다.
    func settle(alpha: CGFloat) async throws -> Bool {
        try await spin(until: { !controller.flow.isAnimating && abs(controller.panel.alphaValue - alpha) < 0.001 }, timeout: 3)
    }

    /// 펫이 보이는 장면: 몸통은 펫 패널이 받고 숨은 말풍선 자리는 지나간다.
    func expectOnlyBodyTakesClicks(_ scene: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(pet.foldedBubble.isHidden, "\(scene): 말풍선이 숨어 있어야 한다", sourceLocation: sourceLocation)
        let body = onScreen(try bodyPoint())
        let empty = bubblePoints.filter { pet.hitTest($0) == nil }.map { onScreen($0) }
        try #require(!empty.isEmpty, "\(scene): 말풍선 자리에서 투명한 점을 찾지 못했다", sourceLocation: sourceLocation)
        let inside = empty.allSatisfy { panel.frame.contains($0) }
        #expect(inside, "\(scene): 투명한 점은 패널 안이어야 한다", sourceLocation: sourceLocation)
        raise()
        // 몸통이 먼저 잡혀야 '지나간다'는 판정에 뜻이 있다(덮은 창이나 아직 반영되지 않은 불투명도 때문에 지나간 것이 아니다).
        let bodyCaught = try await spin(until: { hitsPanel(body) }, timeout: 3)
        try #require(bodyCaught, "\(scene): 펫 몸통의 클릭 대상이 펫 패널이 아니다", sourceLocation: sourceLocation)
        // 투명 부분 처리가 늦게 바뀌는 것까지 보려고 창 서버 반영 시간(실측 약 0.4초)을 넘겨 기다린 뒤 판정한다.
        try await spin(timeout: 0.5)
        let passes = try await spin(until: { hitsPanel(body) && !empty.contains(where: { hitsPanel($0) }) }, timeout: 1.5)
        let caught = hitsPanel(body), blocking = empty.filter { hitsPanel($0) }.count
        #expect(passes, "\(scene): 몸통 잡힘 \(caught), 클릭을 막는 투명 점 \(blocking)/\(empty.count)", sourceLocation: sourceLocation)
    }
}

/// 창 서버에 클릭 대상을 물을 수 있는가. 화면이 없거나 잠겨 있을 때만 거짓이다(만들기 실패는 건너뛰지 않고 오류로 드러난다).
@MainActor private func windowServerReady() throws -> Bool {
    guard NSScreen.main != nil else { return false }
    let rig = try ClickRig(reducedMotion: true)
    defer { rig.cleanUp() }
    return rig.controller.screenAwake()
}

// MARK: 시험

@Suite(.serialized, .oneWindow) @MainActor struct PetClickThroughTests {
    // 규칙(AC-01): 처음 띄웠을 때도, 터미널을 여러 번 여닫은 뒤에도 펫 몸통만 클릭을 받고 숨은 말풍선 자리는 아래 창으로 지나간다.
    // 바로 바뀌는 경우(동작 줄이기)와 0.25초 페이드가 있는 경우를 모두 본다.
    @Test(.enabled("화면이 없거나 잠겨 있다") { try await windowServerReady() }, arguments: [true, false])
    func hiddenBubbleAreaPassesClicksAfterReopening(reducedMotion: Bool) async throws {
        let rig = try ClickRig(reducedMotion: reducedMotion)
        defer { rig.cleanUp() }
        rig.controller.show()
        try await rig.expectOnlyBodyTakesClicks("처음 띄운 상태")

        for round in 1...3 {
            rig.controller.openTerminal()
            #expect(try await rig.settle(alpha: 0), "\(round)번째 열기: 펫이 숨지 않았다")
            rig.controller.closeTerminal()
            #expect(try await rig.settle(alpha: 1), "\(round)번째 닫기: 펫이 다시 보이지 않았다")
            if round != 2 { try await rig.expectOnlyBodyTakesClicks("\(round)번 여닫은 뒤") }
        }
    }

    // 규칙(AC-02): 펫이 숨은 동안 패널은 떠 있지만 펫 몸통 자리도 클릭을 막지 않는다. 닫으면 몸통이 다시 받는다.
    @Test(.enabled("화면이 없거나 잠겨 있다") { try await windowServerReady() })
    func concealedPetPassesClicksWhilePanelStaysVisible() async throws {
        let rig = try ClickRig(reducedMotion: true)
        defer { rig.cleanUp() }
        rig.controller.show()
        rig.raise()
        let body = rig.onScreen(try rig.bodyPoint())
        try #require(try await rig.spin(until: { rig.hitsPanel(body) }, timeout: 3), "숨기기 전 펫 몸통의 클릭 대상이 펫 패널이 아니다")

        rig.controller.openTerminal()
        rig.raise()
        #expect(rig.panel.alphaValue == 0 && rig.panel.isVisible)
        #expect(rig.panel.frame.contains(body))                                // 자리를 비켜서 지나가는 것이 아니다
        #expect(try await rig.spin(until: { !rig.hitsPanel(body) }, timeout: 3), "숨은 펫이 클릭을 막는다")
        try await rig.spin(timeout: 0.5)
        #expect(!rig.hitsPanel(body), "숨은 펫이 다시 클릭을 막는다")
        #expect(rig.panel.alphaValue == 0 && rig.panel.isVisible)

        rig.controller.closeTerminal()
        rig.raise()
        #expect(try await rig.spin(until: { rig.hitsPanel(body) }, timeout: 3), "다시 나타난 펫 몸통이 클릭을 받지 않는다")
    }

    // 규칙(AC-03): 페이드가 시작되자마자 펫과 보이던 말풍선 모두 누름을 받지 않고, 닫으면 바로 다시 받는다.
    // `hitTest`가 왼쪽·오른쪽 누름의 대상을 함께 정한다. 창 서버를 쓰지 않으므로 건너뛰지 않는다.
    @Test func fadingPetIgnoresPressesUntilClosed() throws {
        let rig = try ClickRig(reducedMotion: false, bubbleAlwaysShown: true)
        defer { rig.cleanUp() }
        rig.controller.show()
        let body = try rig.bodyPoint(), bubble = rig.bubblePoints[0]
        func takesPresses() -> Bool {
            rig.pet.hitTest(body) === rig.pet && rig.pet.hitTest(bubble)?.isDescendant(of: rig.pet.foldedBubble) == true
        }
        #expect(!rig.pet.concealed && takesPresses())

        rig.controller.openTerminal()
        #expect(rig.controller.flow.isAnimating && rig.panel.isVisible)         // 아직 여닫는 중이다
        #expect(rig.pet.concealed)
        #expect(rig.pet.spriteContains(body) && !rig.pet.foldedBubble.isHidden) // 그림은 그대로인데 누름만 막는다
        #expect(rig.pet.hitTest(body) == nil)
        #expect(rig.pet.hitTest(bubble) == nil)

        rig.controller.closeTerminal()
        #expect(!rig.pet.concealed && takesPresses())
    }
}
