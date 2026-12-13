import Foundation
import Testing

@testable import HejoCore

@Suite("개인 가계부 명령")
struct FinanceClientTests {
    @Test("월 배분과 전월 복사는 총예산과 별도 명령이다")
    func allocations() {
        let plan = FinanceCommand.allocation(month: "2026-02", salary: "100", allowance: "10",
                                             living: "20", fixed: "0", investment: "70")
        #expect(plan.fields == ["action": "allocation", "month": "2026-02", "salary": "100",
                                "allowance": "10", "living": "20", "fixed": "0", "investment": "70"])
        #expect(FinanceCommand.allocationCopy(month: "2026-03").fields ==
                ["action": "allocation_copy", "month": "2026-03"])
    }

    @Test("카드 설정과 거래의 명시적인 분류 해제 및 실적 제외를 보존한다")
    func cardOptions() {
        let time = "2026-02-01T00:00:00+09:00"
        let account = FinanceCommand.account(name: "카드", kind: .credit, opening: "0", openedAt: time,
                                             closeDay: "31", dueDay: "14", threshold: "100", weekendEarly: true)
        #expect(account.fields["threshold"] == "100")
        #expect(account.fields["weekend_early"] == "true")
        let purchase = FinanceCommand.movement(accountID: "c", kind: .purchase, amount: "25", occurredAt: time,
                                               id: "m", bucket: .unassigned, eligible: false)
        #expect(purchase.fields["bucket"] == "")
        #expect(purchase.fields["eligible"] == "false")
        #expect(FinanceCommand.accountArchive(id: "c").fields == ["action": "account_archive", "id": "c"])
        #expect(FinanceCommand.accountRestore(id: "c").fields == ["action": "account_restore", "id": "c"])
        #expect(FinanceCommand.accountDelete(id: "c").fields == ["action": "account_delete", "id": "c"])
    }

    @Test("배분·실적·질문·연결 상태를 구분하고 알 수 없는 행도 보존한다")
    func workspaceSnapshot() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, """
        {"rows":[{"type":"allocation","living_used":"22"},{"type":"benefit","remaining":"15"},
        {"type":"question","id":"d"},{"type":"connection","status":"review"},{"type":"future"}]}
        """))
        let response = try await client.finance(.snapshot())
        let rows = response.assetRows
        #expect(rows[.allocation]?.first?["living_used"] == "22")
        #expect(rows[.benefit]?.first?["remaining"] == "15")
        #expect(rows[.question]?.first?["id"] == "d")
        #expect(rows[.connection]?.first?["status"] == "review")
        #expect(response.rows.last?["type"] == "future")
    }

    @Test("질문 수만 조회하고 이체 응답에는 출금 은행을 지정한다")
    func questions() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, #"{"rows":[{"type":"question_count","count":"0"}]}"#))
        let result = try await client.finance(.questionCount)
        #expect(result.assetRows[.questionCount]?.first?["count"] == "0")
        #expect(server.requests.first?.bodyJSON == .object(["action": .string("question_count")]))
        #expect(FinanceCommand.answer(id: "d", answer: .refund).fields ==
                ["action": "answer", "id": "d", "answer": "refund"])
        #expect(FinanceCommand.answer(id: "d", answer: .transfer, accountID: "b").fields ==
                ["action": "answer", "id": "d", "answer": "transfer", "account_id": "b"])
    }

    @Test("가져오기 미리보기와 적용은 같은 내용을 보내고 적용에만 선택 행을 명시한다")
    func imports() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, #"{"rows":[{"type":"import","index":"0","status":"new"}]}"#))
        let csv = "occurred_at,kind,amount\n2026-01-01T12:00:00+09:00,deposit,100\n"
        let content = Data(csv.utf8).base64EncodedString()
        let result = try await client.finance(.importPreview(accountID: "b", format: .csv, content: content))
        #expect(result.assetRows[.importRow]?.first?["status"] == "new")
        server.stub(.json(400, #"{"error":{"code":"invalid_request","message":"선택 오류"}}"#))
        await #expect {
            _ = try await client.finance(.importApply(accountID: "b", format: .csv, content: content, indices: [0, 2]))
        } throws: { error in
            if case .invalidRequest? = error as? HejoError { return true }
            return false
        }
        #expect(server.requests.map(\.bodyJSON) == [
            .object(["action": .string("import_preview"), "account_id": .string("b"),
                     "format": .string("csv"), "content": .string(content)]),
            .object(["action": .string("import_apply"), "account_id": .string("b"),
                     "format": .string("csv"), "content": .string(content), "indices": .string("0,2")]),
        ])
    }

    @Test("중복 확인과 해제는 알림을 대상으로 하고 수입 분류는 입금을 대상으로 한다")
    func bankCommands() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let commands: [FinanceCommand] = [
            .duplicate(id: "i", peerID: "m"), .unduplicate(id: "i"),
            .income(id: "m", kind: .salary), .income(id: "m", kind: .other),
            .income(id: "m", kind: .unclassified),
        ]
        for command in commands {
            server.stub(.json(200, #"{"rows":[]}"#))
            let result = try await client.finance(command)
            #expect(result.rows.isEmpty)
        }
        #expect(server.requests.map(\.bodyJSON) == [
            .object(["action": .string("duplicate"), "id": .string("i"), "peer_id": .string("m")]),
            .object(["action": .string("unduplicate"), "id": .string("i")]),
            .object(["action": .string("income"), "id": .string("m"), "income_kind": .string("salary")]),
            .object(["action": .string("income"), "id": .string("m"), "income_kind": .string("other")]),
            .object(["action": .string("income"), "id": .string("m"), "income_kind": .string("unclassified")]),
        ])
    }

    @Test("수입 분류 거부를 호출자에게 전달한다")
    func rejectedIncome() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(400, #"{"error":{"code":"invalid_request","message":"분류할 수 없는 입금입니다."}}"#))
        await #expect {
            _ = try await client.finance(.income(id: "m", kind: .salary))
        } throws: { error in
            if case .invalidRequest? = error as? HejoError { return true }
            return false
        }
    }

    @Test("출처와 실제 은행을 구분하고 중복 후보와 월 수입을 보존한다")
    func bankSnapshot() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, """
        {"rows":[{"type":"inbox","id":"i","source":"토스","bank":"신한은행","direction":"deposit"},
        {"type":"duplicate_candidate","id":"i","peer_id":"m"},
        {"type":"movement","id":"m","kind":"deposit","income_kind":"salary"},
        {"type":"asset_summary","salary":"300000","other_income":"0","income":"300000","unclassified":"500"}]}
        """))
        let response = try await client.finance(.snapshot())
        let assets = response.assetRows
        #expect(assets[.inbox]?.first?["source"] == "토스")
        #expect(assets[.inbox]?.first?["bank"] == "신한은행")
        #expect(assets[.inbox]?.first?["direction"] == "deposit")
        #expect(assets[.duplicateCandidate]?.first?["id"] == "i")
        #expect(assets[.duplicateCandidate]?.first?["peer_id"] == "m")
        #expect(assets[.movement]?.first?["income_kind"] == "salary")
        #expect(assets[.assetSummary]?.first?["salary"] == "300000")
        #expect(assets[.assetSummary]?.first?["other_income"] == "0")
        #expect(assets[.assetSummary]?.first?["income"] == "300000")
        #expect(assets[.assetSummary]?.first?["unclassified"] == "500")
    }

    @Test("계좌와 복합 구매는 지정한 선택 필드만 문자열로 전송한다")
    func assetWrites() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let time = "2026-01-01T00:00:00+09:00"
        server.stub(.json(200, #"{"rows":[]}"#))
        _ = try await client.finance(.account(name: "카드", kind: .credit, opening: "0",
                                              openedAt: time, closeDay: "31", dueDay: "14"))
        server.stub(.json(200, #"{"rows":[]}"#))
        _ = try await client.finance(.movement(accountID: "c", kind: .purchase, amount: "8400",
                                               occurredAt: time, installments: "3", pointsID: "p",
                                               pointsAmount: "600", inboxID: "i"))
        #expect(server.requests.map(\.bodyJSON) == [
            .object(["action": .string("account"), "name": .string("카드"), "kind": .string("credit"),
                     "opening": .string("0"), "opened_at": .string(time),
                     "close_day": .string("31"), "due_day": .string("14")]),
            .object(["action": .string("movement"), "account_id": .string("c"), "kind": .string("purchase"),
                     "amount": .string("8400"), "occurred_at": .string(time), "installments": .string("3"),
                     "points_id": .string("p"), "points_amount": .string("600"), "inbox_id": .string("i")]),
        ])
    }

    @Test("연결과 삭제에는 이동 식별자를 쓰고 대조에는 두 잔액을 구분한다")
    func maintenance() {
        #expect(FinanceCommand.link(id: "a", peerID: "b").fields == ["action": "link", "id": "a", "peer_id": "b"])
        #expect(FinanceCommand.unlink(id: "a").fields == ["action": "unlink", "id": "a"])
        #expect(FinanceCommand.movementDelete(id: "a").fields == ["action": "movement_delete", "id": "a"])
        let command = FinanceCommand.reconcile(accountID: "bank", actual: "0", expected: "9007199254740993")
        #expect(command.fields == ["action": "reconcile", "account_id": "bank",
                                   "actual": "0", "expected": "9007199254740993"])
    }

    @Test("혼합 조회에서 기존 행과 자산 행을 모두 유지하고 청구 순서를 보존한다")
    func assetSnapshot() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, """
        {"rows":[{"type":"summary","currency":"USD"},{"type":"account","balance":"300"},
        {"type":"movement","kind":"adjustment","delta":"-1"},{"type":"candidate","peer_id":"b"},
        {"type":"asset_summary","net":"-20"},{"type":"due","installment":"1"},{"type":"due","installment":"2"}]}
        """))
        let response = try await client.finance(.snapshot(month: "2026-01"))
        let assets = response.assetRows
        #expect(response.rows.first?["currency"] == "USD")
        #expect(assets[.account]?.first?["balance"] == "300")
        #expect(assets[.movement]?.first?["delta"] == "-1")
        #expect(assets[.candidate]?.first?["peer_id"] == "b")
        #expect(assets[.assetSummary]?.first?["net"] == "-20")
        #expect(assets[.due]?.compactMap { $0["installment"] } == ["1", "2"])
    }

    @Test("가계부를 다시 조회하면 직전 응답을 재사용하지 않는다")
    func freshSnapshot() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        let fields = ["action": "snapshot", "month": "2026-01"]
        server.stub(.json(200, #"{"rows":[{"type":"summary","currency":"USD","total":"9007199254740993"}]}"#))
        let first = try await client.finance(fields)
        #expect(first.rows == [["type": "summary", "currency": "USD", "total": "9007199254740993"]])

        server.stub(.json(200, #"{"rows":[]}"#))
        let second = try await client.finance(fields)
        #expect(second.rows.isEmpty)
        #expect(server.requests.count == 2)
    }

    @Test("숫자로 들어온 금액은 문자열 계약 위반으로 처리한다")
    func invalidAmount() async throws {
        let server = MockServer()
        let client = PluginClient(transport: server.transport)
        server.stub(.json(200, #"{"rows":[{"type":"transaction","amount":8400}]}"#))
        await #expect {
            _ = try await client.finance(["action": "snapshot"])
        } throws: { error in
            if case .decoding? = error as? HejoError { return true }
            return false
        }
    }
}
