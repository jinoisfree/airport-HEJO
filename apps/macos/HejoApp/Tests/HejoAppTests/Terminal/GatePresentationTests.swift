import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@Suite struct GatePresentationTests {
    @Test func withoutUnreadEveryStatusShowsItsServerWord() {
        for status in ProjectStatus.allCases {
            let gate = GatePresentation(status: status, hasUnread: false)
            #expect(gate.word == status.rawValue)
            #expect(!gate.isArrived)
            #expect(!gate.showsUnreadDot)
            #expect(!gate.hasUnread)
        }
        #expect(ProjectStatus.allCases.count == 6)
    }

    @Test(arguments: [ProjectStatus.departed, .open])
    func restingStatusBecomesArrivedWithoutADot(_ status: ProjectStatus) {
        let gate = GatePresentation(status: status, hasUnread: true)
        #expect(gate.word == "ARRIVED")
        #expect(gate.isArrived)
        #expect(!gate.showsUnreadDot)
        #expect(gate.hasUnread)
    }

    @Test(arguments: [ProjectStatus.holding, .paging, .boarding, .delayed])
    func urgentStatusKeepsItsWordAndAddsADot(_ status: ProjectStatus) {
        let gate = GatePresentation(status: status, hasUnread: true)
        #expect(gate.word == status.rawValue)
        #expect(!gate.isArrived)
        #expect(gate.showsUnreadDot)
        #expect(gate.hasUnread)
    }

    @Test func arrivedAndDotUseTheBoardBlueWhileOtherInksStay() {
        let blue = Color(hex: 0x75BAFF, opacity: 1)
        #expect(GatePresentation(status: .departed, hasUnread: true).ink == blue)
        #expect(GatePresentation(status: .open, hasUnread: true).ink == blue)
        #expect(GatePresentation.unreadInk == blue)
        #expect(GatePresentation(status: .boarding, hasUnread: false).ink == Color(hex: 0x5FE0A0, opacity: 1))
        // 점이 붙는 상태의 글자판 색은 서버 상태 색 그대로다.
        #expect(GatePresentation(status: .boarding, hasUnread: true).ink == Color(hex: 0x5FE0A0, opacity: 1))
        #expect(GatePresentation(status: .departed, hasUnread: false).ink == Color(hex: 0x5D6470, opacity: 1))
    }
}

// MARK: 직원 사진이 있는 칸(head-wait-flight REQ-4)

/// 메모리 사진 열쇠. 실제 키체인을 읽지 않는다.
struct GatePhotoKeys: AgentPhotoKeys {
    var root: Data?
    func read(account: String) async throws -> Data? { root }
    func insert(_ key: Data, account: String) async throws { Issue.record("사진 키 생성 시도") }
}

/// 실제 칸 폭(열 216에서 오른쪽 여백 4를 뺀 값)에 그린 프로젝트 칸.
@MainActor private enum GateCard {
    nonisolated static let width: CGFloat = 212
    static let blue: UInt32 = 0x75BAFF
    static let green: UInt32 = 0x5FE0A0
    static let amber: UInt32 = 0xFFC53D
    static let red: UInt32 = 0xFF7B72

    /// 가나다순이 그대로 앞에서부터의 순서가 되는 직원들.
    static func crew(_ statuses: [MemberStatus]) -> [Member] {
        let names = ["가온", "노바", "다온", "미라", "하루"]
        return zip(names, statuses).enumerated().map {
            Member(profile: "p\($0.offset)", displayName: $0.element.0, status: $0.element.1, joinedAt: Fixture.ts)
        }
    }

    static func project(_ status: ProjectStatus, crew: [Member], topics: Int = 12, name: String = "여행 일정") -> Project {
        Project(id: "proj", name: name, status: status, topicCount: topics, members: crew, createdAt: Fixture.ts, updatedAt: Fixture.ts)
    }

    static func image(_ box: GateBox, dark: Bool = true) throws -> CGImage {
        let palette = TerminalPalette.make(isDark: dark)
        let renderer = ImageRenderer(content: box.frame(width: width).background(palette.background)
            .environment(\.palette, palette).environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.hejoReduceMotion, true))
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }

    static func pixels(_ box: GateBox, dark: Bool = true) throws -> RunwayPixels {
        try #require(RunwayPixels(image(box, dark: dark)))
    }
}

/// 그림 한 장에서 점 좌표(왼쪽 위 원점, pt)의 색을 본다.
private extension RunwayPixels {
    func shows(_ hex: UInt32, atX x: CGFloat, _ y: CGFloat, tolerance: Int = 14) -> Bool {
        let scale = CGFloat(width) / GateCard.width
        let (r, g, b, _) = rgba(Int(x * scale), Int(y * scale))
        return abs(r - Int(hex >> 16 & 0xFF)) <= tolerance && abs(g - Int(hex >> 8 & 0xFF)) <= tolerance && abs(b - Int(hex & 0xFF)) <= tolerance
    }

    /// 같은 것을 다시 그려도 화소 몇 개가 한 채널에서 1씩 달라질 때가 있다(반올림). 그만큼은 같은 그림으로 본다.
    /// 상태 색은 수십씩 다르므로 이 여유로 가려지지 않는다.
    static let redrawNoise = 2

    static func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int)) -> Bool {
        abs(a.0 - b.0) <= redrawNoise && abs(a.1 - b.1) <= redrawNoise && abs(a.2 - b.2) <= redrawNoise && abs(a.3 - b.3) <= redrawNoise
    }

    func matches(_ other: RunwayPixels) -> Bool {
        bytes.count == other.bytes.count && zip(bytes, other.bytes).allSatisfy { abs(Int($0) - Int($1)) <= Self.redrawNoise }
    }

    /// 그 구역에서 이 색에 가까운 화소 수.
    func count(_ hex: UInt32, x: Range<CGFloat>, y: Range<CGFloat>, tolerance: Int = 40) -> Int {
        let step = GateCard.width / CGFloat(width)
        return stride(from: x.lowerBound, to: x.upperBound, by: step).reduce(0) { sum, px in
            sum + stride(from: y.lowerBound, to: y.upperBound, by: step).count { shows(hex, atX: px, $0, tolerance: tolerance) }
        }
    }
}

/// 사진 지름 42·32·25, 겹침 11·9, 앞 여백 11에서 나오는 자리(칸 높이 72의 가운데 36).
private enum GateSpot {
    /// 사진마다 왼쪽 끝, 가운데, 고리 위쪽(사진 밖 3.5, 굵기 2.5의 한가운데).
    static let first = (left: CGFloat(11), center: CGFloat(32), ringTop: CGFloat(36 - 21 - 2.25))
    static let second = (left: CGFloat(42), center: CGFloat(58), ringTop: CGFloat(36 - 16 - 2.25))
    static let third = (left: CGFloat(65), center: CGFloat(77.5), ringTop: CGFloat(36 - 12.5 - 2.25))
    /// `+N`의 위쪽 가장자리 안쪽(사진 묶음 오른쪽 끝 90에서 5, 아래 끝 57에서 3 나간 높이 15의 딱지).
    static let more = CGPoint(x: 86, y: 46.7)
    /// 글이 시작되는 자리(사진 셋).
    static let text: CGFloat = 98
}

@Suite("프로젝트 칸 그림") @MainActor struct GateBoxRenderTests {
    private func box(
        _ status: ProjectStatus, _ statuses: [MemberStatus], current: Bool = false, pinned: Bool = false, unread: Bool = false,
        authors: Set<String> = [], position: Int = 1, topics: Int = 12, name: String = "여행 일정"
    ) -> GateBox {
        GateBox(project: GateCard.project(status, crew: GateCard.crew(statuses), topics: topics, name: name), position: position,
                isCurrent: current, isPinned: pinned, hasUnread: unread, unreadAuthors: authors)
    }

    // AC-4.1
    @Test func photosShrinkAndOverlapUpToThree() throws {
        func photo(_ index: Int) -> UInt32 { AvatarPalette.hex(for: "p\(index)") }
        let one = try GateCard.pixels(box(.boarding, [.standby]))
        #expect(one.width == 424 && one.height == 144, "칸은 폭 212, 높이 72")
        #expect(one.shows(photo(0), atX: 14, 36) && one.shows(photo(0), atX: 50, 36), "지름 42 한 장")
        #expect(!one.shows(photo(1), atX: 70, 36))

        let two = try GateCard.pixels(box(.boarding, [.standby, .standby]))
        #expect(two.shows(photo(0), atX: 14, 36) && two.shows(photo(1), atX: 71, 36))
        #expect(!two.shows(photo(2), atX: 87, 36))

        for count in [3, 5] {
            let many = try GateCard.pixels(box(.boarding, Array(repeating: .standby, count: count)))
            #expect(many.shows(photo(0), atX: 50, 36), "앞사람이 뒷사람 위에 온다")
            #expect(many.shows(photo(1), atX: 71, 36) && many.shows(photo(2), atX: 87, 36))
        }
    }

    // AC-4.1: `+N`은 폭을 늘리지 않는다(글이 시작되는 자리부터 오른쪽이 세 명일 때와 한 화소도 다르지 않다).
    @Test func extraMembersAddABadgeWithoutWidth() throws {
        let three = try GateCard.pixels(box(.boarding, Array(repeating: .standby, count: 3)))
        let five = try GateCard.pixels(box(.boarding, Array(repeating: .standby, count: 5)))
        #expect(five.shows(0x2B3A55, atX: GateSpot.more.x, GateSpot.more.y))
        #expect(!three.shows(0x2B3A55, atX: GateSpot.more.x, GateSpot.more.y))
        for y in 0..<144 {
            for x in Int(GateSpot.text * 2)..<424 where !RunwayPixels.near(three.rgba(x, y), five.rgba(x, y)) {
                Issue.record("(\(x), \(y))가 다르다")
                return
            }
        }
    }

    // AC-4.3·4.5
    @Test func ringsFollowEachMembersStateInBothThemes() throws {
        let dark = try GateCard.pixels(box(.holding, [.boarding, .holding, .delayed]))
        #expect(dark.shows(GateCard.green, atX: GateSpot.first.center, GateSpot.first.ringTop))
        #expect(dark.shows(GateCard.amber, atX: GateSpot.second.center, GateSpot.second.ringTop))
        #expect(dark.shows(GateCard.red, atX: GateSpot.third.center, GateSpot.third.ringTop))
        // 밝은 화면은 같은 색을 그대로 쓰지 않고 더 진한 값을 쓴다.
        let light = try GateCard.pixels(box(.holding, [.boarding, .holding, .delayed]), dark: false)
        for (spot, bright) in [(GateSpot.first, GateCard.green), (GateSpot.second, GateCard.amber), (GateSpot.third, GateCard.red)] {
            let (r, g, b, _) = light.rgba(Int(spot.center * 2), Int(spot.ringTop * 2))
            #expect(r + g + b < Int(bright >> 16 & 0xFF) + Int(bright >> 8 & 0xFF) + Int(bright & 0xFF) - 150, "\(r), \(g), \(b)")
        }
    }

    // AC-4.3: 쉬는 프로젝트는 직원의 옛 오류를 보이지 않는다.
    @Test(arguments: [ProjectStatus.departed, .open]) func restingProjectHasNoColor(_ status: ProjectStatus) throws {
        let old = try GateCard.pixels(box(status, [.delayed, .boarding, .holding, .delayed]))
        let quiet = try GateCard.pixels(box(status, [.standby, .standby, .standby, .standby]))
        #expect(old.matches(quiet))
        #expect(old.shows(0x2B3A55, atX: GateSpot.more.x, GateSpot.more.y))
    }

    // AC-4.3: 숨은 직원이 여럿이면 내 답 필요 > 오류 > 작업 중.
    @Test func badgeTakesTheMostUrgentHiddenState() throws {
        let rest: [MemberStatus] = [.standby, .standby, .standby]
        for (hidden, color) in [([.boarding, .paging], GateCard.amber), ([.boarding, .delayed], GateCard.red), ([.boarding, .standby], GateCard.green)]
            as [([MemberStatus], UInt32)] {
            #expect(try GateCard.pixels(box(.paging, rest + hidden)).shows(color, atX: GateSpot.more.x, GateSpot.more.y), "\(hidden)")
        }
    }

    // AC-4.3·4.5
    @Test func arrivalTurnsTheBorderAndAuthorRingBlue() throws {
        let dark = try GateCard.pixels(box(.departed, [.standby, .standby], unread: true, authors: ["p1"]))
        #expect(dark.shows(GateCard.blue, atX: 106, 0.75))
        #expect(dark.shows(GateCard.blue, atX: GateSpot.second.center, GateSpot.second.ringTop))
        #expect(!dark.shows(GateCard.blue, atX: GateSpot.first.center, GateSpot.first.ringTop, tolerance: 60))
        let light = try GateCard.pixels(box(.departed, [.standby, .standby], unread: true, authors: ["p1"]), dark: false)
        #expect(light.shows(0x2F6FB5, atX: 106, 0.75))
        #expect(light.shows(0x2F6FB5, atX: GateSpot.second.center, GateSpot.second.ringTop))
        // 답한 직원을 모르면 테두리만 파랑이다.
        let unknown = try GateCard.pixels(box(.departed, [.standby, .standby], unread: true))
        #expect(unknown.shows(GateCard.blue, atX: 106, 0.75))
        #expect(!unknown.shows(GateCard.blue, atX: GateSpot.second.center, GateSpot.second.ringTop, tolerance: 60))
    }

    // AC-4.3: 지금 보는 칸은 호박 테두리를 지키고 도착은 사진 고리와 글자판에만 있다.
    @Test func currentCardKeepsItsAmberBorderWhenArrived() throws {
        let card = try GateCard.pixels(box(.departed, [.standby], current: true, unread: true, authors: ["p0"]))
        #expect(card.shows(0xF2B01E, atX: 106, 0.75))
        #expect(card.shows(GateCard.blue, atX: GateSpot.first.center, GateSpot.first.ringTop))
        #expect(card.count(GateCard.blue, x: 61..<150, y: 46..<64) > 20, "ARRIVED 글자판")
    }

    // 급한 상태에서는 그 상태의 고리를 두고 안 읽음 점(파랑)을 글자판 왼쪽에 더한다.
    @Test func urgentCardKeepsItsRingAndAddsTheDot() throws {
        let read = try GateCard.pixels(box(.boarding, [.boarding]))
        let unread = try GateCard.pixels(box(.boarding, [.boarding], unread: true, authors: ["p0"]))
        #expect(unread.shows(GateCard.green, atX: GateSpot.first.center, GateSpot.first.ringTop))
        #expect(unread.count(GateCard.blue, x: 61..<150, y: 44..<66) > 60)
        #expect(read.count(GateCard.blue, x: 61..<150, y: 44..<66) == 0)
    }

    // AC-4.5: 글이 가장 긴 칸도 212를 넘지 않고 높이는 늘 72다.
    @Test func cardNeverOutgrowsItsColumn() {
        for count in [0, 1, 2, 3, 5] {
            for status in ProjectStatus.allCases {
                let card = box(status, Array(repeating: .delayed, count: count), current: true, pinned: true, unread: true,
                               position: 12, topics: 128, name: "아주 긴 이름을 가진 프로젝트의 게이트 칸")
                let size = ViewProbe.reportedSize(of: card, proposedWidth: GateCard.width)
                #expect(size.width <= GateCard.width && size.height == 72, "\(count)명 \(status): \(size)")
            }
        }
    }

    // MARK: 첫 줄 (AC-4.4)

    private final class FitSink: @unchecked Sendable { var fit: GateHeadline.Fit? }

    private func fit(_ box: GateBox) -> GateHeadline.Fit? {
        let sink = FitSink()
        let host = ViewProbe.host(box.onPreferenceChange(GateHeadlineFit.self) { sink.fit = $0 }, width: GateCard.width)
        return withExtendedLifetime(host) { sink.fit }
    }

    @Test func headlineShrinksTheViewingMarkFirstThenTheCount() {
        let three = Array(repeating: MemberStatus.standby, count: 3)
        // 자리가 넉넉하면 다 보인다.
        #expect(fit(box(.departed, [.standby], current: true, pinned: true, position: 12, topics: 128)) == .full)
        #expect(fit(box(.departed, three, position: 12, topics: 128)) == .full)
        // 모자라면 `보는 중`이 기호로, 고정 핀까지 있으면 `주제 N`도 준다.
        #expect(fit(box(.departed, three, current: true, position: 12, topics: 128)) == .symbol)
        #expect(fit(box(.departed, three, current: true, pinned: true, position: 12, topics: 128)) == .number)
    }

    /// 가장 많이 줄인 모양은 세 자리 게이트 번호와 표시 둘을 담고도 사진 셋 옆의 자리(106)에 들어간다. 번호가 잘릴 일이 없다.
    @Test func gateNumberAlwaysFits() {
        let line = GateHeadline(code: "G128", topicCount: 1_234_567, isPinned: true, isCurrent: true)
        let sink = FitSink()
        let host = ViewProbe.host(line.onPreferenceChange(GateHeadlineFit.self) { sink.fit = $0 }, width: 106)
        #expect(withExtendedLifetime(host) { sink.fit } == .code)
        let marks = GateHeadline(code: "G128", topicCount: 1, isPinned: true, isCurrent: true)
        #expect(ViewProbe.reportedSize(of: marks, proposedWidth: 60).width <= 60)
    }

    // MARK: 접근성

    @Test func labelNamesTheFrontMember() {
        var crew = GateCard.crew([.standby, .standby])
        crew[1].replyCount = 3
        let project = GateCard.project(.boarding, crew: crew, topics: 4)
        #expect(GateBox(project: project, position: 1, isCurrent: false, isPinned: true, hasUnread: true).accessibilityText
            == "여행 일정, 고정됨, 직원 노바, 주제 4, BOARDING, 읽지 않은 답")
        #expect(GateBox(project: GateCard.project(.open, crew: [], topics: 0), position: 1, isCurrent: false).accessibilityText
            == "여행 일정, 주제 0, OPEN")
    }

    // MARK: 사진 (AC-4.7)

    /// 기기에서 올린 사진이 GATES의 칸에 그려진다. 열쇠와 서버 응답은 모두 메모리다.
    @Test func uploadedPhotoAppearsInTheGateList() async throws {
        let root = Data(repeating: 7, count: 32)
        let h = await TerminalHarness.make()
        defer { h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let scope = AgentPhotoScope(serverID: client.studioServerID, profile: "nova")
        let sealed = try AgentPhotoCrypto(root: root, scope: scope).seal(AvatarSamplePNG.solid(64, 64, red: 1, green: 0, blue: 1))
        h.server.plugin("POST", "/agents/nova/photo/read", .ok(#"{"sealed":"\#(sealed.base64EncodedString())"}"#))
        let store = AgentPhotoStore(keys: GatePhotoKeys(root: root))
        let host = ViewProbe.host(GatesView(model: h.model).frame(height: 600).environment(\.agentPhotoStore, store), width: 216)
        let session = store.session(for: scope)
        try #require(await waitUntil { session.preview != nil }, "칸이 사진을 불러오지 않았다")
        #expect(await waitUntil {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let pixels = rep.cgImage.flatMap(RunwayPixels.init) else { return false }
            return stride(from: 0, to: pixels.bytes.count, by: 4).count {
                pixels.bytes[$0] > 180 && pixels.bytes[$0 + 1] < 90 && pixels.bytes[$0 + 2] > 180
            } > 200
        })
    }

    /// 눈으로 볼 그림. `HEJO_TEST_RENDER_DIR`을 주면 사람 수·상태·두 화면을 한 장씩 저장한다.
    @Test func everyCardRendersInBothThemes() throws {
        let folder = ProcessInfo.processInfo.environment["HEJO_TEST_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        for dark in [true, false] {
            for count in [1, 2, 3, 5] {
                for (status, unread) in ProjectStatus.allCases.map({ ($0, false) }) + [(.departed, true), (.boarding, true)] {
                    let busy: MemberStatus = switch status {
                    case .holding: .holding
                    case .paging: .paging
                    case .boarding: .boarding
                    case .delayed: .delayed
                    case .open, .departed: .standby
                    }
                    let crew = (0..<count).map { $0 % 2 == 0 ? busy : MemberStatus.standby }
                    let card = box(status, crew, current: count == 3, pinned: count == 5, unread: unread, authors: ["p0"], position: 12)
                    let image = try GateCard.image(card, dark: dark)
                    #expect(image.width == 424 && image.height == 144)
                    guard let folder else { continue }
                    let name = "\(dark ? "dark" : "light")-\(count)-\(status.rawValue)\(unread ? "-unread" : "").png"
                    try AvatarSamplePNG.encode(image, type: .png).write(to: folder.appendingPathComponent(name))
                }
            }
        }
    }
}

/// 화면 모델에서 칸까지의 연결: 답한 직원과 창의 보임이 칸에 닿는다.
@Suite(.serialized, .oneWindow) @MainActor struct GateListWiringTests {
    @Test func aReplyInAnotherProjectMovesItsCard() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        try #require(await waitUntil { model.visibleProjects.count >= 2 })
        let window = CoverableWindow(
            contentRect: NSRect(x: 80, y: 80, width: 216, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: GatesView(model: model).memoryPhotos()
            .environment(\.palette, TerminalPalette.make(isDark: true)).environment(\.hejoReduceMotion, false))
        window.orderFront(nil)
        defer { RowInteraction.close(window) }
        func snapshot() throws -> RunwayPixels {
            let view = try #require(window.contentView)
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try #require(rep.cgImage.flatMap(RunwayPixels.init))
        }
        /// 사진 고리의 왼쪽 끝(x 8~11)에서 위아래로 이어진 파란 줄의 길이(pt). 칸 테두리는 이 자리를 가로지르기만 해 짧다.
        func ring(_ image: RunwayPixels) -> Int {
            let scale = image.width / 216
            var longest = 0, run = 0
            for y in 0..<image.height {
                let isBlue = (8 * scale..<11 * scale).contains { x in
                    let (r, g, b, _) = image.rgba(x, y)
                    return abs(r - 0x75) < 40 && abs(g - 0xBA) < 40 && abs(b - 0xFF) < 40
                }
                run = isBlue ? run + 1 : 0
                longest = max(longest, run)
            }
            return longest / scale
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(ring(try snapshot()) < 6)
        h.server.plugin("GET", "/projects/proj_b", .ok(Fixture.project(
            "proj_b", "가계부 자동화", lead: nil, members: [Fixture.member("nova", "Nova", role: "researcher")], status: "DEPARTED")))
        h.server.emit("topic.updated", id: "gate-1", data: #"{"topic":\#(Fixture.topic("topic_z", project: "proj_b", title: "월 지출", no: 3, recipient: "nova")),"previous_status":"BOARDING","reason":"status","takeoff":false}"#)
        h.server.emit("message.completed", id: "gate-2", data: EventJSON.completed(
            topic: "topic_z", message: Fixture.message("reply_z", topic: "topic_z", seq: 2, profile: "nova", text: "모았어요"),
            delivery: Fixture.delivery("dlv_reply_z", message: "request_z", profile: "nova", state: "done", reply: "reply_z")))
        try #require(await waitUntil { model.unreadAuthors(projectID: "proj_b") == ["nova"] })
        #expect(await waitUntil { ((try? snapshot()).map(ring) ?? 0) >= 12 }, "답한 직원 사진에 고리가 없다")
        // 물결은 보이는 창에서만 되풀이된다.
        var seen: Set<[UInt8]> = []
        #expect(await waitUntil { if let image = try? snapshot() { seen.insert(image.bytes) }; return seen.count > 8 }, "움직이지 않는다")
    }
}

/// 실제 창에서 움직임을 본다.
@Suite("프로젝트 칸 움직임", .serialized, .oneWindow) @MainActor struct GateBoxMotionTests {
    private final class Scene: ObservableObject {
        @Published var status = ProjectStatus.boarding
        @Published var unread = false
        @Published var topics = 3
        @Published var onScreen = true
        @Published var enabled = true
        var authors: Set<String> = ["p0"]
        var reduceMotion = false
        var member = MemberStatus.standby
    }

    private struct Stage: View {
        @ObservedObject var scene: Scene

        var body: some View {
            GateBox(project: GateCard.project(scene.status, crew: GateCard.crew([scene.member]), topics: scene.topics), position: 1,
                    isCurrent: false, hasUnread: scene.unread, unreadAuthors: scene.authors, isOnScreen: scene.onScreen)
                .disabled(!scene.enabled)
                .frame(width: GateCard.width)
                .environment(\.palette, TerminalPalette.make(isDark: true))
                .environment(\.hejoReduceMotion, scene.reduceMotion)
        }
    }

    /// 칸 하나를 실제 창에 띄우고 화면에 뜬 처리가 끝나기를 기다린다.
    private func show(_ scene: Scene) async throws -> NSWindow {
        let window = RowInteraction.show(Stage(scene: scene), size: CGSize(width: GateCard.width, height: GateBox.height))
        try await Task.sleep(for: .milliseconds(300))
        return window
    }

    private func snapshot(_ window: NSWindow) throws -> RunwayPixels {
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.cgImage.flatMap(RunwayPixels.init))
    }

    private func samples(_ window: NSWindow, seconds: Double) async throws -> [RunwayPixels] {
        let end = ContinuousClock.now + .seconds(seconds)
        var result: [RunwayPixels] = []
        while ContinuousClock.now < end {
            result.append(try snapshot(window))
            try await Task.sleep(for: .milliseconds(40))
        }
        return result
    }

    /// 조건에 맞는 모습이 화면에 나올 때까지 기다린다.
    private func reaches(_ window: NSWindow, _ condition: (RunwayPixels) -> Bool) async -> Bool {
        await waitUntil { (try? snapshot(window)).map(condition) ?? false }
    }

    /// 0.6초 동안 같은 그림만 나올 때까지 기다린다. 계속 움직이는 칸이면 거짓이다(컴퓨터가 바쁠 때를 위해 여러 번 본다).
    private func rests(_ window: NSWindow) async throws -> Bool {
        for _ in 0..<8 {
            let cards = try await samples(window, seconds: 0.6)
            if cards.count > 2, Set(cards.map(\.bytes)).count == 1 { return true }
        }
        return false
    }

    /// 고리의 왼쪽 위(한 바퀴의 87.5%)가 파란가. 닫히는 동안에는 비어 있다.
    private func ringClosed(_ card: RunwayPixels) -> Bool {
        let reach = (21 + 2.25) * CGFloat(0.5).squareRoot()
        return card.count(GateCard.blue, x: (32 - reach - 1.5)..<(32 - reach + 1.5), y: (36 - reach - 1.5)..<(36 - reach + 1.5)) >= 4
    }

    /// 글자판에 남은 앞 단어(BOARDING의 초록).
    private func showsOldWord(_ card: RunwayPixels) -> Bool { card.count(GateCard.green, x: 61..<150, y: 46..<64) > 5 }
    private func showsNewWord(_ card: RunwayPixels) -> Bool { card.count(GateCard.blue, x: 61..<150, y: 46..<64) > 20 }

    // AC-4.8
    @Test func arrivalPlaysOnceAndNotOnLaterUpdates() async throws {
        let scene = Scene()
        let window = try await show(scene)
        defer { RowInteraction.close(window) }
        #expect(showsOldWord(try snapshot(window)))
        // 앞부분은 0.35초뿐이라 컴퓨터가 바쁘면 한 번에 못 볼 수 있으므로, 새 답을 몇 번 되풀이한다.
        var started = false
        for _ in 0..<5 where !started {
            scene.unread = false
            scene.status = .boarding
            try #require(await reaches(window) { !ringClosed($0) && showsOldWord($0) })
            scene.unread = true
            scene.status = .departed
            // 파란 테두리는 도착과 함께 바로 나오므로, 고리가 덜 닫히고 앞 단어가 남은 모습은 장면의 앞부분이다.
            started = try await samples(window, seconds: 2).contains {
                $0.shows(GateCard.blue, atX: 106, 0.75) && !ringClosed($0) && showsOldWord($0)
            }
        }
        #expect(started, "장면이 처음부터 보이지 않았다")
        try #require(await reaches(window) { ringClosed($0) && !showsOldWord($0) && showsNewWord($0) }, "장면이 도착한 모습으로 끝나지 않았다")

        scene.topics = 4
        let later = try await samples(window, seconds: 1)
        #expect(later.allSatisfy { ringClosed($0) && !showsOldWord($0) }, "같은 도착을 다시 재생했다")

        // 읽으면 고리가 없어진다.
        scene.unread = false
        #expect(await reaches(window) { !ringClosed($0) && !showsNewWord($0) })
        #expect(try await rests(window))
    }

    @Test func alreadyArrivedCardOnlyRipples() async throws {
        let scene = Scene()
        scene.status = .departed
        scene.unread = true
        let window = try await show(scene)
        defer { RowInteraction.close(window) }
        let cards = try await samples(window, seconds: 5)
        #expect(cards.allSatisfy { ringClosed($0) && showsNewWord($0) }, "한 번짜리 장면을 재생했다")
        #expect(Set(cards.map(\.bytes)).count > 3, "물결이 보이지 않는다")
    }

    /// 창이 가려진 동안과 다른 화면이 덮은 동안 온 답은 돌아와도 재생하지 않는다.
    @Test(arguments: [true, false]) func arrivalWhileCoveredIsNotPlayed(byWindow: Bool) async throws {
        let scene = Scene()
        let window = try await show(scene)
        defer { RowInteraction.close(window) }
        if byWindow { scene.onScreen = false } else { scene.enabled = false }
        #expect(try await rests(window))
        scene.unread = true
        scene.status = .departed
        #expect(await reaches(window) { ringClosed($0) })
        #expect(try await rests(window))
        // 물결 간격(4초)보다 오래 보아도 그대로다.
        #expect(Set(try await samples(window, seconds: 4.5).map(\.bytes)).count == 1, "덮인 동안 움직였다")
        scene.onScreen = true
        scene.enabled = true
        let back = try await samples(window, seconds: 1)
        #expect(back.allSatisfy { ringClosed($0) }, "돌아왔을 때 장면을 재생했다")
    }

    /// 답한 직원을 모르면 테두리가 대신 닫힌다(사진에는 고리가 없다).
    @Test func unknownAuthorClosesTheBorderInstead() async throws {
        let scene = Scene()
        scene.authors = []
        let window = try await show(scene)
        defer { RowInteraction.close(window) }
        /// 위아래 테두리의 여덟 곳 중 파란 곳.
        func blueBorder(_ card: RunwayPixels) -> Int {
            [CGFloat(0.75), 71.25].reduce(0) { sum, y in
                sum + [CGFloat(40), 84, 128, 172].count { card.shows(GateCard.blue, atX: $0, y) }
            }
        }
        // 닫히는 시간이 짧아 컴퓨터가 바쁘면 한 번에 못 볼 수 있으므로, 새 답을 몇 번 되풀이한다.
        var closing = false
        for _ in 0..<5 where !closing {
            scene.status = .boarding
            scene.unread = false
            try #require(await reaches(window) { blueBorder($0) == 0 && showsOldWord($0) })
            scene.unread = true
            scene.status = .departed
            let cards = try await samples(window, seconds: 1)
            closing = cards.contains { (1..<8).contains(blueBorder($0)) && showsOldWord($0) }
            #expect(cards.allSatisfy { !ringClosed($0) })
        }
        #expect(closing, "테두리가 닫히는 모습이 없다")
        #expect(await reaches(window) { blueBorder($0) == 8 && showsNewWord($0) && !ringClosed($0) })
    }

    @Test func reducedMotionShowsTheResultAtOnce() async throws {
        let scene = Scene()
        scene.reduceMotion = true
        let window = try await show(scene)
        defer { RowInteraction.close(window) }
        scene.unread = true
        scene.status = .departed
        #expect(await reaches(window) { ringClosed($0) && showsNewWord($0) && $0.shows(GateCard.blue, atX: 106, 0.75) })
        let cards = try await samples(window, seconds: 5)
        #expect(Set(cards.map(\.bytes)).count == 1, "동작 줄이기인데 움직였다")
    }

    // AC-4.3·4.5: 일하는 고리는 움직이고, 가려지거나 덮이면 멈추며, 쉬는 칸은 움직이지 않는다.
    @Test(arguments: [MemberStatus.boarding, .holding, .delayed]) func busyRingMovesOnlyWhileVisible(_ status: MemberStatus) async throws {
        let scene = Scene()
        scene.member = status
        let window = try await show(scene)
        defer { RowInteraction.close(window) }
        /// 서로 다른 그림이 넷 나올 때까지 본다.
        func moves() async -> Bool {
            var seen: Set<[UInt8]> = []
            return await reaches(window) { seen.insert($0.bytes); return seen.count > 3 }
        }
        #expect(await moves())
        scene.onScreen = false
        #expect(try await rests(window))
        scene.onScreen = true
        #expect(await moves())
        scene.enabled = false
        #expect(try await rests(window))
        scene.enabled = true
        #expect(await moves())
        scene.status = .departed
        #expect(try await rests(window), "쉬는 칸이 움직였다")
    }
}
