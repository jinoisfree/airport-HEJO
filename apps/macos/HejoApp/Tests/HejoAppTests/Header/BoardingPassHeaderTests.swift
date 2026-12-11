// HEJO v1 10단계 보완(갈래 B). 탑승권 머리(BoardingPassHeader)를 실제로 그려 잰 크기·화소·접근성 요소로 단정한다.
// 시안: docs/changes/hejo-v1/boarding-mock.html. 시험 이름은 `bp_`로 시작한다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct BoardingPassHeaderTests {
    /// 채팅 최소 너비(좁은 판)와 시안의 넓은 판 너비.
    static let narrow: CGFloat = 448
    static let wide: CGFloat = 644

    private func hex(_ color: Color) -> UInt32 {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
        let r = UInt32((ns.redComponent * 255).rounded()), g = UInt32((ns.greenComponent * 255).rounded()), b = UInt32((ns.blueComponent * 255).rounded())
        return r << 16 | g << 8 | b
    }

    // MARK: 치수

    @Test func bp_metricsMatchMock() {
        #expect(BoardingPassMetrics.ticketHeight == 64)
        #expect(BoardingPassMetrics.maxHeaderHeight == 80)
        #expect(BoardingPassMetrics.gateWidth == 64)
        #expect(BoardingPassMetrics.punchDiameter == 12)
        #expect(BoardingPassMetrics.outerInsets == EdgeInsets(top: 12, leading: 12, bottom: 0, trailing: 12))
        #expect(BoardingPassMetrics.listSpacing == 10)
        #expect(BoardingPassMetrics.headerHeight == 76)
        #expect(BoardingPassMetrics.headerHeight <= BoardingPassMetrics.maxHeaderHeight)
    }

    // 머리 전체 높이 = 12 + 64 = 76 ≤ 80: 폭·테마·긴 제목·고객 배지·직원 없음 모두 같다.
    @Test func bp_headerHeightIsTicketPlusTopInset() {
        let long = String(repeating: "아주 긴 주제 제목 ", count: 12)
        let scenarios: [(String, BoardingPassHeader, CGFloat, Bool)] = [
            ("기본 좁음", HeaderSample.header(), Self.narrow, true),
            ("기본 넓음", HeaderSample.header(), Self.wide, true),
            ("아주 넓음", HeaderSample.header(), 1200, true),
            ("라이트", HeaderSample.header(), Self.narrow, false),
            ("긴 제목", HeaderSample.header(topic: HeaderSample.topic(title: long), project: HeaderSample.project(name: long)), Self.narrow, true),
            ("고객 배지", HeaderSample.header(topic: HeaderSample.topic(source: "instagram"), originBadge: "인스타"), Self.narrow, true),
            ("직원 없음", HeaderSample.header(recipient: nil), Self.narrow, true),
            ("긴 직원 이름", HeaderSample.header(recipient: HeaderSample.member(name: String(repeating: "이름", count: 30))), Self.wide, true),
            ("DELAYED", HeaderSample.header(topic: HeaderSample.topic(status: .delayed)), Self.narrow, true),
        ]
        for (name, header, width, dark) in scenarios {
            let height = HeaderProbe.fittingHeight(of: header, width: width, dark: dark)
            #expect(height == BoardingPassMetrics.ticketHeight + 12, "\(name): 머리 높이 \(height)")
            #expect(height <= BoardingPassMetrics.maxHeaderHeight, "\(name): \(height) > 80")
        }
    }

    // 남는 높이를 차지하지 않는다(448×600 칸을 줘도 76). 좁은 폭에서 넘치지 않는다.
    @Test func bp_headerDoesNotTakeSpareHeightOrOverflow() {
        let long = String(repeating: "아주 긴 주제 제목 ", count: 12)
        let header = HeaderSample.header(topic: HeaderSample.topic(title: long), recipient: HeaderSample.member(name: String(repeating: "이름", count: 20)))
        let size = HeaderProbe.reportedSize(of: header, width: Self.narrow, height: 600)
        #expect(size.height == 76, "제안 600에서 \(size.height)")
        #expect(size.width <= Self.narrow, "448 칸을 넘친다: \(size.width)")
    }

    // MARK: GATE 칸·절취선·펀치 구멍

    @Test func bp_gateStubAndPunchSizes() {
        let stub = HeaderProbe.fittingHeight(of: BoardingPassStub(gateCode: "G1").frame(height: 64), width: 64)
        #expect(stub == 64)
        #expect(HeaderProbe.naturalSize(of: BoardingPassStub(gateCode: "G12")).width == BoardingPassMetrics.gateWidth)
        #expect(HeaderProbe.naturalSize(of: BoardingPassPunch()) == CGSize(width: 12, height: 12))
        let line = BoardingPassPerforation().path(in: CGRect(x: 0, y: 0, width: 2, height: 64)).boundingRect
        #expect(line.minX == 1 && line.maxX == 1 && line.minY == 0 && line.maxY == 64)
        #expect(BoardingPassMetrics.perforationWidth == 2 && !BoardingPassMetrics.perforationDash.isEmpty)
    }

    // 실제로 그린 화소: 오른쪽 64pt가 호박 바탕(ticketStub), 그 왼쪽 경계에 점선(바탕과 다른 밝은 점이 띄엄띄엄),
    // 경계선 위·아래 가장자리에 반쯤 걸친 펀치 구멍(표 안쪽 반원이 채팅 카드 바탕색), 표 본문은 ticket 색.
    @Test func bp_renderedTicketHasGatePerforationAndPunches() throws {
        let palette = HeaderProbe.darkPalette
        let ticket = hex(palette.ticket), stubColor = hex(palette.ticketStub), card = hex(palette.cardBackground)
        let width = Self.narrow
        let image = try #require(HeaderProbe.render(HeaderSample.header(), width: width, height: 76))
        #expect(image.width == Int(width) && image.height == 76)
        let right = Int(width) - 12            // 표 오른쪽 끝
        let border = right - 64                // GATE 칸 왼쪽 경계(절취선 자리)
        // GATE 칸 바탕(글자 없는 위쪽 구석)
        #expect(RGBAImage.close(image.rgb(right - 6, 22), stubColor), "GATE 칸 색 \(String(image.rgb(right - 6, 22), radix: 16))")
        #expect(RGBAImage.close(image.rgb(border + 6, 70), stubColor))
        // 표 본문 바탕(아래 여백 안)
        #expect(RGBAImage.close(image.rgb(border - 40, 72), ticket), "표 색 \(String(image.rgb(border - 40, 72), radix: 16))")
        // 절취선: 경계 2pt 줄에서 칸 바탕과 다른 점과 같은 점이 섞여 있다(점선).
        var dashed = 0, gaps = 0
        for y in 22..<66 {
            let pixel = image.rgb(border + 1, y)
            if RGBAImage.close(pixel, stubColor, tolerance: 2) { gaps += 1 } else { dashed += 1 }
        }
        #expect(dashed > 8 && gaps > 8, "절취선 점 \(dashed), 빈칸 \(gaps)")
        // 펀치 구멍: 표 위 가장자리(y 12)와 아래 가장자리(y 76) 경계선 위. 표 안쪽 반원 속은 카드 바탕색이다.
        #expect(RGBAImage.close(image.rgb(border, 15), card), "위 펀치 \(String(image.rgb(border, 15), radix: 16))")
        #expect(RGBAImage.close(image.rgb(border, 73), card), "아래 펀치 \(String(image.rgb(border, 73), radix: 16))")
        // 펀치는 경계선에만 있다(조금 떨어진 표 안쪽은 그대로).
        #expect(!RGBAImage.close(image.rgb(border - 20, 15), card))
    }

    // MARK: 좁은 판

    // 채팅 448(표 424)에서는 이름을 숨기고 아바타만, 넓으면 이름을 보인다. 상태·GATE 값은 유지.
    @Test func bp_narrowHidesStaffNameKeepsStatusAndGate() {
        let header = HeaderSample.header()
        #expect(BoardingPassMetrics.ticketWidth(headerWidth: Self.narrow) == 424)
        let narrow = header.content(ticketWidth: BoardingPassMetrics.ticketWidth(headerWidth: Self.narrow))
        #expect(!narrow.showsStaffName)
        #expect(narrow.staffProfile == "atlas" && narrow.staffName == "Atlas")
        #expect(narrow.statusCells == Array("DEPARTED") && narrow.gateCode == "G1")
        let wide = header.content(ticketWidth: BoardingPassMetrics.ticketWidth(headerWidth: Self.wide))
        #expect(wide.showsStaffName)
        #expect(wide.codeLine == "BOARDING PASS · HJ001")
        #expect(wide.projectName == "flowave" && wide.title == "테스트")
    }

    // 448에서 이름이 그려지지 않는다(결정적 측정: 화소 대신 본문 자연 너비). 좁은 판은 이름 길이와 무관하게 너비가 같고,
    // 넓은 판은 이름이 길수록 넓다. 좁은 판도 이름이 없는 머리(직원 없음)보다 아바타만큼 넓다(아바타는 남는다).
    @Test func bp_narrowOmitsNameKeepsAvatar() {
        func width(_ name: String?, ticketWidth: CGFloat) -> CGFloat {
            let header = HeaderSample.header(recipient: name.map { HeaderSample.member(name: $0) })
            return HeaderProbe.naturalSize(of: BoardingPassInfo(content: header.content(ticketWidth: ticketWidth))).width
        }
        let narrowTicket = BoardingPassMetrics.ticketWidth(headerWidth: Self.narrow)
        let wideTicket = BoardingPassMetrics.ticketWidth(headerWidth: Self.wide)
        #expect(width("Atlas", ticketWidth: narrowTicket) == width("Axxxxxxxxxxx", ticketWidth: narrowTicket))
        #expect(width("Axxxxxxxxxxx", ticketWidth: wideTicket) > width("Atlas", ticketWidth: wideTicket))
        #expect(width("Atlas", ticketWidth: wideTicket) > width("Atlas", ticketWidth: narrowTicket))
        #expect(width("Atlas", ticketWidth: narrowTicket) >= width(nil, ticketWidth: narrowTicket) + BoardingPassMetrics.avatarSize)
    }

    // 제목이 길면 한 줄로 말줄임한다: 높이가 그대로이고 경로 글의 자연 너비가 표 안 칸보다 넓다.
    @Test func bp_longTitleTruncatesOnOneLine() {
        let long = String(repeating: "아주 긴 주제 제목 ", count: 12)
        let header = HeaderSample.header(topic: HeaderSample.topic(title: long))
        #expect(HeaderProbe.fittingHeight(of: header, width: Self.narrow) == 76)
        let content = header.content(ticketWidth: 424)
        let routeWidth = HeaderProbe.naturalSize(of: Text(content.projectName + " → " + content.title).font(.system(size: 14.5, weight: .bold))).width
        #expect(routeWidth > 424, "말줄임이 필요한 길이여야 한다: \(routeWidth)")
    }

    // MARK: 콜백

    @Test func bp_copyButtonCallsOnCopy() {
        var copies = 0
        let header = HeaderSample.header(onCopy: { copies += 1 })
        header.onCopy()
        #expect(copies == 1)
        var pressed = 0
        BoardingPassCopyButton(isCopying: false, action: { pressed += 1 }).action()
        #expect(pressed == 1)
        #expect(BoardingPassHeader.copyTitle == "대화 복사" && BoardingPassHeader.copyIdentifier == "chat.copyConversation")
    }

    // 접근성 구조(소스 검사): 안내 부분만 한 요소로 묶어 라벨을 달고, 복사 버튼은 그 밖에 따로 두며 AX 이름·id·도움말을 단다.
    // 창 없는 시험에서는 SwiftUI가 접근성 트리를 만들지 않아(ViewProbe 머리말과 같음) 실제 AXPress는 AX 스모크가 확인한다.
    @Test func bp_accessibilityStructureInSource() throws {
        let source = try HeaderSource.text()
        let ticket = try #require(source.range(of: "private func ticket("))
        let body = String(source[ticket.lowerBound...])
        let info = try #require(body.range(of: "BoardingPassInfo(content: content)"))
        // 안쪽 여백은 묶음 요소 안쪽(접근성 수식어보다 앞)에 있어 AX 프레임이 표 높이 전체를 덮는다.
        let infoPadding = try #require(body.range(of: ".padding(.vertical, BoardingPassMetrics.bodyVerticalPadding)"))
        let combine = try #require(body.range(of: ".accessibilityElement(children: .combine)"))
        let label = try #require(body.range(of: ".accessibilityLabel(content.accessibilityLabel)"))
        let copy = try #require(body.range(of: "BoardingPassCopyButton(isCopying: isCopying, action: onCopy)"))
        #expect(info.lowerBound < combine.lowerBound && combine.lowerBound < label.lowerBound && label.lowerBound < copy.lowerBound)
        #expect(info.lowerBound < infoPadding.lowerBound && infoPadding.lowerBound < combine.lowerBound)
        let buttonStart = try #require(source.range(of: "struct BoardingPassCopyButton"))
        let button = String(source[buttonStart.lowerBound...])
        for needle in [".help(BoardingPassHeader.copyTitle)", ".accessibilityLabel(BoardingPassHeader.copyTitle)",
                       ".accessibilityIdentifier(BoardingPassHeader.copyIdentifier)", ".disabled(isCopying)"] {
            #expect(button.contains(needle), "복사 버튼에 \(needle) 없음")
        }
        #expect(source.contains(".contextMenu {"))
    }

    @Test func bp_menuItemsAndCallbacks() {
        var renamed = 0, archived = 0
        let menu = BoardingPassMenu(onRename: { renamed += 1 }, onArchive: { archived += 1 })
        let items = menu.items(archived: false)
        #expect(items.map(\.title) == ["제목 바꾸기…", "주제 보관"])
        #expect(items.allSatisfy { $0.enabled })
        items[0].action()
        items[1].action()
        #expect(renamed == 1 && archived == 1)
        // 보관된 주제는 둘 다 막힌다. 연결 쪽이 막은 항목도 막힌다.
        #expect(menu.items(archived: true).allSatisfy { !$0.enabled })
        let limited = BoardingPassMenu(canRename: true, canArchive: false, onRename: {}, onArchive: {})
        #expect(limited.items(archived: false).map(\.enabled) == [true, false])
        // 머리가 받은 메뉴를 그대로 쓴다.
        let header = HeaderSample.header(menu: menu)
        header.menu.onRename()
        #expect(renamed == 2)
    }

    // MARK: 접근성 라벨

    @Test func bp_accessibilityLabelFormat() {
        let plain = HeaderSample.header().content(ticketWidth: 424)
        #expect(plain.accessibilityLabel == "탑승권 HJ001, 테스트, DEPARTED")
        #expect(plain.accessibilityLabel.hasPrefix("탑승권 HJ001,"))
        // 고객 주제: 기존 `CustomerOriginText.accessibilityLabel`과 같은 결과(배지는 `CustomerOriginText.badge`).
        for source in ["instagram", "naver_talk"] {
            let topic = HeaderSample.topic(title: "고객 문의", code: "HJ007", status: .holding, source: source)
            let badge = CustomerOriginText.badge(for: topic)
            let content = HeaderSample.header(topic: topic, originBadge: badge).content(ticketWidth: 424)
            let expected = CustomerOriginText.accessibilityLabel("탑승권 HJ007, 고객 문의, HOLDING", topic: topic)
            #expect(content.accessibilityLabel == expected)
            #expect(content.originBadge == badge)
        }
        #expect(BoardingPassContent.accessibilityLabel(flightCode: "HJ001", title: "t", status: .boarding, originBadge: "톡톡") == "탑승권 HJ001, t, BOARDING, 톡톡")
    }
}
