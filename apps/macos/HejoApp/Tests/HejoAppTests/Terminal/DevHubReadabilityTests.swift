import CoreText
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

struct DevHubReadabilityTests {
    private func question(_ labels: [String], multi: Bool) throws -> HubRequest.Question {
        let data = try JSONSerialization.data(withJSONObject: [
            "header": "선택", "question": "고르세요", "multi_select": multi,
            "options": labels.map { ["label": $0] }
        ])
        return try JSONDecoder().decode(HubRequest.Question.self, from: data)
    }

    @Test func independentQuestionMarksFollowOnlyTheCurrentAnswer() throws {
        let labels = ["개발", "개발 목록", "검토"]
        let single = try question(labels, multi: false)
        #expect(single.selectedLabels(for: "개발 목록") == ["개발 목록"])
        #expect(single.selectedLabels(for: "개발, 검토").isEmpty)
        #expect(single.selectedLabels(for: "개발 목록 직접 입력").isEmpty)
        let multi = try question(labels, multi: true)
        #expect(multi.selectedLabels(for: "개발, 검토") == ["개발", "검토"])
        #expect(multi.selectedLabels(for: "검토") == ["검토"])
        for answer in ["", "개", "개발, ", "개발, 기타 답", "개발, 개발", "개발,검토"] {
            #expect(multi.selectedLabels(for: answer).isEmpty)
        }
    }

    @Test func ambiguousLabelsDoNotProduceFalseChecks() throws {
        let multi = try question(["가", "나", "가, 나", "다"], multi: true)
        #expect(multi.selectedLabels(for: "가, 나").isEmpty)
        #expect(multi.selectedLabels(for: "다, 가, 나").isEmpty)
        #expect(multi.selectedLabels(for: "다, 가") == ["다", "가"])
        let duplicate = try question(["가", "가", "나"], multi: false)
        #expect(duplicate.selectedLabels(for: "가").isEmpty)
    }

    @Test func selectionAndAttentionHaveIndependentMarks() {
        let plain = HubMonitorMarks(selected: false, waiting: false)
        let selected = HubMonitorMarks(selected: true, waiting: false)
        let waiting = HubMonitorMarks(selected: false, waiting: true)
        let both = HubMonitorMarks(selected: true, waiting: true)
        #expect(plain.symbol == nil && plain.notice == nil)
        #expect(selected.symbol == "checkmark.circle.fill" && selected.notice == nil)
        #expect(waiting.symbol == nil && waiting.notice == "응답 필요")
        #expect(both.symbol == selected.symbol && both.notice == waiting.notice)
    }

    @MainActor @Test func monitorColumnsUseWallWidthAfterTheDetailSplit() {
        for (width, height, expectedWall) in [(320.0, 440.0, 118.08), (480, 600, 194.88), (712, 850, 306.24)] {
            let wall = SizeSink()
            let layout = HubRoomColumns {
                ReportLayout(sink: wall) { Color.clear }
            } detail: {
                Color.clear
            }
            let viewport = ViewProbe.reportedSize(of: layout, proposedWidth: width, height: height)
            #expect(abs(viewport.width - width) < 1)
            #expect(abs(wall.size.width - expectedWall) < 1)
            print("V3 MROOM outer \(width) × \(height), wall \(wall.size.width)")
            for scale in [1.0, 1.5] {
                #expect(HubMonitorLayout.columns(width: wall.size.width, scale: scale) == 1)
            }
        }
        #expect(HubMonitorLayout.columns(width: 532, scale: 1) == 3)
        #expect(HubMonitorLayout.columns(width: 532, scale: 1.5) == 2)
    }

    // 두 끝 글자가 같은 첫 줄 밖에 있다. 가로 축소 없이 줄바꿈할 때 전부 들어가야 한다.
    @Test func koreanMonitorNamesAndQuestionDescriptionsNeedMultipleLines() {
        let prefix = String(repeating: "같은 개발 작업의 긴 한글 표시 이름 ", count: 3)
        for scale: CGFloat in [1, 1.5] {
            let font = CTFontCreateWithName("AppleSDGothicNeo-Regular" as CFString, 15 * scale, nil)
            for raw in [prefix + "가", prefix + "나", "첫 줄 설명\n" + prefix + "끝"] {
                let text = NSAttributedString(string: HubPermission.visible(raw), attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font
                ])
                let setter = CTFramesetterCreateWithAttributedString(text)
                let oneLine = CTTypesetterSuggestLineBreak(CTFramesetterGetTypesetter(setter), 0, 164)
                #expect(oneLine < text.length - 1)
                var fit = CFRange()
                let size = CTFramesetterSuggestFrameSizeWithConstraints(
                    setter, CFRange(), nil, CGSize(width: 164, height: CGFloat.greatestFiniteMagnitude), &fit)
                #expect(fit.length == text.length)
                #expect(size.height > 40)
            }
        }
    }
}
