// T-07a: 통화 버튼·통화 줄·종료 기록을 실제로 그려 버튼의 동작, 좁은 폭, 읽기 이름을 본다.
// HEJO_VOICE_EVIDENCE에 폴더를 주면 상태별 그림을 저장한다(눈으로 확인하는 용도).
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

/// 화면이 부른 동작을 적기만 하는 통화.
@MainActor
@Observable
final class FakeVoiceCalling: VoiceCalling {
    var phase: VoicePhase
    var topicID: String? = "topic_voice"
    var startedAt: Date?
    var muted = false
    var deepNext = false
    var caption: VoiceCaption?
    var lastEnded: VoiceEndedRecord?
    var settings: HeadVoice?
    var enabling = false
    private(set) var calls: [String] = []

    init(_ phase: VoicePhase, seconds: TimeInterval = 31.5) {
        self.phase = phase
        startedAt = phase.isInCall && phase != .connecting ? Date(timeIntervalSinceNow: -seconds) : nil
    }

    func start() { calls.append("start") }
    func hangUp() { calls.append("hangUp") }
    func toggleMute() { calls.append("toggleMute"); muted.toggle() }
    func stopSpeaking() { calls.append("stopSpeaking") }
    func cancelTurn() { calls.append("cancelTurn") }
    func toggleDeepNext() { calls.append("toggleDeepNext"); deepNext.toggle() }
    func openTopic() { calls.append("openTopic") }
    func enable() { calls.append("enable"); enabling = true }
    func dismiss() { calls.append("dismiss") }
    func handle(_ event: HejoEvent) {}
    func quiets(_ event: HejoEvent) -> Bool { false }
}

@MainActor
@Suite("음성 통화 화면", .serialized, .oneWindow)
struct VoiceCallViewTests {
    /// 라이트 창 최소 너비에서 채팅 칸의 너비(좌우 12씩).
    private static let lightChat = LightWindowLayout.minimumSize.width - 24

    private static func styled<V: View>(_ view: V, dark: Bool = true) -> some View {
        let palette = TerminalPalette.make(isDark: dark)
        return view.environment(\.palette, palette).environment(\.hejoReduceMotion, true)
            .foregroundStyle(palette.cardInk).environment(\.colorScheme, dark ? .dark : .light)
    }

    private static func caption(_ text: String, _ role: VoiceCaption.Role) -> VoiceCaption {
        VoiceCaption(role: role, text: text, final: false)
    }

    /// 그림과 폭 시험이 함께 쓰는 모든 상태.
    private static func scenes() -> [(name: String, calling: FakeVoiceCalling)] {
        func make(_ phase: VoicePhase, _ change: (FakeVoiceCalling) -> Void = { _ in }) -> FakeVoiceCalling {
            let calling = FakeVoiceCalling(phase)
            change(calling)
            return calling
        }
        var out: [(String, FakeVoiceCalling)] = [
            ("connecting", make(.connecting)),
            ("listening", make(.listening) { $0.caption = caption("회의 자료는 고급 모델로 꼼꼼하게 정리하고 그다음에 내일 일정도 같이 알려 줘", .user) }),
            ("listening-deep", make(.listening) { $0.deepNext = true }),
            ("muted", make(.listening) { $0.muted = true }),
            ("thinking", make(.thinking(deep: false)) { $0.caption = caption("오늘 일정 뭐 있어?", .user) }),
            ("thinking-deep", make(.thinking(deep: true))),
            ("speaking", make(.speaking(deep: false)) { $0.caption = caption("자료를 세 부분으로 정리했어요. 먼저 지난달 결과부터 말씀드릴게요", .assistant) }),
            ("speaking-deep-hour", make(.speaking(deep: true)) { $0.startedAt = Date(timeIntervalSinceNow: -3723.5) }),
            ("asking", make(.asking)),
        ]
        out += VoiceFailure.allCases.map { ("failed-\($0)", make(.failed($0))) }
        out += VoiceSetupNeed.allCases.filter { $0 != .enable }.map { ("setup-\($0)", make(.needsSetup($0))) }
        for auth in ["api_key", "nous", "auto", nil] {
            out.append(("enable-\(auth ?? "unknown")", make(.needsSetup(.enable)) {
                $0.settings = auth.map(VoiceCallTextTests.settings)
            }))
        }
        out.append(("enabling", make(.needsSetup(.enable)) { $0.enabling = true }))
        return out
    }

    // MARK: 폭과 높이

    @Test("통화 줄은 라이트 최소 창과 전체 채팅 칸에서 넘치지 않는다")
    func barFits() {
        for width in [Self.lightChat, TerminalColumnLayout.chatMinimum] {
            for scene in Self.scenes() {
                let size = ViewProbe.reportedSize(of: VoiceCallBar(calling: scene.calling, openHeadSettings: {}), proposedWidth: width)
                #expect(size.width <= width && size.height > 40, "\(scene.name) \(width): \(size)")
            }
        }
        #expect(ViewProbe.fittingHeight(of: VoiceCallBar(calling: FakeVoiceCalling(.idle)), width: Self.lightChat) == 0)
    }

    @Test("켜기 안내는 자리가 모자라면 안내만 줄어들고 정한 높이를 넘지 않는다")
    func enableGuideInShortWindow() {
        let calling = FakeVoiceCalling(.needsSetup(.enable))
        calling.settings = VoiceCallTextTests.settings("api_key")
        let bar = VoiceCallBar(calling: calling)
        let full = ViewProbe.reportedSize(of: bar, proposedWidth: Self.lightChat)
        #expect(full.height < 230, "\(full)")
        let short = ViewProbe.reportedSize(of: bar, proposedWidth: Self.lightChat, height: 150)
        #expect(short.height <= 150, "\(short)")
    }

    @Test("가장 낮은 라이트 창에서도 통화 줄이 실제 입력창을 줄이거나 채팅 칸을 넘지 않는다")
    func keepsComposerInShortestWindow() async throws {
        let h = await TerminalHarness.make { ControlRoomScene.install($0) }
        defer { h.model.shutdown(); h.cleanup() }
        h.model.presentation.onSwitch = { _ in true }
        try #require(h.model.switchTerminalMode())
        try #require(await waitUntil { h.model.lightReady && h.model.selectedTopic != nil })
        let topic = try #require(h.model.selectedTopic)
        let composer = SizeSink()
        // 위쪽 막대 56, 관제실 줄 138+24, 아래 여백 12를 뺀 채팅 칸과 가장 높은 머리.
        let chat = LightWindowLayout.minimumSize.height - 56 - ControlRoomBox.height - 24 - 12
        func height(_ calling: FakeVoiceCalling) -> (composer: CGFloat, whole: CGSize) {
            let column = VStack(spacing: 0) {
                Color.clear.frame(height: ChatHeaderLayout.maxHeight)
                Color.clear.frame(maxHeight: .infinity)
                VoiceCallBar(calling: calling)
                ComposerView(model: h.model, topic: topic)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { composer.size = $0 }
            }.environment(\.isLightTerminal, true)
            let whole = ViewProbe.reportedSize(of: column, proposedWidth: Self.lightChat, height: chat)
            return (composer.size.height, whole)
        }
        let plain = height(FakeVoiceCalling(.idle))
        #expect(plain.composer > 60)
        for scene in Self.scenes() {
            let shown = height(scene.calling)
            #expect(shown.composer == plain.composer && shown.whole.height <= chat, "\(scene.name): \(shown), 원래 \(plain)")
        }
    }

    /// 통합 뒤 라이트 위쪽 막대(`TopBarView`)와 같은 칸: 신호등 · 이름 · 통화 · 고정 · 모드.
    private struct LightTopBar: View {
        let calling: any VoiceCalling
        var showsControls = false

        var body: some View {
            HStack(spacing: 16) {
                HStack(spacing: 8) { ForEach(0..<3) { _ in Circle().frame(width: 12, height: 12) } }
                Text("HEJO. 터미널").font(.system(size: 15, weight: .bold)).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                VoiceCallButton(calling: calling, compact: true, showsControls: showsControls)
                Image(systemName: "pin").frame(width: 28, height: 30)
                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 28, height: 30)
            }
            .padding(.horizontal, 24).frame(height: 56)
        }
    }

    /// 전체 창의 위쪽 막대와 같은 칸. 주제 이름만 줄어든다.
    private struct FullTopBar: View {
        let calling: any VoiceCalling

        var body: some View {
            HStack(spacing: 16) {
                HStack(spacing: 8) { ForEach(0..<3) { _ in Circle().frame(width: 12, height: 12) } }
                Text("HEJO. 터미널").font(.system(size: 15, weight: .bold)).lineLimit(1).fixedSize()
                Text(String(repeating: "아주 긴 주제 이름 ", count: 30)).lineLimit(1)
                Spacer(minLength: 8)
                Text("14:06").font(.mono(15, .medium)).fixedSize()
                Text("연결됨").font(.system(size: 12)).fixedSize()
                HStack(spacing: 8) {
                    VoiceCallButton(calling: calling, compact: false, showsControls: true)
                    Text("내 답 필요 12").font(.system(size: 13, weight: .semibold)).fixedSize()
                        .padding(.horizontal, 12).frame(height: 30).overlay(Capsule().strokeBorder(lineWidth: 1))
                }
                Image(systemName: "arrow.down.right.and.arrow.up.left").frame(width: 28, height: 30)
            }
            .padding(.horizontal, 24).frame(height: 56)
        }
    }

    @Test("위쪽 막대는 두 창의 최소 너비에서 넘치지 않는다")
    func topBarFits() {
        let light = LightWindowLayout.minimumSize.width, full = TerminalColumnLayout.minimumWindowWidth
        for scene in Self.scenes() + [("idle", FakeVoiceCalling(.idle))] {
            for controls in [false, true] {
                let size = ViewProbe.reportedSize(of: LightTopBar(calling: scene.calling, showsControls: controls), proposedWidth: light)
                #expect(size.width <= light, "\(scene.name) 라이트: \(size)")
            }
            let size = ViewProbe.reportedSize(of: FullTopBar(calling: scene.calling), proposedWidth: full)
            #expect(size.width <= full, "\(scene.name) 전체: \(size)")
        }
    }

    // MARK: 누르기

    /// 창에 띄워 식별자로 찾은 버튼을 실제 마우스처럼 누른다.
    private func press<V: View>(_ view: V, _ identifiers: [String]) async throws {
        let window = RowInteraction.show(Self.styled(view.frame(width: 460, height: 320)), size: CGSize(width: 460, height: 320))
        defer { RowInteraction.close(window) }
        for identifier in identifiers {
            var found: [AXNode] = []
            let ready = await waitUntil(timeout: .seconds(5)) {
                window.contentView?.layoutSubtreeIfNeeded()
                found = RowInteraction.find(window, identifier: identifier)
                return found.contains { $0.frame.width > 0 }
            }
            try #require(ready, "\(identifier) 버튼이 없다")
            let node = try #require(found.first { $0.frame.width > 0 })
            #expect(node.label?.isEmpty == false || node.title?.isEmpty == false, "\(identifier) 읽기 이름이 없다")
            await RowInteraction.click(window, node)
        }
    }

    @Test("통화 줄의 버튼은 저마다 맡은 동작만 부른다")
    func barButtons() async throws {
        let cases: [(VoicePhase, [String], [String])] = [
            (.listening, ["voice.deep", "voice.mute", "voice.hangUp"], ["toggleDeepNext", "toggleMute", "hangUp"]),
            (.thinking(deep: true), ["voice.cancelTurn"], ["cancelTurn"]),
            (.speaking(deep: false), ["voice.stopSpeaking"], ["stopSpeaking"]),
            (.failed(.connectionLost), ["voice.retry", "voice.dismiss"], ["start", "dismiss"]),
            (.needsSetup(.signIn), ["voice.retry", "voice.dismiss"], ["start", "dismiss"]),
        ]
        for (phase, identifiers, calls) in cases {
            let calling = FakeVoiceCalling(phase)
            try await press(VoiceCallBar(calling: calling), identifiers)
            #expect(calling.calls == calls, "\(phase)")
        }
    }

    @Test("켜기는 '음성대화 켜기'를 누를 때만 부르고, 켜는 동안에는 다시 눌리지 않는다")
    func enableOnlyWhenPressed() async throws {
        let shown = FakeVoiceCalling(.needsSetup(.enable))
        shown.settings = VoiceCallTextTests.settings("api_key")
        try await press(VoiceCallBar(calling: shown), ["voice.dismiss"])
        #expect(shown.calls == ["dismiss"])

        let calling = FakeVoiceCalling(.needsSetup(.enable))
        try await press(VoiceCallBar(calling: calling), ["voice.enable", "voice.enable", "voice.dismiss"])
        #expect(calling.enabling && calling.calls == ["enable"])
    }

    @Test("마이크 거부는 시스템 설정의 마이크 화면을, 헤드 미지정은 설정을 연다")
    func opensSettings() async throws {
        let opened = StudioOpenedURLs()
        let denied = FakeVoiceCalling(.needsSetup(.microphoneDenied))
        try await press(VoiceCallBar(calling: denied).environment(\.openURL, OpenURLAction { opened.append($0); return .handled }),
                        ["voice.microphoneSettings"])
        #expect(opened.urls == [VoiceCallBar.microphoneSettings] && denied.calls.isEmpty)
        #expect(VoiceCallBar.microphoneSettings.absoluteString.hasSuffix("?Privacy_Microphone"))

        var count = 0
        let missing = FakeVoiceCalling(.needsSetup(.headMissing))
        try await press(VoiceCallBar(calling: missing, openHeadSettings: { count += 1 }), ["voice.headSettings"])
        #expect(count == 1 && missing.calls.isEmpty)
    }

    @Test("위쪽 버튼은 통화 전에는 시작하고, 통화 중에는 음성 주제를 연다")
    func topButton() async throws {
        let idle = FakeVoiceCalling(.idle)
        try await press(VoiceCallButton(calling: idle, compact: false), ["voice.start"])
        #expect(idle.calls == ["start"])
        let active = FakeVoiceCalling(.listening)
        try await press(VoiceCallButton(calling: active, compact: true), ["voice.open"])
        #expect(active.calls == ["openTopic"])
        let away = FakeVoiceCalling(.listening)
        try await press(VoiceCallButton(calling: away, compact: false, showsControls: true), ["voice.open", "voice.mute", "voice.hangUp"])
        #expect(away.calls == ["openTopic", "toggleMute", "hangUp"])
    }

    @Test("종료 기록의 '다시 통화'는 통화 중이 아닐 때만 보인다")
    func endedRow() async throws {
        let record = VoiceEndedRecord(topicID: "topic_voice", endedAt: .now, duration: 192, reason: .idle)
        let idle = FakeVoiceCalling(.idle)
        try await press(VoiceEndedRow(record: record, calling: idle), ["voice.callAgain"])
        #expect(idle.calls == ["start"])
        let window = RowInteraction.show(Self.styled(VoiceEndedRow(record: record, calling: FakeVoiceCalling(.listening))),
                                         size: CGSize(width: 460, height: 120))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(5)) {
            RowInteraction.nodes(window).contains { $0.text?.contains("통화 종료 · 3분 12초") == true }
        })
        #expect(RowInteraction.find(window, identifier: "voice.callAgain").isEmpty)
    }

    @Test("읽기 이름과 값에 지금 상태가 담긴다")
    func accessibility() async throws {
        let calling = FakeVoiceCalling(.thinking(deep: true))
        calling.muted = true
        calling.caption = Self.caption("일정 알려 줘", .user)
        let window = RowInteraction.show(Self.styled(VStack {
            VoiceCallButton(calling: calling, compact: false)
            VoiceCallBar(calling: calling)
        }), size: CGSize(width: 460, height: 200))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(5)) { !RowInteraction.find(window, identifier: "voice.mute").isEmpty })
        let nodes = RowInteraction.nodes(window)
        #expect(nodes.contains { $0.identifier == "voice.open" && $0.label == "음소거됨, 고급 모델로 생각하는 중" })
        #expect(nodes.contains { $0.identifier == "voice.mute" && $0.label == "음소거" })
        #expect(nodes.contains { $0.identifier == "voice.hangUp" && $0.label == "통화 끊기" })
        #expect(nodes.contains { $0.identifier == "voice.cancelTurn" && $0.label == "답 취소" })
        #expect(nodes.contains { $0.label == "자막, 일정 알려 줘" || $0.value == "자막, 일정 알려 줘" })
    }

    @Test("끊긴 통화의 상단 버튼은 진행 중이라고 읽지 않는다")
    func failedCallAccessibility() async throws {
        let calling = FakeVoiceCalling(.failed(.connectionLost))
        let window = RowInteraction.show(Self.styled(VoiceCallButton(calling: calling, compact: false, showsControls: true)),
                                         size: CGSize(width: 460, height: 120))
        defer { RowInteraction.close(window) }
        try #require(await waitUntil(timeout: .seconds(5)) {
            RowInteraction.find(window, identifier: "voice.open").contains { $0.label == "통화 끊김" }
        })
        let nodes = RowInteraction.nodes(window)
        #expect(!nodes.contains { $0.label == "진행 중인 통화" || $0.title == "진행 중인 통화" })
        #expect(!nodes.contains { $0.identifier == "voice.hangUp" })
    }

    // MARK: 그림

    @Test("라이트·다크와 모든 상태를 그린다")
    func renders() throws {
        let record = VoiceEndedRecord(topicID: "topic_voice", endedAt: .now, duration: 192, reason: .user)
        let locked = VoiceEndedRecord(topicID: "topic_voice", endedAt: .now, duration: 47, reason: .screenLocked)
        for dark in [true, false] {
            let palette = TerminalPalette.make(isDark: dark)
            let theme = dark ? "dark" : "light"
            for width in [Self.lightChat, TerminalColumnLayout.chatMinimum] {
                let bars = HStack(alignment: .top, spacing: 16) {
                    ForEach([0, 1], id: \.self) { column in
                        VStack(spacing: 8) {
                            ForEach(Array(Self.scenes().enumerated()).filter { ($0.offset < 14) == (column == 0) }, id: \.offset) {
                                VoiceCallBar(calling: $0.element.calling, openHeadSettings: {})
                            }
                            if column == 1 {
                                VoiceEndedRow(record: record, calling: FakeVoiceCalling(.idle))
                                VoiceEndedRow(record: locked, calling: FakeVoiceCalling(.idle))
                            }
                        }
                        .frame(width: width).padding(.vertical, 12).background(palette.cardBackground)
                    }
                }
                try save(bars.padding(12).background(palette.background), "bar-\(theme)-\(Int(width))", dark: dark)
            }
            let tops = Self.scenes().filter { !$0.name.hasPrefix("enabl") && !$0.name.hasPrefix("setup") } + [("idle", FakeVoiceCalling(.idle))]
            let light = VStack(spacing: 0) {
                ForEach(Array(tops.enumerated()), id: \.offset) { _, scene in
                    HStack(spacing: 8) {
                        LightTopBar(calling: scene.calling).frame(width: 380)
                        LightTopBar(calling: scene.calling).frame(width: 500)
                        LightTopBar(calling: scene.calling, showsControls: true).frame(width: 500)
                    }
                }
            }
            try save(light.foregroundStyle(palette.ink).background(palette.background), "top-light-window-\(theme)", dark: dark)
            let full = VStack(spacing: 0) {
                ForEach(Array(tops.enumerated()), id: \.offset) { _, scene in
                    FullTopBar(calling: scene.calling).frame(width: TerminalColumnLayout.minimumWindowWidth)
                }
            }
            try save(full.foregroundStyle(palette.ink).background(palette.background), "top-full-window-\(theme)", dark: dark)
        }
    }

    private func save<V: View>(_ view: V, _ name: String, dark: Bool) throws {
        let hosting = NSHostingView(rootView: Self.styled(view.fixedSize(), dark: dark))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(hosting.bounds.width * 2), pixelsHigh: Int(hosting.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = hosting.bounds.size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 10_000, "\(name) 그림이 비어 있다")
        guard let folder = ProcessInfo.processInfo.environment["HEJO_VOICE_EVIDENCE"] else { return }
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
}
