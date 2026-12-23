import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 실제 창에서 본 권한 칩과 파일 범위 카드. 버튼은 접근성 트리로 있는지만 보고, 동작은 모델 시험에서 본다
/// (자기 프로세스에 AXPress를 보내면 시험 실행기가 멈춘다).
@MainActor
@Suite(.serialized, .oneWindow) struct StudioWorkspaceScopeViewTests {
    typealias F = StudioFixture

    private func assertApprovedDesign(_ labels: [String]) {
        #expect(labels.filter { $0.contains("New Project") }.count == 1, "\(labels)")
        #expect(labels.filter { $0 == "Push" }.count == 1, "\(labels)")
        for word in StudioWorkspaceViewTests.forbidden {
            #expect(!labels.contains { $0.contains(word) }, "\(word) 표시됨")
        }
    }

    @Test func proposalCardShowsReasonFilesAndOneButton() async throws {
        let job = F.job("a", title: "엑셀 분석 도구", access: "approve", scope: F.proposed())
        let studio = try await StudioHost(jobs: [job])
        defer { studio.close() }
        await studio.settle { studio.labels.contains("이 파일들로 개발 시작") }
        let labels = studio.labels
        #expect(labels.contains("엑셀 분석 도구와 시험"), "\(labels)")
        #expect(labels.contains("tools/excel/analyze.py") && labels.contains("tools/excel/test_analyze.py"))
        #expect(labels.filter { $0 == "이 파일들로 개발 시작" }.count == 1)
        #expect(studio.nodes.first { $0.identifier == "studio.scope.approve" }?.enabled == true)
        #expect(labels.contains("사용자 승인"), "\(labels)")
        #expect(!labels.contains { $0.hasPrefix("개발 범위:") })
        // 고른 주제 제목은 목록에만 한 번 보인다.
        #expect(labels.filter { $0.contains("엑셀 분석 도구") && !$0.contains("시험") }.count == 1, "\(labels)")
        assertApprovedDesign(labels)
        #expect(await studio.fake.count("approve_scope") == 0)    // 화면은 스스로 승인하지 않는다
    }

    @Test func problemShowsTextWithoutButton() async throws {
        let studio = try await StudioHost(jobs: [F.job("a", access: "approve", scope: F.proposed(problem: "outside_paths"))])
        defer { studio.close() }
        await studio.settle { studio.labels.contains("허용 폴더 밖 파일이 있어 열 수 없어요") }
        let labels = studio.labels
        #expect(labels.contains("허용 폴더 밖 파일이 있어 열 수 없어요"), "\(labels)")
        #expect(!labels.contains("이 파일들로 개발 시작"))
        #expect(!studio.nodes.contains { $0.identifier == "studio.scope.approve" })
        assertApprovedDesign(labels)
    }

    @Test func autoModeShowsNoCardAndChipSaysAuto() async throws {
        let studio = try await StudioHost(jobs: [F.job("a", access: "auto", scope: F.proposed())])
        defer { studio.close() }
        await studio.settle { studio.labels.contains("자동 허용") }
        let labels = studio.labels
        #expect(labels.contains("자동 허용"), "\(labels)")
        #expect(!labels.contains("이 파일들로 개발 시작"))
        #expect(!studio.nodes.contains { $0.identifier.hasPrefix("studio.scope") })
        assertApprovedDesign(labels)
    }

    @Test func approvedShowsCompactLineOnly() async throws {
        let studio = try await StudioHost(jobs: [F.job("a", access: "approve", scope: F.approved())])
        defer { studio.close() }
        await studio.settle { studio.labels.contains("개발 범위: 2개 파일") }
        let labels = studio.labels
        #expect(labels.contains("개발 범위: 2개 파일"), "\(labels)")
        #expect(!labels.contains("이 파일들로 개발 시작"))
        #expect(!labels.contains("tools/excel/analyze.py"))
        // 조정자가 없으면 실행 상태 글도 없다.
        #expect(!studio.nodes.contains { $0.identifier == "studio.scope.runner" })
        assertApprovedDesign(labels)
    }

    @Test func chatModeChipIsDisabled() async throws {
        let studio = try await StudioHost(jobs: [F.chat("c1")]) { fake in
            await fake.setReadiness(F.readiness("paseo_missing"))
        }
        defer { studio.close() }
        await studio.settle { studio.workspace.chatMode }
        let labels = studio.labels
        #expect(!labels.contains("사용자 승인") && !labels.contains("자동 허용"), "\(labels)")
        #expect(!studio.nodes.contains { $0.identifier.hasPrefix("studio.scope") })
        assertApprovedDesign(labels)
    }
}
