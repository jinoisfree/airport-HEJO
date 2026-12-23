// `SkillInputField.onLiveText`: 조합 중인 글자까지 든 지금 글을 알리고, 그 때문에 조합·커서·되돌리기가 깨지지 않는가.
// 실제 창에서 `setMarkedText`로 한글 조합을 흉내 낸다. 시험 틀은 `SkillInputRig`.
import AppKit
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct SkillInputLiveTextTests {
    private let end = NSRange(location: NSNotFound, length: 0)

    private func liveRig(rerenders: Bool = false) -> SkillInputRig {
        let rig = SkillInputRig(reportsLive: true)
        rig.store.rerendersOnLive = rerenders
        return rig
    }

    // `유튜` 확정 + `브` 조합 중이면 알린 글은 `유튜브`, `text`는 아직 `유튜`. 확정 뒤 같은 글을 다시 알리지 않는다
    @Test(arguments: [false, true])
    func composingSyllableIsReported(rerenders: Bool) {
        let rig = liveRig(rerenders: rerenders)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        view.insertText("유튜", replacementRange: end)
        view.compose(["ㅂ", "브"])
        rig.spin()
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜", "유튜ㅂ", "유튜브"])
        #expect(rig.store.name == "유튜")
        #expect(view.hasMarkedText())
        #expect(view.string == "유튜브")

        view.commitComposition("브")
        rig.spin()
        #expect(!view.hasMarkedText())
        #expect(view.string == "유튜브")
        #expect(rig.store.name == "유튜브")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜", "유튜ㅂ", "유튜브"])
    }

    // 입력기가 글을 다시 넣지 않고 조합만 끝내도 마지막 글자가 `text`에 남는다
    @Test func unmarkKeepsSyllable() {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        view.insertText("유튜", replacementRange: end)
        view.compose(["ㅂ", "브"])
        view.unmarkText()
        rig.spin()
        rig.rerender()
        #expect(view.string == "유튜브")
        #expect(rig.store.name == "유튜브")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜", "유튜ㅂ", "유튜브"])
    }

    // 조합 취소: 달라진 글을 알린다. 고른 글을 덮어 쓰던 조합이면 옛 `text`가 되살아나지 않는다
    @Test func cancelledCompositionIsReported() {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        view.insertText("유튜", replacementRange: end)
        view.compose(["ㅂ", ""])
        rig.spin()
        #expect(!view.hasMarkedText())
        #expect(view.string == "유튜")
        #expect(rig.store.name == "유튜")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜", "유튜ㅂ", "유튜"])

        view.selectAll(nil)
        view.compose(["ㅎ"])
        rig.spin()
        #expect(rig.store.liveTexts(SkillInputID.name).last == "ㅎ")
        view.compose([""])
        rig.spin()
        #expect(view.string == "")
        #expect(rig.store.name == "")
        #expect(rig.store.liveTexts(SkillInputID.name).last == "")
    }

    // 알림을 받을 때마다 부모가 다시 그려도 조합·커서·고른 범위·되돌리기가 남고, 언제나 최신 closure가 불린다
    @Test func rerenderOnEveryReportKeepsEditing() {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        rig.paste("앞뒤")
        view.setSelectedRange(NSRange(location: 1, length: 0))
        for (step, text) in [("ㅎ", "앞ㅎ뒤"), ("하", "앞하뒤"), ("한", "앞한뒤")] {
            view.compose([step])
            rig.spin()
            #expect(view.string == text)
            #expect(view.markedRange() == NSRange(location: 1, length: 1))
            #expect(view.selectedRange() == NSRange(location: 2, length: 0))
            #expect(rig.store.name == "앞뒤")
        }
        #expect(rig.field(SkillInputID.name) === view)
        #expect(rig.store.liveTexts(SkillInputID.name) == ["앞뒤", "앞ㅎ뒤", "앞하뒤", "앞한뒤"])
        #expect(rig.store.lives.map(\.tick) == [0, 1, 2, 3])

        view.commitComposition("한")
        rig.spin()
        #expect(rig.store.name == "앞한뒤")
        view.setSelectedRange(NSRange(location: 0, length: 2))
        rig.rerender()
        #expect(view.selectedRange() == NSRange(location: 0, length: 2))
        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "앞뒤")
        rig.key("z", code: KeyCode.z, .command)
        #expect(view.string == "")
        #expect(rig.store.name == "")
        #expect(rig.store.liveTexts(SkillInputID.name).suffix(2) == ["앞뒤", ""])
    }

    // 조합이 없는 편집: 키 입력, 붙여 넣기, 전체 지우기, 되돌리기·다시 실행, 잘라내기
    @Test(arguments: [SkillInputID.name, SkillInputID.body])
    func plainEditsAreReportedOnce(id: String) {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(id)
        rig.key("a", code: KeyCode.a)
        #expect(rig.store.liveTexts(id) == ["a"])
        rig.paste("[붙임]")
        #expect(rig.store.liveTexts(id) == ["a", "a[붙임]"])
        // 고른 글을 같은 글로 바꾸면 달라진 것이 없으므로 알리지 않는다.
        rig.key("a", code: KeyCode.a, .command)
        rig.paste("a[붙임]")
        #expect(rig.store.liveTexts(id) == ["a", "a[붙임]"])

        rig.key("a", code: KeyCode.a, .command)
        view.deleteBackward(nil)
        rig.spin()
        #expect(rig.store.liveTexts(id) == ["a", "a[붙임]", ""])
        rig.key("z", code: KeyCode.z, .command)
        #expect(rig.store.liveTexts(id) == ["a", "a[붙임]", "", "a[붙임]"])
        rig.key("z", code: KeyCode.z, [.command, .shift])
        #expect(rig.store.liveTexts(id) == ["a", "a[붙임]", "", "a[붙임]", ""])
        rig.key("z", code: KeyCode.z, .command)
        rig.key("a", code: KeyCode.a, .command)
        rig.key("x", code: KeyCode.x, .command)
        #expect(rig.store.liveTexts(id) == ["a", "a[붙임]", "", "a[붙임]", "", "a[붙임]", ""])
        #expect((id == SkillInputID.name ? rig.store.name : rig.store.body) == "")
    }

    // 비밀 칸은 한 번도 부르지 않는다
    @Test func secretIsNeverReported() {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.secret)
        rig.paste("tok_example_live")
        rig.key("a", code: KeyCode.a)
        view.compose(["ㅎ", "하"])
        rig.pressReveal()
        view.commitComposition("하")
        rig.key("z", code: KeyCode.z, .command)
        rig.store.secret = ""
        rig.spin()
        #expect(view.onLiveChange == nil)
        #expect(rig.store.lives.isEmpty)
    }

    // 여러 줄 칸: 조합 중 Enter는 글자를 한 번 남기고 줄을 바꾼다
    @Test func multiLineReportsCompositionAndNewline() {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.body)
        view.compose(["ㅎ", "하", "한"])
        #expect(rig.store.body == "")
        rig.returnKey()
        #expect(view.string == "한\n")
        #expect(rig.store.body == "한\n")
        #expect(rig.store.liveTexts(SkillInputID.body) == ["ㅎ", "하", "한", "한\n"])
        #expect(rig.store.submits.isEmpty)
    }

    // 한 줄 칸: 조합 중 Enter는 확정만 한다. 그 뒤의 Enter가 한 번 제출한다
    @Test func enterWhileComposingOnlyCommits() {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        view.insertText("유튜", replacementRange: end)
        view.compose(["ㅂ", "브"])
        rig.returnKey()
        #expect(rig.store.submits.isEmpty)
        view.commitComposition("브")
        rig.spin()
        #expect(rig.store.name == "유튜브")
        #expect(rig.store.submits.isEmpty)
        rig.returnKey()
        #expect(rig.store.submits == ["name"])
        #expect(view.string == "유튜브")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜", "유튜ㅂ", "유튜브"])
    }

    // 조합 중에 다른 칸으로 가거나 칸이 꺼져도 글자가 남고 같은 글을 다시 알리지 않는다
    @Test func leavingWhileComposingKeepsText() {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        view.compose(["ㄱ", "그", "글"])
        rig.tab()
        #expect(rig.window.firstResponder === rig.field(SkillInputID.body))
        #expect(rig.store.name == "글")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["ㄱ", "그", "글"])

        rig.focus(SkillInputID.name)
        view.setSelectedRange(NSRange(location: 1, length: 0))
        view.compose(["ㅈ"])
        rig.store.enabled = false
        rig.spin()
        #expect(view.string == "글ㅈ")
        #expect(rig.store.name == "글ㅈ")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["ㄱ", "그", "글", "글ㅈ"])
    }

    // 바깥이 `text`를 바꾼 것(Esc로 비우기 등)은 알리지 않는다. 비운 뒤 같은 글을 다시 쓰면 알린다
    @Test func outsideChangeIsNotReported() {
        let rig = liveRig()
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        rig.paste("유튜브")
        rig.escape()
        #expect(rig.store.cancels == ["name"])
        rig.store.name = ""
        rig.spin()
        #expect(view.string == "")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜브"])
        rig.paste("유튜브")
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜브", "유튜브"])
        // 바깥이 넣은 글을 지우면 알린다.
        rig.store.name = "바깥"
        rig.spin()
        view.selectAll(nil)
        view.deleteBackward(nil)
        #expect(rig.store.liveTexts(SkillInputID.name) == ["유튜브", "유튜브", ""])
    }

    // 바깥 `text`가 한 박자 늦게 따라와도 조합이 깨지지 않고 한 번씩만 알린다
    @Test func laggingTextKeepsComposition() async {
        let rig = liveRig(rerenders: true)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.lagged)
        view.insertText("유튜", replacementRange: end)
        view.compose(["ㅂ", "브"])
        await rig.settle()
        #expect(view.hasMarkedText())
        #expect(view.string == "유튜브")
        #expect(rig.store.lagged == "유튜")
        view.commitComposition("브")
        await rig.settle()
        #expect(view.string == "유튜브")
        #expect(rig.store.lagged == "유튜브")
        #expect(rig.store.liveTexts(SkillInputID.lagged) == ["유튜", "유튜ㅂ", "유튜브"])
    }

    // `onLiveText`가 없으면 `text`는 전과 같이 조합이 끝난 글만 받고, 더 부르는 것이 없다
    @Test func withoutLiveTextNothingChanges() {
        let rig = SkillInputRig(reportsLive: false)
        defer { rig.tearDown() }
        let view = rig.focus(SkillInputID.name)
        #expect(view.onLiveChange == nil)
        view.insertText("유튜", replacementRange: end)
        view.compose(["ㅂ", "브"])
        rig.rerender()
        #expect(view.hasMarkedText())
        #expect(view.string == "유튜브")
        #expect(rig.store.name == "유튜")
        view.commitComposition("브")
        rig.spin()
        #expect(rig.store.name == "유튜브")
        #expect(rig.store.lives.isEmpty)
    }
}
