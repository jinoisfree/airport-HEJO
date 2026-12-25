// 헤드가 바꾸는 맥 앱 설정의 갈래 사이 약속(계약 6절 **맥 앱 설정**). 모양을 바꾸지 않는다.
import Foundation
import HejoCore

/// 요청 하나를 적용한 결과. `reason`은 경로·주소·비밀이 없는 한국어 한 문장이다.
struct RemoteOutcome: Equatable, Sendable {
    var ok: Bool
    var reason: String?
    static let done = RemoteOutcome(ok: true)
    static func failed(_ reason: String) -> RemoteOutcome { RemoteOutcome(ok: false, reason: reason) }
}

/// 이 맥의 설정 값을 읽고 쓴다(맥 전용 실행 제외).
@MainActor
protocol RemoteValuing: AnyObject {
    /// 계약 표의 key마다 지금 값. 표로 나타낼 수 없는 값은 뺀다.
    func current() -> [String: JSONValue]
    /// 값을 쓰고 다시 읽어 확인한 결과.
    func apply(key: String, value: JSONValue) async -> RemoteOutcome
}

/// 이 맥에서만 하는 실행과 화면 열기. 연결이 끊기는 실행은 결과를 저장해 두고 다시 연결됐을 때 돌려준다.
@MainActor
protocol RemoteActing: AnyObject {
    /// 맡는 key: `app.server_add`·`app.server_switch`·`app.server_remove`·`app.logout`·`app.update`.
    var keys: Set<String> { get }
    /// 실행한다. 바로 알 수 있으면 결과를, 다시 연결돼야 알 수 있으면 실행 전에 저장해 두고 `nil`을 돌려준다. `server`는 요청을 보낸 서버의 주소다.
    func run(key: String, value: JSONValue, revision: Int, server: String) async -> RemoteOutcome?
    /// 그 서버에 다시 연결됐을 때 확정된 결과를 한 번만 돌려준다.
    func settled(server: String) -> [AppSettingsReport.Result]
    /// 설정 화면을 연다. 모르는 이름이면 `false`.
    func open(screen: String) -> Bool
}

/// 이 앱 설치를 가리키는 임의의 값. 처음 쓸 때 만든다.
enum RemoteDevice {
    static let key = "hejo.remoteSettings.deviceID"
    static func id(defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: key), !saved.isEmpty { return saved }
        let made = UUID().uuidString.lowercased()
        defaults.set(made, forKey: key)
        return made
    }
}
