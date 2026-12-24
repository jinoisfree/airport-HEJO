// 탑승권 카드와 접힌 줄의 그림·크기·접근성(AC-1.2, 1.7, 2.1~2.3, 3.1, 3.3~3.6). 직원 사진 저장소를 넣지 않아 첫 글자로 그린다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor
enum TicketProbe {
    static let phases: [TicketPhase] = [.working, .asking(question: false), .arrived, .failed, .stopped]

    static func row(
        _ holders: [TicketHolder], width: CGFloat, visible: Bool = false, open: @escaping (DelegationLink) -> Void = { _ in }
    ) -> TicketRow {
        TicketRow(holders: holders, showsTools: true, displayName: TicketSample.name, open: open, width: width, visible: visible)
    }

    static func dressed(_ view: some View, dark: Bool = true, reduceMotion: Bool = true) -> some View {
        let palette = TerminalPalette.make(isDark: dark)
        return view
            .environment(\.palette, palette).environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.hejoReduceMotion, reduceMotion).environment(\.ticketFlipMemory, TicketFlipMemory())
    }

    static func image(
        _ view: some View, width: CGFloat, height: CGFloat = 48, dark: Bool = true, reduceMotion: Bool = true, scale: CGFloat = 1
    ) throws -> RGBAImage {
        let renderer = ImageRenderer(content: dressed(
            view.frame(width: width, height: height, alignment: .leading)
                .background(TerminalPalette.make(isDark: dark).cardBackground), dark: dark, reduceMotion: reduceMotion))
        renderer.scale = scale
        return try #require(renderer.cgImage.flatMap(RGBAImage.init))
    }

    static func count(_ color: UInt32, in image: RGBAImage, x: Range<Int>? = nil, tolerance: Int = 24) -> Int {
        (0..<image.height).reduce(0) { sum, row in
            sum + (x ?? 0..<image.width).count { RGBAImage.close(image.rgb($0, row), color, tolerance: tolerance) }
        }
    }

    /// 같은 그림도 다시 그리면 색이 한 단계 다를 때가 있어 두 단계까지는 같다고 본다.
    static func same(_ a: RGBAImage, _ b: RGBAImage, x: Range<Int>) -> Bool {
        (0..<a.height).allSatisfy { row in x.allSatisfy { RGBAImage.close(a.rgb($0, row), b.rgb($0, row), tolerance: 2) } }
    }
}

@MainActor
@Suite("말하는 탑승권: 카드 그림")
struct TicketCardTests {
    /// 직원마다 사진 바탕색(저장소가 없을 때).
    private static let inks: [UInt32] = [0xB86A4B, 0x3D8F82, 0x4A78B5, 0x8A6FB0, 0x7D8A3C]

    private func crew(_ count: Int, _ phase: TicketPhase, tool: String? = nil, title: String = TicketSample.longTitle) -> [TicketHolder] {
        (0..<count).map { TicketSample.holder($0, $0 == 0 ? phase : .working, tool: tool, title: title) }
    }

    // MARK: 자리(AC-3.1)

    @Test("다섯 상태, 한 명부터 다섯 명까지 폭 300·470·613에서 높이 44이고 넘치지 않는다", arguments: [CGFloat(300), 370, 470, 613], [1, 2, 3, 5])
    func sizes(width: CGFloat, people: Int) {
        for phase in TicketProbe.phases {
            // `delegate_task`의 말이 가장 길다.
            let holders = crew(people, phase, tool: "delegate_task")
            let limit = min(width, VoiceTicketCard.maximumWidth)
            let row = ViewProbe.reportedSize(of: TicketProbe.row(holders, width: limit), proposedWidth: limit)
            #expect(row.height == 44, "\(phase) \(row)")
            #expect(row.width <= limit, "\(phase) \(people)명, 폭 \(width)에서 \(row.width)")
            let card = VoiceTicketCard(holders: holders, showsTools: true, displayName: TicketSample.name, open: { _ in })
            #expect(ViewProbe.reportedSize(of: card, proposedWidth: width) == CGSize(width: limit, height: 44))
        }
    }

    @Test("이름과 제목이 아주 길어도 폭 안에서 줄고 말은 그대로 다 보인다")
    func longNamesTruncate() throws {
        let holder = [TicketSample.holder(0, .working, tool: "delegate_task", title: String(repeating: "긴 제목 ", count: 40))]
        let long = TicketRow(
            holders: holder, showsTools: true, displayName: { _ in String(repeating: "긴이름", count: 20) }, open: { _ in },
            width: 300, visible: false)
        let size = ViewProbe.reportedSize(of: long, proposedWidth: 300)
        #expect(size.height == 44 && size.width <= 300 && size.width > 285, "\(size)")
        // 말의 줄(위쪽)은 짧은 이름일 때와 같다.
        let short = TicketProbe.row(holder, width: 300)
        #expect(TicketProbe.same(try speechBand(long), try speechBand(short), x: 50..<180))
    }

    private func speechBand(_ row: TicketRow) throws -> RGBAImage {
        try TicketProbe.image(row.frame(height: 20, alignment: .top).clipped(), width: 300, height: 20)
    }

    @Test("짧은 내용이면 폭도 그만큼만 차지한다")
    func widthFollowsContent() {
        let short = [TicketSample.holder(0, .working, title: "")]
        #expect(ViewProbe.reportedSize(of: TicketProbe.row(short, width: 470), proposedWidth: 470).width < 260)
    }

    // MARK: 상태(AC-1.2, 3.4)

    @Test("상태마다 표시와 색이 다르고, 밝은 화면은 진한 색을 쓴다", arguments: [true, false])
    func phaseColors(dark: Bool) throws {
        let marks: [(TicketPhase, UInt32)] = dark
            ? [(.asking(question: false), 0xFFC53D), (.arrived, 0x75BAFF), (.failed, 0xFF7B72)]
            : [(.asking(question: false), 0xD99A00), (.arrived, 0x2F86E0), (.failed, 0xD9443A)]
        // 표시는 큰 사진의 오른쪽 아래에 있다.
        let photo = 28..<48
        for quiet in [TicketPhase.working, .stopped] {
            let image = try TicketProbe.image(TicketProbe.row(crew(1, quiet), width: 470), width: 470, dark: dark)
            for (_, color) in marks { #expect(TicketProbe.count(color, in: image, x: photo) == 0) }
        }
        for (phase, color) in marks {
            let image = try TicketProbe.image(TicketProbe.row(crew(1, phase), width: 470), width: 470, dark: dark)
            #expect(TicketProbe.count(color, in: image, x: photo) > 40, "\(phase)")
        }
    }

    @Test("실패한 직원의 사진은 흐린 회색이다")
    func failedPhotoIsGray() throws {
        func photo(_ phase: TicketPhase) throws -> Int {
            // 오른쪽 아래의 표시와 겹치지 않는 왼쪽만 센다.
            TicketProbe.count(Self.inks[0], in: try TicketProbe.image(TicketProbe.row(crew(1, phase), width: 300), width: 300), x: 0..<24)
        }
        #expect(try photo(.working) > 400)
        #expect(try photo(.failed) < 10)
    }

    // MARK: 여러 명(AC-1.7)

    @Test("작은 사진은 넓은 폭에서 셋, 좁은 폭에서 둘까지이고 나머지는 +N이다", arguments: [CGFloat(300), 470])
    func matesAreLimited(width: CGFloat) throws {
        let limit = width == 300 ? 2 : 3
        for people in [1, 2, 3, 5] {
            let image = try TicketProbe.image(TicketProbe.row(crew(people, .working), width: width), width: width)
            for (index, ink) in Self.inks.enumerated() {
                // 단추의 쉬는 불투명도만큼 바탕이 섞인다.
                let pixels = TicketProbe.count(ink, in: image, tolerance: 16)
                #expect(index < min(people, limit + 1) ? pixels > 60 : pixels < 30, "\(people)명 중 \(index)번째: \(pixels)")
            }
        }
        // `+N`이 실제로 그려지고 숫자가 사람 수를 따른다.
        func mates(_ people: Int) throws -> RGBAImage {
            let view = TicketMates(mates: crew(people, .working), compact: limit == 2, displayName: TicketSample.name, open: { _ in })
            return try TicketProbe.image(view, width: 110)
        }
        let more = TicketMates.width(count: limit, compact: limit == 2)..<110
        #expect(!TicketProbe.same(try mates(limit), try mates(limit + 1), x: Int(more.lowerBound)..<110))
        #expect(!TicketProbe.same(try mates(limit + 1), try mates(limit + 2), x: Int(more.lowerBound)..<110))
        #expect(TicketMates.width(count: 0, compact: false) == 0)
        #expect(TicketMates.width(count: 4, compact: false) == TicketMates.width(count: 9, compact: false))
        #expect(TicketMates.width(count: 4, compact: true) == 65)
    }

    @Test("일하는 직원의 작은 사진에는 상태색 고리가 있고, 먼저 끝난 직원은 고리 없이 남는다")
    func finishedMateHasNoRing() throws {
        // 앞자리를 파랑으로 두고 초록 고리만 센다.
        func green(_ mate: TicketPhase?) throws -> Int {
            let holders = [TicketSample.holder(0, .arrived), TicketSample.holder(1, mate)]
            let image = try TicketProbe.image(TicketProbe.row(holders, width: 470), width: 470, scale: 2)
            #expect(TicketProbe.count(Self.inks[1], in: image, tolerance: 10) > 200)
            return TicketProbe.count(0x5FE0A0, in: image)
        }
        #expect(try green(.working) > 60)
        #expect(try green(nil) == 0)
    }

    // MARK: 멈춤(AC-3.3)

    @Test("보이고 동작 줄이기가 아닐 때만 사진이 움직인다", arguments: [TicketPhase.working, .asking(question: false)])
    func photoStopsWhenHidden(phase: TicketPhase) throws {
        func photo(at seconds: TimeInterval, visible: Bool, reduceMotion: Bool) throws -> RGBAImage {
            let row = TicketProbe.row(crew(1, phase), width: 300, visible: visible)
                .environment(\.ticketNow, Date(timeIntervalSinceReferenceDate: seconds))
            return try TicketProbe.image(row, width: 300, reduceMotion: reduceMotion)
        }
        let area = 0..<22
        let rest = try photo(at: 300, visible: false, reduceMotion: false)
        #expect(!TicketProbe.same(rest, try photo(at: 300.3, visible: true, reduceMotion: false), x: area))
        #expect(TicketProbe.same(rest, try photo(at: 300.3, visible: false, reduceMotion: false), x: area))
        #expect(TicketProbe.same(rest, try photo(at: 300.3, visible: true, reduceMotion: true), x: area))
    }

    @Test("조각의 바깥 모서리는 둥글고, 서 있는 동안에만 자기 칸 밖까지 그대로 보인다")
    func stubCornersOpenWhileStanding() throws {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        func image(_ elapsed: TimeInterval?, _ phase: TicketPhase = .arrived) throws -> RGBAImage {
            // 원근으로 좌우 3씩 커진 조각을 흉내 낸다.
            let stub = Color(hex: 0xFF00FF).padding(.horizontal, -3).frame(width: 72, height: 40)
                .modifier(TicketStubFrame(phase: phase, flippedAt: elapsed.map { _ in start }))
                .environment(\.ticketNow, start.addingTimeInterval(elapsed ?? 0))
            return try TicketProbe.image(stub.padding(.leading, 10), width: 100, height: 40)
        }
        func filled(_ image: RGBAImage, _ x: Int, _ y: Int) -> Bool { RGBAImage.close(image.rgb(x, y), 0xFF00FF, tolerance: 8) }
        for elapsed in [0, 0.2, 0.6, 1, nil] {
            let picture = try image(elapsed)
            #expect(!filled(picture, 81, 0) && !filled(picture, 83, 20) && !filled(picture, 8, 20) && filled(picture, 40, 20))
        }
        let standing = try image(0.4)
        #expect(filled(standing, 81, 0) && filled(standing, 83, 20) && filled(standing, 8, 20))
        // 테두리는 앞면에만 있다.
        #expect(try !filled(image(0.1), 81, 20) && filled(image(0.6), 81, 20) && filled(image(nil), 81, 20))
        #expect(try !filled(image(nil, .stopped), 81, 20))
    }

    @Test("스크롤 영역의 보이는 곳과 겹칠 때만 보임이다")
    func scrollOverlap() async {
        final class Box { var values: [Bool] = [] }
        func overlap(above: CGFloat, scrolls: Bool = true) async -> Bool? {
            let box = Box()
            let content = VStack(spacing: 0) {
                Color.clear.frame(height: above)
                Color.clear.frame(height: 44).onScrollOverlap { box.values.append($0) }
            }
            let host = NSHostingView(rootView: AnyView(
                Group { if scrolls { ScrollView { content } } else { content } }.frame(width: 200, height: 100, alignment: .top)))
            host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
            for _ in 0..<100 where box.values.isEmpty {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
            return box.values.last
        }
        #expect(await overlap(above: 20) == true)
        #expect(await overlap(above: 80) == true)
        #expect(await overlap(above: 400) == false)
        #expect(await overlap(above: 400, scrolls: false) == true)
    }
}

@MainActor
@Suite("말하는 탑승권: 접힌 줄과 줄 고르기")
struct ClosedDelegationRowTests {
    private func row(_ holder: TicketHolder, name: String = "노바") -> ClosedDelegationRow {
        ClosedDelegationRow(link: holder.link, displayName: name, open: {})
    }

    @Test("접힌 줄은 높이 26이고 길면 폭 안에서 준다", arguments: [CGFloat(300), 470, 613])
    func size(width: CGFloat) {
        for role in ["sent", "report"] {
            let long = row(TicketSample.holder(0, nil, title: String(repeating: "긴 제목 ", count: 40), role: role))
            #expect(ViewProbe.reportedSize(of: long, proposedWidth: width) == CGSize(width: min(width, 470), height: 26))
        }
    }

    @Test("넘긴 줄에는 색이 없고, 보고 줄은 앞에 자세히 보기가 붙어 더 길다")
    func looks() throws {
        for dark in [true, false] {
            let image = try TicketProbe.image(row(TicketSample.holder(0, nil)), width: 300, height: 26, dark: dark)
            for phase in TicketProbe.phases where phase != .stopped {
                let tone = try #require(NSColor(TicketTone.color(phase, scheme: dark ? .dark : .light)).usingColorSpace(.sRGB))
                let rgb = [tone.redComponent, tone.greenComponent, tone.blueComponent].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
                #expect(TicketProbe.count(rgb, in: image) == 0, "\(phase)")
            }
        }
        func end(_ role: String) throws -> Int {
            let image = try TicketProbe.image(row(TicketSample.holder(0, nil, role: role)), width: 470, height: 26)
            let ground = image.rgb(469, 13)
            return try #require((0..<470).last { image.rgb($0, 13) != ground })
        }
        #expect(try end("report") - end("sent") > 50)
    }

    @Test("진행 중인 넘긴 줄이 하나라도 있으면 모두 탑승권 하나로, 없으면 줄마다 접힌 줄이다")
    func choosesTicketOrRows() {
        let mixed = [TicketSample.holder(0, nil), TicketSample.holder(1, .working)]
        #expect(DelegationLinksView.ticket(mixed) == mixed)
        #expect(DelegationLinksView.ticket([TicketSample.holder(0, nil), TicketSample.holder(1, nil)]).isEmpty)
        #expect(DelegationLinksView.ticket([]).isEmpty)
    }

    @Test("상태를 모르면 줄마다 접힌 줄이고 사이는 5다. 보고 줄 아래 결제 후 화면은 주제를 알 때만 있다")
    func linksHeight() async {
        let harness = await TerminalHarness.make { DelegationScene.install($0) }
        defer { harness.cleanup() }
        func height(_ links: [DelegationLink], topicID: String? = nil) -> CGFloat {
            ViewProbe.fittingHeight(of: DelegationLinksView(links: links, model: harness.model, topicID: topicID), width: 360)
        }
        let sent = TicketSample.holder(0, nil).link, other = TicketSample.holder(1, nil, role: "forwarded").link
        var report = TicketSample.holder(2, nil, role: "report").link
        #expect(height([sent]) == 26)
        #expect(height([sent, other, report]) == 88.0)
        report.screenAttachmentID = "att_1"
        #expect(height([sent, report], topicID: "topic_a") > 140)
        // 가벼운 창은 빈 주제를 넘겨 화면을 읽지 않는다.
        #expect(height([sent, report], topicID: "") == 57.0)
    }
}

@MainActor
@Suite("말하는 탑승권: 접근성", .oneWindow)
struct TicketAccessibilityTests {
    @Test("라벨은 줄 문구에 자기 말을 더하고, 먼저 끝난 직원은 줄 문구만이다")
    func labels() {
        func label(_ holder: TicketHolder, showsTools: Bool = true) -> String {
            VoiceTicketCard.label(for: holder, displayName: "노바", showsTools: showsTools)
        }
        let working = TicketSample.holder(0, .working, tool: "web_search")
        #expect(label(working) == "넘긴 작업 · 노바의 HJ100 안내문 고치기, 웹에서 찾고 있어요")
        #expect(label(working, showsTools: false) == "넘긴 작업 · 노바의 HJ100 안내문 고치기, 일하고 있어요")
        #expect(label(TicketSample.holder(0, .arrived, title: "")) == "넘긴 작업 · 노바의 HJ100, 다 했어요, 결과 보세요")
        #expect(label(TicketSample.holder(0, nil)) == "넘긴 작업 · 노바의 HJ100 안내문 고치기")
    }

    @Test("여러 명이면 직원마다 누를 수 있는 항목이고 앞자리가 돌아가도 순서와 문구가 같다")
    func everyHolderIsPressable() async throws {
        final class Box { var opened: [String] = [] }
        let box = Box()
        let holders = [TicketSample.holder(0, .working), TicketSample.holder(1, .working, tool: "patch"), TicketSample.holder(2, nil)]
        keepTestLoopRunning()
        NSApplication.shared.finishLaunching()
        // 화면 밖에 둔 창이다.
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 470, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        defer { RowInteraction.close(window) }
        for second in [0.0, 3] {
            let row = TicketProbe.row(holders, width: 470, visible: true) { box.opened.append($0.id) }
                .environment(\.ticketNow, Date(timeIntervalSinceReferenceDate: second))
            window.contentView = NSHostingView(rootView: TicketProbe.dressed(row, reduceMotion: false))
            window.orderBack(nil)
            var nodes: [AXNode] = []
            for _ in 0..<200 where nodes.count != 3 {
                window.contentView?.layoutSubtreeIfNeeded()
                nodes = RowInteraction.find(window, identifier: DelegationLinksView.accessibilityID)
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(nodes.map { $0.label ?? $0.title } == [
                "넘긴 작업 · 노바의 HJ100 안내문 고치기, 일하고 있어요", "넘긴 작업 · 미라의 HJ101 안내문 고치기, 파일 고치고 있어요",
                "넘긴 작업 · 소라의 HJ102 안내문 고치기",
            ])
            box.opened = []
            for node in nodes { inNestedRunLoop { _ = AXUIElementPerformAction(node.element, kAXPressAction as CFString) } }
            #expect(box.opened == ["hdg_0", "hdg_1", "hdg_2"])
        }
    }

    @Test("바뀐 상태를 저절로 읽어 주는 코드가 없다")
    func nothingIsAnnounced() throws {
        let root = RepositoryFiles.root.appendingPathComponent("apps/macos/HejoApp/Sources/HejoApp/Terminal/VoiceTicket")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        #expect(files.count > 5)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for word in ["updatesFrequently", "AccessibilityNotification", "NSAccessibility.post"] {
                #expect(!source.contains(word), "\(file.lastPathComponent): \(word)")
            }
        }
    }
}
