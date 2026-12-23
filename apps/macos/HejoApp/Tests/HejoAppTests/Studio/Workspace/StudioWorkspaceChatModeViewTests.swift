import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 개발 준비가 안 됐을 때의 화면: 채팅 칸 위 안내 한 줄, 서버 주소만 여는 설치 안내, 다시 확인, 대화 모드 입력창.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioWorkspaceChatModeViewTests {
    typealias F = StudioFixture
    static let message = "Paseo가 설치되어 있지 않아 일반 대화로 도와드려요."
    static let guide = "https://example.com/paseo/download"

    /// 버튼 동작을 기록용 openURL로 실행한다. 자기 프로세스에 AXPress를 보내면 시험 실행기가 멈추므로
    /// (ChatWidthHandleAXTests 머리말) 버튼이 있는지는 접근성 트리로, 동작은 같은 함수로 확인한다.
    private func open(_ studio: StudioHost) throws -> [URL] {
        let action = try #require(studio.workspace.readinessNotice?.action)
        let opened = StudioOpenedURLs()
        StudioReadinessNotice.open(action, with: OpenURLAction { url in
            opened.append(url)
            return .handled
        })
        return opened.urls
    }

    @Test func paseoMissingShowsInstallButtonThatOpensServerURL() async throws {
        let chatText = "Paseo는 어떻게 설치해?\n공식 안내를 열어 볼게요.\n세 번째 줄도 그대로 보여요."
        let studio = try await StudioHost(jobs: [F.chat("c1", title: "Paseo 설치 문의")]) { fake in
            await fake.setReadiness(F.readiness("paseo_missing", message: Self.message, guide: Self.guide))
            await fake.scriptStatus("c1", .success(F.status(F.chat("c1", title: "Paseo 설치 문의"), timeline: [
                (1, "message", "user", "Paseo는 어떻게 설치해?"), (2, "message", "parent", chatText)])))
        }
        defer { studio.close() }
        await studio.settle { studio.workspace.timeline.count == 2 }
        let labels = studio.labels
        #expect(labels.contains(Self.message), "\(labels)")
        #expect(labels.filter { $0 == "Paseo 설치 안내" }.count == 1, "\(labels)")
        #expect(!labels.contains("안내 보기"))
        // 대화 기록은 본문 전체(여러 줄)를 보인다.
        #expect(labels.contains(chatText), "\(labels)")
        // 대화 모드 입력창: 같은 공통 입력창, 칩은 고를 수 없고 이유를 보인다.
        #expect(labels.contains { $0.contains("대화 모드는 직원 기본 설정을 써요") }, "\(labels)")
        #expect(!labels.contains { $0.contains("Model A") })
        // Push는 하나이고 이유와 함께 꺼져 있다.
        let push = studio.nodes.filter { $0.identifier == "studio.push" }
        #expect(push.count == 1 && push.first?.enabled == false)
        #expect(studio.workspace.pushBlocker == "개발 준비가 안 돼 대화 모드에서는 푸시할 수 없어요")
        // 승인 시안의 금지 요소는 여전히 없다.
        #expect(labels.filter { $0.contains("New Project") }.count == 1)
        for word in StudioWorkspaceViewTests.forbidden {
            #expect(!labels.contains { $0.contains(word) }, "\(word) 표시됨")
        }

        #expect(studio.nodes.filter { $0.identifier == "studio.readiness.install" }.count == 1)
        let url = try #require(URL(string: Self.guide))
        #expect(try open(studio) == [url])
    }

    @Test(arguments: ["daemon_stopped", "provider_missing", "targets_missing"])
    func otherStatesShowGuideAndRecheck(state: String) async throws {
        let text = "준비 안내 " + state
        let studio = try await StudioHost(jobs: [F.chat("c1")]) { fake in
            await fake.setReadiness(F.readiness(state, message: text, guide: Self.guide))
        }
        defer { studio.close() }
        await studio.settle { studio.workspace.readinessNotice != nil }
        let labels = studio.labels
        #expect(labels.contains(text), "\(labels)")
        #expect(!labels.contains("Paseo 설치 안내"))
        #expect(studio.nodes.contains { $0.identifier == "studio.readiness.guide" })
        #expect(studio.nodes.contains { $0.identifier == "studio.readiness.recheck" })

        #expect(!studio.nodes.contains { $0.identifier == "studio.readiness.install" })
        let url = try #require(URL(string: Self.guide))
        #expect(try open(studio) == [url])

        let before = await studio.fake.count("list")
        await studio.fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        await studio.workspace.recheckReadiness()     // "다시 확인" 버튼의 동작
        let reloaded = await studio.settle { studio.workspace.readinessNotice == nil }
        #expect(reloaded)
        #expect(await studio.fake.count("list") > before)
        #expect(!studio.labels.contains(text))
    }

    @Test func readyStateHasNoNotice() async throws {
        let studio = try await StudioHost { fake in
            await fake.setReadiness(F.readiness("ready", message: "준비됐어요.", guide: nil))
        }
        defer { studio.close() }
        await studio.settle { studio.workspace.selectedID == "a" }
        let labels = studio.labels
        #expect(!labels.contains("준비됐어요."))
        #expect(!labels.contains("다시 확인") && !labels.contains("Paseo 설치 안내") && !labels.contains("안내 보기"))
        #expect(!studio.nodes.contains { $0.identifier.hasPrefix("studio.readiness") })
        #expect(!labels.contains { $0.contains("대화 모드는 직원 기본 설정을 써요") })
    }

    @Test func sourceNeverHardCodesGuideURL() throws {
        for name in ["StudioWorkspace.swift", "StudioChatMode.swift", "StudioWorkspaceModel.swift"] {
            let text = try StudioSources.read("Studio/Workspace/" + name)
            #expect(!text.contains("https://") && !text.contains("http://") && !text.contains("paseo.sh"), "\(name)")
        }
        let view = try StudioSources.read("Studio/Workspace/StudioWorkspace.swift")
        // 안내 줄은 채팅 칸 안(머리 아래)에 있고 새 칸을 만들지 않는다.
        #expect(view.contains("StudioReadinessNotice(workspace:"))
        #expect(view.components(separatedBy: "TopicSplit(").count == 2)
        // 버튼은 위에서 시험한 동작 함수만 부른다.
        let notice = try StudioSources.read("Studio/Workspace/StudioChatMode.swift")
        #expect(notice.components(separatedBy: "Self.open(action, with: openURL)").count == 3)
        #expect(notice.contains("Button(\"다시 확인\") { Task { await workspace.recheckReadiness() } }"))
    }
}
