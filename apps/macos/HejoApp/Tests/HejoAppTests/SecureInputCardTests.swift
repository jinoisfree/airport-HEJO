import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite("보안 입력 카드(75차)")
struct SecureInputCardTests {
    private let now = Date(timeIntervalSince1970: 1_899_996_100)

    private func item(_ id: String = "sin_1", mode: SecureInputMode = .text, expires: Int = 1_899_996_400) -> SecureInputRequest {
        SecureInputRequest(id: id, mode: mode, label: "2단계 인증번호", origin: "https://example.com", expires: expires)
    }

    private func conflict(_ code: String) -> HejoError {
        .conflict(.other, ServerMessage(code: code, message: "m"))
    }

    private func loaded(_ items: [SecureInputRequest]) async -> SecureInputBoard {
        let board = SecureInputBoard()
        await board.refresh(now: now) { items }
        return board
    }

    @Test("보내기 직전에 입력값을 지우고 성공하면 카드가 사라진다")
    func clearsValueBeforeSendingAndRemovesOnEntered() async {
        let request = item()
        let board = await loaded([request])
        board.setValue("000000", for: request)
        var sent: [String] = []
        await board.submit(request, now: now) { id, mode, value in
            #expect(board.value(for: id).isEmpty, "보내는 동안 입력값이 남아 있으면 안 된다")
            #expect(mode == .text)
            sent.append(value)
        }
        #expect(sent == ["000000"])
        #expect(board.items.isEmpty)
        #expect(board.values.isEmpty)
        #expect(board.notice == nil)
    }

    @Test("실패해도 입력값은 남지 않는다")
    func clearsValueOnFailure() async {
        let request = item()
        let board = await loaded([request])
        board.setValue("000000", for: request)
        await board.submit(request, now: now) { _, _, _ in throw URLError(.timedOut) }
        #expect(board.value(for: request.id).isEmpty)
        #expect(board.notice == SecureInputBoard.failedNotice)
        #expect(board.items == [request])
        #expect(!(board.notice ?? "").contains("000000"))
    }

    @Test("결과별 안내와 카드 제거")
    func noticesPerResult() async {
        let cases: [(Error, String?, Bool)] = [
            (conflict("secure_input_stale"), SecureInputBoard.staleNotice, true),
            (conflict("keypad_not_found"), SecureInputBoard.keypadNotFoundNotice, true),
            (HejoError.http(status: 404, ServerMessage(code: "secure_input_not_found", message: "m")), nil, false),
            (conflict("topic_busy"), SecureInputBoard.failedNotice, true)
        ]
        for (error, notice, keepsCard) in cases {
            let request = item(mode: .keypad)
            let board = await loaded([request])
            board.setValue("000000", for: request)
            await board.submit(request, now: now) { _, _, _ in throw error }
            #expect(board.notice == notice, "\(error)")
            #expect(board.items.isEmpty == !keepsCard, "\(error)")
            #expect(board.value(for: request.id).isEmpty)
        }
    }

    @Test("안내는 카드가 목록에서 사라져도 남고 새 요청이 오면 지워진다")
    func noticeSurvivesUntilNewRequest() async {
        let request = item()
        let board = await loaded([request])
        board.setValue("000000", for: request)
        await board.submit(request, now: now) { _, _, _ in throw conflict("secure_input_stale") }
        await board.refresh(now: now) { [] }
        #expect(board.items.isEmpty)
        #expect(board.notice == SecureInputBoard.staleNotice)
        await board.refresh(now: now) { [item("sin_2")] }
        #expect(board.notice == nil)
        #expect(board.items.map(\.id) == ["sin_2"])
    }

    @Test("취소: 성공·404는 카드 제거, 그 밖은 안내")
    func cancelResults() async {
        let request = item()
        var board = await loaded([request])
        board.setValue("000000", for: request)
        var cancelled: [String] = []
        await board.cancel(request) { cancelled.append($0) }
        #expect(cancelled == ["sin_1"] && board.items.isEmpty && board.values.isEmpty)

        board = await loaded([request])
        await board.cancel(request) { _ in
            throw HejoError.http(status: 404, ServerMessage(code: "secure_input_not_found", message: "m"))
        }
        #expect(board.items.isEmpty && board.notice == nil)

        board = await loaded([request])
        await board.cancel(request) { _ in throw URLError(.timedOut) }
        #expect(board.items == [request] && board.notice == SecureInputBoard.failedNotice)
    }

    @Test("목록에서 사라진 카드와 주제 떠남은 입력값을 지운다")
    func removedCardsAndResetDropValues() async {
        let first = item("sin_1"), second = item("sin_2")
        let board = await loaded([first, second])
        board.setValue("000000", for: first)
        board.setValue("000000", for: second)
        await board.refresh(now: now) { [second] }
        #expect(board.values.keys.sorted() == ["sin_2"])
        board.reset()
        #expect(board.items.isEmpty && board.values.isEmpty && board.notice == nil)
    }

    @Test("통신 실패면 보이던 카드를 두고 만료된 카드는 뺀다")
    func refreshFailureKeepsLiveCards() async {
        let live = item("sin_1"), old = item("sin_2", expires: 1_899_996_000)
        let board = await loaded([live, old])
        #expect(board.items == [live])
        await board.refresh(now: now) { throw URLError(.timedOut) }
        #expect(board.items == [live])
        await board.refresh(now: Date(timeIntervalSince1970: 1_899_996_400)) { throw URLError(.timedOut) }
        #expect(board.items.isEmpty)
    }

    @Test("주제를 떠난 뒤 늦게 온 목록은 반영하지 않는다")
    func lateRefreshAfterResetIsIgnored() async {
        let board = SecureInputBoard()
        await board.refresh(now: now) {
            board.reset()
            return [item()]
        }
        #expect(board.items.isEmpty)
    }

    @Test("남은 시간 문구")
    func remainingText() {
        #expect(SecureInputBoard.remainingText(expires: 1_899_996_400, now: now) == "남은 시간 5:00")
        #expect(SecureInputBoard.remainingText(expires: 1_899_996_159, now: now) == "남은 시간 0:59")
        #expect(SecureInputBoard.remainingText(
            expires: 1_899_996_101, now: now.addingTimeInterval(0.5)) == "남은 시간 0:01")
        #expect(SecureInputBoard.remainingText(expires: 1_899_996_100, now: now) == SecureInputBoard.expiredText)
        #expect(SecureInputBoard.remainingText(expires: 1_899_996_000, now: now) == "만료됨")
    }

    @Test("keypad는 숫자만 최대 12자, text는 제어 문자 없이 최대 64자")
    func inputFiltering() async {
        let keypad = item("sin_k", mode: .keypad), text = item("sin_t", mode: .text)
        let board = await loaded([keypad, text])
        board.setValue("00a0-0 0", for: keypad)
        #expect(board.value(for: keypad.id) == "00000")
        board.setValue(String(repeating: "0", count: 20), for: keypad)
        #expect(board.value(for: keypad.id) == String(repeating: "0", count: 12))
        board.setValue("٠٠", for: keypad)
        #expect(board.value(for: keypad.id).isEmpty)
        board.setValue("000\n000", for: text)
        #expect(board.value(for: text.id) == "000000")
        board.setValue(String(repeating: "0", count: 70), for: text)
        #expect(board.value(for: text.id).count == 64)
    }

    @Test("빈 값·만료된 카드는 보내지 않는다")
    func doesNotSendInvalidOrExpired() async {
        let request = item()
        let board = await loaded([request])
        var calls = 0
        await board.submit(request, now: now) { _, _, _ in calls += 1 }
        #expect(calls == 0 && board.items == [request])
        board.setValue("000000", for: request)
        await board.submit(request, now: Date(timeIntervalSince1970: 1_899_996_400)) { _, _, _ in calls += 1 }
        #expect(calls == 0 && board.items.isEmpty && board.values.isEmpty)
    }
}
