// 헤드 채팅에서 개발하기: 채팅 카드 뒤집기의 상태 기계. 순수 값이라 시험한다(회전 그림은 `DevFlipCard`).

/// 채팅 카드의 면: 앞면(관제실 대화)과 뒷면(개발 화면).
enum DevSide: Sendable {
    case tower, dev
}

/// 보이는 면과 회전 단계. 규칙:
/// - 뒤집기는 짝이 있고 쉬는 중일 때만 시작된다. 도는 중에 온 요청은 무시한다.
/// - 내용은 절반 지점에서 바꿔 끼운다. 올라가 있는 면은 언제나 `side` 하나다.
/// - 스스로 뒤집히지 않는다. 예외로 짝이 사라지거나 주제가 바뀌면 움직임 없이 앞면이 된다.
struct DevFlipState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// 쉬는 중.
        case resting
        /// 앞 절반: 지금 면이 90도까지 돌아 사라진다.
        case firstHalf
        /// 뒤 절반: 바뀐 면이 반대쪽에서 돌아 들어온다.
        case secondHalf
    }

    private(set) var side = DevSide.tower
    private(set) var phase = Phase.resting
    private(set) var topicID: String?
    private(set) var paired = false
    /// 회전 번호. 멈춘 회전의 늦은 완료 알림이 다음 회전을 넘기지 않게 한다.
    private(set) var turn = 0

    /// 도는 동안 입력과 누르기를 받지 않고 내용을 숨긴다.
    var blocksInput: Bool { phase != .resting }

    var canFlip: Bool { paired && phase == .resting }

    /// 지금 올릴 면. 주제나 짝이 바뀐 직후 `sync`가 돌기 전에 그려도 남의 뒷면이 보이지 않게 함께 확인한다.
    func mounted(topicID: String?, paired: Bool) -> DevSide {
        paired && topicID == self.topicID ? side : .tower
    }

    /// 보는 주제와 짝의 유무를 맞춘다. 주제가 바뀌었거나 짝이 없으면 도는 중이라도 즉시 앞면이다.
    mutating func sync(topicID: String?, paired: Bool) {
        if topicID != self.topicID || !paired {
            if phase != .resting { turn += 1 }
            side = .tower
            phase = .resting
        }
        self.topicID = topicID
        self.paired = paired
    }

    /// 뒤집기 요청. '동작 줄이기'면 회전 없이 바로 바꾼다. 받아들이지 않은 요청은 거짓이다.
    @discardableResult
    mutating func flip(reduceMotion: Bool) -> Bool {
        guard canFlip else { return false }
        if reduceMotion {
            swapSide()
        } else {
            turn += 1
            phase = .firstHalf
        }
        return true
    }

    /// 앞 절반이 끝났다: 면을 바꾸고 뒤 절반으로 간다.
    @discardableResult
    mutating func reachHalf(turn: Int) -> Bool {
        guard turn == self.turn, phase == .firstHalf else { return false }
        swapSide()
        phase = .secondHalf
        return true
    }

    /// 뒤 절반이 끝났다.
    @discardableResult
    mutating func finish(turn: Int) -> Bool {
        guard turn == self.turn, phase == .secondHalf else { return false }
        phase = .resting
        return true
    }

    private mutating func swapSide() {
        side = side == .tower ? .dev : .tower
    }
}
