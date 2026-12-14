import AppKit
import SwiftUI
import Testing
@testable import HejoApp

/// AI 개발실 작업 화면(StudioWorkspace)의 조작에 이름표·식별자가 있고, 허용되지 않은 조작은 꺼져 있다.
@MainActor
@Suite(.serialized) struct StudioAccessibilityTests {
    @Test(arguments: [1520, 1024])
    func workspaceControlsAreLabelled(width: Int) async throws {
        let studio = try await StudioHost(width: CGFloat(width))
        defer { studio.close() }
        var nodes = studio.nodes
        var ids = Set(nodes.map(\.identifier))
        var labels = nodes.map(\.label)
        for id in ["studio.push", "studio.developer", "studio.topic.completion", "composer.attach"] {
            #expect(ids.contains(id), "\(id) 없음")
        }
        for label in ["AI 개발실", "주제 검색", "주제 경계", "채팅 경계", "Model A", "High", StudioWorkspaceModel.permissionLabel] {
            #expect(labels.contains(label), "\(label) 없음: \(labels)")
        }
        // 고른 작업 a는 서버가 진행 중으로 알린 작업이라 정지 버튼이 보이고, 푸시 준비는 꺼져 있다.
        #expect(ids.contains("composer.stop"))
        #expect(nodes.first { $0.identifier == "studio.push" }?.enabled == false)

        await studio.workspace.select("b")
        await studio.settle { studio.nodes.contains { $0.identifier == "composer.send" } }
        nodes = studio.nodes
        ids = Set(nodes.map(\.identifier))
        #expect(ids.contains("composer.send") && !ids.contains("composer.stop"))
        #expect(nodes.first { $0.identifier == "studio.push" }?.enabled == true)

        studio.workspace.newProject()
        await studio.settle { studio.nodes.contains { $0.identifier == "studio.beneficiary" } }
        nodes = studio.nodes
        ids = Set(nodes.map(\.identifier))
        labels = nodes.map(\.label)
        #expect(ids.contains("studio.beneficiary") && ids.contains("studio.target"))
        #expect(nodes.first { $0.identifier == "studio.push" }?.enabled == false)
        #expect(nodes.first { $0.identifier == "studio.topic.completion" }?.enabled == false)
        #expect(labels.contains { $0.contains("쓸 직원") })
    }
}
