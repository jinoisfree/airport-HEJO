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
        #expect(board.notice == "입력을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다.")
    }

    @Test("숫자판은 버튼 누름까지만 확인한다")
    func keypadSuccess() async {
        let request = item(mode: .keypad)
        let board = await loaded([request])
        board.setValue("000000", for: request)
        await board.submit(request, now: now) { _, _, _ in }
        #expect(board.notice == "숫자 버튼 누름을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다.")
    }

    @Test("실패해도 입력값은 남지 않는다")
    func clearsValueOnFailure() async {
        let request = item()
        let board = await loaded([request])
        board.setValue("000000", for: request)
        await board.submit(request, now: now) { _, _, _ in throw URLError(.timedOut) }
        #expect(board.value(for: request.id).isEmpty)
        #expect(board.notice == "입력됐는지 확인할 수 없습니다. 다시 보내지 마세요.")
        #expect(board.items.isEmpty)
        #expect(!(board.notice ?? "").contains("000000"))
    }

    @Test("결과별 안내와 카드 제거")
    func noticesPerResult() async {
        let cases: [(Error, String)] = [
            (conflict("secure_input_stale"), "입력 대상이 바뀌어 보내지 않았습니다."),
            (conflict("secure_input_rejected"), "입력칸의 제한 때문에 보내지 않았습니다."),
            (conflict("keypad_not_found"), "숫자 버튼을 확인할 수 없어 누르지 않았습니다."),
            (conflict("secure_input_unconfirmed"), SecureInputBoard.unconfirmedNotice),
            (HejoError.http(status: 404, ServerMessage(code: "secure_input_not_found")), SecureInputBoard.unconfirmedNotice),
            (conflict("topic_busy"), SecureInputBoard.unconfirmedNotice),
            (HejoError.decoding("형식 오류"), SecureInputBoard.unconfirmedNotice),
            (CancellationError(), SecureInputBoard.unconfirmedNotice)
        ]
        for (error, notice) in cases {
            let request = item(mode: .keypad)
            let board = await loaded([request])
            board.setValue("000000", for: request)
            await board.submit(request, now: now) { _, _, _ in throw error }
            #expect(board.notice == notice, "\(error)")
            #expect(board.items.isEmpty)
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
        #expect(board.items == [request] && board.notice == "요청이 취소됐는지 확인할 수 없습니다.")
    }

    @Test("전송 중 연타와 늦은 목록, 주제를 다시 열어도 같은 요청은 한 번만 보낸다")
    func submitOnce() async {
        let request = item()
        let closed = ClosedSecureInputs()
        let board = SecureInputBoard(closed: closed)
        await board.refresh(now: now) { [request] }
        board.setValue("000000", for: request)
        var sends = 0
        await board.refresh(now: now) {
            await board.submit(request, now: now) { _, _, _ in
                sends += 1
                #expect(board.items.isEmpty && board.values.isEmpty)
                board.setValue("000000", for: request)
                await board.submit(request, now: now) { _, _, _ in sends += 1 }
                await board.cancel(request) { _ in Issue.record("제출 뒤 취소") }
                throw URLError(.networkConnectionLost)
            }
            return [request]
        }
        #expect(board.items.isEmpty && board.values.isEmpty)
        #expect(board.notice == SecureInputBoard.unconfirmedNotice)
        let reopened = SecureInputBoard(closed: closed)
        await reopened.refresh(now: now) { [request] }
        reopened.setValue("000000", for: request)
        await reopened.submit(request, now: now) { _, _, _ in sends += 1 }
        #expect(reopened.items.isEmpty && reopened.values.isEmpty)
        #expect(sends == 1)
    }

    @Test("새 카드·주제 전환 후 이전 제출 응답으로 안내를 덮어쓰지 않는다")
    func staleResponse() async {
        let request = item(), next = item("sin_2")
        let board = await loaded([request])
        board.setValue("000000", for: request)
        await board.submit(request, now: now) { _, _, _ in
            await board.refresh(now: now) { [request, next] }
            throw URLError(.timedOut)
        }
        #expect(board.items == [next] && board.notice == nil)
        board.setValue("000000", for: next)
        await board.submit(next, now: now) { _, _, _ in board.reset() }
        #expect(board.notice == nil)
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

    @Test("허용 길이·문자를 벗어난 값을 잘라서 보내지 않는다")
    func invalidInputNeverPartiallySent() async {
        let keypad = item("sin_k", mode: .keypad), text = item("sin_t", mode: .text)
        let board = await loaded([keypad, text])
        let cases = [(keypad, "00a0-0 0"), (keypad, String(repeating: "0", count: 13)), (keypad, "٠٠"),
                     (text, "000\n000"), (text, String(repeating: "0", count: 63) + "e\u{301}")]
        for (request, value) in cases {
            board.setValue(value, for: request)
            await board.submit(request, now: now) { _, _, _ in Issue.record("형식 오류인데 전송") }
            #expect(board.items.contains(request))
        }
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
