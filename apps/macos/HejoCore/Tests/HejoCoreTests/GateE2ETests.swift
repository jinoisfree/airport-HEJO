import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 계약 1.8절 게이트 모드 연결. 시험 전용 임시 대시보드(게이트 강제, 시험 전용 계정)에 실제로 접속해
// 로그인 → 고용 → 프로젝트·주제 → 전송 → 이벤트 스트림까지 HejoCore만으로 되는지 본다.
// 환경 변수(`HEJO_E2E_BASE_URL`, `HEJO_E2E_USER`, `HEJO_E2E_PASSWORD`)가 있을 때만 실행한다. 기본 `swift test`(C2)에서는
// 건너뛰며, `scripts/hermes/e2e-gate.sh`가 임시 대시보드를 띄우고 환경 변수를 주어 이 시험만 실행한다.

private let e2eEnvironment = ProcessInfo.processInfo.environment
private let e2eEnabled = e2eEnvironment["HEJO_E2E_BASE_URL"] != nil

@Suite("GateE2E(시험 대시보드, 환경 변수가 있을 때만)", .serialized, .enabled(if: e2eEnabled))
struct GateE2ETests {
    private func target() throws -> ConnectionTarget {
        try ConnectionTarget(parsing: try #require(e2eEnvironment["HEJO_E2E_BASE_URL"]))
    }

    @Test("게이트 모드: 비인증은 막히고, 틀린 비밀번호는 거부되고, 로그인하면 고용·전송·이벤트까지 된다")
    func loginHireSendAndStreamEvents() async throws {
        let user = try #require(e2eEnvironment["HEJO_E2E_USER"])
        let password = try #require(e2eEnvironment["HEJO_E2E_PASSWORD"])
        let target = try target()
        let transport = URLSessionTransport()
        let store = InMemoryCredentialStore()
        let connector = HejoConnector(target: target, transport: transport, credentialStore: store)

        // 1) 로그인 전: 게이트가 켜져 있고(auth_required) 비인증·위조 쿠키로는 플러그인을 부를 수 없다.
        let first = await connector.connect()
        guard case .authRequired(let requirement) = first.state else { Issue.record("로그인 전 상태: \(first.state)"); return }
        #expect(requirement.mode == .gatedLogin && requirement.reason == .noCredential)
        let passwordProviders = requirement.providers.filter { $0.supportsPassword }
        guard let provider = passwordProviders.first else { Issue.record("비밀번호 로그인 방식이 있어야 한다"); return }
        do {
            _ = try await PluginClient(baseURL: target.baseURL, credential: nil, transport: transport).health()
            Issue.record("비인증 플러그인 호출이 통과했다")
        } catch HejoError.unauthorized {}
        do {
            _ = try await PluginClient(baseURL: target.baseURL, credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: transport).health()
            Issue.record("발급받지 않은 세션 쿠키가 게이트 모드에서 통과했다")
        } catch HejoError.unauthorized {}

        // 2) 틀린 비밀번호는 자격 문제로 거부된다.
        do {
            _ = try await connector.login(provider: provider.name, username: user, password: "pw_wrong_" + UUID().uuidString)
            Issue.record("틀린 비밀번호로 로그인됐다")
        } catch HejoError.unauthorized {}
        #expect(try store.load() == nil, "실패한 로그인은 저장하지 않는다")

        // 3) 올바른 로그인 → 연결.
        let result = try await connector.login(provider: provider.name, username: user, password: password)
        guard case .connected(let info) = result.state, let clients = result.clients else { Issue.record("로그인 뒤 상태: \(result.state)"); return }
        #expect(info.authMode == .gatedLogin)
        let saved = try store.load()
        guard case .sessionCookie? = saved else { Issue.record("쿠키 인증 정보가 저장돼야 한다"); return }

        // 4) 같은 로그인 쿠키로 플러그인: 고용 → 프로젝트 → 주제 → 이벤트 구독 → 전송.
        let plugin = clients.plugin
        let profile = "e2e-test-" + String(UUID().uuidString.prefix(6)).lowercased()
        let hired = try await plugin.hire(template: "assistant", name: profile, displayName: "E2E")
        #expect(hired.profile.name == profile)
        let project = try await plugin.createProject(name: "e2e", members: [profile], lead: profile)
        let topic = try await plugin.createTopic(projectID: project.id, title: "e2e")
        #expect(topic.flightCode.hasPrefix("HJ"))

        let collector = EventCollector()
        let stream = try await plugin.events(since: nil)
        let reader = Task { for try await event in stream { await collector.add(event) } }
        defer { reader.cancel() }
        try await Task.sleep(nanoseconds: 700_000_000)

        let sent = try await plugin.sendMessage(topicID: topic.id, text: "한 글자로만 답해: 네", to: [profile])
        #expect(sent.deliveries.count == 1 && sent.deliveries.first?.recipientProfile == profile)

        // 시험용 임시 Hermes에는 모델 자격이 없어 답은 실패로 끝날 수 있다. 이 시험은 완료(성공·실패 모두)까지 이벤트가 흐르는지를 본다.
        let completed = await collector.wait(for: "message.completed", timeout: 90)
        let names = await collector.names
        #expect(names.contains("message.created"), "이벤트: \(names)")
        #expect(completed, "message.completed가 오지 않았다: \(names)")

        // 5) 로그인 뒤 목록 조회도 된다(쿠키 인증이 모든 경로에 통한다).
        let projects = try await plugin.projects()
        #expect(projects.items.contains { $0.id == project.id })
    }
}

private actor EventCollector {
    private(set) var names: [String] = []
    func add(_ streamed: StreamedEvent) { names.append(streamed.event.name) }
    func wait(for name: String, timeout: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if names.contains(name) { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return names.contains(name)
    }
}
