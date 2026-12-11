// 컨트롤 R1(본문 칩·링크 누르기): 칩은 `onMention`·`onFlight`, 링크는 주입한 열기 함수(기본 브라우저).
import AppKit
import Foundation
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct MarkdownChipTests {
    private final class Log {
        var mentions: [String] = []
        var flights: [String] = []
        var opened: [URL] = []
    }

    private func router(_ log: Log) -> MarkdownLinkRouter {
        MarkdownLinkRouter(onMention: { log.mentions.append($0) }, onFlight: { log.flights.append($0) }, open: { log.opened.append($0) })
    }

    /// 본문 속성 문자열의 링크 주소를 눌린 것으로 처리한다(`Text` 링크 누르기와 같은 경로).
    private func press(_ text: String, linkAt index: Int = 0, _ router: MarkdownLinkRouter) -> Bool {
        let styled = MarkdownStyler.attributed(MarkdownInlineParser.parse(text), bodySize: 13.5, theme: .dark)
        let links = styled.runs.compactMap(\.link)
        return router.handle(links[index])
    }

    // R1: `@직원` 칩을 누르면 직원 이름 조각이 `onMention`으로 간다(`@`는 뺀다).
    @Test func r1_pressingMentionChipCallsOnMentionWithName() {
        let log = Log()
        #expect(press("안녕 @흑우 확인해 줘", router(log)))
        #expect(log.mentions == ["흑우"] && log.flights.isEmpty && log.opened.isEmpty)
        #expect(press("@black-cow 와 @Atlas", linkAt: 1, router(log)))
        #expect(log.mentions == ["흑우", "Atlas"])
    }

    // R1: `HJ001` 칩을 누르면 전체 편명이 `onFlight`으로 간다.
    @Test func r1_pressingFlightChipCallsOnFlightWithCode() {
        let log = Log()
        #expect(press("진행은 HJ001 에서", router(log)))
        #expect(log.flights == ["HJ001"] && log.mentions.isEmpty && log.opened.isEmpty)
        #expect(press("HJ1234.", router(log)))
        #expect(log.flights == ["HJ001", "HJ1234"])
    }

    // R1: http(s) 링크는 열기 함수로, 그 밖의 주소는 열지 않는다.
    @Test func r1_pressingHttpLinkOpensBrowserOnly() {
        let log = Log()
        #expect(press("[문서](https://example.com/doc)", router(log)))
        #expect(log.opened == [URL(string: "https://example.com/doc")!] && log.mentions.isEmpty && log.flights.isEmpty)
        #expect(!router(log).handle(URL(string: "javascript:alert(1)")!))
        #expect(!router(log).handle(URL(string: "hejo-chip://bogus?v=x")!))
        #expect(log.opened.count == 1)
    }

    // R1: 칩 직접 누르기(`press`)와 주소 왕복.
    @Test func r1_chipURLsRoundTripAndPressDispatches() {
        for chip in [MarkdownChip.mention("흑우 a"), .mention("a&b=c"), .flight("HJ108")] {
            #expect(MarkdownLinkRouter.chip(from: MarkdownLinkRouter.url(for: chip)) == chip)
        }
        let log = Log()
        router(log).press(.mention("mira"))
        router(log).press(.flight("HJ002"))
        #expect(log.mentions == ["mira"] && log.flights == ["HJ002"])
    }

    // 보기: 공개 보기가 만들어지고 크기를 가진다(서식 있는 글·큰 글·스트리밍 코드 모두).
    @Test func viewRendersWithoutCrashingForEveryBlockKind() {
        let sources = [MarkdownTestSupport.mockRaw, MarkdownTestSupport.mockExtras, "```swift\nlet a", String(repeating: "가", count: 20_000), ""]
        for source in sources {
            let view = FormattedMessageText(source: source, style: MessageTextStyle(isStreaming: source.hasPrefix("```")),
                                            onMention: { _ in }, onFlight: { _ in })
            let host = NSHostingView(rootView: view.frame(width: 480))
            host.frame = NSRect(x: 0, y: 0, width: 480, height: 10)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width >= 0)
            if !source.isEmpty { #expect(host.fittingSize.height > 10) }
        }
        // 라이트·다크 명시.
        let light = FormattedMessageText(source: "# 제목", style: MessageTextStyle(scheme: .light), onMention: { _ in }, onFlight: { _ in })
        #expect(NSHostingView(rootView: light).fittingSize.height > 0)
        #expect(MessageTextStyle.standard.bodySize == 13.5 && MessageTextStyle.standard.scheme == nil && !MessageTextStyle.standard.isStreaming)
        #expect(!MessageTextStyle.standard.isUser)
    }

    // 사용자 말풍선: `isUser`만 주면 밝은·어두운 팔레트 모두 다크 색표. `scheme`을 주면 그것이 앞선다.
    @Test func userBubbleUsesDarkSchemeOnAnyPalette() {
        let user = MessageTextStyle(isUser: true)
        #expect(user.resolvedScheme(paletteIsDark: false) == .dark)
        #expect(user.resolvedScheme(paletteIsDark: true) == .dark)
        #expect(MessageTextStyle(isUser: true, scheme: .light).resolvedScheme(paletteIsDark: false) == .light)
        #expect(MessageTextStyle.standard.resolvedScheme(paletteIsDark: false) == .light)
        #expect(MessageTextStyle.standard.resolvedScheme(paletteIsDark: true) == .dark)
        let view = FormattedMessageText(source: "**굵게** `코드`", style: user, onMention: { _ in }, onFlight: { _ in })
        #expect(NSHostingView(rootView: view.frame(width: 300)).fittingSize.height > 0)
    }
}
