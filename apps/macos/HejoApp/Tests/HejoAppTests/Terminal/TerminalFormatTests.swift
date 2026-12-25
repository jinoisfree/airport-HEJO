// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import Testing
@testable import HejoApp

@Suite struct TerminalFormatTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let seoul = TimeZone(secondsFromGMT: 9 * 3600)!

    // 규칙: 프로젝트 박스 코드는 목록 위치(1부터)로 `G1`, `G2`….
    @Test func gateCodeUsesOneBasedPosition() {
        #expect(TerminalFormat.gateCode(position: 1) == "G1")
        #expect(TerminalFormat.gateCode(position: 12) == "G12")
        #expect(TerminalFormat.gateCode(position: 0) == "G1")
    }

    // 규칙: UTC 시각은 지정한 시간대의 HH:mm으로, 읽지 못하면 nil이다.
    @Test func clockConvertsFromUTC() {
        #expect(TerminalFormat.clock(iso: "2026-12-10T10:21:00Z", timeZone: utc) == "10:21")
        #expect(TerminalFormat.clock(iso: "2026-12-10T10:21:00Z", timeZone: seoul) == "19:21")
        #expect(TerminalFormat.clock(iso: "not a time", timeZone: utc) == nil)
        #expect(TerminalFormat.clock(iso: nil, timeZone: utc) == nil)
    }

    // 규칙: 입국 도장 날짜 줄은 시안과 같은 `10 DEC · 10:21` 모양이다.
    @Test func stampDateMatchesMockupShape() {
        #expect(TerminalFormat.stampDate(iso: "2026-12-10T10:21:00Z", timeZone: utc) == "10 DEC · 10:21")
        #expect(TerminalFormat.stampDate(iso: "2026-03-05T00:05:00Z", timeZone: utc) == "5 MAR · 00:05")
        #expect(TerminalFormat.stampDate(iso: nil) == "")
    }

    // 규칙: 컨텍스트 비율은 서버 percent를 우선하고, 없으면 사용/한도로 계산하며, 알 수 없으면 nil이다(오류가 아니다).
    @Test func contextPercentPrefersServerValue() {
        #expect(TerminalFormat.contextPercent(used: 72_000, limit: 200_000, percent: nil) == 36)
        #expect(TerminalFormat.contextPercent(used: 1, limit: 2, percent: 90) == 90)
        #expect(TerminalFormat.contextPercent(used: nil, limit: 200_000, percent: nil) == nil)
        #expect(TerminalFormat.contextPercent(used: 5, limit: 0, percent: nil) == nil)
        #expect(TerminalFormat.contextPercent(used: 300_000, limit: 200_000, percent: nil) == 100)
    }

    @Test func contextPercentClampsBeforeConvertingToInt() {
        #expect(TerminalFormat.contextPercent(used: Int.max, limit: 1, percent: nil) == 100)
        #expect(TerminalFormat.contextPercent(used: Int.min, limit: 1, percent: nil) == 0)
    }

    @Test func tokensAreAbbreviated() {
        #expect(TerminalFormat.tokens(72_000) == "72K")
        #expect(TerminalFormat.tokens(200_000) == "200K")
        #expect(TerminalFormat.tokens(1_500_000) == "1.5M")
        #expect(TerminalFormat.tokens(850) == "850")
        #expect(TerminalFormat.tokens(nil) == "알 수 없음")
    }

    // 규칙: 직원 색은 프로필 이름으로 항상 같다(실행마다 달라지는 해시를 쓰지 않는다).
    @Test func avatarColorIsStableForAProfile() {
        #expect(AvatarPalette.index(for: "mira") == 1)
        #expect(AvatarPalette.index(for: "nova") == 0)
        #expect(AvatarPalette.index(for: "atlas") == 4)
        #expect(AvatarPalette.initial(for: "atlas") == "A")
        #expect(AvatarPalette.initial(for: "  아틀라스") == "아")
        #expect(AvatarPalette.initial(for: "") == "?")
    }
}
