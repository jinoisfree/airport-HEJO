// HEJO v1 10단계 추가 1(개정, 갈래 D, H·채팅 머리). 탑승권 머리가 80pt 이하이고 메시지 목록이 채팅 영역의 70% 이상을 쓰는지,
// 실제 SwiftUI 뷰(`ChatBoardingPass`→`BoardingPassHeader`·`ComposerView`)를 고정 폭에 그려 잰 높이로 단정한다. 시험 이름은 `h_`로 시작한다.
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct ChatHeaderTests {
    /// 채팅 카드의 실제 폭(`TerminalRootView`가 `ChatView`에 주는 448pt).
    static let chatWidth: CGFloat = 448
    /// 시험 가정: 창(채팅 영역) 높이. 설계 원문의 '창 높이 700'.
    static let chatHeight: CGFloat = 700

    private func topic(_ json: String) throws -> Topic { try JSONDecoder().decode(Topic.self, from: Data(json.utf8)) }

    /// 머리 높이를 재는 장면들: 짧은 제목, 아주 긴 제목·프로젝트, 고객 주제(출처 뱃지), 긴 직원 이름·상태, 라이트 테마.
    private func scenarios(_ h: TerminalHarness) throws -> [(String, Topic, Project?, Bool)] {
        let base = try #require(h.model.selectedTopic)
        let project = h.model.selectedProject
        var long = base
        long.title = String(repeating: "아주 긴 주제 제목 ", count: 12)
        var longProject = try #require(project)
        longProject.name = String(repeating: "아주 긴 프로젝트 이름 ", count: 6)
        let customer = try topic(Fixture.customerTopic("topic_c", title: "고객 문의 · 긴 제목이 이어지는 경우 " + String(repeating: "문의 ", count: 10), no: 7, source: "naver_talk"))
        var delayed = base
        delayed.status = .delayed
        var dev = long
        dev.devLink = DevLink(
            jobID: "job_1", topicID: "topic_dev", flight: "HJ042", title: String(repeating: "아주 긴 개발 제목 ", count: 12), lead: "atlas",
            attention: .push, stage: .push, status: .paging)
        return [
            ("DEV PASS(긴 제목)", dev, project, true),
            ("짧은 제목", base, project, true),
            ("긴 제목", long, project, true),
            ("긴 제목+긴 프로젝트", long, longProject, true),
            ("고객 주제(출처 뱃지)", customer, project, true),
            ("상태 DELAYED", delayed, project, true),
            ("라이트 테마", base, project, false),
        ]
    }

    private func pass(_ h: TerminalHarness, _ topic: Topic, _ project: Project?) -> ChatBoardingPass {
        ChatBoardingPass(topic: topic, project: project, model: h.model)
    }

    // 머리 높이 ≤ 80(바깥 여백 포함 76 고정): 실제 뷰를 448pt 폭에 그려 `fittingSize.height`를 잰다.
    @Test func h_boardingPassHeightIsWithinLimit() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        #expect(ChatHeaderLayout.maxHeight == 80 && ChatHeaderLayout.maxHeight == BoardingPassMetrics.maxHeaderHeight)
        var measured: [String] = []
        for (name, topic, project, dark) in try scenarios(h) {
            let height = ViewProbe.fittingHeight(of: pass(h, topic, project), width: Self.chatWidth, dark: dark)
            measured.append("\(name)=\(height)")
            #expect(height == BoardingPassMetrics.headerHeight, "\(name): 머리 높이 \(height) ≠ 76")
            #expect(height <= ChatHeaderLayout.maxHeight, "\(name): 머리 높이 \(height) > \(ChatHeaderLayout.maxHeight)")
        }
        print("HEADER-HEIGHTS", measured.joined(separator: ", "))
    }

    // 폭이 달라도 머리 높이는 고정(76)이다.
    @Test func h_boardingPassHeightIsFixedAtOtherWidths() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let topic = try #require(h.model.selectedTopic)
        let wide = ViewProbe.fittingHeight(of: pass(h, topic, h.model.selectedProject), width: 900)
        let narrow = ViewProbe.fittingHeight(of: pass(h, topic, h.model.selectedProject), width: 320)
        print("HEADER-WIDTHS wide(900)=\(wide) narrow(320)=\(narrow)")
        #expect(wide == BoardingPassMetrics.headerHeight && narrow == BoardingPassMetrics.headerHeight)
    }

    // 창(채팅 영역) 높이 700에서 메시지 목록 높이 / 채팅 영역 높이 ≥ 0.60(10단계 보완 2 기준), 머리와 목록은 겹치지 않는다(h_headerIsStackedAboveListWithoutOverlap).
    // 가정: 안내 줄(notice) 없음, 머리 아래 간격(10)은 목록 안쪽 위 여백이라 목록에 든다, 입력창 높이는 실제 `ComposerView`를 같은 폭에 그려 잰 값.
    // 머리는 모든 장면 중 가장 큰 높이를 쓴다(최악 경우).
    @Test func h_messageListUsesAtLeastSixtyPercentOfChatArea() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        await h.loadComposer()
        let topic = try #require(h.model.selectedTopic)
        let composer = ViewProbe.fittingHeight(of: ComposerView(model: h.model, topic: topic), width: Self.chatWidth)
        var worstHeader: CGFloat = 0
        for (_, topic, project, dark) in try scenarios(h) {
            worstHeader = max(worstHeader, ViewProbe.fittingHeight(of: pass(h, topic, project), width: Self.chatWidth, dark: dark))
        }
        let header = worstHeader
        let list = ChatHeaderLayout.messageListHeight(chatHeight: Self.chatHeight, header: header, composer: composer)
        let ratio = ChatHeaderLayout.messageListRatio(chatHeight: Self.chatHeight, header: header, composer: composer)
        print("LIST-RATIO header=\(header) composer=\(composer) list=\(list) ratio=\(ratio)")
        #expect(composer > 40 && composer < 300, "입력창 높이를 믿을 수 없다: \(composer)")
        #expect(ChatHeaderLayout.minMessageListRatio == 0.60)
        #expect(ratio >= ChatHeaderLayout.minMessageListRatio, "메시지 목록 비율 \(ratio) < \(ChatHeaderLayout.minMessageListRatio)")
        // 머리 높이 + 목록 높이 + 입력창 높이 ≤ 채팅 영역(겹침 없음).
        #expect(header + list + composer <= Self.chatHeight + 0.5)

        #expect(worstHeader == BoardingPassMetrics.headerHeight)
    }

    // 448 폭(표 424)에서는 직원 이름을 숨기고 아바타만 둔다. 넓으면 이름을 보인다.
    @Test func h_narrowChatHidesStaffName() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let topic = try #require(h.model.selectedTopic)
        let header = pass(h, topic, h.model.selectedProject).header
        let narrow = header.content(ticketWidth: BoardingPassMetrics.ticketWidth(headerWidth: Self.chatWidth))
        #expect(!narrow.showsStaffName)
        #expect(narrow.staffProfile != nil, "기본 주제의 직원이 연결되지 않았다")
        let wide = header.content(ticketWidth: BoardingPassMetrics.ticketWidth(headerWidth: 900))
        #expect(wide.showsStaffName)
    }

    // 순수 계산: 남은 높이는 머리·안내·입력창을 뺀 전부, 음수가 되지 않는다.
    @Test func h_layoutArithmetic() {
        #expect(ChatHeaderLayout.messageListHeight(chatHeight: 700, header: 86, composer: 100) == 514)
        #expect(ChatHeaderLayout.messageListHeight(chatHeight: 700, header: 86, notice: 20, composer: 100) == 494)
        #expect(ChatHeaderLayout.messageListHeight(chatHeight: 100, header: 86, composer: 150) == 0)
        #expect(ChatHeaderLayout.messageListRatio(chatHeight: 0, header: 0, composer: 0) == 0)
        #expect(abs(ChatHeaderLayout.messageListRatio(chatHeight: 700, header: 86, composer: 100) - 514.0 / 700.0) < 1e-9)
    }

    // 머리는 메시지 목록 위에 따로 놓이고(겹쳐 그리지 않음) 목록 위 간격 10은 목록 안쪽 위 여백이다. 옛 한 줄 머리·전용 복사 버튼은 없다.
    @Test func h_headerIsStackedAboveListWithoutOverlap() throws {
        let chat = try SourceFiles.terminalView("ChatView.swift")
        let body = try #require(chat.range(of: "struct ChatView")).lowerBound
        let ticket = try #require(chat.range(of: "// MARK: 탑승권 머리")).lowerBound
        let chatBody = String(chat[body..<ticket])
        #expect(chatBody.contains("ChatBoardingPass(") && chatBody.contains("MessageList("))
        #expect(!chatBody.contains("ZStack"))
        #expect(chatBody.firstRange(of: "ChatBoardingPass(")!.lowerBound < chatBody.firstRange(of: "MessageList(")!.lowerBound)
        #expect(chat.contains(".padding(.top, BoardingPassMetrics.listSpacing)"))   // 목록 안쪽 위 여백 = 표와 목록 간격
        let passEnd = try #require(chat.range(of: "// MARK: 메시지 목록")).lowerBound
        let pass = String(chat[ticket..<passEnd])
        #expect(pass.contains("BoardingPassHeader(") && pass.contains("DevPassHeader("))
        for old in ["struct BoardingPass:", "struct CopyConversationButton", "ViewThatFits", "maxHeight: .infinity"] {
            #expect(!pass.contains(old), "옛 머리 요소가 남았다: \(old)")
        }
    }

    // 새 머리는 `BOARDING PASS · 편명` 줄과 GATE 칸을 그린다(옛 'GATE·BOARDING PASS 없음' 단정의 반대).
    @Test func h_headerShowsBoardingPassCodeAndGate() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let topic = try #require(h.model.selectedTopic)
        let content = pass(h, topic, h.model.selectedProject).header.content(ticketWidth: 424)
        #expect(content.codeLine == "BOARDING PASS · \(topic.flightCode)")
        #expect(content.gateCode == "G1")
        #expect(content.status == topic.status)
    }

    // 접근성 라벨 형식은 그대로다: `탑승권 HJ001, 제목, 상태` + 고객이면 `, 인스타`.
    @Test func h_accessibilityLabelFormatIsUnchanged() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let topic = try #require(h.model.selectedTopic)
        let base = "탑승권 \(topic.flightCode), \(topic.title), \(topic.status.rawValue)"
        #expect(base == "탑승권 HJ001, 헤드라인 후보, BOARDING")
        #expect(pass(h, topic, h.model.selectedProject).header.content(ticketWidth: 424).accessibilityLabel == base)
        let customer = try self.topic(Fixture.customerTopic("topic_c", title: "고객 A", no: 7, source: "instagram"))
        let expected = CustomerOriginText.accessibilityLabel("탑승권 HJ007, 고객 A, DEPARTED", topic: customer)
        #expect(expected == "탑승권 HJ007, 고객 A, DEPARTED, 인스타")
        let label = BoardingPassContent.accessibilityLabel(
            flightCode: "HJ007", title: "고객 A", status: .departed, originBadge: CustomerOriginText.badge(for: customer))
        #expect(label == expected)
    }
}
