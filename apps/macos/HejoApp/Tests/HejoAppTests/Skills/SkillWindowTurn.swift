// 실제 창을 띄우는 스킬 시험은 한 번에 하나만 돈다.
// 키 창과 메인 실행 루프는 프로세스에 하나뿐이라, 창 시험 둘이 겹치면 단축키가 다른 창으로 가거나 누름이 늦게 닿는다.
import AppKit
import Testing

@testable import HejoApp

/// 먼저 온 시험부터 차례를 준다.
private actor SkillWindowLine {
    static let shared = SkillWindowLine()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}

struct SkillWindowTurn: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        // 시험 한 번(인자마다 한 번)씩만 차례를 잡는다. 묶음 전체에는 걸지 않는다.
        guard testCase != nil else { return try await function() }
        await SkillWindowLine.shared.enter()
        do {
            try await function()
            await SkillWindowLine.shared.leave()
        } catch {
            await SkillWindowLine.shared.leave()
            throw error
        }
    }
}

extension Trait where Self == SkillWindowTurn {
    /// 창을 띄우는 스킬 시험 묶음에 붙인다.
    static var skillWindow: Self { Self() }
}

@MainActor
enum SkillClick {
    /// 누름과 뗌을 끊지 않고 보낸다. 둘 사이에 다른 시험이 메인 실행 루프를 오래 붙들면 버튼이 누름을 버린다.
    static func click(_ window: NSWindow, _ node: AXNode) async {
        let frame = node.frame
        let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            window.sendEvent(event)
        }
        try? await Task.sleep(for: .milliseconds(30))
    }
}
