import Testing
@testable import HejoApp

@MainActor
struct StudioReadinessTests {
    private struct UnexpectedExecutor: StudioExecutor {
        func execute(_ job: StudioJob) async throws -> StudioResult {
            Issue.record("미준비 상태에서 개발 실행기를 호출함")
            throw StudioFailure.unavailable
        }
    }

    private func state(virtualization: Bool = true, appBundle: Bool = true, executable: Bool = true,
                       imageApproval: Bool = true, validSignature: Bool = true,
                       models: [String] = ["one"], reasoning: [String] = ["low"]) -> StudioReadiness {
        StudioReadiness(virtualization: virtualization, appBundle: appBundle, executable: executable,
                        imageApproval: imageApproval, validSignature: validSignature,
                        models: models, reasoningLevels: reasoning)
    }

    @Test func distinguishesApprovalFromRuntimeFailure() {
        let missing = state(imageApproval: false, validSignature: false)
        #expect(missing.environment == .imageUnapproved)
        #expect(missing.limitation?.contains("이미지") == true)
        for value in [state(virtualization: false), state(appBundle: false),
                      state(executable: false), state(validSignature: false)] {
            #expect(value.environment == .unavailable)
            #expect(value.limitation?.contains("격리 실행") == true)
            #expect(value.models.isEmpty && value.reasoningLevels.isEmpty)
        }
    }

    @Test func optionsAreSeparateFromRuntimeAvailability() {
        let ready = state(models: ["one", "", "two"], reasoning: ["low", "high", String(repeating: "a", count: 97)])
        #expect(ready.canDevelop)
        #expect(ready.models == ["one", "two"])
        #expect(ready.reasoningLevels == ["low", "high"])
        #expect(ready.limitation == nil)
        let noModels = state(models: [])
        #expect(noModels.environment == .available)
        #expect(noModels.reasoningLevels == ["low"])
        #expect(noModels.limitation?.contains("모델") == true)
        let noLevels = state(reasoning: [])
        #expect(noLevels.environment == .available)
        #expect(noLevels.models == ["one"])
        #expect(noLevels.limitation?.contains("추론 단계") == true)
    }

    @Test func searchStillWorksWithoutLaunchingDevelopment() async {
        for value in [state(imageApproval: false), state(validSignature: false),
                      state(models: []), state(reasoning: [])] {
            let room = StudioDevelopment(executor: UnexpectedExecutor())
            room.prompt = "기능 검색"
            // 이전 선택이 남아 있어도 준비 상태가 실행을 막아야 한다.
            room.options.model = "one"
            room.options.reasoning = "low"
            await room.search(available: value.canDevelop) { _ in ["기존 도구"] }?.value
            #expect(room.stage == .reuse)
            #expect(room.details == ["기존 도구"])
            await room.search(available: value.canDevelop) { _ in [] }?.value
            #expect(room.stage == .unavailable)
        }
    }
}
