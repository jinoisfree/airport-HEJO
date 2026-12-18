import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct VaultApprovalTests {
    @Test func directUnlockDoesNotResolvePendingPayment() async throws {
        let path = "/pending/pnd_payment/respond"
        let payment = Fixture.approval("pnd_payment", topic: "topic_a")
            .replacingOccurrences(of: "\"terminal\"", with: "\"browser_vault\"")
            .replacingOccurrences(of: "\"ls\"", with: "\"payment\"")
        let harness = await TerminalHarness.make { server in
            server.plugin("GET", "/pending", .ok(Fixture.pendingList([payment])))
            server.plugin("POST", path, .ok(#"{"id":"pnd_payment","kind":"approval","state":"resolved","choice":"deny","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
            server.plugin("POST", "/vault") { request in
                switch request.json["action"] {
                case .string("prepare"): return .ok(#"{"ticket":"sample"}"#)
                case .string("unlock"): return .ok(#"{"name":"bitwarden","unlocked":true}"#)
                case .string("sources"):
                    return .ok(#"{"sources":[{"name":"bitwarden","enabled":true,"installed":true,"unlocked":true}]}"#)
                default: return .error(400, code: "invalid_request")
                }
            }
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        let paymentRequest = try #require(model.pendingForSelectedTopic.first)
        model.setDraftText("작성 중")
        let client = try #require(model.pluginClient)
        let vault = VaultCoordinator(client: client, head: nil)
        vault.profile = "atlas"
        let state = VaultSecurityState()
        let marker = "sampleUnlockOnly"
        await state.run(vault, profile: "atlas", change: .unlock(.bitwarden), password: marker)
        #expect(state.errorMessage == nil)
        #expect(state.sources.first?.unlocked == true)
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_payment"])
        #expect(harness.server.sent("POST", path).isEmpty)

        await model.perform(.respondApproval(paymentRequest, .deny))
        #expect(model.pendingForSelectedTopic.isEmpty)
        #expect(model.draft.text == "작성 중")
        let requests = harness.server.requests
        let actions = requests.filter { $0.pluginPath == "/vault" }.map { $0.json["action"] }
        #expect(actions ==
                [.string("prepare"), .string("unlock"), .string("prepare"), .string("sources")])
        let replies = requests.filter { $0.pluginPath.hasSuffix("/respond") }.map(\.pluginPath)
        #expect(replies == [path])
        #expect(harness.server.sent("POST", path).first?.json["choice"] == .string("deny"))
        #expect(harness.server.sent("POST", "/topics/topic_a/messages").isEmpty)
        let leakedIntoURL = requests.contains {
            $0.path.contains(marker) || $0.query.values.contains { $0.contains(marker) }
        }
        #expect(!leakedIntoURL)
        let marked = requests.filter { $0.bodyText.contains(marker) }
        let onlyUnlock = marked.count == 1 && marked.first?.pluginPath == "/vault"
            && marked.first?.json["action"] == .string("unlock")
        #expect(onlyUnlock)
    }

    @Test func chatTextCannotApproveVaultOrPayment() async {
        let text = "금고 요청과 결제를 한 번 승인합니다"
        let messages = "/topics/topic_a/messages"
        let payment = Fixture.approval("pnd_payment", topic: "topic_a")
            .replacingOccurrences(of: "\"terminal\"", with: "\"browser_vault\"")
            .replacingOccurrences(of: "\"ls\"", with: "\"payment\"")
        let harness = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([payment])))
            $0.plugin("POST", messages, .created(Fixture.sendResult(
                message: Fixture.message("msg_u9", seq: 9, user: true, text: text),
                deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "running")])))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        model.setDraftText(text)
        await model.perform(.sendDraft(.queue))
        let sent = harness.server.sent("POST", messages)
        #expect(sent.count == 1)
        #expect(sent.first?.json["text"] == .string(text))
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_payment"])
        #expect(!harness.server.requests.contains {
            $0.path.contains("/vault") || $0.path.hasSuffix("/respond")
        })
    }

    @Test func testPaymentAndVaultRouting() async throws {
        let path = "/pending/pnd_payment/respond"
        let payment = Fixture.approval("pnd_payment", topic: "topic_a")
            .replacingOccurrences(of: "\"terminal\"", with: "\"browser_vault\"")
            .replacingOccurrences(of: "\"ls\"", with: "\"payment\"")
        let harness = await TerminalHarness.make {
            $0.plugin("GET", "/pending", .ok(Fixture.pendingList([payment])))
            $0.plugin("POST", path, .ok(#"{"id":"pnd_payment","kind":"approval","state":"resolved","choice":"allow_once","resolved_by":"user","resolved_at":"2026-01-01T00:15:00Z"}"#))
        }
        defer { harness.cleanup() }
        let model = harness.model
        #expect(await waitUntil { model.pendingForSelectedTopic.count == 1 })
        let request = try #require(model.pendingForSelectedTopic.first)

        // 금고 창 자체는 대역으로 바꿔 실제 창이나 관리자에 접근하지 않는다.
        var openings = 0
        let entry = VaultApprovalEntry(openVault: { openings += 1 })
        entry.openVault()
        #expect(openings == 1)
        #expect(model.pendingForSelectedTopic.map(\.id) == ["pnd_payment"])
        #expect(harness.server.sent("POST", path).isEmpty)

        await model.perform(.respondApproval(request, .allowOnce))
        let posts = harness.server.sent("POST", path)
        #expect(posts.count == 1)
        #expect(posts.first?.json["choice"] == .string("allow_once"))
        #expect(model.pendingForSelectedTopic.isEmpty)
        #expect(openings == 1)
        #expect(!harness.server.requests.contains { $0.path.contains("/vault") })
    }
}
