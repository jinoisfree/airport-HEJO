// 기존 hejo 저장소 @ 79eb75a 의 펫 시간표·자세 표를 literal 기대값으로 옮긴 시험(원본 Sources/PetAnimation.swift 값).
import CoreGraphics
import Foundation
import Testing
@testable import HejoApp

@Suite struct PetAnimationTimelineTests {
    // 규칙: 자세 번호(행)는 원본 표와 같다(쉬기 0, 오른쪽 1, 왼쪽 2, 손 흔들기 3, 점프 4, 오류 5, 허락 대기 6, 작업 중 7, 답 대기 8).
    @Test func animationRowsMatchOriginalTable() {
        #expect(PetAnimation.allCases.map(\.rawValue) == [0, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(PetAnimation.waiting.name == "승인 대기 · 폰 흔들기")
        #expect(PetAnimation.replyWaiting.name == "응답 대기 · 컴퓨터")
    }

    // 규칙: 작업 상태 → 자세 행(작업 중 7, 허락 대기 6, 응답 3, 오류 5, 나머지 0).
    @Test func workStateRows() {
        #expect(PetWorkState.running.row == 7)
        #expect(PetWorkState.waiting.row == 6)
        #expect(PetWorkState.responded.row == 3)
        #expect(PetWorkState.failed.row == 5)
        for state in [PetWorkState.idle, .interrupted, .unknown] { #expect(state.row == 0) }
    }

    // 규칙: 프레임 길이 표(초)가 원본과 같다. 각 단계 한가운데 시각이 그 단계의 열을 돌려준다.
    private static let table: [(PetAnimation, [Double])] = [
        (.idle, [1.68, 0.66, 0.66, 0.84, 0.84, 1.92]),
        (.right, [0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.22]),
        (.left, [0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.22]),
        (.waving, [0.14, 0.14, 0.14, 0.28]),
        (.jumping, [0.14, 0.14, 0.14, 0.14, 0.28]),
        (.failed, [0.14, 0.14, 0.14, 0.14, 0.14, 0.14, 0.14, 0.24]),
        (.waiting, [0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.12, 0.12]),
        (.running, [0.12, 0.12, 0.12, 0.12, 0.12, 0.22]),
        (.replyWaiting, [0.15, 0.15, 0.15, 0.15, 0.15, 0.28]),
    ]

    @Test func frameLengthsMatchOriginalTable() {
        for (animation, durations) in Self.table {
            var start = 0.0
            for (column, duration) in durations.enumerated() {
                let frame = PetAnimationTimeline.frame(for: animation, elapsed: start + duration / 2)
                #expect(frame == PetAnimationFrame(row: animation.rawValue, column: column), "\(animation) column \(column)")
                start += duration
            }
        }
    }

    // 규칙: 짧은 동작은 세 바퀴 돌고 쉬기로 돌아간다. 허락 대기·답 대기·반복 요청은 계속 돈다.
    @Test func transientActionsReturnToIdleAfterThreePasses() {
        let jumpCycle = 0.84
        #expect(PetAnimationTimeline.frame(for: .jumping, elapsed: jumpCycle * 3 - 0.01).row == 4)
        #expect(PetAnimationTimeline.frame(for: .jumping, elapsed: jumpCycle * 3 + 0.01).row == 0)
        #expect(PetAnimationTimeline.frame(for: .waving, elapsed: 0.7 * 3 + 0.01).row == 0)
        #expect(PetAnimationTimeline.frame(for: .waiting, elapsed: 100).row == 6)
        #expect(PetAnimationTimeline.frame(for: .replyWaiting, elapsed: 100).row == 8)
        #expect(PetAnimationTimeline.frame(for: .jumping, elapsed: 100, loop: true).row == 4)
    }

    // 규칙: 동작 줄이기에서는 어떤 시각에도 첫 열에 멈춘다.
    @Test func reducedMotionStopsOnFirstColumn() {
        for animation in PetAnimation.allCases {
            for elapsed in [0.0, 0.5, 3.3, 99] {
                #expect(PetAnimationTimeline.frame(for: animation, elapsed: elapsed, reducedMotion: true) == PetAnimationFrame(row: animation.rawValue, column: 0))
            }
        }
        #expect(PetAnimationTimeline.dozeFrame(elapsed: 3, reducedMotion: true) == PetAnimationFrame(row: 11, column: PetAnimationTimeline.dozeStill))
    }

    // 규칙: 졸기 단계 표(그림, 초, z 개수)가 원본과 같다. 한 바퀴 5.82초.
    @Test func dozeStepsMatchOriginalTable() {
        let expected: [(Int, Double, Int)] = [
            (0, 0.900, 0), (1, 0.450, 0),
            (2, 0.600, 1), (3, 0.200, 1), (4, 0.440, 1), (3, 0.200, 1),
            (2, 0.600, 2), (3, 0.200, 2), (4, 0.440, 2), (3, 0.200, 2),
            (2, 0.600, 3), (3, 0.200, 3), (4, 0.440, 3), (3, 0.200, 3),
            (1, 0.150, 0),
        ]
        let actual = PetAnimationTimeline.dozeSteps
        #expect(actual.count == expected.count)
        for (a, e) in zip(actual, expected) { #expect(a.image == e.0 && a.seconds == e.1 && a.zs == e.2) }
        #expect(abs(PetAnimationTimeline.dozeCycle - 5.82) < 1e-9)
        #expect(PetAnimationTimeline.dozeRow == 11)
        #expect(PetAnimationTimeline.dozeStill == 10)   // 마지막으로 '두 눈 감음(2)' 그림인 단계(z 세 개)
        #expect(PetAnimationTimeline.dozeFrame(elapsed: 0.1) == PetAnimationFrame(row: 11, column: 0))
        #expect(PetAnimationTimeline.dozeFrame(elapsed: 1.0) == PetAnimationFrame(row: 11, column: 1))
        #expect(PetAnimationTimeline.dozeZs(column: 2).count == 1)
        #expect(PetAnimationTimeline.dozeZs(column: 10).count == 3)
        #expect(PetAnimationTimeline.dozeZs(column: 0).isEmpty)
    }

    // 규칙: 8방향 따라보기는 위쪽이 0번이고 시계 방향 22.5° 간격이다(행 9는 0~7번, 행 10은 8~15번).
    @Test func lookFrameDirections() {
        let origin = CGPoint(x: 100, y: 100)
        func look(_ dx: CGFloat, _ dy: CGFloat) -> PetAnimationFrame? {
            PetAnimationTimeline.lookFrame(from: origin, toward: CGPoint(x: origin.x + dx, y: origin.y + dy))
        }
        #expect(look(0, 50) == PetAnimationFrame(row: 9, column: 0))     // 위
        #expect(look(50, 0) == PetAnimationFrame(row: 9, column: 4))     // 오른쪽
        #expect(look(0, -50) == PetAnimationFrame(row: 10, column: 0))   // 아래
        #expect(look(-50, 0) == PetAnimationFrame(row: 10, column: 4))   // 왼쪽
        #expect(look(0.5, 0.5) == nil)                                   // 거의 같은 자리면 바꾸지 않는다
    }

    // 규칙: 따라보는 방향이 경계 근처에서 흔들려도 ±13.25° 안에서는 이전 방향을 지킨다.
    @Test func lookFrameHysteresis() {
        let origin = CGPoint.zero
        let up = PetAnimationFrame(row: 9, column: 0)
        // 위에서 12° 돌아간 점: 이전 방향 유지.
        let near = CGPoint(x: 100 * sin(12 * Double.pi / 180), y: 100 * cos(12 * Double.pi / 180))
        #expect(PetAnimationTimeline.lookFrame(from: origin, toward: near, previous: up) == up)
        // 14° 돌아간 점: 다음 방향(1번).
        let far = CGPoint(x: 100 * sin(14 * Double.pi / 180), y: 100 * cos(14 * Double.pi / 180))
        #expect(PetAnimationTimeline.lookFrame(from: origin, toward: far, previous: up) == PetAnimationFrame(row: 9, column: 1))
    }

    // 규칙: 끌기 방향은 가로 이동량으로 정하고, 0.5pt 미만이면 이전 방향을 쓴다.
    @Test func dragDirection() {
        #expect(PetAnimationTimeline.dragAnimation(horizontalDelta: -3) == .left)
        #expect(PetAnimationTimeline.dragAnimation(horizontalDelta: 3) == .right)
        #expect(PetAnimationTimeline.dragAnimation(horizontalDelta: 0.2, previous: .left) == .left)
    }
}
