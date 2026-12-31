// 관제실 칸의 화면 설정(이 Mac 설정, 설정 > 펫). UserDefaults에 두며 인증 정보는 두지 않는다. 작업 head-control-room.
import CryptoKit
import Foundation

/// 관제실 칸을 눌렀을 때 갈 곳.
enum ControlRoomClickTarget: String, CaseIterable, Identifiable, Sendable {
    /// 관제실(헤드와 대화).
    case chat
    /// 관제 기록부(헤드 기억 화면, 설정의 관제 기록부 탭).
    case memory

    var id: String { rawValue }
    var title: String {
        switch self {
        case .chat: "관제실 대화"
        case .memory: "관제 기록부"
        }
    }
}

/// 관제실 칸의 우클릭 바로가기(요구 REQ-TWR-02 AC-05). 처리는 `TerminalModel.perform(_:)`.
enum ControlRoomMenuItem: CaseIterable, Sendable {
    case chat, memory, settings, boxSettings

    var title: String {
        switch self {
        case .chat: "관제실 대화"
        case .memory: "관제 기록부"
        case .settings: "관제실 설정…"
        case .boxSettings: "칸 화면 설정…"
        }
    }
}

/// 관제실 칸 보이기·누르면 갈 곳. 기본은 보이고, 누르면 관제실 대화.
struct ControlRoomPreferences: @unchecked Sendable {
    static let visibleKey = "hejo.controlRoom.visible"
    static let clickTargetKey = "hejo.controlRoom.clickTarget"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 주소·사용자 이름은 저장하지 않고, 서버와 로그인 사용자별로 화면 설정을 나눈다.
    static func topicKey(server: String, user: String, project: String) -> String {
        let scope = [server, user, project].map { "\($0.utf8.count):\($0)" }.joined()
        return "hejo.controlRoom.topic." + Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
    }

    var visible: Bool {
        get { defaults.object(forKey: Self.visibleKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.visibleKey) }
    }

    var clickTarget: ControlRoomClickTarget {
        get { (defaults.string(forKey: Self.clickTargetKey)).flatMap(ControlRoomClickTarget.init(rawValue:)) ?? .chat }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.clickTargetKey) }
    }
}
