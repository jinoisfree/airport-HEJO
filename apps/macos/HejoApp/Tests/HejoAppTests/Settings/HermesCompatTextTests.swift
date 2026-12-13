import HejoCore
import Testing
@testable import HejoApp

/// HV15-05.T2: 설정 창 연결 탭의 'Hermes 호환' 줄은 `/health`의 `hermes`(계약 6절)를 그대로 옮기고, 맞지 않으면 빠진 항목을 보인다.
@Suite("연결 탭 Hermes 호환 글")
struct HermesCompatTextTests {
    @Test("맞지 않으면 '맞지 않음'과 빠진 항목, 버전을 모르면 버전을 빼고, 옛 플러그인은 알 수 없음")
    func incompatibleShowsMissingItems() {
        let incompatible = HermesCompatibility(status: .incompatible, version: nil,
                                               missing: ["method:session.mutate", "capability:event-replay-v1"])
        #expect(ServerStatusInfo.compatText(incompatible) == "맞지 않음 · 빠짐: method:session.mutate, capability:event-replay-v1")
        #expect(ServerStatusInfo.compatText(HermesCompatibility(status: .ok, version: "1.0.2", missing: [])) == "맞음 · v1.0.2")
        #expect(ServerStatusInfo.compatText(HermesCompatibility(status: .unknown, version: nil, missing: [])) == "확인 전")
        #expect(ServerStatusInfo.compatText(nil) == "알 수 없음(플러그인이 알리지 않음)")
    }

    @Test("게이트가 꺼진 Hermes는 위쪽 막대에 비밀번호 로그인 안내를 보인다")
    func gateOffStatusText() {
        #expect(ConnectionStatusText.make(phase: .disconnected(.passwordLoginRequired)).label == "Hermes 비밀번호 로그인을 켜야 함")
    }
}
