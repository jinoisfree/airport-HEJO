import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

struct StudioOptionReadabilityTests {
    @MainActor @Test func shortModelOptionsUseOnlyTheirNaturalHeight() {
        let list = StudioFlowOptionList(title: "다음 구현 모델") {
            StudioFlowOption(label: "모델 한 개", selected: true, disabled: false,
                             identifier: "studio.flow.test.model.one") {}
        }
        let size = ViewProbe.reportedSize(of: list, proposedWidth: 320, height: 400)
        #expect(size.height >= StudioPickerLayout.rowHeight && size.height < 100)
    }

    @MainActor @Test func longModelOptionsFitWithoutApplyingTheNextAssignment() {
        let prefix = String(repeating: "한글 모델 후보 이름 ", count: 7)
        var clicks: [Int] = []
        let list = StudioFlowOptionList(title: "다음 구현 모델") {
            ForEach(1...40, id: \.self) { index in
                StudioFlowOption(label: prefix + String(index), detail: "첫 줄 설정 설명\n둘째 줄 적용 범위",
                                 selected: index == 37, disabled: index == 1 || index == 40,
                                 identifier: "studio.flow.test.model.\(index)") { clicks.append(index) }
            }
        }
        for dark in [false, true] {
            for width: CGFloat in [200, 360] {
                let regular = ViewProbe.reportedSize(of: list, proposedWidth: width, height: 500, dark: dark)
                let large = ViewProbe.reportedSize(of: list.dynamicTypeSize(.accessibility1),
                                                   proposedWidth: width, height: 500, dark: dark)
                for size in [regular, large] {
                    #expect(size.width > 0 && size.width <= width)
                    #expect(size.height >= StudioPickerLayout.rowHeight && size.height < 500)
                }
            }
        }
        #expect(clicks.isEmpty)
    }

    @MainActor @Test func actualQuestionFormFitsSupportedProposalsWithoutSubmitting() async throws {
        let client = FakeStudioSessionClient()
        let workspace = StudioWorkspaceModel(client: client)
        let options = (1...40).map {
            ["label": String(repeating: "한글 질문 선택지 ", count: 8) + String($0),
             "description": "선택하기 전에 읽는 설명\n두 번째 줄"]
        }
        let json = try JSONSerialization.data(withJSONObject: [
            "id": "options", "kind": "question", "title": "선택",
            "questions": [["question": "개발 작업을 고르세요", "multi_select": true, "options": options]],
            "actions": []
        ])
        let request = try JSONDecoder().decode(StudioDevQuestionRequest.self, from: json)
        let key = StudioCardDraftKey(job: "job", kind: .question, card: request.id)
        var draft = StudioQuestionDraft(count: 1)
        draft.toggle(0, label: request.questions[0].options[36].label, multi: true)
        draft.toggle(0, label: StudioQuestionDraft.otherLabel, multi: true)
        draft.other[0] = "직접 입력한 한글"
        workspace.cardDrafts.keep(draft, for: key)
        let form = StudioQuestionForm(request: request, actions: workspace, key: key)
        for (width, height, dark) in [(320.0, 440.0, false), (480.0, 600.0, true)] {
            let size = ViewProbe.reportedSize(of: form, proposedWidth: width, height: height, dark: dark)
            #expect(size.width > 0 && size.width <= width)
            #expect(size.height >= StudioPickerLayout.rowHeight && size.height <= height)
        }
        #expect(workspace.cardDrafts.value(key, as: StudioQuestionDraft.self) == draft)
        #expect(await client.calls.isEmpty)
    }

    @Test func longQuestionCapsViewportWithoutChangingTheDraft() throws {
        let prefix = String(repeating: "긴 한글 선택지의 마지막 번호 ", count: 4)
        let options = (1...40).map { ["label": prefix + String($0), "description": "첫 줄\n두 번째 줄"] }
        let json = try JSONSerialization.data(withJSONObject: [
            "question": "작업", "multi_select": true, "options": options
        ])
        let question = try JSONDecoder().decode(StudioDevQuestion.self, from: json)
        var draft = StudioQuestionDraft(count: 1)
        draft.toggle(0, label: prefix + "37", multi: true)
        draft.toggle(0, label: StudioQuestionDraft.otherLabel, multi: true)
        draft.other[0] = "추가 답변"
        let before = draft
        let limit = StudioFlowOptionLayout.questionLimit
        #expect(StudioFlowOptionLayout.visibleHeight(80, limit: limit) == 80)
        for row: CGFloat in [40, 116, 180] {
            let last = CGFloat(question.options.count) * row
            let total = last + 40 + 32
            let viewport = StudioFlowOptionLayout.visibleHeight(total, limit: limit)
            #expect(viewport >= 72 && viewport < 440)
            let endOffset = total - viewport
            #expect(endOffset > 0 && endOffset <= last)
            #expect(question.options.last?.label == prefix + "40")
        }
        #expect(draft == before)
        #expect(draft.answer(0, question) == prefix + "37, 추가 답변")
    }

    @Test func neutralDescriptionsContrastWithBothBubbleColors() {
        func luminance(_ color: Color) -> Double {
            let rgb = color.resolve(in: EnvironmentValues())
            return 0.2126 * Double(rgb.linearRed) + 0.7152 * Double(rgb.linearGreen) + 0.0722 * Double(rgb.linearBlue)
        }
        for dark in [false, true] {
            let palette = TerminalPalette.make(isDark: dark)
            let background = luminance(palette.agentBubble)
            func ratio(_ color: Color) -> Double {
                let ink = luminance(color)
                return (max(ink, background) + 0.05) / (min(ink, background) + 0.05)
            }
            #expect(ratio(palette.cardSubtle) < 4.5)
            #expect(ratio(StudioQuestionPresentation.descriptionInk(palette)) >= 4.5)
        }
    }

    @Test func selectedFocusedAndHoveredAreIndependent() {
        let rows: [StudioChoiceAppearance] = (0..<5).map { (index: Int) in
            StudioChoiceAppearance(selected: index == 1, focused: index == 2,
                                   hovered: index == 3, enabled: (1...3).contains(index))
        }
        #expect(rows.indices.filter { rows[$0].selected } == [1])
        #expect(rows.indices.filter { rows[$0].focusWidth >= 2 } == [2])
        #expect(rows.indices.filter { rows[$0].showsHover } == [3])
        let both = StudioChoiceAppearance(selected: true, focused: true, hovered: false, enabled: true)
        #expect(both.selected && both.focusWidth >= 2)
        let blocked = StudioChoiceAppearance(selected: true, focused: true, hovered: true, enabled: false)
        #expect(blocked.selected && blocked.focusWidth == 0 && !blocked.showsHover)
        #expect(StudioPickerLayout.descriptionSize >= 14)
    }

    @Test func similarOptionsPreserveDraftAndDirectInput() throws {
        let prefix = String(repeating: "선택한 작업의 마지막 이름을 확인하세요 ", count: 4)
        let a = prefix + "가", b = prefix + "나"
        let note = "첫 줄은 작업 이름입니다.\n둘째 줄은 적용 범위입니다."
        let data = try JSONSerialization.data(withJSONObject: [
            "question": "대상", "multi_select": true,
            "options": [["label": a, "description": note], ["label": b, "description": note]]
        ])
        let question = try JSONDecoder().decode(StudioDevQuestion.self, from: data)
        var draft = StudioQuestionDraft(count: 1)
        draft.toggle(0, label: b, multi: true)
        draft.toggle(0, label: StudioQuestionDraft.otherLabel, multi: true)
        draft.other[0] = "직접 입력"
        let initial = draft
        for option in question.options {
            let state = StudioChoiceAppearance(selected: draft.picked[0].contains(option.label),
                                               focused: option.label == a, hovered: false, enabled: true)
            #expect(state.selected == (option.label == b))
            #expect(option.description == note)
        }
        #expect(draft == initial)
        #expect(draft.answer(0, question) == b + ", 직접 입력")
    }
}
