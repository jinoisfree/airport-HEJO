import CoreText
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct StudioPickerReadabilityTests {
    @Test func actualPickerFitsSmallProposalWithoutSelectingOrSending() async {
        let fake = FakeStudioSessionClient()
        let models = (1...40).map {
            StudioDevModel(id: "m-\($0)", label: String(repeating: "긴 한글 이름 ", count: 16) + String($0),
                reasoning: StudioFixture.modelA.reasoning, defaultReasoning: "low")
        }
        await fake.setJobs([StudioFixture.job("job", model: "m-37", models: models)])
        let workspace = StudioWorkspaceModel(client: fake)
        workspace.agents = StudioFixture.agents
        await workspace.configure(developer: "dev", server: "s")
        let before = await fake.calls.count
        let picker = StudioPickerList(workspace: workspace, kind: .model) { Issue.record("배치 도중 선택창이 닫힘") }
        for (width, height, dark) in [(240.0, 200.0, true), (320.0, 440.0, false)] {
            let size = ViewProbe.reportedSize(of: picker, proposedWidth: width, height: height, dark: dark)
            print("V3 PICKER \(width) × \(height), picker \(size.width) × \(size.height)")
            #expect(size.width >= 200 && size.width <= width)
            #expect(size.height >= StudioPickerLayout.rowHeight && size.height <= height)
        }
        #expect(workspace.selectedModel?.id == "m-37")
        #expect(await fake.calls.count == before)
    }

    // 20C의 240×200 입력. 한 행이 화면보다 커도 끝까지 읽어야 한다.
    @Test func multilineRowsNeedVerticalScrolling() {
        let prefix = String(repeating: "개발팀의 긴 한글 이름과 English model 구분 ", count: 3)
        for suffix in ["가", "나"] {
            let label = prefix + "마지막-" + suffix
            let font = CTFontCreateWithName("AppleSDGothicNeo-Regular" as CFString, 15, nil)
            let text = NSAttributedString(string: label, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ])
            let setter = CTFramesetterCreateWithAttributedString(text)
            var fit = CFRange()
            let size = CTFramesetterSuggestFrameSizeWithConstraints(
                setter, CFRange(), nil, CGSize(width: 164, height: CGFloat.greatestFiniteMagnitude), &fit)
            #expect(fit.length == text.length)
            #expect(size.height + 12 > 116)
            #expect(StudioPickerLayout.rowHeight >= 40)
            #expect(StudioPickerLayout.bodySize >= 15)
            #expect(StudioPickerLayout.listHeight(count: 40) < 40 * StudioPickerLayout.rowHeight)
            #expect(StudioPickerLayout.listHeight(count: 1) >= StudioPickerLayout.rowHeight)
            #expect(StudioPickerLayout.listHeight(count: 0) >= 0)
        }
    }

    @Test func openingRecipientPickerDoesNotChangeLeadOrEnableBlockedChoices() async {
        let fake = FakeStudioSessionClient()
        await fake.setJobs([StudioFixture.leadJob("lead-job", models: [StudioFixture.modelA])])
        await fake.setLead(StudioFixture.leadPerson)
        let workspace = StudioWorkspaceModel(client: fake, notifier: RecordingAttentionNotifier())
        workspace.agents = StudioFixture.agents
        await workspace.configure(developer: "dev", server: "s")
        workspace.text = "초안 보존"
        let before = await fake.calls.count
        var opened = 0
        let bindings = workspace.leadComposerBindings(open: { _ in Issue.record("팀장 모델 선택기가 열림") },
                                                      chooseRecipient: { opened += 1 })
        bindings.choosePermission?()
        #expect(opened == 1)
        #expect(bindings.chooseModel == nil && bindings.chooseReasoning == nil)
        #expect(workspace.selectedRecipient == "lead")
        #expect(workspace.recipientBlocker("paseo") == StudioWorkspaceModel.recipientNoSession)
        #expect(workspace.text == "초안 보존")
        #expect(await fake.calls.count == before)
    }

    @Test func openingPickersPreservesLongModelNamesAndCurrentChoice() async {
        let prefix = String(repeating: "이름 끝에서만 구별되는 개발 모델 ", count: 5)
        let models = (1...40).map { i in
            StudioDevModel(id: "m-\(i)", label: prefix + String(i),
                           reasoning: StudioFixture.modelA.reasoning, defaultReasoning: "low")
        }
        let fake = FakeStudioSessionClient()
        await fake.setJobs([StudioFixture.job("job", model: "m-37", models: models)])
        let workspace = StudioWorkspaceModel(client: fake)
        workspace.agents = StudioFixture.agents
        await workspace.configure(developer: "dev", server: "s")
        workspace.text = "한글 입력 중"
        var opens: [StudioPickerKind] = []
        let bindings = workspace.composerBindings { opens.append($0) }
        bindings.chooseModel?()
        bindings.chooseReasoning?()
        #expect(opens == [.model, .reasoning])
        #expect(workspace.availableModels.map(\.label) == models.map(\.label))
        #expect(workspace.selectedModel?.id == "m-37")
        #expect(workspace.selectedReasoning?.id == "low")
        #expect(workspace.text == "한글 입력 중")
        #expect(workspace.selectedID == "job")
    }
}
