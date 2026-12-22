// T-07a: 통화 상태 → 제목·설명·버튼(그리지 않는 판정).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite("음성 통화 문구")
struct VoiceCallTextTests {
    static func settings(_ auth: String) -> HeadVoice { HeadVoice(profile: "head", ready: false, auth: auth) }

    private static func points(_ auth: String?) -> [String] {
        VoiceCallText.enablePoints(auth.map(settings)).map(\.text)
    }

    @Test("통화 전에는 아무것도 보이지 않는다")
    func idle() { #expect(VoiceCallText.bar(phase: .idle) == nil) }

    @Test("통화 중 상태마다 글자와 버튼이 시안과 같다")
    func inCall() throws {
        let expected: [(VoicePhase, String, [VoiceBarAction])] = [
            (.connecting, "연결하는 중", [.mute, .hangUp]),
            (.listening, "듣는 중", [.deep, .mute, .hangUp]),
            (.thinking(deep: false), "답을 준비하는 중", [.deep, .mute, .hangUp]),
            (.thinking(deep: true), "고급 모델로 생각하는 중", [.cancelTurn, .mute, .hangUp]),
            (.speaking(deep: false), "말하는 중", [.stopSpeaking, .mute, .hangUp]),
            (.speaking(deep: true), "말하는 중", [.stopSpeaking, .mute, .hangUp]),
            (.asking, "화면에서 확인해 주세요", [.mute, .hangUp]),
        ]
        for (phase, title, actions) in expected {
            let bar = try #require(VoiceCallText.bar(phase: phase))
            #expect(bar.title == title && bar.actions == actions && !bar.detail.isEmpty)
            #expect(bar.showsDeepBadge == (phase == .speaking(deep: true)))
        }
    }

    @Test("음소거와 고급은 듣는 중의 안내를 바꾼다")
    func mutedAndDeep() throws {
        let muted = try #require(VoiceCallText.bar(phase: .listening, muted: true))
        #expect(muted.title == "음소거됨" && muted.detail.contains("듣지 못해요") && muted.wave == .still)
        let deep = try #require(VoiceCallText.bar(phase: .listening, deepNext: true))
        #expect(deep.title == "듣는 중" && deep.detail.contains("고급 모델"))
        // 고급을 고른 뒤 새로 말하면 자막이 이어서 보인다.
        let old = VoiceCaption(role: .user, text: "앞서 한 말", final: true)
        let live = VoiceCaption(role: .user, text: "회의 자료", final: false)
        #expect(VoiceCallText.bar(phase: .listening, deepNext: true, caption: old)?.isCaption == false)
        #expect(VoiceCallText.bar(phase: .listening, deepNext: true, caption: live)?.detail == "회의 자료")
    }

    @Test("자막은 지금 말하는 쪽의 말만 한 줄로 보인다")
    func captions() {
        let user = VoiceCaption(role: .user, text: "오늘 일정\n뭐 있어?", final: true)
        let head = VoiceCaption(role: .assistant, text: "회의가 하나 있어요.", final: false)
        #expect(VoiceCallText.bar(phase: .listening, caption: user)?.detail == "오늘 일정 뭐 있어?")
        #expect(VoiceCallText.bar(phase: .listening, caption: head)?.isCaption == false)
        #expect(VoiceCallText.bar(phase: .speaking(deep: false), caption: head)?.detail == "회의가 하나 있어요.")
        #expect(VoiceCallText.bar(phase: .speaking(deep: false), caption: user)?.isCaption == false)
        #expect(VoiceCallText.bar(phase: .thinking(deep: false), caption: user)?.isCaption == true)
        #expect(VoiceCallText.bar(phase: .asking, caption: head)?.isCaption == false)
        let blank = VoiceCaption(role: .user, text: " \n", final: false)
        #expect(VoiceCallText.bar(phase: .listening, caption: blank)?.isCaption == false)
    }

    @Test("설정 필요 다섯 가지는 서로 다른 안내와 알맞은 버튼을 보인다")
    func setupNeeds() throws {
        let bars = try VoiceSetupNeed.allCases.map { try #require(VoiceCallText.bar(phase: .needsSetup($0))) }
        #expect(bars.count == 5 && Set(bars.map(\.title)).count == 5)
        #expect(bars.allSatisfy { $0.actions.last == .dismiss && $0.actions.count >= 2 })
        func bar(_ need: VoiceSetupNeed, open: Bool = false) -> VoiceBarContent? {
            VoiceCallText.bar(phase: .needsSetup(need), canOpenHeadSettings: open)
        }
        #expect(bar(.headMissing)?.actions == [.retry, .dismiss])
        #expect(bar(.headMissing, open: true)?.actions == [.openHeadSettings, .dismiss])
        #expect(bar(.unsupported)?.title == "Hermes 업데이트가 필요해요")
        #expect(bar(.unsupported)?.detail.contains("Hermes 1.0.4 이상") == true)
        #expect(bar(.signIn)?.title.contains("ChatGPT 로그인") == true)
        #expect(bar(.enable)?.actions == [.enable, .dismiss])
        #expect(bar(.microphoneDenied)?.actions.first == .openMicrophoneSettings)
    }

    @Test("실패 다섯 가지는 서로 다른 이유를 보이고, 한도 초과에는 다시 시도를 두지 않는다")
    func failures() throws {
        let bars = try VoiceFailure.allCases.map { try #require(VoiceCallText.bar(phase: .failed($0))) }
        #expect(bars.count == 5 && Set(bars.map(\.title)).count == 5 && Set(bars.map(\.detail)).count == 5)
        #expect(bars.allSatisfy { $0.tone == .error && $0.actions.last == .dismiss })
        #expect(VoiceCallText.bar(phase: .failed(.costProtection))?.title == "요금 보호로 통화를 막았어요")
        #expect(VoiceCallText.bar(phase: .failed(.quota))?.title.contains("ChatGPT 음성 한도") == true)
        #expect(VoiceCallText.bar(phase: .failed(.quota))?.actions == [.dismiss])
        #expect(VoiceCallText.bar(phase: .failed(.connectionLost))?.retryTitle == "다시 연결")
    }

    @Test("어느 안내도 API 키를 추가하라고 하지 않는다")
    func neverSuggestsAPIKey() {
        let phases = VoiceSetupNeed.allCases.map(VoicePhase.needsSetup) + VoiceFailure.allCases.map(VoicePhase.failed)
        for phase in phases {
            let bar = VoiceCallText.bar(phase: phase, settings: Self.settings("subscription"))
            let text = ([bar?.title, bar?.detail].compactMap { $0 } + (bar?.points.map(\.text) ?? [])).joined()
            #expect(!text.contains("API"), "\(phase): \(text)")
        }
    }

    @Test("켜기 안내는 영향 범위·전송·계정·되돌리기를 모두 밝힌다")
    func enableScope() {
        for auth in [nil, "auto", "api_key", "nous", "subscription", "future"] {
            let text = Self.points(auth).joined(separator: "\n")
            #expect(text.contains("다른 Hermes 음성 기능에도 적용"))
            #expect(text.contains("OpenAI로 전송"))
            #expect(text.contains("ChatGPT 계정으로만"))
            #expect(text.contains("되돌릴 수 있어요"))
        }
    }

    @Test("켜기 안내는 지금 계정 방식과 바뀔 방식을 보이고, 모르면 모른다고 한다")
    func enableAccount() {
        #expect(Self.points("api_key").contains { $0.contains("OpenAI API 키 방식") && $0.contains("ChatGPT 계정으로 바뀌어요") })
        #expect(Self.points("nous").contains { $0.contains("Nous 크레딧 방식") && $0.contains("ChatGPT 계정으로 바뀌어요") })
        #expect(Self.points("auto").contains { $0.contains("자동 선택") })
        #expect(!Self.points("subscription").contains { $0.contains("지금") })
        // 아직 읽지 못했거나 모르는 값이면 어느 방식이라고도 하지 않고 원문 값도 보이지 않는다.
        for auth in [nil, "", "future_mode"] {
            let text = Self.points(auth).joined(separator: "\n")
            #expect(text.contains("확인하지 못했어요"))
            #expect(!text.contains("API 키") && !text.contains("Nous") && !text.contains("future_mode"))
        }
    }

    @Test("위쪽 버튼은 통화 중에만 통화 표시로 바뀐다")
    func pill() {
        func title(_ phase: VoicePhase, muted: Bool = false, topic: Bool = true) -> String? {
            VoiceCallText.pill(phase: phase, muted: muted, hasTopic: topic)?.title
        }
        #expect(title(.idle) == nil)
        #expect(VoiceSetupNeed.allCases.allSatisfy { title(.needsSetup($0)) == nil })
        #expect(title(.connecting) == "연결 중" && title(.listening) == "통화 중" && title(.asking) == "통화 중")
        #expect(title(.listening, muted: true) == "음소거됨" && title(.speaking(deep: false), muted: true) == "음소거됨")
        #expect(title(.failed(.connectionLost)) == "통화 끊김" && title(.failed(.quota)) == "통화 안 됨")
        #expect(title(.failed(.quota), topic: false) == nil)
    }

    @Test("통화 종료 기록과 시간 표시")
    func ended() {
        func record(_ duration: TimeInterval, _ reason: VoiceEndReason = .user) -> VoiceEndedRecord {
            VoiceEndedRecord(topicID: "t", endedAt: .now, duration: duration, reason: reason)
        }
        #expect(VoiceCallText.ended(record(192)) == "통화 종료 · 3분 12초")
        #expect(VoiceCallText.ended(record(9.9)) == "통화 종료 · 9초")
        #expect(VoiceCallText.ended(record(180)) == "통화 종료 · 3분")
        #expect(VoiceCallText.ended(record(3900)) == "통화 종료 · 1시간 5분")
        #expect(VoiceCallText.ended(record(0)) == "통화 종료")
        let silent: Set<VoiceEndReason> = [.user, .spoken]
        let reasons = VoiceEndReason.allCases.filter { !silent.contains($0) }.compactMap(VoiceCallText.endReason)
        #expect(silent.allSatisfy { VoiceCallText.endReason($0) == nil })
        #expect(Set(reasons).count == VoiceEndReason.allCases.count - 2)

        let start = Date(timeIntervalSince1970: 0)
        func clock(_ seconds: Double) -> String { VoiceCallText.clock(from: start, to: start.addingTimeInterval(seconds)) }
        #expect(clock(31.8) == "00:31" && clock(605) == "10:05" && clock(3723) == "1:02:03" && clock(-5) == "00:00")
    }
}
