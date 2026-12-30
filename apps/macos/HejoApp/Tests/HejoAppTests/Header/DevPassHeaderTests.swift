// 헤드 채팅에서 개발하기: DEV PASS 머리(DevPassHeader)와 주제 목록의 상태 단어. 실제로 그려 잰 크기·화소와 표시 규칙으로 단정한다.
// 기대값은 확정 시안(머리 카드 A)과 수락 기준 AC-10·11·18·23이다. 시험 이름은 `dp_`로 시작한다.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct DevPassHeaderTests {
    static let narrow: CGFloat = 448
    static let wide: CGFloat = 644
    static let statuses: [DevStatus] = [.boarding, .paging, .departed, .delayed]
    static let longTitle = String(repeating: "아주 긴 개발 제목 ", count: 12)

    private func link(
        title: String = "답 복사 버튼 추가", attention: DevAttention? = nil, stage: DevStage = .plan, status: DevStatus = .boarding
    ) -> DevLink {
        DevLink(
            jobID: "job_a", topicID: "topic_dev", flight: "HJ042", title: title, lead: "devlead",
            attention: attention, stage: stage, status: status)
    }

    private func header(_ link: DevLink, side: DevSide = .tower) -> DevPassHeader {
        DevPassHeader(link: link, side: side, onFlip: {})
    }

    private func render(_ link: DevLink, side: DevSide = .tower) throws -> RGBAImage {
        try #require(HeaderProbe.render(header(link, side: side), width: Self.narrow, height: BoardingPassMetrics.headerHeight))
    }

    /// 칸 안에서 `color`와 같은 화소 수.
    private func count(_ color: UInt32, in image: RGBAImage, x: Range<Int>, y: Range<Int>) -> Int {
        var total = 0
        for row in y { for column in x where RGBAImage.close(image.rgb(column, row), color, tolerance: 6) { total += 1 } }
        return total
    }

    /// 칸 안에서 두 그림이 다른 화소 수.
    private func differences(_ a: RGBAImage, _ b: RGBAImage, x: Range<Int>, y: Range<Int>) -> Int {
        var total = 0
        for row in y { for column in x where !RGBAImage.close(a.rgb(column, row), b.rgb(column, row)) { total += 1 } }
        return total
    }

    // MARK: 높이와 너비(AC-11)

    @Test func dp_heightEqualsBoardingPassAndStaysUnderLimit() {
        #expect(DevPassMetrics.contentHeight == BoardingPassMetrics.ticketHeight)
        for width in [Self.narrow, Self.wide, 1200] {
            let base = HeaderProbe.fittingHeight(of: HeaderSample.header(), width: width)
            for side in [DevSide.tower, .dev] {
                for status in Self.statuses {
                    for title in ["짧은 제목", Self.longTitle] {
                        for dark in [true, false] {
                            let view = header(link(title: title, attention: .start, status: status), side: side)
                            let height = HeaderProbe.fittingHeight(of: view, width: width, dark: dark)
                            #expect(height == base, "너비 \(width), \(status): \(height) ≠ \(base)")
                            #expect(height <= BoardingPassMetrics.maxHeaderHeight)
                        }
                    }
                }
            }
        }
    }

    // 깜빡이는 동안(동작 줄이기 꺼짐)에도 높이가 같다.
    @Test func dp_breathingLineKeepsHeight() {
        for reduce in [true, false] {
            let line = DevPassProgressLine(stage: .build, status: .boarding, tint: .green).environment(\.hejoReduceMotion, reduce)
            #expect(HeaderProbe.fittingHeight(of: line, width: 300) == DevPassMetrics.segmentHeight)
        }
    }

    @Test func dp_narrowHeaderDoesNotOverflowOrTakeSpareHeight() {
        for status in Self.statuses {
            let view = header(link(title: Self.longTitle, attention: .push, stage: .push, status: status))
            let size = HeaderProbe.reportedSize(of: view, width: Self.narrow, height: 600)
            #expect(size.height == BoardingPassMetrics.headerHeight)
            #expect(size.width <= Self.narrow, "448 칸을 넘친다: \(size.width)")
        }
    }

    // 제목이 길어도 표지 줄·상태판·진행 줄·오른쪽 칸의 화소는 그대로다(제목만 말줄임).
    @Test func dp_onlyTheTitleTruncates() throws {
        let short = try render(link(title: "짧은 제목")), long = try render(link(title: Self.longTitle))
        let tiles = DevPassPresentation.statusWord(.boarding).count * 11 - 1
        let bodyRight = Int(Self.narrow) - 12 - 64
        let tileRight = bodyRight - 14
        #expect(differences(short, long, x: 26..<tileRight, y: 13..<31) == 0, "표지 줄이 바뀌었다")
        #expect(differences(short, long, x: (tileRight - tiles)..<tileRight, y: 34..<52) == 0, "상태판이 바뀌었다")
        #expect(differences(short, long, x: 26..<tileRight, y: 58..<69) == 0, "진행 줄이 바뀌었다")
        #expect(differences(short, long, x: bodyRight..<(Int(Self.narrow) - 12), y: 13..<75) == 0, "오른쪽 칸이 바뀌었다")
        #expect(differences(short, long, x: 26..<(tileRight - tiles), y: 34..<52) > 0, "제목이 그려지지 않았다")
    }

    // MARK: 글자(AC-10·11)

    @Test func dp_wordsForEveryStatusAndStage() {
        #expect(DevPassPresentation.codeLine(flight: "HJ042") == "DEV PASS · HJ042")
        #expect(Self.statuses.map(DevPassPresentation.statusWord) == ["BOARDING", "PAGING", "DEPARTED", "DELAYED"])
        #expect(DevStage.allCases.map(DevPassPresentation.stageName) == ["접수", "계획", "구현", "검토", "푸시", "반영"])
    }

    @Test func dp_progressHasSixSegmentsAndOneCurrent() {
        for (index, stage) in DevStage.allCases.enumerated() {
            let segments = DevPassPresentation.segments(stage)
            #expect(segments.count == 6)
            #expect(segments.prefix(index).allSatisfy { $0 == .done })
            #expect(segments[index] == .now)
            #expect(segments.dropFirst(index + 1).allSatisfy { $0 == .todo })
        }
    }

    // 모르는 값은 읽을 때 접수·진행 중이 되고, 화면은 그 값을 그대로 그린다.
    @Test func dp_unknownValuesShowIntakeAndBoarding() throws {
        let json = #"{"job_id":"job_a","topic_id":"topic_dev","flight":"HJ042","title":"제목","lead":"devlead","attention":null,"stage":"later","status":"later","hold":null}"#
        let link = try JSONDecoder().decode(DevLink.self, from: Data(json.utf8))
        #expect(DevPassPresentation.stageName(link.stage) == "접수")
        #expect(DevPassPresentation.statusWord(link.status) == "BOARDING")
        #expect(DevPassPresentation.segments(link.stage).first == .now)
        #expect(HeaderProbe.fittingHeight(of: header(link), width: Self.narrow) == BoardingPassMetrics.headerHeight)
    }

    // MARK: 오른쪽 칸(AC-11)

    @Test func dp_stubShowsCurrentSideLargeAndOtherSideSmall() {
        #expect(DevPassPresentation.sideCode(.tower) == "TWR" && DevPassPresentation.flipText(.tower) == "⇄ DEV")
        #expect(DevPassPresentation.sideCode(.dev) == "DEV" && DevPassPresentation.flipText(.dev) == "⇄ TWR")
        #expect(DevPassPresentation.flipLabel(.tower) == "개발 화면으로 뒤집기")
        #expect(DevPassPresentation.flipLabel(.dev) == "관제실 대화로 뒤집기")
        for dot in [false, true] {
            let stub = DevPassStub(side: .tower, showsDot: dot, onFlip: {})
            #expect(HeaderProbe.naturalSize(of: stub).width == BoardingPassMetrics.gateWidth)
        }
    }

    @Test func dp_dotOnlyOnFrontWithAttention() throws {
        let kinds: [DevAttention] = [.start, .question, .review, .push, .other]
        for attention in kinds {
            #expect(DevPassPresentation.showsDot(side: .tower, attention: attention))
            #expect(!DevPassPresentation.showsDot(side: .dev, attention: attention))
        }
        #expect(!DevPassPresentation.showsDot(side: .tower, attention: nil))
        #expect(!DevPassPresentation.showsDot(side: .dev, attention: nil))
        // 화소: 작은 글자 줄에 호박색 점이 있을 때와 없을 때.
        func dots(_ link: DevLink, _ side: DevSide) throws -> Int {
            count(0xFFC53D, in: try render(link, side: side), x: 376..<434, y: 50..<66)
        }
        #expect(try dots(link(attention: .start, status: .paging), .tower) > 6)
        #expect(try dots(link(status: .paging), .tower) == 0)
        #expect(try dots(link(attention: .start, status: .paging), .dev) == 0)
    }

    @Test func dp_flipCallbackReachesTheStub() {
        var flips = 0
        let view = DevPassHeader(link: link(), side: .tower, onFlip: { flips += 1 })
        view.onFlip()
        DevPassStub(side: .dev, showsDot: false, onFlip: { flips += 1 }).onFlip()
        #expect(flips == 2)
    }

    // 앞면과 뒷면은 같은 카드다: 오른쪽 칸 밖의 화소가 같다.
    @Test func dp_bothSidesShareTheCard() throws {
        let value = link(attention: .review, stage: .review, status: .paging)
        let front = try render(value, side: .tower), back = try render(value, side: .dev)
        #expect(differences(front, back, x: 0..<364, y: 0..<76) == 0)
        #expect(differences(front, back, x: 376..<434, y: 20..<66) > 0)
    }

    // MARK: 색과 깜빡임(AC-11)

    @Test func dp_breathesOnlyWhileActiveAndMotionAllowed() {
        let expected: [(DevStatus, Bool)] = [(.boarding, true), (.paging, true), (.departed, false), (.delayed, false)]
        for (status, breathes) in expected {
            #expect(DevPassPresentation.breathes(status: status, reduceMotion: false) == breathes)
            #expect(!DevPassPresentation.breathes(status: status, reduceMotion: true))
        }
    }

    @Test func dp_breathGoesFromFullToLowAndBack() {
        let period = DevPassPresentation.breathPeriod
        #expect(period == 2.2 && DevPassPresentation.breathLow == 0.38)
        #expect(abs(DevPassPresentation.breathOpacity(at: 0) - 1) < 0.0001)
        #expect(abs(DevPassPresentation.breathOpacity(at: period / 2) - 0.38) < 0.0001)
        #expect(abs(DevPassPresentation.breathOpacity(at: period) - 1) < 0.0001)
        for step in 0..<50 {
            let value = DevPassPresentation.breathOpacity(at: 800_000_000 + Double(step) * 0.05)
            #expect(value >= 0.3799 && value <= 1.0001)
        }
    }

    @Test func dp_statusColorsMatchMockAndPaintTheCurrentSegment() throws {
        let expected: [(DevStatus, UInt32)] = [(.paging, 0xFFC53D), (.boarding, 0x5FE0A0), (.departed, 0x75BAFF), (.delayed, 0xFF7B72)]
        for (status, color) in expected {
            #expect(DevPassPresentation.tintHex(status, isDark: true) == color)
            // 진행 선(단계 이름 왼쪽)에서 지금 칸 하나만큼 상태색이 있다.
            let image = try render(link(stage: .plan, status: status))
            #expect(count(color, in: image, x: 26..<310, y: 58..<69) > 30, "\(status): 진행 선에 상태색이 없다")
        }
    }

    // MARK: 반영 완료(AC-23)

    @Test func dp_departedStillDrawsDevPass() throws {
        let value = link(stage: .landed, status: .departed)
        #expect(DevPassPresentation.statusWord(value.status) == "DEPARTED")
        #expect(DevPassPresentation.stageName(value.stage) == "반영")
        #expect(DevPassPresentation.segments(value.stage).last == .now)
        for side in [DevSide.tower, .dev] {
            #expect(HeaderProbe.fittingHeight(of: header(value, side: side), width: Self.narrow) == BoardingPassMetrics.headerHeight)
        }
        let image = try render(value)
        #expect(count(0x75BAFF, in: image, x: 26..<358, y: 58..<69) > 30)
    }

    // T-2.1c: 푸시할 것 없이 끝난 짝은 "완료"이고 여섯 칸이 모두 지나온 칸이다(첫 칸이 지금 칸이 되지 않는다).
    @Test func dp_doneShowsFinishedWithEverySegmentPassed() throws {
        let value = link(stage: .done, status: .departed)
        #expect(DevPassPresentation.stageName(value.stage) == "완료")
        #expect(DevPassPresentation.segments(value.stage) == Array(repeating: .done, count: 6))
        #expect(DevPassPresentation.accessibilityLabel(value) == "개발 탑승권 HJ042, 답 복사 버튼 추가, DEPARTED, 완료")
        #expect(HeaderProbe.fittingHeight(of: header(value), width: Self.narrow) == BoardingPassMetrics.headerHeight)
        // 진행 선(단계 이름 왼쪽)에 상태색인 지금 칸이 없다.
        #expect(count(0x75BAFF, in: try render(value), x: 26..<310, y: 58..<69) == 0)
    }

    // MARK: 접근성·두지 않는 것

    @Test func dp_accessibilityReadsStatusStageAndWaiting() {
        #expect(DevPassPresentation.accessibilityLabel(link()) == "개발 탑승권 HJ042, 답 복사 버튼 추가, BOARDING, 계획 단계")
        #expect(DevPassPresentation.accessibilityLabel(link(attention: .start, status: .paging))
            == "개발 탑승권 HJ042, 답 복사 버튼 추가, PAGING, 계획 단계, 결정 대기")
    }

    // 누를 수 있는 것은 뒤집기 하나이고, Push·복사 버튼·아바타·경로 글자가 없다.
    @Test func dp_sourceHasOnlyTheFlipButton() throws {
        let url = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/DevPassHeader.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        #expect(source.components(separatedBy: "Button(").count == 2)
        #expect(source.contains("Button(action: onFlip)"))
        for needle in ["Push", "BoardingPassCopyButton", "AvatarView", "Menu", "link.lead", "onTapGesture"] {
            #expect(!source.contains(needle), "DEV PASS에 \(needle)이 있다")
        }
        for needle in [".accessibilityLabel(DevPassPresentation.flipLabel(side))", "@EffectiveReduceMotion"] {
            #expect(source.contains(needle), "\(needle) 없음")
        }
    }

    // MARK: 주제 목록의 상태 단어(AC-18)

    @Test func dp_topicRowShowsPagingWhileDevelopmentWaits() {
        var topic = HeaderSample.topic(status: .departed)
        #expect(DepartureRow(topic: topic, isSelected: false).rowLabel == "HJ001 테스트 DEPARTED, 완료")
        topic.devLink = link(attention: .start, status: .paging)
        #expect(BoardPresentation(status: topic.boardStatus, hasUnreadReply: false, isInstagramUnread: false).kind == .paging)
        #expect(DepartureRow(topic: topic, isSelected: false).rowLabel == "HJ001 테스트 PAGING, 내 응답 필요, 개발 토픽")
        // 안 읽은 답이 있어도 결정 대기가 먼저다.
        #expect(DepartureRow(topic: topic, isSelected: false, hasUnreadReply: true).rowLabel == "HJ001 테스트 PAGING, 내 응답 필요, 읽지 않음, 개발 토픽")
        // 결정이 끝나면 개발이 이어지는 동안 작업 중이고, 반영되면 서버 상태로 돌아간다. 보관된 주제는 바꾸지 않는다.
        topic.devLink = link(status: .boarding)
        #expect(DepartureRow(topic: topic, isSelected: false).rowLabel == "HJ001 테스트 BOARDING, 작업 중, 개발 토픽")
        topic.devLink = link(stage: .landed, status: .departed)
        #expect(DepartureRow(topic: topic, isSelected: false).rowLabel == "HJ001 테스트 DEPARTED, 완료, 개발 토픽")
        topic.devLink = link(attention: .start, status: .paging)
        topic.archived = true
        #expect(DepartureRow(topic: topic, isSelected: false).rowLabel == "HJ001 테스트 DEPARTED, 완료, 개발 토픽")
    }
}
