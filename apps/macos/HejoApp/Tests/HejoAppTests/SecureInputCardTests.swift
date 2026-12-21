// 보안 입력 카드 화면 규칙(75·83~86차). 목록·전송·안내·폐기 규칙은 SecureInputCenterTests가 맡고,
// 여기서는 그리지 않고 시험할 수 있는 화면 판정(장착 조건, 그림 격자, 가린 선택 개수, 버튼 켜짐)만 본다.
// 기대값의 원본은 docs/api-contract.md 6절 **보안 입력 카드**(그림 숫자판·대기 카드)와 명세 AC-UA-16, plan-83 T83C다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite("보안 입력 카드(75·83~86차)", .serialized)
struct SecureInputCardTests {
    private static let now = Date(timeIntervalSince1970: 1_899_996_100)

    private func item(_ id: String = "sin_1", mode: SecureInputMode = .text, expires: Int = 1_899_996_400,
                      origin: String = "https://example.com", image: Bool = false) -> SecureInputRequest {
        SecureInputRequest(id: id, mode: mode, label: "2단계 인증번호", origin: origin, expires: expires, image: image)
    }

    private static func png() -> Data {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]
        bytes += Array("IHDR".utf8) + [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 0, 0, 0, 0]
        return Data(bytes)
    }

    private static func key(_ index: Int, row: Int, column: Int) -> SecureInputPictureKey {
        SecureInputPictureKey(id: String(format: "%032x", index + 1), row: row, column: column, png: png())!
    }

    private static func keys() -> [SecureInputPictureKey] {
        let positions = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (2, 0), (2, 1), (2, 2), (3, 1)]
        return positions.enumerated().map { key($0.offset, row: $0.element.0, column: $0.element.1) }
    }

    private func loaded(_ items: [SecureInputRequest], _ client: ScriptedSecureInputs = ScriptedSecureInputs())
        async -> (SecureInputCenter, ScriptedSecureInputs) {
        let center = SecureInputCenter()
        center.now = { Self.now }
        center.pollInterval = .seconds(3600)
        client.list = { items }
        center.start(client: client, topicID: "topic_twr")
        let ready = await waitUntil { center.items == items && client.count("list") >= 1 }
        if !ready { Issue.record("첫 목록을 읽지 못했다") }
        return (center, client)
    }

    // MARK: 장착 조건(AC-UA-16)

    @Test("카드는 전체·라이트 모드 구별 없이, 쓰기 가능한 헤드 공간에서 센터가 읽는 주제를 볼 때만 붙는다")
    func mountCondition() {
        // 조건에 모드가 없다: 라이트 모드에서도 같은 판정으로 붙는다.
        #expect(SecureInputCardRules.isMounted(
            isHeadSelected: true, isHeadSpaceReadOnly: false, watchedTopicID: "topic_twr", topicID: "topic_twr"))
        #expect(!SecureInputCardRules.isMounted(
            isHeadSelected: false, isHeadSpaceReadOnly: false, watchedTopicID: "topic_twr", topicID: "topic_twr"))
        #expect(!SecureInputCardRules.isMounted(
            isHeadSelected: true, isHeadSpaceReadOnly: true, watchedTopicID: "topic_twr", topicID: "topic_twr"))
        #expect(!SecureInputCardRules.isMounted(
            isHeadSelected: true, isHeadSpaceReadOnly: false, watchedTopicID: nil, topicID: "topic_twr"))
        #expect(!SecureInputCardRules.isMounted(
            isHeadSelected: true, isHeadSpaceReadOnly: false, watchedTopicID: "topic_other", topicID: "topic_twr"))
    }

    // MARK: 그림 숫자판(T83C)

    @Test("그림 격자: 키를 (줄, 열) 자리에 놓고 마지막 줄은 가운데만 쓴다")
    func pictureGrid() {
        // 받은 순서와 무관하게 자리로 놓는다.
        let keys = Self.keys().reversed()
        let grid = SecureInputCardRules.grid(Array(keys))
        #expect(grid.count == 4 && grid.allSatisfy { $0.count == 3 })
        for row in 0..<3 {
            for column in 0..<3 {
                #expect(grid[row][column]?.row == row && grid[row][column]?.column == column)
            }
        }
        #expect(grid[3][0] == nil && grid[3][2] == nil)
        #expect(grid[3][1]?.id == Self.keys()[9].id)
        #expect(grid.joined().compactMap { $0 }.count == SecureInputPictureKey.count)
        #expect(SecureInputCardRules.isKeySlot(row: 3, column: 1))
        #expect(!SecureInputCardRules.isKeySlot(row: 3, column: 0) && !SecureInputCardRules.isKeySlot(row: 3, column: 2))
        #expect(!SecureInputCardRules.isKeySlot(row: 4, column: 1) && !SecureInputCardRules.isKeySlot(row: 0, column: 3))
    }

    @Test("그림 격자: 같은 자리의 두 번째 키는 덮어쓰지 않는다")
    func pictureGridKeepsFirstAtSamePosition() {
        let first = Self.key(0, row: 1, column: 1), second = Self.key(1, row: 1, column: 1)
        let grid = SecureInputCardRules.grid([first, second])
        #expect(grid[1][1]?.id == first.id)
        #expect(grid.joined().compactMap { $0 }.count == 1)
    }

    @Test("고른 키는 개수만 가린 점으로 보이고 어떤 키인지는 문구에 없다")
    func selectionShownOnlyAsCount() {
        #expect(SecureInputCardRules.dots(selectionCount: 0) == [false, false, false, false, false, false])
        #expect(SecureInputCardRules.dots(selectionCount: 2) == [true, true, false, false, false, false])
        #expect(SecureInputCardRules.dots(selectionCount: 6) == Array(repeating: true, count: 6))
        #expect(SecureInputCardRules.dots(selectionCount: 9).count == 6)
        #expect(SecureInputCardRules.dots(selectionCount: -1) == Array(repeating: false, count: 6))
        #expect(SecureInputCardRules.selectionText(count: 3) == "6자리 중 3자리 고름")
    }

    @Test("선택 문구·점에는 키 ID가 들어가지 않는다")
    func selectionDoesNotRevealKeys() async {
        let request = item("sin_p", mode: .picture)
        let client = ScriptedSecureInputs()
        let keys = Self.keys()
        client.picture = { _ in .keys(keys) }
        let (center, _) = await loaded([request], client)
        await center.loadPicture(request)
        for key in [keys[4], keys[4], keys[9]] { center.select(key.id, for: request) }
        let count = center.selectionCount(for: request.id)
        #expect(count == 3)
        let text = SecureInputCardRules.selectionText(count: count)
        #expect(keys.allSatisfy { !text.contains($0.id) })
        #expect(SecureInputCardRules.dots(selectionCount: count).filter { $0 }.count == 3)
    }

    @Test("보내기는 정확히 여섯 자리에서만, 전송 중·만료면 꺼진다")
    func sendEnabledOnlyAtSix() {
        for count in 0...7 {
            #expect(SecureInputCardRules.canSendPicture(selectionCount: count, sending: false, expired: false) == (count == 6))
        }
        #expect(!SecureInputCardRules.canSendPicture(selectionCount: 6, sending: true, expired: false))
        #expect(!SecureInputCardRules.canSendPicture(selectionCount: 6, sending: false, expired: true))
        #expect(!SecureInputCardRules.canDeletePicture(selectionCount: 0, sending: false, expired: false))
        #expect(SecureInputCardRules.canDeletePicture(selectionCount: 1, sending: false, expired: false))
        #expect(!SecureInputCardRules.canDeletePicture(selectionCount: 3, sending: true, expired: false))
        #expect(!SecureInputCardRules.canDeletePicture(selectionCount: 3, sending: false, expired: true))
    }

    @Test("그림 키 저절로 다시 읽기: 키가 없고 전송·읽기 중이 아니며 직전 실패가 없을 때만")
    func pictureReloadCondition() {
        #expect(SecureInputCardRules.needsPictureLoad(hasKeys: false, sending: false, loading: false, failed: false))
        #expect(!SecureInputCardRules.needsPictureLoad(hasKeys: true, sending: false, loading: false, failed: false))
        #expect(!SecureInputCardRules.needsPictureLoad(hasKeys: false, sending: true, loading: false, failed: false))
        #expect(!SecureInputCardRules.needsPictureLoad(hasKeys: false, sending: false, loading: true, failed: false))
        // 실패 뒤에는 되풀이하지 않는다(다시 불러오기로만).
        #expect(!SecureInputCardRules.needsPictureLoad(hasKeys: false, sending: false, loading: false, failed: true))
    }

    @Test("카드 안 그림 문구: 받음·불러오는 중·불러올 수 없음")
    func pictureStatusText() {
        #expect(SecureInputCardRules.pictureStatus(hasPicture: true, loading: false, failed: false) == .loaded)
        #expect(SecureInputCardRules.pictureStatus(hasPicture: true, loading: true, failed: true) == .loaded)
        #expect(SecureInputCardRules.pictureStatus(hasPicture: false, loading: false, failed: false) == .loading)
        #expect(SecureInputCardRules.pictureStatus(hasPicture: false, loading: true, failed: false) == .loading)
        // 실패 표시가 있으면 새 읽기가 진행 중이어도 실패 문구를 둔다(2초 재조회 때 깜박임 없음).
        #expect(SecureInputCardRules.pictureStatus(hasPicture: false, loading: true, failed: true) == .failed)
        #expect(SecureInputCardRules.pictureStatus(hasPicture: false, loading: false, failed: true) == .failed)
        #expect(SecureInputCardRules.pictureStatusText(.loaded) == nil)
        #expect(SecureInputCardRules.pictureStatusText(.loading) == "그림을 불러오는 중")
        #expect(SecureInputCardRules.pictureStatusText(.failed) == "그림을 불러올 수 없습니다")
    }

    @Test("그림 읽기 실패는 그 카드에만 표시되고 공용 안내를 덮지 않는다")
    func pictureFailureStaysOnCard() async {
        let picture = item("sin_p", mode: .picture), wait = item("sin_w", mode: .wait, image: true)
        let client = ScriptedSecureInputs()
        client.picture = { _ in throw URLError(.timedOut) }
        let (center, _) = await loaded([picture, wait], client)
        await center.loadPicture(picture)
        await center.loadPicture(wait)
        #expect(center.notice == nil)
        for card in [picture, wait] {
            let status = SecureInputCardRules.pictureStatus(
                hasPicture: false, loading: center.loadingPictures.contains(card.id),
                failed: center.pictureFailed(for: card.id))
            #expect(status == .failed)
        }
        #expect(!SecureInputCardRules.needsPictureLoad(
            hasKeys: false, sending: false, loading: false, failed: center.pictureFailed(for: picture.id)))
        // 대기 그림의 주기 재조회는 실패 뒤에도 계속 나가고, 읽는 동안에도 실패 문구가 유지된다.
        let gate = SecureInputGate()
        client.picture = { _ in await gate.wait(); throw URLError(.timedOut) }
        let reload = Task { await center.loadPicture(wait) }
        #expect(await waitUntil { center.loadingPictures.contains(wait.id) })
        #expect(SecureInputCardRules.pictureStatus(
            hasPicture: center.image(for: wait.id) != nil, loading: center.loadingPictures.contains(wait.id),
            failed: center.pictureFailed(for: wait.id)) == .failed)
        gate.open()
        await reload.value
        #expect(client.count("picture:\(wait.id)") == 2)
        #expect(center.pictureFailed(for: wait.id) && center.notice == nil)
        // 다시 불러오기가 성공하면 받음으로 바뀐다.
        let keys = Self.keys()
        client.picture = { _ in .keys(keys) }
        await center.loadPicture(picture)
        #expect(SecureInputCardRules.pictureStatus(
            hasPicture: center.pictureKeys(for: picture.id) != nil, loading: false,
            failed: center.pictureFailed(for: picture.id)) == .loaded)
        #expect(!center.pictureFailed(for: picture.id))
        center.stop()
    }

    @Test("화면을 떠나 그림을 지우면 카드는 남고, 다시 보일 때 키를 새로 받으며 선택은 0개부터다")
    func purgeThenReloadStartsFromZero() async {
        let request = item("sin_p", mode: .picture)
        let client = ScriptedSecureInputs()
        let keys = Self.keys()
        client.picture = { _ in .keys(keys) }
        let (center, _) = await loaded([request], client)
        await center.loadPicture(request)
        for key in keys.prefix(4) { center.select(key.id, for: request) }
        #expect(center.selectionCount(for: request.id) == 4)
        center.purgePictures()
        #expect(center.items == [request])
        #expect(center.pictureKeys(for: request.id) == nil && center.selectionCount(for: request.id) == 0)
        #expect(SecureInputCardRules.needsPictureLoad(
            hasKeys: false, sending: center.sending.contains(request.id),
            loading: center.loadingPictures.contains(request.id), failed: center.pictureFailed(for: request.id)))
        await center.loadPicture(request)
        #expect(center.pictureKeys(for: request.id) == keys)
        #expect(SecureInputCardRules.dots(selectionCount: center.selectionCount(for: request.id)) == Array(repeating: false, count: 6))
        #expect(client.count("picture") == 2)
        center.stop()
    }

    @Test("400 뒤 남은 그림 카드는 키가 비어 다시 읽어야 하고, 다시 읽으면 같은 키가 온다")
    func pictureReloadAfterNotDelivered() async {
        let request = item("sin_p", mode: .picture)
        let client = ScriptedSecureInputs()
        let keys = Self.keys()
        client.picture = { _ in .keys(keys) }
        client.submitKeys = { _, _ in throw HejoError.http(status: 400, ServerMessage(code: "bad_request", message: "m")) }
        let (center, _) = await loaded([request], client)
        await center.loadPicture(request)
        for key in keys.prefix(6) { center.select(key.id, for: request) }
        #expect(SecureInputCardRules.canSendPicture(
            selectionCount: center.selectionCount(for: request.id), sending: false, expired: false))
        await center.submitSelection(request)
        #expect(center.items == [request])
        #expect(center.notice == SecureInputCenter.notDeliveredNotice)
        func needs() -> Bool {
            SecureInputCardRules.needsPictureLoad(
                hasKeys: center.pictureKeys(for: request.id) != nil, sending: center.sending.contains(request.id),
                loading: center.loadingPictures.contains(request.id), failed: center.pictureFailed(for: request.id))
        }
        #expect(needs())
        #expect(center.selectionCount(for: request.id) == 0)
        await center.loadPicture(request)
        #expect(center.pictureKeys(for: request.id) == keys)
        #expect(!needs())
        #expect(client.count("picture") == 2)
    }

    // MARK: 글자·숫자판

    @Test("입력 버튼: 허용 길이·문자를 벗어난 값, 빈 값, 전송 중, 만료면 꺼진다")
    func valueSubmitGate() {
        let invalid: [(SecureInputMode, String)] = [
            (.keypad, "00a0-0 0"), (.keypad, String(repeating: "0", count: 13)), (.keypad, "٠٠"),
            (.text, "000\n000"), (.text, String(repeating: "0", count: 63) + "e\u{301}"),
            (.text, ""), (.keypad, "")
        ]
        for (mode, value) in invalid {
            #expect(!SecureInputCardRules.canSubmitValue(value, mode: mode, sending: false, expired: false), "\(mode)")
        }
        #expect(SecureInputCardRules.canSubmitValue("000000", mode: .keypad, sending: false, expired: false))
        #expect(SecureInputCardRules.canSubmitValue("abc 123", mode: .text, sending: false, expired: false))
        #expect(!SecureInputCardRules.canSubmitValue("000000", mode: .text, sending: true, expired: false))
        #expect(!SecureInputCardRules.canSubmitValue("000000", mode: .text, sending: false, expired: true))
        // 값을 받지 않는 방식은 입력 버튼이 없다(켜지지 않는다).
        #expect(!SecureInputCardRules.canSubmitValue("000000", mode: .picture, sending: false, expired: false))
        #expect(!SecureInputCardRules.canSubmitValue("000000", mode: .wait, sending: false, expired: false))
    }

    @Test("형식 안내는 값을 담지 않는다")
    func formatHintsHaveNoValue() {
        #expect(SecureInputCardRules.formatHint(.keypad) == "숫자 0~9만 1~12자리 입력하세요.")
        #expect(SecureInputCardRules.formatHint(.text) == "제어 문자 없이 1~64자로 입력하세요.")
        #expect(SecureInputCardRules.fieldPrompt(.keypad) == "숫자 입력")
        #expect(SecureInputCardRules.fieldPrompt(.text) == "값 입력")
    }

    // MARK: 공통 머리

    @Test("제목과 출처: 대기 카드는 인증 대기, 출처는 비어도 알린다")
    func titleAndOrigin() {
        #expect(SecureInputCardRules.title(item()) == "보안 입력 · 2단계 인증번호")
        #expect(SecureInputCardRules.title(item(mode: .picture)) == "보안 입력 · 2단계 인증번호")
        #expect(SecureInputCardRules.title(item(mode: .wait)) == "인증 대기 · 2단계 인증번호")
        #expect(SecureInputCardRules.originText("https://example.com") == "https://example.com")
        #expect(SecureInputCardRules.originText("") == "출처를 확인할 수 없습니다")
    }

    @Test("대기 그림은 약 2초마다 다시 읽는다")
    func waitImageInterval() {
        #expect(SecureInputCardRules.imageRefreshInterval == .seconds(2))
    }

    // 옛 SecureInputBoard 시험 중 화면 밖으로 옮겨 간 규칙이 SecureInputCenterTests에 없는 것 하나를 여기서 지킨다.
    @Test("목록을 못 읽으면 보이던 카드를 두고, 만료된 카드는 뺀다")
    func refreshFailureKeepsLiveCards() async {
        let live = item("sin_1"), old = item("sin_2", expires: 1_899_996_200)
        let client = ScriptedSecureInputs()
        let (center, _) = await loaded([live, old], client)
        client.list = { throw URLError(.timedOut) }
        await center.refreshNow()
        #expect(center.items == [live, old])
        center.now = { Date(timeIntervalSince1970: 1_899_996_200) }
        await center.refreshNow()
        #expect(center.items == [live])
        center.stop()
    }
}
