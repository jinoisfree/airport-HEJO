import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 승인 시안(AT03)의 개발실 구성: 금지 요소 없음, New Project 하나, Push 하나, 입력창 위 완료 조작 하나.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioWorkspaceViewTests {
    static let forbidden = ["연결됨", "새 도구 만들기", "스킬 만들기", "기존 도구 검색", "새 대화", "병렬개발", "단독개발",
                            "계획 검증", "결과 검증", "16K / 200K", "8% ·"]

    @Test(arguments: [1520, 1024])
    func renderedWorkspaceHasOnlyApprovedControls(width: Int) async throws {
        let studio = try await StudioHost(width: CGFloat(width))
        defer { studio.close() }
        await studio.settle { studio.workspace.timeline.isEmpty == false || studio.workspace.selectedID == "a" }
        let labels = studio.labels
        #expect(labels.filter { $0.contains("New Project") }.count == 1, "\(labels)")
        #expect(labels.filter { $0 == "Push" }.count == 1, "\(labels)")
        #expect(labels.filter { $0 == "완료 처리" || $0 == "다시 열기" }.count == 1, "\(labels)")
        #expect(labels.contains("AI 개발실"))
        for word in Self.forbidden {
            #expect(!labels.contains { $0.contains(word) }, "\(word) 표시됨")
        }
        // 고른 주제 제목은 목록에만 한 번 보인다(채팅 머리에 중복 제목 없음).
        let title = try #require(studio.workspace.selectedJob?.title)
        #expect(labels.filter { $0.contains(title) }.count == 1, "\(labels)")
        // 사용률을 모르면 숫자를 보이지 않는다.
        #expect(labels.contains("컨텍스트 알 수 없음"))
        #expect(!labels.contains { $0.hasPrefix("컨텍스트 ") && $0.hasSuffix("%") })
    }

    @Test func pushFollowsServerCapability() async throws {
        let studio = try await StudioHost()
        defer { studio.close() }
        #expect(studio.workspace.selectedID == "a")
        #expect(studio.workspace.pushBlocker != nil)
        await studio.workspace.select("b")
        await studio.settle { studio.workspace.selectedID == "b" }
        #expect(studio.workspace.pushBlocker == nil)
        let push = studio.nodes.filter { $0.identifier == "studio.push" }
        #expect(push.count == 1)
    }

    @Test func sourceKeepsApprovedLayout() throws {
        let view = try StudioSources.read("Studio/Workspace/StudioWorkspace.swift")
        #expect(view.contains("TopicSplit(title: \"AI 개발실\""))
        #expect(view.contains("SharedComposer") == false)     // 입력창은 어댑터(StudioAccessComposer) 한 곳
        #expect(view.contains("StudioAccessComposer(workspace:"))
        // 파일 범위는 채팅 칸 안(입력창 위)의 카드이고 새 칸을 만들지 않는다.
        #expect(view.contains("StudioScopeCard(workspace:"))
        #expect(view.components(separatedBy: "TopicSplit(").count == 2)
        let scope = try StudioSources.read("Studio/Workspace/StudioScopeViews.swift")
        #expect(scope.contains("SharedComposer(bindings: workspace.accessComposerBindings("))
        #expect(scope.components(separatedBy: "Button(\"이 파일들로 개발 시작\")").count == 2)
        #expect(view.contains("@AppStorage(\"studio.chat.width\")") && view.contains("@AppStorage(\"studio.topic.width\")"))
        // 플립 효과·자체 주제 카드·두 번째 새 대화 버튼을 만들지 않는다(주제 칸은 공통 TopicSplit이 그린다).
        for effect in ["rotation3DEffect", "flip", "TopicCard(", "DashedButton", "New Project"] {
            #expect(!view.contains(effect), "\(effect)")
        }
        #expect(view.components(separatedBy: "Label(\"Push\"").count == 2)
        let composer = try StudioSources.read("Studio/Composer/StudioComposerView.swift")
        #expect(composer.contains("SharedComposer(bindings:"))
    }
}
