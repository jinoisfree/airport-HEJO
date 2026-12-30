// 답이 나오는 중에 위로 올려 읽기(S-01·S-02). 사용자가 올린 자리를 앱이 맨 아래로 끌어내리지 않는지 실제 창과 실제 스크롤로 본다.
// 끌려 내려가기는 올린 순간과 예약된 따라가기가 겹칠 때만 나고 앱이 바쁠수록 잦다. 그래서 메인 스레드를 막아 가며 여러 번 되풀이한다.
import AppKit
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct ListFollowTests {
    @Test func leavingBeforeFirstSettleCancelsTheLastMove() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 480))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 5000))
        let anchor = NSView()
        document.addSubview(anchor)
        scroll.documentView = document
        let follow = ListFollow()
        follow.anchor = anchor
        let clip = scroll.contentView
        let end = document.frame.height - clip.bounds.height - ListFollow.bottomPadding
        clip.scroll(to: NSPoint(x: 0, y: end))
        follow.observeOpeningBottom()
        #expect(!follow.leftOpeningBottom)
        clip.scroll(to: NSPoint(x: 0, y: end - 1500))
        #expect(follow.leftOpeningBottom)
        follow.isAway = follow.leftOpeningBottom
        follow.start()
        follow.scrollToBottom()
        #expect(abs(clip.bounds.minY - (end - 1500)) <= 1)
    }

    /// 창보다 긴 진행 중 답. 위로 400pt 올려도 그 행이 보이는 영역에 걸쳐 있어 커진 높이가 바로 반영된다.
    private static let opening = (1...7).map { "\($0)번째 문단 " + text(280) }.joined(separator: "\n\n")

    /// 줄바꿈이 없는 `count`자.
    private static func text(_ count: Int) -> String {
        let sentence = "올려 읽는 동안에도 답은 이어서 자란다는 것을 보는 시험용 문장입니다 "
        return String(String(repeating: sentence, count: count / sentence.count + 1).prefix(count - 1)) + "."
    }

    /// 창보다 긴 답이 진행 중인 주제를 띄운다. `busy`ms씩 메인 스레드를 막기를 되풀이한다(0이면 막지 않는다).
    private func withRunningReply(busy: Int = 0, _ body: (RevealScene) async throws -> Void) async throws {
        try await RevealScene.run(last: [RevealScene.message("tall", seq: 41, text: Self.opening, state: "streaming")]) { scene in
            let load = Task {
                while busy > 0, !Task.isCancelled {
                    usleep(UInt32(busy) * 1000)
                    try? await Task.sleep(for: .milliseconds(7))
                }
            }
            defer { load.cancel() }
            try await body(scene)
        }
    }

    /// 맨 아래로 돌아가 답이 자라게 하고, 따라가기가 시작된 뒤 `round`마다 다른 때(0~90ms)에 돌아온다.
    private func startFollowing(_ scene: RevealScene, round: Int) async throws {
        try scene.scrollToEnd()
        try await Task.sleep(for: .milliseconds(250))
        let start = try #require(scene.metrics)
        scene.delta("tall", Self.text(260))
        try #require(await waitUntil(timeout: .seconds(5)) { (scene.metrics?.top ?? 0) - start.top >= 15 }, "따라가지 않았다: \(start) → \(scene.state)")
        try await Task.sleep(for: .milliseconds(round * 37 % 91))
    }

    /// `duration` 동안 `place`에서 가장 멀어진 자리.
    private func farthest(_ scene: RevealScene, from place: RevealScene.Metrics, for duration: Duration = .milliseconds(600)) async throws -> RevealScene.Metrics {
        var worst = place
        let end = ContinuousClock.now + duration
        _ = try await scene.watch(until: { ContinuousClock.now > end }) { now in
            if abs(now.top - place.top) > abs(worst.top - place.top) { worst = now }
        }
        return worst
    }

    /// 휠을 `amount`pt 굴린다(양수가 위). 목록은 다음 런루프에서 움직인다.
    private func wheel(_ scene: RevealScene, up amount: Int32) throws {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let scroll = try #require(scene.scrollView)
        scroll.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
    }

    // MARK: S-01

    @Test(arguments: [0, 25, 60]) func scrollingUpIsNeverPulledBack(busy: Int) async throws {
        try await withRunningReply(busy: busy) { scene in
            var pulled: [String] = []
            for round in 0..<20 {
                try await startFollowing(scene, round: round)
                let moved = try scene.scrollUp(by: 400)
                scene.delta("tall", Self.text(120))
                let worst = try await farthest(scene, from: moved)
                if abs(worst.top - moved.top) > 1 { pulled.append("\(moved) → \(worst)") }
            }
            #expect(pulled.isEmpty, "20번 중 \(pulled.count)번 끌려갔다: \(pulled)")
        }
    }

    // 휠은 조금씩 여러 번 움직인다. 굴리는 도중에 되돌아가는 것도 잡는다.
    @Test(arguments: [0, 25, 60]) func wheelingUpIsNeverPulledBack(busy: Int) async throws {
        try await withRunningReply(busy: busy) { scene in
            var pulled: [String] = []
            for round in 0..<16 {
                try await startFollowing(scene, round: round)
                scene.delta("tall", Self.text(120))
                var last = try #require(scene.metrics), began = false, returned = false
                for _ in 0..<12 {
                    try wheel(scene, up: 35)
                    try await Task.sleep(for: .milliseconds(8))
                    let now = try #require(scene.metrics)
                    // 첫 휠이 닿기 전의 내려감은 정상적인 따라가기다.
                    if began, now.top > last.top + 1 { returned = true }
                    if now.top < last.top { began = true }
                    last = now
                }
                try #require(began && last.distance > RevealScene.tolerance, "휠로 올라가지 않았다: \(last)")
                let worst = try await farthest(scene, from: last)
                if returned || worst.top > last.top + 1 { pulled.append("\(last) → \(worst)") }
            }
            #expect(pulled.isEmpty, "16번 중 \(pulled.count)번 끌려갔다: \(pulled)")
        }
    }

    // MARK: S-02

    @Test func wheelingKeepsThePlaceAndTheBottomFollowsAgain() async throws {
        try await withRunningReply { scene in
            for _ in 0..<12 { try wheel(scene, up: 35) }
            try #require(await waitUntil { (scene.metrics?.distance ?? 0) > 300 }, "휠로 올라가지 않았다: \(scene.state)")
            try await Task.sleep(for: .milliseconds(200))
            let reading = try #require(scene.metrics)
            scene.delta("tall", Self.text(500))
            let worst = try await farthest(scene, from: reading, for: .seconds(2))
            #expect(abs(worst.top - reading.top) <= 1, "보던 자리를 잃었다: \(reading) → \(worst)")
            let grown = try #require(scene.metrics)
            try #require(grown.height - reading.height >= 100, "글이 늘지 않았다(장면 불성립): \(reading) → \(grown)")

            for _ in 0..<60 where !scene.isAtBottom {
                try wheel(scene, up: -80)
                try await Task.sleep(for: .milliseconds(16))
            }
            try #require(scene.isAtBottom, "휠로 맨 아래까지 내려가지 않았다: \(scene.state)")
            scene.delta("tall", Self.text(300))
            #expect(await waitUntil { (scene.metrics?.height ?? 0) - grown.height >= 60 }, "글이 늘지 않았다(장면 불성립)")
            let after = try await scene.settled()
            #expect(after.distance <= RevealScene.tolerance, "맨 아래로 돌아왔는데 따라가지 않는다: \(after)")
        }
    }

    enum Call: CaseIterable { case ownMessage, pendingCard }

    // 올려 읽는 중에도 내 글과 새 대기 카드는 맨 아래로 가고, 그 뒤 답을 다시 따라간다('맨 아래' 버튼은 `LatestMessageFlowTests`가 본다).
    @Test(arguments: Call.allCases) func ownMessageAndNewCardGoToTheBottom(call: Call) async throws {
        try await withRunningReply { scene in
            let moved = try scene.scrollUp(by: 400)
            scene.delta("tall", Self.text(120))
            let worst = try await farthest(scene, from: moved)
            try #require(abs(worst.top - moved.top) <= 1, "보던 자리를 잃었다: \(moved) → \(worst)")
            switch call {
            case .ownMessage:
                let mine = Fixture.message("mine", seq: 101, user: true, text: "올려 읽다가 보낸 내 글입니다.")
                scene.emit("message.created", #"{"topic_id":"\#(RevealScene.topic)","message":\#(mine),"deliveries":[]}"#)
            case .pendingCard: try await scene.place(.pending)
            }
            #expect(await waitUntil(timeout: .seconds(5)) { scene.isAtBottom }, "맨 아래로 가지 않았다: \(scene.state)")
            let before = try await scene.settled()
            scene.delta("tall", Self.text(300))
            try #require(await waitUntil { (scene.metrics?.height ?? 0) - before.height >= 60 }, "글이 늘지 않았다(장면 불성립)")
            let after = try await scene.settled()
            #expect(after.distance <= RevealScene.tolerance, "다시 따라가지 않는다: \(after)")
        }
    }

    // MARK: 떠남

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    // 늦은 배치로 높이만 늘면 다시 맞추고, 사용자가 위로 올리면 그만둔다.
    // 앱이 아래로 내린 뒤 끝이 아직 먼 것과, 내용이 줄어 당겨진 것은 올린 것이 아니다.
    @Test func followsLateLayoutAndStopsWhenUserScrollsUp() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        let document = FlippedView()
        scroll.documentView = document
        /// 하단 여백 12pt를 뺀 높이를 정한다. 보이는 높이가 300pt라 맨 아래의 위쪽은 `height` − 300이다.
        func resize(_ height: CGFloat) { document.frame = NSRect(x: 0, y: 0, width: 200, height: height + 12) }
        func move(to top: CGFloat) { scroll.contentView.scroll(to: NSPoint(x: 0, y: top)) }
        var top: CGFloat { scroll.contentView.bounds.minY }
        let follow = ListFollow()
        follow.anchor = document
        resize(1000)
        move(to: 700)
        follow.start()
        follow.isAway = false

        resize(1400)
        #expect(!follow.isAway && top == 700)
        follow.scrollToBottom()
        #expect(top == 1100, "늦게 늘어난 높이를 따라가지 않았다")

        move(to: 1080)
        #expect(follow.isAway)
        resize(1500)
        follow.scrollToBottom()
        #expect(top == 1080, "떠난 뒤 내렸다")
        move(to: 1090)
        #expect(follow.isAway, "맨 아래까지 내려오지 않았다")
        move(to: 1192)
        #expect(!follow.isAway, "맨 아래(거리 8pt)로 돌아왔다")

        move(to: 1191)
        #expect(follow.isAway, "거리 9pt")
        resize(1495)
        #expect(!follow.isAway && top == 1191, "움직이지 않고 맨 아래에 닿았다")
        resize(1500)
        follow.isAway = false
        follow.scrollToBottom()
        #expect(!follow.isAway && top == 1200)

        resize(2000)
        move(to: 1300)
        #expect(!follow.isAway, "아래로 내린 것이다")
        move(to: 1700)
        resize(1600)
        scroll.layoutSubtreeIfNeeded()
        #expect(top == 1312 && !follow.isAway, "내용이 줄어 문서 끝으로 당겨졌다: \(top)")
    }
}
