// HEJO v1 8단계(갈래 D, F3). ⌥↩(끼워 넣기, `mode: "steer"`)가 실제로 무엇을 하는지에 대한 문구·숨김을 한 곳에서 정한다.
import Foundation

/// `steer`로 보냈을 때 Hermes가 실제로 하는 일. Hermes `display.busy_input_mode`(기본 `interrupt`)에 달려 있어
/// 끼워 넣기가 현재 턴을 끊을 수 있다. 화면 문구는 이 값 하나로만 정한다(문구를 다른 곳에 따로 쓰지 않는다).
enum SteerBehavior: Equatable, Sendable {
    /// 현재 답을 끊지 않고 진행 중인 턴에 끼워 넣는다(실측으로 확인된 때만).
    case steers
    /// 현재 답을 멈추고 새로 시작한다(Hermes 기본 설정).
    case interrupts
    /// 아직 모른다 또는 서버 설정에 따라 다르다.
    case unknown

    /// 앱 전체가 쓰는 값. 실측으로 구현 담당이 확정했다(아래).
    static let current: SteerBehavior = .unknown
    // 실측(8단계 F3, 이 호스트 `busy_input_mode`=steer, 짧은 턴 2개): 끼워 넣은 요청 B가 진행 중인 답 A에 붙었지만 A의 답이 B를 반영하지 않고 끝났다.
    // 끼워 넣기가 보장되지 않아 `.steers`로 말하지 않고, 이 호스트는 `interrupt`도 아니어서 `.interrupts`로 말하지도 않는다.

    /// 끼워 넣기 동작의 이름(보내기 버튼 도움말·⌥↩ 안내에 쓴다).
    var title: String {
        switch self {
        case .steers: return "끼워 넣어 보내기"
        case .interrupts: return "현재 답을 멈추고 새로 시작"
        case .unknown: return "끼워 넣기를 시도"
        }
    }

    /// 덧붙일 주의 문구(없으면 nil).
    var caution: String? {
        self == .unknown ? "현재 답에 반영되지 않을 수 있어요" : nil
    }

    /// 한 줄 도움말용: 이름 + 주의.
    var helpText: String {
        title + (caution.map { " · " + $0 } ?? "")
    }

    /// 진행 중인 주제에서 끼워 넣어 보낸 직후의 전달 상태 문구(이름 뒤에 붙는다).
    var deliveredText: String {
        switch self {
        case .steers: return "진행 중인 답에 끼워 넣었어요"
        case .interrupts: return "현재 답을 멈추고 새로 시작했어요"
        case .unknown: return "끼워 넣기를 시도했어요 (현재 답에 반영되지 않았을 수 있어요)"
        }
    }

    /// 보내기 버튼 도움말에 ⌥↩ 끼워 넣기 안내를 보일지. 모든 값에서 정직한 문구가 있으므로 지금은 항상 보인다.
    /// 끼워 넣기를 아예 감추기로 하면 이 값만 바꾼다(키 동작 자체는 `ComposerKeyPolicy`가 정한다).
    var showsShortcutHint: Bool { true }
}
