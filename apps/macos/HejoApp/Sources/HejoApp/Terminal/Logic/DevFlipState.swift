// 관제실과 개발실의 면 전환 상태. 그림은 `DevFlipSurface`가 그린다.

/// 채팅 카드의 면: 앞면(관제실 대화)과 뒷면(개발 화면).
enum DevSide: Sendable {
    case tower, dev
}

/// 보이는 면과 회전 단계. 규칙:
/// - 뒤집기는 짝이 있고 쉬는 중일 때만 시작된다. 도는 중에 온 요청은 무시한다.
/// - 내용은 절반 지점에서 바꿔 끼운다. 올라가 있는 면은 언제나 `side` 하나다.
/// - 스스로 뒤집히는 경우는 둘뿐이다(`follow`): 뒷면을 보는데 앞면에 새 요청이 뜨면 앞면으로 오고,
///   그렇게 온 앞면의 요청이 모두 사라지면 뒷면으로 돌아간다. 사용자가 직접 뒤집으면 돌아가지 않는다.
/// - 짝이 사라지거나 주제가 바뀌면 움직임 없이 앞면이 된다.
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
    /// 자동 복귀: 앞면 요청 때문에 앞면으로 왔다. 요청이 모두 사라지면 뒷면으로 돌아간다.
    private(set) var returnsToDev = false
    /// 이미 앞면에서 보였거나 이것 때문에 뒤집은 앞면 요청. 여기에 없는 것이 '새 요청'이다.
    private var seen: Set<String> = []

    /// 도는 동안 입력과 누르기를 받지 않고 내용을 숨긴다.
    var blocksInput: Bool { phase != .resting }

    var canFlip: Bool { paired && phase == .resting }

    /// 지금 올릴 면. 주제나 짝이 바뀐 직후 `sync`가 돌기 전에 그려도 남의 뒷면이 보이지 않게 함께 확인한다.
    func mounted(topicID: String?, paired: Bool) -> DevSide {
        paired && topicID == self.topicID ? side : .tower
    }

    /// 보는 주제와 짝의 유무를 맞춘다. 주제가 바뀌었거나 짝이 없으면 도는 중이라도 즉시 앞면이다.
    /// `paired`가 `nil`이면 고른 주제의 내용이 아직 없다(필터를 바꿔 목록이 비었다). 같은 주제면 보던 면을 그대로 둔다.
    mutating func sync(topicID: String?, paired: Bool?) {
        if paired == nil, topicID == self.topicID || !self.paired {
            settle()
            return
        }
        if topicID != self.topicID || paired != true {
            if phase != .resting { turn += 1 }
            side = .tower
            phase = .resting
            returnsToDev = false
            seen = []
        }
        self.topicID = topicID
        self.paired = paired ?? false
    }

    // 입력 때문에 보류한 앞면 요청도 직접 다른 개발을 고른 순간에는 이미 본 요청이다.
    mutating func markSeen(_ requests: Set<String>) {
        seen = requests
    }

    /// 사용자의 뒤집기 요청. '동작 줄이기'면 회전 없이 바로 바꾼다. 받아들이지 않은 요청은 거짓이다.
    @discardableResult
    mutating func flip(reduceMotion: Bool) -> Bool {
        guard canFlip else { return false }
        returnsToDev = false
        begin(reduceMotion: reduceMotion)
        return true
    }

    /// 앞면 요청(id 집합)을 보고 스스로 뒤집는다. 요청이 바뀌거나 회전이 끝날 때마다 부른다. 뒤집기를 시작했으면 참이다.
    /// `held`는 지금 면을 바꾸면 안 되는 동안이다(시트가 떠 있음 등). 풀린 뒤 다시 불러 판정한다.
    @discardableResult
    mutating func follow(requests: Set<String>, held: Bool, reduceMotion: Bool) -> Bool {
        guard canFlip else { return false }
        switch side {
        case .tower:
            seen = requests
            guard returnsToDev, requests.isEmpty, !held else { return false }
            returnsToDev = false
        case .dev:
            guard !held else { return false }
            let arrived = !requests.isSubset(of: seen)
            seen = arrived ? requests : seen.intersection(requests)
            guard arrived else { return false }
            returnsToDev = true
        }
        begin(reduceMotion: reduceMotion)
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

    private mutating func begin(reduceMotion: Bool) {
        if reduceMotion {
            swapSide()
        } else {
            turn += 1
            phase = .firstHalf
        }
    }

    /// 도는 중이면 남은 회전을 움직임 없이 마친다.
    private mutating func settle() {
        guard phase != .resting else { return }
        if phase == .firstHalf { swapSide() }
        turn += 1
        phase = .resting
    }

    /// 가려진 작업 영역의 회전을 중단하고 늦은 완료를 무효화한다.
    @discardableResult
    mutating func cancel() -> Bool {
        guard phase != .resting else { return false }
        turn += 1
        phase = .resting
        return true
    }

    private mutating func swapSide() {
        side = side == .tower ? .dev : .tower
    }
}
