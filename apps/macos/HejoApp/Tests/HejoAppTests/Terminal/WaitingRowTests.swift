// 맡기고 기다리는 주제 줄(직원 사진·표시·상태 단어·라벨·누르기), 비행 기억, 직원 카드의 멈춘 테두리.
// 사진과 글자를 보는 그림 시험은 `visible: false`로 비행기를 빼고 그린다. 비행기 그림은 `WaitingFlight/Drawing` 시험이 본다.
import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@Suite @MainActor struct WaitingRowTests {
    static let width: CGFloat = 371
    /// 사진 바탕색이 모두 다른 다섯 명과 그 색.
    static let people: [WaitingCrew.Person] = [
        .init(profile: "nova", name: "노바"), .init(profile: "mira", name: "미라"), .init(profile: "sora", name: "소라"),
        .init(profile: "kane", name: "케인"), .init(profile: "rumi", name: "루미")
    ]
    static let inks: [UInt32] = [0xB86A4B, 0x3D8F82, 0x4A78B5, 0x8A6FB0, 0x7D8A3C]
    static let green: UInt32 = 0x5FE0A0, amber: UInt32 = 0xFFC53D, blue: UInt32 = 0x75BAFF, red: UInt32 = 0xFF716E

    private func waiting(_ profiles: [String], state: WaitingState = .working) -> [WaitingOn] {
        profiles.map { WaitingOn(delegationID: "hdg_\($0)", profile: $0, topicID: "topic_\($0)", state: state) }
    }

    private func topic(title: String = "테스트", status: TopicStatus = .departed, waitingOn profiles: [String] = []) -> Topic {
        var topic = HeaderSample.topic(title: title, status: status)
        topic.waitingOn = waiting(profiles)
        return topic
    }

    private func playing(_ scene: WaitingScene) -> WaitingFlightPlaying {
        WaitingFlightPlaying(scene: scene, craft: .liner, startedAt: Date.timeIntervalSinceReferenceDate)
    }

    private func delegated(
        _ count: Int, title: String = "테스트", scene: WaitingScene = .working, status: TopicStatus = .boarding
    ) -> DepartureRow {
        let crew = Array(Self.people.prefix(count))
        return DepartureRow(
            topic: topic(title: title, waitingOn: crew.map(\.profile)), isSelected: false, status: status, crew: crew,
            playing: playing(scene), visible: false)
    }

    private func render(_ view: some View, width: CGFloat = width, height: CGFloat = 40) throws -> RGBAImage {
        try #require(HeaderProbe.render(view.background(TerminalPalette.boardBackground), width: width, height: height))
    }

    private func count(_ color: UInt32, in image: RGBAImage, x: Range<Int>? = nil) -> Int {
        var total = 0
        for row in 0..<image.height {
            for column in x ?? 0..<image.width where RGBAImage.close(image.rgb(column, row), color, tolerance: 8) { total += 1 }
        }
        return total
    }

    /// 같은 그림도 다시 그리면 색이 한 단계 다를 때가 있어 두 단계까지는 같다고 본다.
    private func same(_ a: RGBAImage, _ b: RGBAImage, x: Range<Int>? = nil) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        for row in 0..<a.height {
            for column in x ?? 0..<a.width where !RGBAImage.close(a.rgb(column, row), b.rgb(column, row), tolerance: 2) { return false }
        }
        return true
    }

    /// 편명·제목·상태 글자판만 있는 줄: 칸 66·나머지·108, 사이 8, 좌우 4, 높이 40. 제목 앞에는 개발 표시 18과 간격 6을 비운다.
    private func plainRow(_ title: String, word: TopicStatus) -> some View {
        let past = word == .departed
        return HStack(spacing: 8) {
            Text("HJ001").font(.mono(12, .medium)).lineLimit(1)
                .foregroundStyle(Color(hex: past ? 0x5D6470 : 0xCFD3DA)).frame(width: 66, alignment: .leading)
            Text(title).font(.system(size: 13)).lineLimit(1)
                .foregroundStyle(Color(hex: past ? 0x6B7280 : 0xE9E4D4))
                .padding(.leading, 18 + 6).frame(maxWidth: .infinity, alignment: .leading)
            BoardStatusTiles(presentation: BoardPresentation(status: word, hasUnreadReply: false, isInstagramUnread: false))
                .frame(width: 108, alignment: .trailing)
        }
        .padding(.horizontal, 4).frame(height: 40)
    }

    // MARK: 쉬는 줄과 직접 일하는 줄(AC-3.1)

    // 일이 없는 줄과 직접 일하는 줄에는 편명·제목·글자판 말고 아무것도 없다(사진도, 아래 초록 선도).
    @Test(arguments: [TopicStatus.departed, .paging, .holding, .delayed, .boarding])
    func rowsWithoutDelegationShowOnlyFlightTitleAndWord(status: TopicStatus) throws {
        let scene: WaitingFlightPlaying? = status == .boarding ? playing(.working) : nil
        for title in ["짧은 제목", String(repeating: "아주 긴 제목 ", count: 20)] {
            let row = DepartureRow(topic: topic(title: title, status: status), isSelected: false, playing: scene, visible: false)
            #expect(same(try render(row), try render(plainRow(title, word: status))))
            #expect(ViewProbe.reportedSize(of: row, proposedWidth: Self.width, height: 40) == CGSize(width: Self.width, height: 40))
        }
    }

    // MARK: 직원 사진(AC-3.1)

    // 한 명 24, 여러 명 20을 8씩 겹치고 넷째부터는 수로만 보인다.
    @Test func crewSizesFollowTheHeadcount() {
        func width(_ count: Int) -> CGFloat { ViewProbe.naturalWidth(of: WaitingCrew(people: Array(Self.people.prefix(count)))) }
        #expect(width(1) == 24)
        #expect(width(2) == 32)
        #expect(width(3) == 44)
        #expect(width(4) == width(5))
        #expect(width(5) > 44 && width(5) <= 60)
    }

    @Test func atMostThreePhotosAreDrawn() throws {
        for shown in [1, 2, 3, 5] {
            let image = try render(delegated(shown))
            for (index, ink) in Self.inks.enumerated() {
                let pixels = count(ink, in: image)
                #expect(index < min(shown, 3) ? pixels > 60 : pixels < 10, "\(shown)명 중 \(index)번째 색 \(pixels)")
            }
        }
        // 넷과 다섯은 사진이 같고 수(+1, +2)만 다르다.
        #expect(!same(try render(delegated(4)), try render(delegated(5))))
    }

    // 사진은 제목 바로 뒤에 온다.
    @Test func photosFollowTheTitle() throws {
        let short = try render(delegated(1, title: "짧은 제목"))
        let plain = try render(plainRow("짧은 제목", word: .boarding))
        let ink = Self.inks[0]
        let first = try #require((0..<short.width).first { x in (0..<40).contains { RGBAImage.close(short.rgb(x, $0), ink, tolerance: 8) } })
        // 제목이 차지한 칸은 그대로이고, 제목의 마지막 글자와 사진 사이는 한 글자 폭이 안 된다.
        #expect(same(short, plain, x: 0..<(first - 4)))
        let titleStart = 4 + 66 + 8 + 18 + 6
        let titleEnd = try #require((titleStart..<first).last { x in
            (0..<40).contains { !RGBAImage.close(plain.rgb(x, $0), 0x0A0D12, tolerance: 8) }
        })
        #expect(first - titleEnd <= 12, "제목 끝 \(titleEnd), 사진 시작 \(first)")
    }

    // 제목이 길면 제목이 먼저 줄고 사진은 온전하다(가장 좁은 줄에서도).
    @Test(arguments: [1, 2, 3, 5]) func longTitleTruncatesBeforePhotos(people: Int) throws {
        let narrow = CenterMetrics.boardRowMinimum
        let long = delegated(people, title: String(repeating: "아주 긴 제목 ", count: 20))
        #expect(ViewProbe.reportedSize(of: long, proposedWidth: narrow, height: 40) == CGSize(width: narrow, height: 40))
        let cut = try render(long, width: narrow), whole = try render(delegated(people, title: "제목"), width: narrow)
        for ink in Self.inks.prefix(min(people, 3)) {
            let expected = count(ink, in: whole)
            #expect(abs(count(ink, in: cut) - expected) <= expected / 5, "사진이 잘렸다")
        }
        // 글자판 칸은 그대로다.
        #expect(same(cut, whole, x: (Int(narrow) - 112)..<Int(narrow)))
    }

    // MARK: 표시와 색(AC-3.2)

    @Test func badgeFollowsTheWordAndLanding() {
        typealias Badge = WaitingCrew.Badge
        #expect(Badge(status: .boarding, scene: .working) == nil)
        #expect(Badge(status: .paging, scene: .asking) == .asking)
        #expect(Badge(status: .holding, scene: nil) == .asking)
        #expect(Badge(status: .delayed, scene: .failed) == .failed)
        // 고장 나기 전(글자판이 아직 BOARDING)에는 느낌표를 먼저 보이지 않는다.
        #expect(Badge(status: .boarding, scene: .failed) == nil)
        #expect(Badge(status: .boarding, scene: .landing) == .landed)
        #expect(Badge(status: .departed, scene: .landing) == .landed)
        #expect(Badge(status: .departed, scene: nil) == nil)
    }

    @Test func rowPaintsEachStateInItsColor() throws {
        let cases: [(WaitingScene, TopicStatus, UInt32)] = [
            (.asking, .paging, Self.amber), (.failed, .delayed, Self.red), (.landing, .boarding, Self.blue)
        ]
        let subject = 78..<(Int(Self.width) - 120)
        let working = try render(delegated(1))
        for (scene, status, color) in cases {
            #expect(count(color, in: working, x: subject) == 0)
            #expect(count(color, in: try render(delegated(1, scene: scene, status: status)), x: subject) > 30, "\(scene) 표시가 없다")
        }
        // 실패한 직원의 사진은 어두워진다.
        #expect(count(Self.inks[0], in: working) > 60)
        #expect(count(Self.inks[0], in: try render(delegated(1, scene: .failed, status: .delayed))) < 10)
    }

    // 받은 상태가 주제의 값보다 먼저다: 결과가 왔어도 글자판을 넘길 때까지는 앞 단어다.
    @Test func wordUsesTheGivenStatus() throws {
        let tiles = (Int(Self.width) - 112)..<Int(Self.width)
        let arrived = topic(status: .departed)
        func row(_ status: TopicStatus) -> DepartureRow {
            DepartureRow(
                topic: arrived, isSelected: false, hasUnreadReply: true, status: status,
                crew: [Self.people[1]], playing: playing(.landing), visible: false)
        }
        #expect(row(.boarding).rowLabel == "HJ001 테스트 BOARDING, 작업 중, 읽지 않음")
        #expect(row(.departed).rowLabel == "HJ001 테스트 ARRIVED, 답변 도착, 읽지 않음")
        #expect(count(Self.green, in: try render(row(.boarding)), x: tiles) > 30)
        #expect(count(Self.blue, in: try render(row(.departed)), x: tiles) > 30)
        #expect(count(Self.green, in: try render(row(.departed)), x: tiles) == 0)
    }

    // MARK: 비행기(AC-3.1, AC-3.2, AC-3.8)

    /// 동작 줄이기의 멈춘 비행기를 그린 줄과 비행기를 뺀 줄이 다른 점의 자리.
    private func plane(_ row: DepartureRow) throws -> [(x: Int, y: Int)] {
        var bare = row
        bare.visible = false
        let with = try render(row), without = try render(bare)
        return (0..<with.height).flatMap { y in
            (0..<with.width).compactMap { x in RGBAImage.close(with.rgb(x, y), without.rgb(x, y), tolerance: 24) ? nil : (x, y) }
        }
    }

    @Test func rowsWithWorkDrawTheAircraft() throws {
        // 직접 일하는 줄: 사진 없이 비행기와 초록 테두리가 있다.
        let direct = DepartureRow(topic: topic(status: .boarding), isSelected: false, playing: playing(.working))
        #expect(try plane(direct).count > 400)
        // 가는 테두리는 바탕과 섞여 흐려지므로 초록 기운으로 본다.
        let image = try render(direct)
        let greenish = (0..<40).reduce(0) { sum, y in
            sum + (0..<200).count { x in
                let color = image.rgb(x, y), r = Int(color >> 16 & 0xFF), g = Int(color >> 8 & 0xFF)
                return g > 60 && g > r + 30
            }
        }
        #expect(greenish > 200, "초록 점 \(greenish)")
        #expect(try plane(DepartureRow(topic: topic(status: .departed), isSelected: false)).isEmpty)
        // 내 답 필요: 비행기가 사진 둘레에 있다. 위아래 테두리(6pt) 안쪽만 본다.
        func center(_ title: String) throws -> Int {
            var row = delegated(1, title: title, scene: .asking, status: .paging)
            row.visible = true
            let inside = try plane(row).filter { (6..<34).contains($0.y) && (12..<360).contains($0.x) }.map(\.x)
            return try (#require(inside.min()) + #require(inside.max())) / 2
        }
        let short = try center("견적"), long = try center("랜딩 페이지 문구 정리")
        #expect(long - short > 60, "비행기가 사진을 따라가지 않는다: \(short), \(long)")
    }

    // MARK: 접근성(AC-3.9)

    @Test func labelNamesTheCrewOnlyWhileWaiting() {
        #expect(delegated(1).rowLabel == "HJ001 테스트 BOARDING, 작업 중, 노바에게 맡기고 기다리는 중")
        #expect(delegated(2, scene: .asking, status: .paging).rowLabel == "HJ001 테스트 PAGING, 내 응답 필요, 노바, 미라에게 맡기고 기다리는 중")
        // 화면에서 수로 줄인 직원도 이름으로 읽는다.
        #expect(delegated(5).rowLabel.hasSuffix("노바, 미라, 소라, 케인, 루미에게 맡기고 기다리는 중"))
        #expect(DepartureRow(topic: topic(status: .boarding), isSelected: false).rowLabel == "HJ001 테스트 BOARDING, 작업 중")
    }

    // MARK: 직원 사진 저장소(AC-4.7)

    private struct PhotoKeys: AgentPhotoKeys {
        func read(account: String) async throws -> Data? { Data(repeating: 7, count: 32) }
        func insert(_ key: Data, account: String) async throws { Issue.record("사진 키 생성 시도") }
    }

    private struct PhotoService: AgentPhotoService {
        let studioServerID: String
        func readAgentPhoto(profile: String, access: Data) async throws -> Data? { nil }
        func putAgentPhoto(profile: String, access: Data, sealed: Data) async throws {}
        func deleteAgentPhoto(profile: String, access: Data) async throws {}
    }

    /// 자홍 한 색 사진을 넣은 메모리 저장소. 저장소는 세션을 약하게 잡으므로 함께 돌려준다.
    private func storeWithPhoto(of profile: String, serverID: String) async throws -> (AgentPhotoStore, AgentPhotoSession) {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<64 { for y in 0..<64 { bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 1, alpha: 1), atX: x, y: y) } }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = AgentPhotoStore(keys: PhotoKeys())
        let shown = store.session(for: AgentPhotoScope(serverID: serverID, profile: profile))
        await store.edit(
            .save(file), session: AgentPhotoSession(), profile: profile, service: { PhotoService(studioServerID: serverID) }, current: { true })
        #expect(shown.preview != nil)
        return (store, shown)
    }

    private func magenta(_ image: RGBAImage) -> Int {
        var total = 0
        for y in 0..<image.height { for x in 0..<image.width where RGBAImage.close(image.rgb(x, y), 0xFF00FF, tolerance: 60) { total += 1 } }
        return total
    }

    @Test func uploadedPhotoIsDrawnInTheRow() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let (store, shown) = try await storeWithPhoto(of: "nova", serverID: client.studioServerID)
        let row = delegated(2).environment(\.agentPhotoClient, client).environment(\.agentPhotoStore, store)
        #expect(magenta(try render(row)) > 60)
        #expect(magenta(try render(delegated(2))) == 0)
        withExtendedLifetime(shown) {}
    }

    // 가운데 화면이 연결을 넘겨야 직원 카드와 주제 줄이 올린 사진을 찾는다.
    @Test func centerViewPassesTheConnectionToItsPhotos() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let client = try #require(h.model.pluginClient)
        let (store, shown) = try await storeWithPhoto(of: "atlas", serverID: client.studioServerID)
        func pixels(_ store: AgentPhotoStore) throws -> Int {
            magenta(try render(CenterView(model: h.model).environment(\.agentPhotoStore, store), width: 460, height: 500))
        }
        #expect(try pixels(store) > 100)
        #expect(try pixels(AgentPhotoStore(keys: NoPhotoKeys())) == 0)
        withExtendedLifetime(shown) {}
    }

    // MARK: 직원 카드(AC-3.11)

    private func card(_ status: MemberStatus) throws -> RGBAImage {
        let member = Member(profile: "nova", displayName: "노바", role: "writer", status: status, joinedAt: HeaderSample.ts)
        return try render(CrewCard(member: member, isLead: false).environment(\.hejoReduceMotion, false), width: 150, height: 48)
    }

    @Test func workingCardHasAStillGreenBorder() async throws {
        let ok: UInt32 = 0x4CC38A   // 어두운 화면의 초록
        let first = try card(.boarding)
        try await Task.sleep(for: .milliseconds(400))
        #expect(same(first, try card(.boarding)), "작업 중인 카드가 움직인다")
        // 네 변 모두 같은 초록이다.
        for (x, y) in [(75, 0), (75, 47), (0, 24), (149, 24)] {
            #expect(RGBAImage.close(first.rgb(x, y), ok, tolerance: 12), "(\(x), \(y)) \(String(first.rgb(x, y), radix: 16))")
        }
        #expect(count(ok, in: try card(.standby)) == 0)
        #expect(count(0xFF7B72, in: try card(.delayed)) > 100)
        for status in [MemberStatus.holding, .paging] {
            let image = try card(status)
            #expect(count(0xF2B01E, in: image) > 100 && count(ok, in: image) == 0)
        }
    }

    // 주제 줄과 직원 카드에 비행기와 따로 움직이던 두 효과를 쓰지 않는다.
    @Test func oldMovingLinesAreGone() throws {
        let source = try SourceFiles.terminalView("CenterView.swift")
        #expect(!source.contains("RunLine"))
        #expect(!source.contains("OrbitBorder"))
    }
}

/// 시험이 정한 시각으로 비행 기억을 움직인다.
extension WaitingFlightStore {
    func follow(_ entries: [Entry], screenVisible: Bool, now: TimeInterval) {
        clock = { now }
        follow(entries, screenVisible: screenVisible)
    }

    func setInViewport(_ id: String, _ shown: Bool, now: TimeInterval) {
        clock = { now }
        setInViewport(id, shown)
    }
}

/// 비행 기억(`WaitingFlightStore`)이 무엇을 언제까지 기억하는가(AC-3.3).
@Suite @MainActor struct WaitingFlightStoreTests {
    private func rowValue(
        _ phase: WaitingInput.Phase, id: String = "topic_a", key: String = "hdg_0001", kind: WaitingInput.Kind = .delegation,
        status: TopicStatus = .boarding, profiles: [String] = ["mira"]
    ) -> WaitingFlightStore.Entry {
        .init(
            id: id, input: WaitingInput(key: phase == .none ? "" : key, kind: kind, phase: phase, settled: phase == .none),
            status: status, profiles: profiles)
    }

    @Test func restingTopicsAreNotTracked() {
        let store = WaitingFlightStore()
        store.follow([rowValue(.none, status: .departed, profiles: [])], screenVisible: true, now: 100)
        store.setInViewport("topic_a", true, now: 101)
        #expect(store.flights.isEmpty && !store.isWaiting)
    }

    // 줄이 스크롤로 없어졌다 나타나거나, 직접 일하다 맡겨도 같은 비행기다.
    @Test func recreatedRowsKeepTheSameFlight() throws {
        let store = WaitingFlightStore()
        store.follow([rowValue(.working, key: "topic_a|1", kind: .direct, profiles: [])], screenVisible: true, now: 100)
        store.setInViewport("topic_a", true, now: 100)
        let craft = try #require(store.flights["topic_a"]).playing?.craft
        store.setInViewport("topic_a", false, now: 110)
        store.setInViewport("topic_a", true, now: 120)
        #expect(try #require(store.flights["topic_a"]).playing?.craft == craft)
        for key in ["hdg_0001", "a", "foobar"] {
            store.follow([rowValue(.working, key: key)], screenVisible: true, now: 130)
            #expect(try #require(store.flights["topic_a"]).playing?.craft == craft)
        }
        #expect(!store.isWaiting, "날기만 하는 동안에는 깨울 때가 없다")
    }

    // 다른 프로젝트나 필터를 보고 와도 일이 남아 있으면 그대로이고, 그 사이 끝났으면 장면 없이 잊는다.
    @Test func leavingTheListKeepsOnlyUnfinishedFlights() throws {
        let store = WaitingFlightStore()
        let both = [rowValue(.working), rowValue(.working, id: "topic_b", key: "a")]
        store.follow(both, screenVisible: true, now: 100)
        for id in ["topic_a", "topic_b"] { store.setInViewport(id, true, now: 100) }
        let craft = store.flights["topic_a"]?.playing?.craft
        store.follow([], screenVisible: true, now: 110)
        #expect(Set(store.flights.keys) == ["topic_a", "topic_b"])
        var finished = WaitingInput(settled: true)
        finished.answerSeq = 9
        store.follow(
            [rowValue(.working, key: "foobar"),.init(id: "topic_b", input: finished, status: .departed)], screenVisible: true, now: 120)
        #expect(Set(store.flights.keys) == ["topic_a"])
        #expect(try #require(store.flights["topic_a"]).playing?.craft == craft)
    }

    // 목록에서 빠진 사이 끝난 일은 잊는다. 같은 주제의 다음 일은 새 비행기로 뜨고, 앞 일의 답을 제 결과로 세지 않는다.
    @Test func workFinishedOutsideTheListIsForgotten() throws {
        func entry(_ phase: WaitingInput.Phase, key: String = "", seq: Int) -> WaitingFlightStore.Entry {
            .init(id: "topic_a", input: WaitingInput(key: key, phase: phase, settled: phase == .none, answerSeq: seq),
                  status: phase == .none ? .departed : .boarding)
        }
        let store = WaitingFlightStore()
        store.follow([entry(.working, key: "a", seq: 5)], screenVisible: true, now: 100)
        store.setInViewport("topic_a", true, now: 100)
        #expect(store.flights["topic_a"]?.playing?.craft == .jet)
        store.follow([], screenVisible: true, now: 110)
        store.refresh(entry(.none, seq: 6))
        #expect(store.flights.isEmpty)
        store.follow([entry(.working, key: "foobar", seq: 6)], screenVisible: true, now: 120)
        #expect(store.flights["topic_a"]?.playing?.craft == .liner)
        store.follow([entry(.none, seq: 6)], screenVisible: true, now: 130)
        #expect(store.flights.isEmpty, "답 없이 멈춘 일이 착륙했다")
        store.refresh(entry(.working, key: "a", seq: 6))
        #expect(store.flights.isEmpty, "지켜보지 않던 주제를 새로 담지 않는다")
    }

    // 둘 중 하나가 실패하고 그 보고가 먼저 끝나면, 장면을 마칠 때까지 실패한 직원의 사진이 남는다.
    @Test func aFailureKeepsItsOwnCrew() {
        let store = WaitingFlightStore()
        store.follow([rowValue(.working, profiles: ["mira", "nova"])], screenVisible: true, now: 100)
        store.setInViewport("topic_a", true, now: 100)
        store.follow([rowValue(.failed, status: .delayed, profiles: ["mira", "nova"])], screenVisible: true, now: 110)
        store.follow([rowValue(.working, profiles: ["nova"])], screenVisible: true, now: 113)
        #expect(store.flights["topic_a"]?.status == .delayed && store.flights["topic_a"]?.profiles == ["mira", "nova"])
        store.follow([rowValue(.working, profiles: ["nova"])], screenVisible: true, now: 110 + WaitingFlightTiming.failureEnd)
        #expect(store.flights["topic_a"]?.status == .boarding && store.flights["topic_a"]?.profiles == ["nova"])
    }

    // 새 이벤트가 없어도 제때 깨어나 글자판을 넘기고 장면을 내린다(실제 시계).
    @Test func scenesAdvanceByThemselves() async throws {
        let store = WaitingFlightStore()
        store.follow([rowValue(.reporting, key: "a")], screenVisible: true)
        store.setInViewport("topic_a", true)
        #expect(!store.isWaiting)
        let finished = WaitingInput(settled: true, answerSeq: 9)
        store.follow([.init(id: "topic_a", input: finished, status: .departed)], screenVisible: true)
        #expect(store.isWaiting)
        #expect(store.flights["topic_a"]?.status == .boarding)
        #expect(await waitUntil { store.flights["topic_a"]?.playing?.scene == .landing || store.flights.isEmpty })
        #expect(await waitUntil { store.flights["topic_a"]?.status == .departed || store.flights.isEmpty })
        #expect(await waitUntil { store.flights.isEmpty })
        #expect(!store.isWaiting)
    }

    // 단어와 사진은 지금 값을 따라가고, 답 없이 멈춘 일은 바로 잊는다.
    @Test func wordAndCrewFollowTheTopic() throws {
        let store = WaitingFlightStore()
        store.follow([rowValue(.asking, status: .paging)], screenVisible: true, now: 100)
        #expect(try #require(store.flights["topic_a"]).status == .paging)
        store.follow([rowValue(.working, profiles: ["mira", "nova"])], screenVisible: true, now: 101)
        let flight = try #require(store.flights["topic_a"])
        #expect(flight.status == .boarding && flight.profiles == ["mira", "nova"])
        store.follow([rowValue(.none, status: .departed, profiles: [])], screenVisible: true, now: 102)
        #expect(store.flights.isEmpty && !store.isWaiting)
    }

    // 보관된 주제는 남은 위임이 있어도 사진을 보이지 않는다.
    @Test func archivedTopicsHaveNoCrew() {
        var topic = HeaderSample.topic(archived: true)
        topic.waitingOn = [WaitingOn(delegationID: "hdg_0001", profile: "mira", topicID: "topic_b", state: .working)]
        let entry = WaitingFlightStore.Entry(topic: topic, hasPending: false, answerSeq: 0)
        #expect(entry.profiles.isEmpty)
        #expect(entry.status == .departed)
    }
}

/// 실제 창에서 누르기(AC-3.9). 비행기 층과 사진이 누르기를 가로채지 않는다.
@Suite(.serialized, .oneWindow) @MainActor struct WaitingRowClickTests {
    private struct FlyingButton: View {
        let row: DepartureRow
        let action: () -> Void
        var body: some View { Button(action: action) { row }.buttonStyle(.hejo(.row)) }
    }

    // 편명, 제목, 사진, 빈 곳, 글자판 어디를 눌러도 열린다.
    @Test func flyingRowIsClickableEverywhere() async throws {
        let people = Array(WaitingRowTests.people.prefix(3))
        let row = DepartureRow(
            topic: HeaderSample.topic(), isSelected: false, status: .paging, crew: people,
            playing: WaitingFlightPlaying(scene: .asking, craft: .jet, startedAt: Date.timeIntervalSinceReferenceDate))
        var clicks = 0
        let window = RowInteraction.show(FlyingButton(row: row) { clicks += 1 }, size: CGSize(width: 371, height: 40))
        defer { RowInteraction.close(window) }
        let points: [CGFloat] = [20, 90, 135, 220, 340]
        for (index, x) in points.enumerated() {
            await RowInteraction.click(window, screenPoint: window.convertPoint(toScreen: CGPoint(x: x, y: 20)))
            #expect(await waitUntil(timeout: .seconds(5)) { clicks == index + 1 }, "x \(x)를 눌러도 열리지 않는다")
        }
    }

    // 안내판의 기다리는 줄을 누르면 그 주제가 열리고, 선택 모드에서는 고르기만 한다.
    @Test func boardRowOpensAndSelectionModeChecks() async throws {
        let delegation = #","waiting_on":[{"delegation_id":"hdg_0001","profile":"mira","topic_id":"topic_x","state":"working"}]}"#
        let waiting = String(Fixture.topic("topic_b", title: "견적 정리", no: 2).dropLast()) + delegation
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/projects/proj_a/topics", .ok(Fixture.page(
                [Fixture.topic("topic_a", title: "헤드라인 후보", no: 1), waiting], counts: Fixture.counts)))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        try #require(model.displayedTopics.map(\.id) == ["topic_b", "topic_a"])
        try #require(model.displayedTopics.first?.isDelegating == true && model.selectedTopicID == "topic_a")
        let window = RowInteraction.show(DeparturesBoard(model: model).memoryPhotos(), size: CGSize(width: 480, height: 300))
        defer { RowInteraction.close(window) }
        func row() -> AXNode? { RowInteraction.nodes(window).first { $0.label?.hasPrefix("HJ002 견적 정리 BOARDING") == true } }
        #expect(await waitUntil { row() != nil })
        await RowInteraction.click(window, try #require(row()))
        #expect(await waitUntil { model.selectedTopicID == "topic_b" })

        await model.perform(.startTopicBulk(checking: nil))
        #expect(await waitUntil { row() != nil })
        await RowInteraction.click(window, try #require(row()))
        #expect(await waitUntil { model.topicBulk?.checked == ["topic_b"] })
        #expect(model.selectedTopicID == "topic_b")
    }
}
