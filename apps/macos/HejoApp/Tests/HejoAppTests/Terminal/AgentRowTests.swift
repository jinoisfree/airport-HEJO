// hejo-v1-3 갈래 A(REQ-HV13-01·03): 답 글이 오기 전에는 빈 말풍선을 그리지 않고, 직원 머리줄은 사진 22pt·이름 cardInk 12pt 세미볼드다.
// 인계서 8절 T-A1~T-A5. 행은 `ChatBubbleWidthTests.renderedBubble`과 같은 방식(MessageRow + 좌우 여백 20 + BubbleWidthProbe, 채팅 폭 600)으로,
// 화소는 불투명한 `cardBackground` 바탕 위의 호스팅 뷰를 메모리 비트맵으로 떠서 본다(창·키체인·`~/.hermes`를 쓰지 않는다).
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

// MARK: 시험 도구

/// 기존 `CustomerChannelTests`의 답장 초안 카드 JSON(같은 글).
private let agentRowDraftCard = #"""
{"cards":[{"type":"composed","sections":[
{"layout":"row","items":[{"kind":"badge","text":"승인 대기","tone":"warning"},{"kind":"text","role":"caption","text":"인스타그램 DM · 고객 A"}]},
{"items":[{"kind":"text","role":"heading","text":"답장 초안","tone":"accent"},{"kind":"divider"},{"kind":"text","role":"body","text":"안녕하세요, 고객 A님."}]}
]}],"next":["승인","거절","의견","종결"],"markdown":"승인 대기 · 고객 A"}
"""#

private let chatWidth: CGFloat = 600

private func agentMessage(
    text: String, state: MessageState, error: ItemError? = nil, card: CustomerCard? = nil, profile: String = "atlas"
) -> Message {
    Message(
        id: "m_agent", topicID: "topic_a", seq: 1, authorKind: .agent, authorProfile: profile, deliveryID: "dlv_m_agent",
        text: text, state: state, error: error, createdAt: "2026-01-01T00:00:00Z",
        completedAt: state == .streaming ? nil : "2026-01-01T00:00:01Z", card: card)
}

private func cardMessage(state: MessageState, text: String) -> Message {
    let raw = Fixture.cardMessage("msg_card", seq: 1, card: agentRowDraftCard)
    var message = (try? JSONDecoder().decode(Message.self, from: Data(raw.utf8)))!
    message.state = state
    message.text = text
    return message
}

/// 공통 방법으로 그린 메시지 행(목록과 같은 좌우 여백).
@MainActor private func row(_ message: Message, model: TerminalModel, probe: BubbleWidthProbe) -> some View {
    MessageRow(message: message, members: [], gate: "G1", model: model)
        .padding(.horizontal, BubbleMetrics.listHorizontalPadding)
        .environment(\.bubbleWidthProbe, probe)
}

/// 행을 채팅 폭 600에 그려 말풍선 배치가 적은 크기와 행 높이를 돌려준다.
@MainActor private func rendered(_ message: Message, model: TerminalModel) -> (bubble: CGSize?, height: CGFloat) {
    let probe = BubbleWidthProbe()
    let view = row(message, model: model, probe: probe)
    _ = ViewProbe.host(view, width: chatWidth)
    let height = ViewProbe.fittingHeight(of: view, width: chatWidth)
    return (probe.lastSize, height)
}

/// 제약 없는 자연 크기.
@MainActor private func naturalSize<V: View>(of view: V, dark: Bool = true) -> CGSize {
    let root = AnyView(
        view.fixedSize()
            .environment(\.palette, TerminalPalette.make(isDark: dark))
            .environment(\.hejoReduceMotion, true))
    return NSHostingView(rootView: root).fittingSize
}

/// 호스팅 뷰를 뜬 화소. 좌표는 점(pt) 단위로 묻고, 비트맵 배율(1배·2배)에 맞춰 화소 칸을 고른다.
private struct RowPixels {
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: CGFloat
    let bytes: [UInt8]

    /// 점 단위 영역 `rect`(원점 왼쪽 위) 안 화소의 밝기((R+G+B)/3) 목록.
    func brightness(in rect: CGRect) -> [Int] {
        let x0 = max(0, Int((rect.minX * scale).rounded(.down))), x1 = min(pixelWidth, Int((rect.maxX * scale).rounded(.up)))
        let y0 = max(0, Int((rect.minY * scale).rounded(.down))), y1 = min(pixelHeight, Int((rect.maxY * scale).rounded(.up)))
        guard x0 < x1, y0 < y1 else { return [] }
        var values: [Int] = []
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * pixelWidth + x) * 4
                values.append((Int(bytes[i]) + Int(bytes[i + 1]) + Int(bytes[i + 2])) / 3)
            }
        }
        return values
    }
}

/// 뷰를 불투명한 `cardBackground` 바탕 위에 놓고 호스팅 뷰를 비트맵으로 뜬다. `width`가 nil이면 자연 크기.
@MainActor private func snapshot<V: View>(_ view: V, width: CGFloat?, dark: Bool) -> (pixels: RowPixels, size: CGSize)? {
    let palette = TerminalPalette.make(isDark: dark)
    let sized: AnyView = width.map { AnyView(view.frame(width: $0)) } ?? AnyView(view.fixedSize())
    let root = AnyView(
        sized.background(palette.cardBackground)
            .environment(\.palette, palette)
            .environment(\.hejoReduceMotion, true))
    let hosting = NSHostingView(rootView: root)
    let size = hosting.fittingSize
    guard size.width > 0, size.height > 0 else { return nil }
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    guard let image = rep.cgImage else { return nil }
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    guard drawn else { return nil }
    return (RowPixels(pixelWidth: w, pixelHeight: h, scale: CGFloat(w) / size.width, bytes: bytes), size)
}

private func brightness(of hex: UInt32) -> Int {
    (Int((hex >> 16) & 0xFF) + Int((hex >> 8) & 0xFF) + Int(hex & 0xFF)) / 3
}

private let darkBackground: UInt32 = 0x1F2126
private let lightBackground: UInt32 = 0xF7F8FA

private func chatViewSource() throws -> String { try SourceFiles.terminalView("ChatView.swift") }

// MARK: 시험

@MainActor @Suite struct AgentRowTests {
    // T-A1 (AC-01·02·03): 글 말풍선을 그릴지의 규칙.
    @Test func showsTextBubbleRule() {
        #expect(AgentRowRules.showsTextBubble(for: agentMessage(text: "", state: .streaming)) == false)
        #expect(AgentRowRules.showsTextBubble(for: agentMessage(text: "가", state: .streaming)) == true)
        for state in [MessageState.completed, .failed, .cancelled] {
            #expect(AgentRowRules.showsTextBubble(for: agentMessage(text: "", state: state)) == true, "\(state)")
        }
        let markdownOnly = CustomerCard(cards: [], markdown: "고객 A 문의")
        #expect(AgentRowRules.showsTextBubble(for: agentMessage(text: "", state: .streaming, card: markdownOnly)) == true)
    }

    // T-A2 (AC-01·02): 빈 글 진행 중 행에는 말풍선이 없고 머리줄·작업 줄은 남는다. 글이 생기면 말풍선이 생긴다.
    @Test func streamingEmptyRowHasNoBubbleButKeepsHeaderAndWorkLine() async {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let empty = agentMessage(text: "", state: .streaming)
        let emptyRow = rendered(empty, model: h.model)
        #expect(emptyRow.bubble == nil)

        var withText = empty
        withText.text = "안녕"
        let textRow = rendered(withText, model: h.model)
        #expect(textRow.bubble != nil)

        let workLineHeight = ViewProbe.fittingHeight(
            of: WorkLine(message: empty, name: "atlas", stopRequested: false, preferences: h.model.chatPreferences), width: 360)
        #expect(
            emptyRow.height >= AgentRowRules.avatarSize + workLineHeight,
            "빈 글 행 \(emptyRow.height) ≥ 사진 \(AgentRowRules.avatarSize) + 작업 줄 \(workLineHeight)")
        #expect(textRow.height - emptyRow.height >= 20, "글 있는 행 \(textRow.height) − 빈 글 행 \(emptyRow.height) ≥ 20")
    }

    // T-A3 (AC-03): 끝난·실패한·중단된 빈 답은 말풍선을 그리고, 실패·중단 상태 글이 그 안에 그려진다.
    @Test func nonStreamingEmptyRowsKeepBubbleAndStateLine() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let completed = rendered(agentMessage(text: "", state: .completed), model: h.model).bubble
        let failed = rendered(agentMessage(text: "", state: .failed), model: h.model).bubble
        let cancelled = rendered(agentMessage(text: "", state: .cancelled), model: h.model).bubble
        let failedWithError = rendered(
            agentMessage(text: "", state: .failed, error: ItemError(code: "timeout", message: "시간 초과")), model: h.model
        ).bubble
        let c = try #require(completed), f = try #require(failed), x = try #require(cancelled), fe = try #require(failedWithError)
        #expect(f.height > c.height, "failed \(f.height) > completed \(c.height)")
        #expect(x.height > c.height, "cancelled \(x.height) > completed \(c.height)")
        #expect(fe.width > f.width, "오류 글이 붙은 failed \(fe.width) > failed \(f.width)")

        // (가) 규칙의 문구.
        #expect(AgentRowRules.stateLine(for: agentMessage(text: "", state: .failed)) == "답하지 못했어요")
        #expect(
            AgentRowRules.stateLine(for: agentMessage(text: "", state: .failed, error: ItemError(code: "timeout", message: "시간 초과")))
                == "답하지 못했어요 · 시간 초과")
        #expect(AgentRowRules.stateLine(for: agentMessage(text: "", state: .cancelled)) == "중단됨")
        #expect(AgentRowRules.stateLine(for: agentMessage(text: "", state: .completed)) == nil)
        #expect(AgentRowRules.stateLine(for: agentMessage(text: "", state: .streaming)) == nil)

        // (나) 그린 결과의 폭이 각 문구의 너비와 맞는다(말풍선 좌우 여백 12씩).
        let failedText = ViewProbe.naturalWidth(of: Text("답하지 못했어요").font(.system(size: 11)))
        let cancelledText = ViewProbe.naturalWidth(of: Text("중단됨").font(.system(size: 11)))
        #expect(abs(failedText - cancelledText) >= 4, "두 기준 너비가 달라야 한다: \(failedText) / \(cancelledText)")
        #expect(abs(f.width - (24 + failedText)) <= 2, "failed 말풍선 폭 \(f.width) ≈ 24 + \(failedText)")
        #expect(abs(x.width - (24 + cancelledText)) <= 2, "cancelled 말풍선 폭 \(x.width) ≈ 24 + \(cancelledText)")

        // (다) 소스: textBubble이 규칙을 쓰고 뷰 쪽 문구는 남지 않는다.
        let source = try chatViewSource()
        #expect(source.contains("AgentRowRules.stateLine"))
        #expect(!source.contains("\"중단됨\""))
        #expect(!source.contains("\"답하지 못했어요\""))
        #expect(!source.contains("private var stateLine"))
    }

    // T-A4 (AC-08·09) (가)·(라): 머리줄 치수.
    @Test func headerMetrics() {
        #expect(AgentRowRules.avatarSize == 22)
        #expect(AgentRowRules.nameFontSize == 12)
        #expect(AgentRowRules.timeFontSize == 11)

        let nameOnly = naturalSize(of: AgentMessageHeader(profile: "atlas", name: "Atlas", time: nil))
        let semibold12 = ViewProbe.naturalWidth(of: Text("Atlas").font(.system(size: 12, weight: .semibold)))
        let regular11 = ViewProbe.naturalWidth(of: Text("Atlas").font(.system(size: 11)))
        #expect(abs(semibold12 - regular11) > 1, "두 기준 너비가 달라야 한다: \(semibold12) / \(regular11)")
        #expect(nameOnly.height == 22, "머리줄 높이 \(nameOnly.height)")
        #expect(abs(nameOnly.width - (22 + 6 + semibold12)) <= 1, "머리줄 너비 \(nameOnly.width) ≈ 28 + \(semibold12)")

        let timeOnly = naturalSize(of: AgentMessageHeader(profile: "atlas", name: "", time: "17:29"))
        let time11 = ViewProbe.naturalWidth(of: Text(" · 17:29").font(.system(size: 11)))
        #expect(abs((timeOnly.width - 28) - time11) <= 1, "시각만: \(timeOnly.width) − 28 ≈ \(time11)")
    }

    // T-A4 (나)·(다): 이름은 cardInk, 시각은 cardSubtle로 그려진다(사진 오른쪽 x ≥ 28 화소만 본다).
    @Test(arguments: [true, false]) func headerColors(dark: Bool) throws {
        let name = try #require(snapshot(AgentMessageHeader(profile: "atlas", name: "Atlas", time: nil), width: nil, dark: dark))
        let nameValues = name.pixels.brightness(in: CGRect(x: 28, y: 0, width: name.size.width - 28, height: name.size.height))
        let time = try #require(snapshot(AgentMessageHeader(profile: "atlas", name: "", time: "17:29"), width: nil, dark: dark))
        let timeValues = time.pixels.brightness(in: CGRect(x: 28, y: 0, width: time.size.width - 28, height: time.size.height))
        try #require(!nameValues.isEmpty && !timeValues.isEmpty)
        if dark {
            let brightest = nameValues.max()!, timeBrightest = timeValues.max()!
            #expect(brightest >= 200, "이름 가장 밝은 화소 \(brightest)")
            #expect((100...180).contains(timeBrightest), "시각 가장 밝은 화소 \(timeBrightest)")
        } else {
            let darkest = nameValues.min()!, timeDarkest = timeValues.min()!
            #expect(darkest <= 60, "이름 가장 어두운 화소 \(darkest)")
            #expect((100...180).contains(timeDarkest), "시각 가장 어두운 화소 \(timeDarkest)")
        }
    }

    // T-A4 (마): 실제 MessageRow의 머리줄이 이름을 cardInk로, 사진을 지름 22로 그린다.
    @Test(arguments: [true, false]) func realRowHeader(dark: Bool) async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let message = agentMessage(text: "안녕", state: .completed, profile: "atlas")
        let shot = try #require(snapshot(row(message, model: h.model, probe: BubbleWidthProbe()), width: chatWidth, dark: dark))
        let band = shot.pixels.brightness(in: CGRect(x: 48, y: 0, width: chatWidth - 48, height: 22))
        try #require(!band.isEmpty)
        if dark {
            #expect(band.max()! >= 200, "머리줄 띠 가장 밝은 화소 \(band.max()!)")
        } else {
            #expect(band.min()! <= 60, "머리줄 띠 가장 어두운 화소 \(band.min()!)")
        }
        let background = brightness(of: dark ? darkBackground : lightBackground)
        let avatarBottom = shot.pixels.brightness(in: CGRect(x: 20, y: 18, width: 22, height: 4))
        #expect(avatarBottom.contains { abs($0 - background) >= 30 }, "행 위 18~22pt, x 20~42에 사진 화소가 있다")
    }

    // T-A4 (바): agentRow 본문이 머리줄 뷰를 쓰고 AvatarView를 직접 쓰지 않는다.
    @Test func agentRowSourceUsesHeader() throws {
        let source = try chatViewSource()
        let start = try #require(source.range(of: "private var agentRow"))
        let end = try #require(source.range(of: "private var textBubble", range: start.upperBound..<source.endIndex))
        let body = source[start.lowerBound..<end.lowerBound]
        #expect(body.contains("AgentMessageHeader("))
        #expect(!body.contains("AvatarView("))
    }

    // T-A5 (AC-04): 사용자 행과 고객 카드 행은 바뀌지 않는다.
    @Test func userRowAndCustomerCardUnchanged() async throws {
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let user = Message(
            id: "m_user", topicID: "topic_a", seq: 1, authorKind: .user, text: "안녕", state: .completed, recipients: ["atlas"],
            createdAt: "2026-01-01T00:00:00Z", completedAt: "2026-01-01T00:00:01Z")
        #expect(rendered(user, model: h.model).bubble != nil)

        let completedCard = cardMessage(state: .completed, text: "승인 대기 · 고객 A")
        let streamingCard = cardMessage(state: .streaming, text: "")
        let layout = try #require(CustomerCardRules.layout(for: completedCard))
        try #require(CustomerCardRules.layout(for: streamingCard) != nil)
        let cardHeight = ViewProbe.fittingHeight(
            of: CustomerCardBubble(message: completedCard, layout: layout, model: h.model, buttons: []),
            width: BubbleMetrics.cardMaxWidth(rowContentWidth: 560))
        for message in [completedCard, streamingCard] {
            let drawn = rendered(message, model: h.model)
            #expect(drawn.bubble == nil, "\(message.state): 글 말풍선을 쓰지 않는다")
            #expect(drawn.height >= 22 + cardHeight, "\(message.state): 행 \(drawn.height) ≥ 22 + 카드 \(cardHeight)")
        }
    }
}
