import Foundation
import Testing
@testable import HejoApp

/// 예전 계획·구현 실행 경로가 개발실 갈래에 남지 않았는지 본다. 남은 공용 조각(safe)도 확인한다.
struct StudioDevelopmentTests {
    @Test func oldExecutionPathIsGone() throws {
        let files = try StudioSources.owned()
        #expect(!files.isEmpty)
        let banned = ["StudioHelperExecutor", "개발 환경에서 맥락 사용량과 대화 압축을 지원하지 않아요.",
                      "StudioDevelopment(executor", "AssignedStudioExecutor(", ".readiness.models", "readiness.reasoningLevels",
                      "func implement(", "Stage.", "새 도구 만들기", "스킬 만들기", "기존 도구 검색"]
        for (path, text) in files {
            for word in banned {
                #expect(!text.contains(word), "\(path)에 \(word)")
            }
        }
    }

    @Test func workspaceUsesOnlySessionClient() throws {
        let model = try StudioSources.read("Studio/Workspace/StudioWorkspaceModel.swift")
        #expect(!model.contains("PluginClient"))
        #expect(!model.contains("sendMessage"))
        #expect(model.contains("any StudioSessionClient"))
    }

    @Test func attachmentTextCheckStillRejectsSecrets() {
        #expect(StudioDevelopment.safe("엑셀 파일을 요약하는 도구"))
        #expect(!StudioDevelopment.safe("   "))
        #expect(!StudioDevelopment.safe("token=abc"))
        #expect(!StudioDevelopment.safe("https://example.com"))
        #expect(!StudioDevelopment.safe(String(repeating: "가", count: 10), maxBytes: 8))
    }
}
