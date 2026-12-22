// 문단 나누기와 편집 모델(화면 없이). 기대값은 손으로 적었다.
import Foundation
import Testing

@testable import HejoApp

@Suite struct ArtifactSegmentsTests {
    /// 한글 자모 조합처럼 "같아 보이는" 글까지 구별하려고 바이트로 견준다.
    private func expectRoundTrip(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(Array(ArtifactSegments(text).text.utf8) == Array(text.utf8), sourceLocation: sourceLocation)
    }

    @Test(arguments: [
        ("", []),
        ("\n\n", []),
        (" \t\n", []),
        ("한 줄", ["한 줄"]),
        ("# 제목\n\n본문 첫 줄\n둘째 줄\n", ["# 제목", "본문 첫 줄\n둘째 줄"]),
        ("\n\n앞이 빈 글\n \n\n\n다음\n\n", ["앞이 빈 글", "다음"]),
        ("가\r\n\r\n나\r\n다\r\n", ["가", "나\r\n다"]),
        ("가\r\r나", ["가", "나"]),
        ("e\u{301}\n\n\u{1112}\u{1161}\u{11AB}", ["e\u{301}", "\u{1112}\u{1161}\u{11AB}"]),
        // 코드 펜스: 안의 빈 줄, 짧은 닫는 줄, 다른 표시, 안 닫힌 것
        ("```swift\nlet a = 1\n\nlet b = 2\n```\n\n끝", ["```swift\nlet a = 1\n\nlet b = 2\n```", "끝"]),
        ("````\n```\n\n```\n````\n\n끝", ["````\n```\n\n```\n````", "끝"]),
        ("~~~\n```\n\n~~~\n\n끝", ["~~~\n```\n\n~~~", "끝"]),
        ("앞\n\n```\n가\n\n나\n\n", ["앞", "```\n가\n\n나"]),
        ("```한 줄 코드```\n\n다음", ["```한 줄 코드```", "다음"]),
        // 표
        ("| 가 | 나 |\n| --- | --- |\n| 1 | 2 |\n\n글", ["| 가 | 나 |\n| --- | --- |\n| 1 | 2 |", "글"]),
        // 목록: 항목 사이 빈 줄, 항목에 딸린 문단, 목록 안의 코드, 종류가 다른 목록
        ("- 가\n\n- 나\n\n글", ["- 가\n\n- 나", "글"]),
        ("1. 가\n\n   딸린 글\n\n2. 나\n\n글", ["1. 가\n\n   딸린 글\n\n2. 나", "글"]),
        ("- 가\n  ```\n  x\n\n  y\n  ```\n\n글", ["- 가\n  ```\n  x\n\n  y\n  ```", "글"]),
        ("- 가\n\n1. 나", ["- 가", "1. 나"]),
        ("안내:\n- 가\n\n- 나", ["안내:\n- 가\n\n- 나"]),
        ("**굵게**\n\n**또 굵게**", ["**굵게**", "**또 굵게**"]),
        ("가\n\n---\n\n나", ["가", "---", "나"]),
    ] as [(String, [String])])
    func 문단으로_나누고_다시_이으면_그대로다(_ text: String, _ expected: [String]) {
        let parts = ArtifactSegments(text)
        #expect(parts.blocks.map { Array($0.text.utf8) } == expected.map { Array($0.utf8) })
        expectRoundTrip(text)
    }

    @Test func 아무렇게나_섞은_글도_그대로_이어진다() {
        let lines = ["", "", " ", "\t", "글", "  들여 쓴 글", "- 가", "1. 나", "```", "~~~~", "    ```", "| a | b |", "> 인용", "# 제목", "👩‍👩‍👧", "- ```"]
        let ends = ["\n", "\n", "\r\n", "\r", ""]
        var seed: UInt64 = 7
        func pick(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        for _ in 0..<400 {
            let text = (0..<pick(14)).map { _ in lines[pick(lines.count)] + ends[pick(ends.count)] }.joined()
            let parts = ArtifactSegments(text)
            expectRoundTrip(text)
            #expect(parts.blocks.allSatisfy { !$0.text.isEmpty })
            // 문단의 시작 자리로 그 문단을 다시 찾는다.
            for index in parts.blocks.indices {
                let found = parts.locate(parts.start(of: index))
                #expect(found?.index == index && found?.caret == 0)
            }
        }
    }

    @Test func 누른_자리를_원문의_자리로_바꾼다() {
        // 'bold'의 b 뒤를 누름 → 원문 'a **b' 뒤
        #expect(ArtifactSegments.caret(in: "a **bold** z", rendered: "a bold z", at: 3) == 5)
        // 원문에 없는 글머리 기호는 건너뛴다.
        #expect(ArtifactSegments.caret(in: "- 사과\n- 배", rendered: "•\t사과\n•\t배", at: 4) == 4)
        #expect(ArtifactSegments.caret(in: "# 제목", rendered: "제목", at: 0) == 0)
    }

    @Test func 줄바꿈이_두_글자인_글의_커서_자리() {
        #expect(ArtifactSegments.byte(in: "a\r\nb", caret: 2) == 3)
        #expect(ArtifactSegments.caret(in: "a\r\nb", byte: 3) == 2)
        #expect(ArtifactSegments.byte(in: "가😀나", caret: 3) == 7)
        #expect(ArtifactSegments.caret(in: "가😀나", byte: 7) == 3)
    }
}

@Suite @MainActor struct ArtifactEditorModelTests {
    private func make(_ text: String) -> ArtifactEditorModel {
        let model = ArtifactEditorModel()
        model.reload(text)
        return model
    }

    /// 몇 번째 문단을 연다.
    private func open(_ model: ArtifactEditorModel, _ index: Int) {
        model.open(model.document.blocks[index].id, caret: .end)
    }

    /// 입력칸처럼 글 끝에 이어 친다.
    private func type(_ model: ArtifactEditorModel, _ text: String) {
        for character in text {
            let end = model.draft.utf16.count
            model.willEdit(NSRange(location: end, length: 0), replacement: String(character), composing: false)
            model.edit(model.draft + String(character))
        }
    }

    private func replaceAll(_ model: ArtifactEditorModel, _ text: String) {
        model.willEdit(NSRange(location: 0, length: model.draft.utf16.count), replacement: text, composing: false)
        model.edit(text)
    }

    @Test func 고친_문단만_바뀌고_나머지는_그대로다() {
        let model = make("\n# 제목  \n\n\n본문\n둘째\n \n- 가\n\n- 나\n\n\n")
        var written: [String] = []
        model.write = { written.append($0) }
        open(model, 1)
        type(model, "!?")
        #expect(written == ["\n# 제목  \n\n\n본문\n둘째!\n \n- 가\n\n- 나\n\n\n", "\n# 제목  \n\n\n본문\n둘째!?\n \n- 가\n\n- 나\n\n\n"])
        model.finish()
        #expect(model.activeID == nil)
        #expect(model.output == written.last)
        #expect(model.document.blocks.map(\.text) == ["# 제목  ", "본문\n둘째!?", "- 가\n\n- 나"])
    }

    @Test func 열었다가_그냥_나가면_아무것도_쓰지_않는다() {
        let model = make("가\r\n나\n다\r\n\r\n라")
        var writes = 0
        model.write = { _ in writes += 1 }
        open(model, 0)
        #expect(model.draft == "가\n나\n다")
        model.move(1, caret: .end)
        model.finish()
        #expect(writes == 0)
        // 고쳤다가 원래대로 돌리면 섞인 줄바꿈까지 원문 그대로다.
        open(model, 0)
        type(model, "x")
        replaceAll(model, "가\n나\n다")
        #expect(Array(model.output.utf8) == Array("가\r\n나\n다\r\n\r\n라".utf8))
    }

    @Test func 새_줄은_원문의_줄바꿈을_따른다() {
        let model = make("가\r\n\r\n나\r\n")
        open(model, 0)
        type(model, "\n둘째 줄")
        #expect(Array(model.output.utf8) == Array("가\r\n둘째 줄\r\n\r\n나\r\n".utf8))
    }

    @Test func 비운_문단은_사라지고_빈_줄이_쌓이지_않는다() {
        let model = make("가\n\n나\n\n다\n")
        open(model, 1)
        replaceAll(model, "")
        #expect(model.output == "가\n\n다\n")
        model.finish()
        #expect(model.document.blocks.map(\.text) == ["가", "다"])
        open(model, 1)
        replaceAll(model, " \n")
        #expect(model.output == "가\n")
        model.finish()
        open(model, 0)
        replaceAll(model, "")
        #expect(model.output == "")
        model.finish()
        #expect(model.document.blocks.isEmpty)
    }

    @Test func 앞뒤에_친_빈_줄은_문서에_쌓이지_않는다() {
        let model = make("가\n\n나")
        open(model, 0)
        type(model, "\n\n\n")
        #expect(model.output == "가\n\n나")
        type(model, "새 문단")
        #expect(model.output == "가\n\n\n새 문단\n\n나")
        model.move(1, caret: .end)
        // 한 문단에 빈 줄을 넣어 쓰면 떠날 때 두 문단이 되고, 옮겨 간 곳은 원래의 다음 문단이다.
        #expect(model.document.blocks.map(\.text) == ["가", "새 문단", "나"])
        #expect(model.draft == "나")
    }

    @Test func 끝에_새_문단을_붙인다() {
        let model = make("가\n")
        model.add()
        #expect(model.output == "가\n")
        type(model, "나")
        #expect(model.output == "가\n\n나\n")
        model.add()
        model.finish()
        #expect(model.output == "가\n\n나\n")
        #expect(model.document.blocks.count == 2)

        let empty = make("")
        empty.enter()
        type(empty, "첫 글")
        #expect(empty.output == "첫 글")
    }

    @Test func 되돌리기는_문단을_오간_뒤에도_이어진다() {
        let model = make("가\n\n나\n\n다")
        open(model, 0)
        type(model, "12")
        model.move(1, caret: .end)
        replaceAll(model, "")
        model.move(1, caret: .end)
        type(model, "3")
        #expect(model.output == "가12\n\n다3")
        model.finish()

        model.undo()
        #expect(model.output == "가12\n\n다")
        model.undo()
        #expect(model.output == "가12\n\n나\n\n다")
        #expect(model.draft == "나")
        model.undo()
        #expect(model.output == "가\n\n나\n\n다")
        #expect(model.draft == "가")
        #expect(!model.canUndo)
        model.redo()
        model.redo()
        model.redo()
        #expect(model.output == "가12\n\n다3")
        #expect(!model.canRedo)
        model.undo()
        type(model, "새")
        #expect(!model.canRedo)
    }

    @Test func 되돌리기는_빈_줄부터_지운다() {
        let model = make("가")
        open(model, 0)
        type(model, "나\n")
        model.undo()
        #expect(model.draft == "가나")
        model.undo()
        #expect(model.output == "가")
    }

    @Test func 밖에서_바뀌면_다시_나눈다() {
        let model = make("가\n\n나\n\n다")
        open(model, 1)
        type(model, "!")
        // 고치던 문단이 그대로 있으면 계속 고친다.
        model.reload("앞\n\n가\n\n나!\n\n다")
        #expect(model.activeID != nil)
        type(model, "?")
        #expect(model.output == "앞\n\n가\n\n나!?\n\n다")
        // 취소처럼 달라지면 고치기를 마치고, 예전 되돌리기가 새 글을 망가뜨리지 않는다.
        model.reload("가\n\n나\n\n다")
        #expect(model.activeID == nil)
        #expect(!model.canUndo)
        model.undo()
        #expect(model.output == "가\n\n나\n\n다")
        #expect(model.document.blocks.map(\.text) == ["가", "나", "다"])
    }

    @Test func 안_닫힌_코드가_뒤를_삼켜도_자리를_잃지_않는다() {
        let model = make("가\n\n나\n\n다")
        open(model, 0)
        replaceAll(model, "```\n가")
        model.move(1, caret: .end)
        #expect(model.output == "```\n가\n\n나\n\n다")
        #expect(model.document.blocks.count == 1)
        #expect(model.draft == "```\n가\n\n나\n\n다")
        model.undo()
        #expect(model.document.blocks.map(\.text) == ["가", "나", "다"])
    }

    @Test func 글자를_칠_때는_문서를_다시_나누지_않는다() {
        let text = (0..<6_000).map { "문단 \($0) 글입니다" }.joined(separator: "\n\n")
        let model = make(text)
        open(model, 3_000)
        type(model, "\n\n새 문단")
        // 문서는 그대로고 내보낸 글만 바뀌었다가, 떠날 때 한 번 나뉜다.
        #expect(model.document.blocks.count == 6_000)
        #expect(ArtifactSegments(model.output).blocks.count == 6_001)
        let untouched = model.document.blocks[5_999].id
        model.finish()
        #expect(model.document.blocks.count == 6_001)
        #expect(model.document.blocks.last?.id == untouched)
    }
}
