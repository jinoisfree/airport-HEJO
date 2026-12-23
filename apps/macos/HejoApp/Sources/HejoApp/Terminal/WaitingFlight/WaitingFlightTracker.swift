import Foundation

/// 한 주제의 비행을 정하는 순수 값. 시각은 밖에서 넣는다.
struct WaitingFlightTracker: Equatable, Sendable {
    /// 아직 끝나지 않은 일 하나. 직접·위임·개발로 이어져도 같은 비행이다.
    private struct Flight: Equatable, Sendable {
        let craft: FlightCraft
        var kind: WaitingInput.Kind
        var phase: WaitingInput.Phase
        /// `kind`나 `phase`가 마지막으로 바뀔 때의 답 순번. 이보다 커지면 답이 온 것이다.
        var answerSeq: Int
    }

    /// 지금 그릴 비행. 없으면 비행기가 없다.
    private(set) var playing: WaitingFlightPlaying?
    /// 다음에 `advance`를 불러야 하는 때. 없으면 부를 필요가 없다.
    var nextDeadline: TimeInterval? { [graceEnd, wordFlip, sceneEnd].compactMap { $0 }.min() }
    /// 착륙·실패 장면이 글자판을 넘기기 전이라 앞 단어를 그대로 두어야 하는가.
    var holdsWord: Bool { wordFlip != nil || (graceEnd != nil && playing != nil) }

    private var flight: Flight?
    private var latest = WaitingInput()
    private var visible = false
    /// 사라진 기다림이 돌아오기를 기다리는 끝. 그동안 `flight`를 그대로 둔다.
    private var graceEnd: TimeInterval?
    /// 착륙·실패 장면이 글자판을 넘기는 때.
    private var wordFlip: TimeInterval?
    /// 한 번만 보이는 장면이 끝나는 때.
    private var sceneEnd: TimeInterval?

    mutating func update(_ input: WaitingInput, visible: Bool, now: TimeInterval) {
        advance(now: now)
        latest = input
        self.visible = visible
        switch input.phase {
        case .none: workVanished(now: now)
        case .working, .asking, .reporting: fly(input, now: now)
        case .failed: fail(input, now: now)
        }
    }

    /// 늦게 불려도 지난 전환을 제때 일어난 것으로 처리해, 끝난 장면이 뒤늦게 시작하지 않는다.
    mutating func advance(now: TimeInterval) {
        while let due = nextDeadline, due <= now {
            if graceEnd == due {
                graceEnd = nil
                finish(at: due)
            } else if wordFlip == due {
                wordFlip = nil
            } else {
                clearScene()
                if let flight { show(.working, craft: flight.craft, at: due) }
            }
        }
    }

    // MARK: 전환

    private mutating func fly(_ input: WaitingInput, now: TimeInterval) {
        graceEnd = nil
        let scene: WaitingScene = input.phase == .asking ? .asking : .working
        // 여럿에게 맡긴 일 중 하나가 실패하고 그 보고가 먼저 끝났다. 보이던 실패 장면을 마친 뒤 남은 일로 넘어간다.
        // 사용자의 답이 필요하면 기다리지 않는다.
        if visible, scene == .working, flight != nil, let playing, playing.scene == .failed,
           playing.startedAt + WaitingFlightTiming.failureEnd > now {
            _ = join(input)
            sceneEnd = playing.startedAt + WaitingFlightTiming.failureEnd
            return
        }
        let continuing = flight != nil
        let craft = join(input)
        if !continuing || playing?.scene != scene {
            show(scene, craft: craft, at: now)
        }
    }

    private mutating func fail(_ input: WaitingInput, now: TimeInterval) {
        graceEnd = nil
        let previous = flight?.phase
        if input.kind == .direct {
            // 직접 하던 일의 오류는 오래 남으므로 비행 중이던 것만 한 번 보인다.
            guard let flight else { return }
            if previous == .failed { return endFailure(now: now) }
            self.flight = nil
            if visible { showFailure(craft: flight.craft, at: now, once: true) } else { clearScene() }
            return
        }
        if previous == nil, let playing, playing.scene == .failed {
            // 실패 장면이 끝나기 전에 같은 실패가 돌아왔다. 처음부터 다시 보이지 않는다.
            flight = Flight(craft: playing.craft, kind: input.kind, phase: .failed, answerSeq: input.answerSeq)
            sceneEnd = nil
            return
        }
        let craft = join(input)
        guard previous != .failed else { return }
        if previous != nil, visible {
            showFailure(craft: craft, at: now, once: false)
        } else {
            // 고장 나는 순간을 보지 못했으므로 되돌아와 멈춘 모습으로 둔다.
            show(.failed, craft: craft, at: now - WaitingFlightTiming.failureEnd)
        }
    }

    private mutating func workVanished(now: TimeInterval) {
        guard let flight, graceEnd == nil else { return }
        if flight.phase == .failed || playing?.scene == .failed {
            endFailure(now: now)
        } else if flight.kind == .delegation, flight.phase == .reporting {
            graceEnd = now + WaitingFlightTiming.reappearGrace
            if !visible { clearScene() }
        } else {
            finish(at: now)
        }
    }

    /// 비행을 끝낸다. 보이는 줄에 결과가 실제로 왔을 때만 착륙한다.
    private mutating func finish(at time: TimeInterval) {
        guard let flight else { return }
        self.flight = nil
        let answered = latest.answerSeq > flight.answerSeq
        let arrived = switch flight.kind {
        case .direct: answered
        // 헤드가 정리하던 중에 끝나고 마지막 글이 답일 때만 결과다. 건너뛴 일이나 맡겼다는 답, 멈춘 보고는 결과가 아니다.
        case .delegation: flight.phase == .reporting && answered && latest.answerSeq >= latest.endedSeq
        // 개발은 답이 없어도 반영되면 끝난 것이다. 짝이 풀리기만 했으면 `kind`가 `.development`가 아니다.
        case .development: latest.kind == .development
        }
        guard visible, playing != nil, latest.settled, arrived else { return clearScene() }
        show(.landing, craft: flight.craft, at: time)
        wordFlip = time + WaitingFlightTiming.landingFlip
        sceneEnd = time + WaitingFlightTiming.landingEnd
    }

    /// 실패한 일이 닫혔다. 보이던 장면은 끝까지 보이고 내린다.
    private mutating func endFailure(now: TimeInterval) {
        flight = nil
        guard visible, let playing, playing.startedAt + WaitingFlightTiming.failureEnd > now else { return clearScene() }
        sceneEnd = playing.startedAt + WaitingFlightTiming.failureEnd
    }

    /// 하던 비행에 잇거나 새 비행을 시작하고 그 비행기를 돌려준다.
    private mutating func join(_ input: WaitingInput) -> FlightCraft {
        if let flight, flight.kind == input.kind, flight.phase == input.phase { return flight.craft }
        let craft = flight?.craft ?? FlightCraft.pick(for: input.key)
        flight = Flight(craft: craft, kind: input.kind, phase: input.phase, answerSeq: input.answerSeq)
        return craft
    }

    // MARK: 장면

    private mutating func showFailure(craft: FlightCraft, at time: TimeInterval, once: Bool) {
        show(.failed, craft: craft, at: time)
        wordFlip = time + WaitingFlightTiming.failureFlip
        if once { sceneEnd = time + WaitingFlightTiming.failureEnd }
    }

    private mutating func show(_ scene: WaitingScene, craft: FlightCraft, at time: TimeInterval) {
        clearScene()
        playing = WaitingFlightPlaying(scene: scene, craft: craft, startedAt: time)
    }

    private mutating func clearScene() {
        playing = nil
        wordFlip = nil
        sceneEnd = nil
    }
}

extension FlightCraft {
    /// 같은 값이면 언제나 같은 비행기다(FNV-1a 64비트. Swift의 `hashValue`는 실행마다 달라 쓸 수 없다).
    static func pick(for key: String) -> FlightCraft {
        let hash = key.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return allCases[Int(hash % UInt64(allCases.count))]
    }
}
