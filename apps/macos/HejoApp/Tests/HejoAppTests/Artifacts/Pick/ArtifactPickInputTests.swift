import AppKit
import Observation
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Observable
private final class InputRecord {
    var text = ""
    var submits = 0
    var cancels = 0
}

private struct InputHost: View {
    let record: InputRecord
    let multiline: Bool

    var body: some View {
        ArtifactPickInput(
            text: record.text, placeholder: "안내", label: "시험 칸", identifier: "input", multiline: multiline, focusOnAppear: true,
            onChange: { record.text = $0 }, onSubmit: { record.submits += 1 }, onCancel: { record.cancels += 1 })
            .frame(width: 300, height: multiline ? 80 : nil).padding(20)
    }
}

/// 창들과 검색칸이 함께 쓰는 입력칸을 실제 창에서 확인한다.
@Suite("아티팩트 입력칸", .serialized, .oneWindow)
@MainActor
struct ArtifactPickInputTests {
    private func show(multiline: Bool = false, text: String = "") async throws -> (ArtifactPickRig, InputRecord, ArtifactPickTextView) {
        let record = InputRecord()
        record.text = text
        let rig = ArtifactPickRig(InputHost(record: record, multiline: multiline), size: CGSize(width: 400, height: 160))
        #expect(await rig.until { rig.focused == "input" })
        return (rig, record, try #require(rig.field("input")))
    }

    @Test(arguments: [false, true])
    func 편집_단축키가_모두_된다(multiline: Bool) async throws {
        let (rig, record, field) = try await show(multiline: multiline)
        defer { rig.close() }
        rig.board.setString("붙인 글", forType: .string)
        rig.key("v", code: KeyCode.v, .command)
        #expect(record.text == "붙인 글")
        rig.key("a", code: KeyCode.a, .command)
        #expect(field.selectedRange() == NSRange(location: 0, length: 4))
        rig.board.clearContents()
        rig.key("c", code: KeyCode.c, .command)
        #expect(rig.board.string(forType: .string) == "붙인 글")
        rig.board.clearContents()
        rig.key("x", code: KeyCode.x, .command)
        #expect(rig.board.string(forType: .string) == "붙인 글")
        #expect(record.text == "")
        rig.key("z", code: KeyCode.z, .command)
        #expect(record.text == "붙인 글")
        rig.key("z", code: KeyCode.z, [.command, .shift])
        #expect(record.text == "")
    }

    @Test func 오른쪽_클릭_메뉴로_자르고_복사하고_붙인다() async throws {
        let (rig, record, field) = try await show(text: "메뉴 글")
        defer { rig.close() }
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: field.convert(NSPoint(x: 5, y: 8), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: rig.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let actions = try #require(field.menu(for: event)).items.compactMap(\.action)
        #expect(actions.contains(#selector(NSText.cut(_:))))
        #expect(actions.contains(#selector(NSText.copy(_:))))
        #expect(actions.contains(#selector(NSText.paste(_:))))
        field.selectAll(nil)
        expectGeneralPasteboardUnchanged { _ = NSApp.sendAction(#selector(NSText.cut(_:)), to: field, from: nil) }
        #expect(record.text == "")
        #expect(rig.board.string(forType: .string) == "메뉴 글")
    }

    @Test func 자동_고침이_모두_꺼져_있다() async throws {
        let (rig, _, field) = try await show()
        defer { rig.close() }
        #expect(!field.isAutomaticQuoteSubstitutionEnabled)
        #expect(!field.isAutomaticDashSubstitutionEnabled)
        #expect(!field.isAutomaticTextReplacementEnabled)
        #expect(!field.isAutomaticSpellingCorrectionEnabled)
        #expect(!field.isAutomaticTextCompletionEnabled)
        #expect(!field.isContinuousSpellCheckingEnabled)
        #expect(field.inlinePredictionType == .no)
        #expect(field.accessibilityLabel() == "시험 칸")
    }

    @Test func 한_줄_칸은_Enter_한_번에_한_번_제출하고_조합_중에는_하지_않는다() async throws {
        let (rig, record, field) = try await show()
        defer { rig.close() }
        rig.enter()
        rig.enter(repeated: true)
        #expect(record.submits == 1)
        field.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        rig.enter()
        #expect(record.submits == 1)
        #expect(record.text == "한")
        #expect(!field.string.contains("\n"))
        field.unmarkText()
        rig.enter()
        #expect(record.submits == 2)
    }

    @Test func 한_줄_칸에_붙인_줄바꿈은_빈칸이_된다() async throws {
        let (rig, record, _) = try await show()
        defer { rig.close() }
        rig.board.setString("첫 줄\r\n둘째 줄\n", forType: .string)
        rig.key("v", code: KeyCode.v, .command)
        #expect(record.text == "첫 줄 둘째 줄")
    }

    @Test func 여러_줄_칸은_Enter가_줄바꿈이다() async throws {
        let (rig, record, _) = try await show(multiline: true, text: "가")
        defer { rig.close() }
        rig.enter()
        #expect(record.text == "가\n")
        #expect(record.submits == 0)
    }

    @Test func Esc는_취소를_알리고_커서를_놓는다() async throws {
        let (rig, record, field) = try await show(text: "글")
        defer { rig.close() }
        rig.escape()
        #expect(record.cancels == 1)
        #expect(rig.window.firstResponder !== field)
    }

    @Test func 바깥에서_바꾼_글이_조합_중에도_들어온다() async throws {
        let (rig, record, field) = try await show()
        defer { rig.close() }
        field.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        rig.spin()
        record.text = ""
        #expect(await rig.until { field.string.isEmpty })
        #expect(record.text == "")
        #expect(!field.hasMarkedText())
    }
}
