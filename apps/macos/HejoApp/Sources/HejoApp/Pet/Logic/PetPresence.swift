// 바깥 펫 숨김 규칙(갈래 P). 터미널 창이 열려 있거나 열리는 중이고 창 안 관제실 칸이 보이면, 관제실 칸 안에 펫이 이미 있으므로
// 바탕화면의 바깥 펫 패널을 0.25초 동안 페이드로 감추고 누름을 통과시킨다. 터미널을 닫으면 다시 페이드로 나타난다.
// 패널은 내리지 않는다(`orderOut` 금지). 세 손가락 탭 허용 판정이 `panel.isVisible`을 쓰기 때문이다. 동작 줄이기에서는 페이드 없이 바로 바꾼다.
// 이 파일은 화면을 모르는 순수 계산만 둔다. 실제 패널 반영은 `PetController`가 한다.
import CoreGraphics
import Foundation

enum PetPresence {
    /// 숨김·보임 페이드 시간(초).
    static let fadeDuration: TimeInterval = 0.25

    /// 라이트는 관제실 그림이 항상 있고, 전체에서만 관제실 칸 설정을 따른다.
    static func hidden(terminalOpen: Bool, controlRoomVisible: Bool, mode: TerminalMode = .full) -> Bool {
        terminalOpen && (mode == .light || controlRoomVisible)
    }

    /// 패널에 입힐 한 번의 바뀜.
    struct Fade: Equatable {
        /// 숨김으로 가는지.
        let hidden: Bool
        /// 목표 불투명도(숨김 0, 보임 1).
        let alpha: CGFloat
        /// 숨김 동안 누름을 통과시킨다(창 머리 누름을 막지 않게).
        let ignoresMouseEvents: Bool
        /// 페이드 시간. 0이면 바로 바꾼다(동작 줄이기).
        let duration: TimeInterval
    }

    /// 지금 목표를 기억해 같은 목표면 다시 페이드하지 않는다. 처음은 보임이다.
    struct State: Equatable {
        private(set) var hidden = false

        /// 새 목표를 받는다. 목표가 바뀌었을 때만 입힐 바뀜을 돌려주고, 같으면 `nil`.
        mutating func update(hidden target: Bool, reducedMotion: Bool) -> Fade? {
            guard target != hidden else { return nil }
            hidden = target
            return Fade(hidden: target, alpha: target ? 0 : 1, ignoresMouseEvents: target,
                        duration: reducedMotion ? 0 : PetPresence.fadeDuration)
        }
    }
}
