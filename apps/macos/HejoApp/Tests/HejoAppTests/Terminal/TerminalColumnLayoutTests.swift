// HEJO v1 10단계 추가 3(갈래 D). 가운데·채팅 너비 분배(순수 계산), 채팅 너비 저장, 창 최소 크기 정책.
import AppKit
import Foundation
import Testing

@testable import HejoApp

@Suite struct TerminalColumnLayoutTests {
    typealias Layout = TerminalColumnLayout

    // 고정 칸 합: 레일과 간격 64 + GATES 216 + 간격 8 + 무빙워크 28 + 간격 8 + 연결선 32 + 여백 24 = 380.
    @Test func fixedWidthIsTheSumOfTheFixedColumns() {
        #expect(Layout.leftInset == 64)
        #expect(Layout.leftOfCenter == 324)
        #expect(Layout.fixedWidth == 380)
        #expect(Layout.chatMinimum == 448)
    }

    // 최소 창 너비 = 고정 칸 + 가운데 최소(측정값) + 채팅 최소 448.
    @Test func minimumWindowWidthIsFixedPlusCenterMinimumPlusChatMinimum() {
        #expect(Layout.minimumWindowWidth == Layout.fixedWidth + Layout.centerMinimum + 448)
        #expect(Layout.minimumWindowWidth == CGFloat(1252))
        #expect(TerminalWindowPolicy.minimumContentSize() == NSSize(width: 1252, height: 680))
    }

    // `minimumContentSize()`는 구성 상수(여백·칸·연결선)의 합과 같다.
    @Test func minimumContentSizeEqualsTheSumOfItsParts() {
        let parts: [CGFloat] = [
            Layout.leftInset, Layout.gatesWidth, Layout.columnGap, Layout.movingWalkWidth, Layout.columnGap,
            Layout.centerMinimum, Layout.connectorWidth, Layout.chatMinimum, Layout.rightInset,
        ]
        let size = TerminalWindowPolicy.minimumContentSize()
        #expect(size.width == parts.reduce(0, +))
        #expect(size.height == TerminalWindowPolicy.minimumContentHeight)
        #expect(size.height == 680)
    }

    // 최소 너비: 채팅 448, 가운데 최소. 활주로 = GATES·무빙워크·가운데.
    @Test func columnsAtMinimumWidth() {
        let columns = Layout.columns(windowWidth: Layout.minimumWindowWidth, chatPreference: nil)
        #expect(columns.chat == 448)
        #expect(columns.center == Layout.centerMinimum)
        #expect(columns.runway == 216 + 8 + 28 + 8 + columns.center)
    }

    // 기본 창(1280): 채팅 448, 가운데 452, 활주로 712(활주로 기준 너비).
    @Test func columnsAtDefaultWidth() {
        let columns = Layout.columns(windowWidth: 1280, chatPreference: nil)
        #expect(columns == Layout.Columns(chat: 448, center: 452))
        #expect(columns.runway == 712)
        #expect(RunwayLayout.baseWidth == 712)
    }

    // 넓은 창: 채팅은 그대로(기본 448)이고 가운데가 는다. 선호 채팅 너비가 있으면 그만큼.
    @Test func columnsAtWideWidth() {
        #expect(Layout.columns(windowWidth: 2000, chatPreference: nil) == Layout.Columns(chat: 448, center: 2000 - 380 - 448))
        #expect(Layout.columns(windowWidth: 2000, chatPreference: 640) == Layout.Columns(chat: 640, center: 2000 - 380 - 640))
    }

    // 최소 제한: 채팅은 448 밑으로, 가운데는 최소 밑으로 가지 않는다(선호값이 커도 가운데가 최소가 되는 곳에서 멈춘다).
    @Test func chatIsClampedBetweenMinimumAndWhatLeavesTheCenterItsMinimum() {
        #expect(Layout.columns(windowWidth: 1500, chatPreference: 100).chat == 448)
        let atMax = Layout.columns(windowWidth: 1500, chatPreference: 9999)
        #expect(atMax.center == Layout.centerMinimum)
        #expect(atMax.chat == 1500 - 380 - Layout.centerMinimum)
        #expect(Layout.maximumChat(windowWidth: 1500) == atMax.chat)
        // 창이 최소보다 좁아도 두 열은 최소 밑으로 가지 않는다(잘릴 뿐이다).
        let tiny = Layout.columns(windowWidth: 900, chatPreference: nil)
        #expect(tiny.chat == 448 && tiny.center == Layout.centerMinimum)
    }

    // 창 크기가 바뀌면 채팅 너비는 유지하고 가운데가 늘고 준다. 가운데가 최소에 닿으면 채팅이 최소까지 준다.
    @Test func resizingKeepsChatThenShrinksItOnceCenterIsAtMinimum() {
        let preference: CGFloat = 520
        var previousCenter: CGFloat = 0
        for width in stride(from: CGFloat(1800), through: 1400, by: -100) {
            let columns = Layout.columns(windowWidth: width, chatPreference: preference)
            #expect(columns.chat == preference, "창 \(width)")
            #expect(columns.center == width - 380 - preference)
            if previousCenter != 0 { #expect(columns.center < previousCenter) }
            previousCenter = columns.center
        }
        // 1324: 가운데 424로 딱 맞는다. 그 아래에서는 채팅이 줄어든다.
        #expect(Layout.columns(windowWidth: 1324, chatPreference: preference) == Layout.Columns(chat: 520, center: 424))
        #expect(Layout.columns(windowWidth: 1300, chatPreference: preference) == Layout.Columns(chat: 496, center: 424))
        #expect(Layout.columns(windowWidth: Layout.minimumWindowWidth, chatPreference: preference) == Layout.Columns(chat: 448, center: 424))
        // 선호값은 따로 있으므로 창을 다시 넓히면 520으로 돌아온다.
        #expect(Layout.columns(windowWidth: 1800, chatPreference: preference).chat == 520)
    }

    // 끌기: 오른쪽으로 끌면 채팅이 줄고 가운데가 는다(맞바뀜). 한도를 넘으면 자른다.
    @Test func draggingSwapsWidthsAndClamps() {
        #expect(Layout.dragged(startChat: 448, translation: -100, windowWidth: 1600) == 548)
        #expect(Layout.dragged(startChat: 548, translation: 60, windowWidth: 1600) == 488)
        #expect(Layout.dragged(startChat: 448, translation: 300, windowWidth: 1600) == 448)
        #expect(Layout.dragged(startChat: 448, translation: -5000, windowWidth: 1600) == Layout.maximumChat(windowWidth: 1600))
        let before = Layout.columns(windowWidth: 1600, chatPreference: 448)
        let after = Layout.columns(windowWidth: 1600, chatPreference: Layout.dragged(startChat: 448, translation: -100, windowWidth: 1600))
        #expect(before.chat + before.center == after.chat + after.center)   // 합은 그대로, 폭만 맞바뀐다
        #expect(after.chat - before.chat == 100 && before.center - after.center == 100)
    }

    // 증가·감소는 24pt씩, 한도에서 멈춘다.
    @Test func nudgeMovesByTwentyFourAndStopsAtTheLimits() {
        #expect(Layout.adjustStep == 24)
        #expect(Layout.nudged(chat: 448, steps: 1, windowWidth: 1600) == 472)
        #expect(Layout.nudged(chat: 472, steps: -1, windowWidth: 1600) == 448)
        #expect(Layout.nudged(chat: 448, steps: -1, windowWidth: 1600) == 448)
        #expect(Layout.nudged(chat: Layout.maximumChat(windowWidth: 1600), steps: 1, windowWidth: 1600) == Layout.maximumChat(windowWidth: 1600))
    }

    // 저장: 값을 쓰고 읽고, 지우면 기본으로. 448 미만·숫자 아님 같은 쓸 수 없는 값은 무시한다.
    @Test func preferencesRoundTripAndIgnoreUnusableValues() {
        let name = "hejo.test.layout." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = TerminalLayoutPreferences(defaults: defaults)
        #expect(store.chatWidth == nil)
        store.chatWidth = 560
        #expect(store.chatWidth == 560)
        #expect(TerminalLayoutPreferences(defaults: defaults).chatWidth == 560)
        store.chatWidth = nil
        #expect(store.chatWidth == nil && defaults.object(forKey: TerminalLayoutPreferences.chatWidthKey) == nil)
        defaults.set(120.0, forKey: TerminalLayoutPreferences.chatWidthKey)
        #expect(store.chatWidth == nil)
        defaults.set("wide", forKey: TerminalLayoutPreferences.chatWidthKey)
        #expect(store.chatWidth == nil)
        #expect(TerminalLayoutPreferences.chatWidthKey == "hejo.terminal.chatWidth")
    }
}
