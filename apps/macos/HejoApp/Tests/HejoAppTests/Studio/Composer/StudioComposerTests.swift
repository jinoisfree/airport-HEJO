import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 개발실 입력창은 공통 SharedComposer에 서버 값만 넣는다.
@MainActor
struct StudioComposerTests {
    typealias F = StudioFixture

    private func make(_ jobs: [StudioDevJob]) async -> (StudioWorkspaceModel, FakeStudioSessionClient) {
        let fake = FakeStudioSessionClient()
        await fake.setJobs(jobs)
        let model = StudioWorkspaceModel(client: fake)
        model.agents = F.agents
        await model.configure(developer: "dev", server: "s")
        return (model, fake)
    }

    @Test func bindingsCarryServerLabelsAndAllowedActions() async {
        let (model, _) = await make([F.job("j1", reasoning: "low", usage: StudioDevUsage(used: 25, max: 100))])
        var opened: [StudioPickerKind] = []
        let bindings = model.composerBindings { opened.append($0) }
        #expect(bindings.model == "Model A")
        #expect(bindings.reasoning == "Low")
        #expect(bindings.permission == StudioWorkspaceModel.permissionLabel)
        #expect(bindings.usage == 0.25)
        #expect(bindings.attach == nil && bindings.choosePermission == nil)
        #expect(bindings.compact != nil)
        #expect(bindings.disabledReason == StudioWorkspaceModel.unsupportedNote)
        #expect(!bindings.disabledReason.contains("맥락 사용량과 대화 압축을 지원하지 않아요"))
        bindings.chooseModel?()
        bindings.chooseReasoning?()
        #expect(opened == [.model, .reasoning])
        bindings.text.wrappedValue = "초안"
        #expect(model.text == "초안")
        #expect(model.composerBindings { _ in }.canSend)
    }

    @Test func unknownModelsShowNoInventedValues() async {
        let (model, _) = await make([F.job("j1", model: nil, models: [])])
        let bindings = model.composerBindings { _ in }
        #expect(bindings.model == "모델 없음" && bindings.reasoning == "추론 없음")
        #expect(bindings.chooseModel == nil && bindings.chooseReasoning == nil)
        #expect(bindings.usage == nil)
    }

    /// 주제도 초안도 고르지 않은 상태는 고장('모델 없음')이 아니라 안내를 보인다.
    @Test func noTopicShowsGuideInsteadOfMissingModel() async {
        let (model, _) = await make([])
        #expect(model.selectedJob == nil && model.selectedDraft == nil)
        let bindings = model.composerBindings { _ in }
        #expect(bindings.model == StudioWorkspaceModel.pickTopicChip)
        #expect(bindings.reasoning == StudioWorkspaceModel.pickTopicReasoning)
        #expect(bindings.model != "모델 없음" && bindings.reasoning != "추론 없음")
        #expect(bindings.placeholder == StudioWorkspaceModel.noTopicNote)
        #expect(bindings.disabledReason == StudioWorkspaceModel.noTopicNote)
        #expect(bindings.disabledReason.contains("New Project"))
        #expect(bindings.canSend == false)

        // 새 프로젝트를 시작하면 안내가 사라지고 초안 문구로 바뀐다.
        model.newProject()
        let draft = model.composerBindings { _ in }
        #expect(draft.model != StudioWorkspaceModel.pickTopicChip)
        #expect(draft.placeholder != StudioWorkspaceModel.noTopicNote)
    }

    @Test func pickerListShowsOnlyServerEntries() async {
        let (model, _) = await make([F.job("j1")])
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 200),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = NSHostingView(rootView: StudioPickerList(workspace: model, kind: .model) {})
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        defer { window.close() }
        var labels: [String] = []
        for _ in 0..<50 where !labels.contains("Model B") {
            try? await Task.sleep(for: .milliseconds(20))
            labels = StudioViewLabels.collect(window)
        }
        #expect(labels.contains("Model A") && labels.contains("Model B"), "\(labels)")
        #expect(!labels.contains { $0.contains("model-") })
    }

    @Test func composerUsesSharedComposerOnly() throws {
        let source = try StudioSources.read("Studio/Composer/StudioComposerView.swift")
        #expect(source.contains("SharedComposer(bindings:"))
        #expect(!source.contains("ComposerTextView("))
    }
}
