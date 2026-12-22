// 스킬 장터의 유일한 상태. 뼈대: M1 갈래가 채운다.
import Foundation
import HejoCore
import Observation

@MainActor
@Observable
final class SkillMarketModel {
    private(set) var state = SkillMarketState()

    @ObservationIgnored var host = SkillMarketHost()
    @ObservationIgnored private var service: (any SkillHubService)?
    @ObservationIgnored private let texts: SkillTextLibrary
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(texts: SkillTextLibrary, defaults: UserDefaults = .standard,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.texts = texts
        self.defaults = defaults
        self.sleep = sleep
    }

    /// 연결이 되거나(값) 끊기면(`nil`) 부른다. `connectionID`는 서버와 로그인이 같으면 같은 값이다.
    func connect(_ service: (any SkillHubService)?, connectionID: String?) { self.service = service }

    /// 장터 화면이 보일 때마다 부른다. 목록을 새로 읽는다(REQ-SM-06).
    func appear() {}

    func send(_ action: SkillMarketAction) {}
}
