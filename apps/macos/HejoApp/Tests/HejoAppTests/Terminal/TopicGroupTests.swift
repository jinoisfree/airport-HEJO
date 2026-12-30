// 주제 묶음(계약 6절): 안내판에서 고르고 찾고 옮기는 결과. 서버는 대역이고 모델은 부르지 않는다.
import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite struct TopicGroupTests {
    nonisolated static let titles = ["표지 그림의 색을 다시 고르기", "알림이 두 번 울리는 문제", "다음 주 촬영 일정 맞추기", "머리말 문장을 짧게 다듬기", "경쟁 서비스의 요금표 비교", "사진 목록을 월별로 나누기"]
    nonisolated static let names = [("그림 작업", "clay"), ("앱 개발", "violet"), ("일정 관리", "sand"), ("원고 편집", "mauve"), ("자료 조사", "mist")]

    /// `no`번 주제. 묶음은 g1~g5와 미분류가 돌아가며, `group`을 주면 그대로 쓴다(`""`는 키 없음).
    nonisolated static func topic(_ no: Int, status: String = "DEPARTED", group: String? = nil, pin: Int? = nil, title: String? = nil) -> String {
        let key = group ?? (no % 6 == 5 ? "null" : "\"g\(no % 6 + 1)\"")
        let at = String(format: "2026-01-01T%02d:%02d:00Z", no / 60, no % 60)
        var json = Fixture.topic("t\(no)", title: title ?? titles[no % 6] + " \(no)", no: no, status: status)
            .replacingOccurrences(of: #""last_message_at":"\#(Fixture.ts)""#, with: #""last_message_at":"\#(at)""#)
        if !key.isEmpty { json = #"{"group_id":\#(key),"# + json.dropFirst() }
        if let pin { json = #"{"pin_order":\#(pin),"# + json.dropFirst() }
        return json
    }

    nonisolated static func overview(_ revision: Int, counts: [Int] = [0, 0, 0, 0, 0], ungrouped: Int = 0, eligible: Int = 0) -> String {
        let groups = names.enumerated().map { #"{"id":"g\#($0 + 1)","name":"\#($1.0)","color_key":"\#($1.1)","position":\#($0),"count":\#(counts[$0])}"# }
        return #"{"revision":\#(revision),"groups":[\#(groups.joined(separator: ","))],"ungrouped_count":\#(ungrouped),"eligible_count":\#(eligible)}"#
    }

    /// 편명이 큰 것부터 주는 서버. 쪽은 요청한 만큼이다.
    static func serve(_ server: MockHejoServer, _ rows: [String], revision: Int = 3) {
        server.plugin("GET", "/projects/proj_a/topics") { request in
            let from = Int(request.query["after"] ?? "0") ?? 0
            let to = min(rows.count, from + (Int(request.query["limit"] ?? "30") ?? 30))
            return .ok(Fixture.page(Array(rows[from..<to]), after: to < rows.count ? "\(to)" : nil,
                                    counts: #"{"all":\#(rows.count),"active":0,"done":\#(rows.count)}"#))
        }
        for no in rows.indices { server.plugin("GET", "/topics/t\(no)/messages", .ok(Fixture.page([]))) }
        server.plugin("GET", "/projects/proj_a/topic-groups", .ok(overview(revision, counts: [1, 2, 1, 1, 1], ungrouped: 1, eligible: 1)))
    }

    private func opened(_ rows: [String], _ customize: (MockHejoServer) -> Void = { _ in }) async -> TerminalHarness {
        let h = await TerminalHarness.make {
            Self.serve($0, rows)
            customize($0)
        }
        h.model.openTopicGroups()
        #expect(await waitUntil { h.model.topicGroups.isSupported != nil })
        return h
    }

    private func emit(_ h: TerminalHarness, _ id: String, _ topic: String) {
        h.server.emit("topic.updated", id: id, data: #"{"topic":\#(topic),"previous_status":"DEPARTED","reason":"status","takeoff":false}"#)
    }

    private let six = (0..<6).reversed().map { Self.topic($0) }

    // MARK: 읽기와 찾기

    @Test func openingTheBoardReadsOnlyTheGroupsAndATabReadsEveryPageOnce() async throws {
        let h = await opened((0..<130).reversed().map { Self.topic($0) })
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let before = h.server.sent("GET", "/projects/proj_a/topics").count
        #expect(m.boardTopics == m.displayedTopics && m.boardCounts?.all == 130)
        m.selectTopicTab(.group("g2"))
        try #require(await waitUntil { m.topicGroups.isComplete })
        #expect(h.server.sent("GET", "/projects/proj_a/topics").count == before + 2)
        #expect(m.boardTopics.count == 22 && m.boardTopics.allSatisfy { $0.membership == .group("g2") })
        #expect(m.boardCounts == TopicCounts(all: 22, active: 0, done: 22))
        m.topicGroups.find("울리는문제 127")
        #expect(m.boardTopics.map(\.id) == ["t127"])
        m.selectTopicTab(.all)
        m.topicGroups.find("미분류")
        #expect(m.boardTopics.count == 21, "묶음 이름으로도 찾는다")
        m.topicGroups.find("hj 004")
        #expect(m.boardTopics.map(\.id) == ["t4"])
        #expect(h.server.sent("GET", "/projects/proj_a/topics").count == before + 2, "한 번 읽은 뒤에는 글자마다 부르지 않는다")
        #expect(m.selectedTopicID == "t129", "골라 보아도 열린 대화는 그대로다")
    }

    @Test func aFailedPageIsRetriedFromWhereItStopped() async throws {
        let rows = (0..<250).reversed().map { Self.topic($0) }
        let h = await opened(rows)
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        h.server.plugin("GET", "/projects/proj_a/topics") { request in
            let from = Int(request.query["after"] ?? "0") ?? 0
            if from == 100 { return .error(500, code: "internal_error") }
            let to = min(rows.count, from + 100)
            return .ok(Fixture.page(Array(rows[from..<to]), after: to < rows.count ? "\(to)" : nil))
        }
        let before = h.server.sent("GET", "/projects/proj_a/topics").count
        m.topicGroups.find("문제")
        try #require(await waitUntil { m.topicGroups.readFailure != nil })
        #expect(m.boardTopics.count > 10 && !m.topicGroups.isComplete)
        m.topicGroups.find("문제 1")
        #expect(h.server.sent("GET", "/projects/proj_a/topics").count == before + 2, "실패한 채 글자마다 다시 부르지 않는다")
        Self.serve(h.server, rows)
        m.topicGroups.retry()
        try #require(await waitUntil { m.topicGroups.isComplete })
        #expect(h.server.sent("GET", "/projects/proj_a/topics").suffix(2).map { $0.query["after"] } == ["100", "200"])
    }

    @Test func anOlderServerKeepsTheListAndStillFinds() async throws {
        let h = await opened(six.map { $0.replacingOccurrences(of: #""group_id":[^,]*,"#, with: "", options: .regularExpression) }) {
            $0.plugin("GET", "/projects/proj_a/topic-groups", .json(404, #"{"detail":"Not Found"}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        #expect(m.topicGroups.isSupported == false && m.topicGroups.failure == nil)
        #expect(TopicGroupShelf.tabs(m.topicGroups).map(\.id) == [.all])
        m.topicGroups.find("요금표")
        #expect(await waitUntil { m.boardTopics.map(\.id) == ["t4"] })
        #expect(m.boardTopics.allSatisfy { m.topicGroups.label(of: $0) == nil })
    }

    @Test func aServerErrorIsNotTakenForAnOldServer() async throws {
        let h = await TerminalHarness.make {
            Self.serve($0, six)
            $0.plugin("GET", "/projects/proj_a/topic-groups", .error(500, code: "internal_error"))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.openTopicGroups()
        try #require(await waitUntil { m.topicGroups.failure != nil })
        #expect(m.topicGroups.isSupported == nil)
        h.server.plugin("GET", "/projects/proj_a/topic-groups", .ok(Self.overview(3)))
        m.topicGroups.retry()
        #expect(await waitUntil { m.topicGroups.isSupported == true })
    }

    // MARK: 옮기기와 이벤트

    @Test func movingShowsAtOnceAndALateEventCannotUndoIt() async throws {
        let h = await opened(six) { $0.plugin("POST", "/projects/proj_a/topic-groups", .ok(Self.overview(4, counts: [1, 1, 1, 1, 2], ungrouped: 1))) }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.selectTopicTab(.group("g2"))
        try #require(await waitUntil { m.topicGroups.isComplete })
        #expect(await m.moveTopics(["t1"], to: "g5") == nil)
        #expect(m.topicGroups.rows["t1"]?.membership == .group("g5"))
        #expect(await waitUntil { m.boardTopics.isEmpty })
        let sent = try #require(h.server.sent("POST", "/projects/proj_a/topic-groups").first)
        #expect(sent.json["revision"] == .number(3) && sent.json["op"] == .string("move") && sent.json["group_id"] == .string("g5"))
        // 옮기기 전에 떠난 이벤트가 뒤늦게 온다.
        emit(h, "late", Self.topic(1, status: "BOARDING"))
        try #require(await waitUntil { m.displayedTopics.first?.id == "t1" })
        #expect(m.displayedTopics.first?.membership == .group("g5"))
        // 그 판의 묶음 이벤트가 지나간 뒤의 값은 서버의 새 값이다.
        h.server.emit("topic_groups.updated", id: "own", data: #"{"project_id":"proj_a","revision":4}"#)
        emit(h, "new", Self.topic(1, status: "HOLDING", group: "\"g3\""))
        #expect(await waitUntil { m.displayedTopics.first?.membership == .group("g3") })
        #expect(h.server.sent("GET", "/projects/proj_a/topic-groups").count == 1, "내가 만든 판은 다시 읽지 않는다")
    }

    @Test func aConflictChangesNothingAndReadsAgain() async throws {
        let h = await opened(six) {
            $0.plugin("POST", "/projects/proj_a/topic-groups", .error(409, code: "revision_conflict"))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let problem = await m.moveTopics(["t1"], to: nil)
        #expect(problem?.contains("그사이 묶음이 바뀌었어요") == true)
        #expect(m.displayedTopics.first { $0.id == "t1" }?.membership == .group("g2"))
        #expect(await waitUntil { h.server.sent("GET", "/projects/proj_a/topic-groups").count == 2 })
        #expect(!m.topicGroups.isBusy)
    }

    @Test func deletingWhenTheActiveCountIsAlreadyZeroKeepsTotalsConsistent() async throws {
        let h = await opened((0..<60).reversed().map { Self.topic($0, status: $0 == 55 ? "BOARDING" : "DEPARTED") })
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let connection = try #require(m.pluginClient?.connectionID)
        try #require(await waitUntil { m.topics.items.contains { $0.id == "t55" } })
        #expect(m.topics.counts == TopicCounts(all: 60, active: 0, done: 60))
        m.topicWasDeleted(TopicDeletionNotice(connectionID: connection, topicID: "t55", jobID: nil))
        try #require(await waitUntil { !m.topics.items.contains { $0.id == "t55" } })
        let counts = try #require(m.topics.counts)
        #expect(counts.all == counts.active + counts.done)
    }

    @Test func groupEventKeepsLoadedPagesAndOnlyUpdatesMembership() async throws {
        let numbers = (0..<130).reversed()
        let h = await opened(numbers.map { Self.topic($0) })
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try #require(await waitUntil { m.displayedTopics.count == 30 })
        m.topicRowAppeared("t100")
        try #require(await waitUntil { m.displayedTopics.count == 60 })
        let path = "/projects/proj_a/topics"
        let requests = h.server.sent("GET", path).count
        let gate = h.server.gate("GET", path)
        defer { gate.open() }
        Self.serve(h.server, numbers.map { Self.topic($0, group: "\"g4\"", pin: $0 == 71 ? 1 : nil, title: "옛 제목") }, revision: 9)
        h.server.emit("topic_groups.updated", id: "r9", data: #"{"project_id":"proj_a","revision":9}"#)
        try #require(await waitUntil { h.server.sent("GET", path).count > requests })
        emit(h, "pin", Self.topic(72, pin: 1, title: "새 제목"))
        try #require(await waitUntil { m.displayedTopics.first?.id == "t72" && m.displayedTopics.first?.title == "새 제목" })
        let before = m.displayedTopics
        gate.open()
        try #require(await waitUntil(timeout: .seconds(3)) { m.displayedTopics.first?.membership == .group("g4") })
        #expect(m.displayedTopics.count == 60)
        let expected = before.map { row in
            var updated = row
            updated.membership = .group("g4")
            return updated
        }
        #expect(m.displayedTopics == expected)
        #expect(h.server.sent("GET", path).count == requests + 1)
    }

    @Test func changesFromAnotherDeviceAreGatheredAndReadOnce() async throws {
        let h = await opened(six)
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.topicGroups.gathering = .milliseconds(80)
        Self.serve(h.server, (0..<6).reversed().map { Self.topic($0, group: "\"g4\"") }, revision: 9)
        for revision in [2, 7, 8, 9, 9] {
            h.server.emit("topic_groups.updated", id: "r\(revision)", data: #"{"project_id":"proj_a","revision":\#(revision)}"#)
        }
        h.server.emit("topic_groups.updated", id: "other", data: #"{"project_id":"proj_b","revision":50}"#)
        #expect(await waitUntil(timeout: .seconds(3)) { m.displayedTopics.allSatisfy { $0.membership == .group("g4") } })
        try await Task.sleep(for: .milliseconds(300))
        #expect(h.server.sent("GET", "/projects/proj_a/topic-groups").count == 2)
    }

    @Test func switchingTheProjectDropsLateAnswersAndTheView() async throws {
        let h = await opened(six)
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        let gate = h.server.gate("GET", "/projects/proj_a/topics")
        m.topicGroups.find("문제")
        m.selectProject("proj_b")
        gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(m.topicGroups.rows.isEmpty && !m.topicGroups.isNarrowed && m.topicGroups.projectID == nil)
    }

    // MARK: 여러 개 고르기와 편집

    @Test func pinningManyPinsNothingPastTheLimitAndKeepsTheShownOrder() async throws {
        var rows = six
        rows[0] = Self.topic(5, pin: 1)
        let h = await opened(rows) { server in
            for no in 0..<6 {
                server.plugin("PUT", "/topics/t\(no)/pin") { _ in .ok(Self.topic(no, pin: 10 - no)) }
            }
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.startTopicBulk()
        for id in ["t0", "t1", "t2"] { m.toggleTopicChecked(id) }
        await m.pinCheckedTopics()
        #expect(m.notice == "프로젝트마다 주제를 3개까지 고정할 수 있어요." && m.topicBulk != nil)
        #expect(h.server.requests.allSatisfy { $0.method != "PUT" })
        m.toggleTopicChecked("t1")
        await m.pinCheckedTopics()
        #expect(h.server.requests.filter { $0.method == "PUT" }.map(\.path).map { $0.split(separator: "/").suffix(2).first } == ["t2", "t0"])
        #expect(m.topicBulk == nil)
    }

    @Test func classifyingKeepsOneRequestNumberUntilTheServerAnswers() async throws {
        let h = await opened(six) { $0.plugin("POST", "/projects/proj_a/topic-groups/classify", .failure(.timedOut)) }
        defer { h.model.shutdown(); h.cleanup() }
        let desk = h.model.topicGroups
        #expect(await desk.classify() != nil)
        h.server.plugin("POST", "/projects/proj_a/topic-groups/classify", .json(202, #"{"job":{"request_id":"r","state":"running","total":1,"processed":0,"assigned":0,"failed":0}}"#))
        #expect(await desk.classify() == nil)
        let sent = h.server.sent("POST", "/projects/proj_a/topic-groups/classify").map { $0.json["request_id"] }
        #expect(sent.count == 2 && sent[0] == sent[1])
        #expect(desk.overview?.job?.isRunning == true)
    }

    @Test func groupNamesFollowTheServerRules() {
        let groups = [TopicGroup(id: "g", name: "앱 개발", colorKey: "violet", position: 0, count: 0)]
        func problem(_ name: String, own: String? = nil) -> String? { TopicGroupText.nameProblem(name, groups: groups, own: own) }
        #expect(problem("앱개발") == "같은 이름의 묶음이 있어요." && problem("앱개발", own: "g") == nil)
        #expect(problem(" 지금볼 것 ") == "묶음 이름으로 쓸 수 없는 말이에요." && problem("  ") == "이름을 입력하세요.")
        #expect(problem(String(repeating: "가", count: 14).decomposedStringWithCanonicalMapping) == nil && problem(String(repeating: "가", count: 15)) != nil)
    }

    @Test func tabsThatDoNotFitGoToTheMenuWhole() {
        let widths = [26.0, 70, 70, 70, 70]
        #expect(TopicTabFit.kept(widths, spacing: 16, room: 400, selected: 0) == [0, 1, 2, 3, 4])
        #expect(TopicTabFit.kept(widths, spacing: 16, room: 200, selected: 0) == [0, 1, 2])
        #expect(TopicTabFit.kept(widths, spacing: 16, room: 200, selected: 4) == [0, 1, 4])
        #expect(TopicTabFit.kept(widths, spacing: 16, room: 0, selected: 0) == [0])
    }

    // MARK: 화면

    @Test func toolsDoNotCaptureThePointerThatRevealedThem() {
        let point = CGPoint(x: 100, y: 20)
        #expect(!TopicRowTools.moved(from: point, to: point))
        #expect(!TopicRowTools.moved(from: point, to: CGPoint(x: 101, y: 21)))
        #expect(TopicRowTools.moved(from: point, to: CGPoint(x: 105, y: 20)))
    }

    @Test func groupIsOnlyAnnouncedAndKeepsTheRowSize() throws {
        let topic = try JSONDecoder().decode(Topic.self, from: Data(Self.topic(1, pin: 1).utf8))
        let label = TopicGroupLabel(name: "앱 개발", colorKey: "violet")
        let plain = DepartureRow(topic: topic, isSelected: false, visible: false)
        let marked = DepartureRow(topic: topic, isSelected: false, visible: false, group: label)
        let size = CGSize(width: CenterMetrics.boardRowMinimum, height: 40)
        #expect(ViewProbe.reportedSize(of: marked, proposedWidth: size.width, height: 40) == size)
        #expect(marked.rowLabel == plain.rowLabel + ", 묶음 앱 개발")
        #expect(ViewProbe.reportedSize(of: marked, proposedWidth: 420, height: 40) == CGSize(width: 420, height: 40))
        // 고르기 표시가 붙어도 가장 좁은 안내판을 넘치지 않는다.
        let taken = DepartureRow(topic: topic, isSelected: false, visible: false, group: label, taken: TopicGroupMetrics.checkWidth)
        #expect(ViewProbe.reportedSize(of: taken, proposedWidth: 336, height: 40) == CGSize(width: 336, height: 40))
        // 네 자리 편명과 핀은 겹치지 않는다.
        let number = ViewProbe.naturalWidth(of: Text(BoardText.flightText(flightNo: 1000)).font(.mono(12, .medium)))
        #expect(number + ViewProbe.naturalWidth(of: TopicPinMark()) <= CenterMetrics.flightColumn)
    }

    /// 200개 목록에서 고르고 정렬하는 시간. 화면을 그리는 시간은 넣지 않는다.
    @Test func searchingTwoHundredTopicsIsQuick() async throws {
        let h = await opened((0..<200).reversed().map { Self.topic($0) })
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.topicGroups.find("문제")
        try #require(await waitUntil { m.topicGroups.isComplete })
        let clock = ContinuousClock()
        let words = ["주", "알림", "문제 1", "ㅇ", "그림"]
        var times: [Double] = []
        for n in 0..<100 {
            let took = clock.measure {
                m.topicGroups.find(words[n % words.count])
                _ = (m.boardTopics.count, m.boardCounts)
            }
            times.append(Double(took.components.attoseconds) / 1e15)
        }
        times.sort()
        print("맥 200개 찾기 100번 고르기: 중앙 \(times[50])ms, 95백분위 \(times[94])ms")
        #expect(times[94] <= 100)
    }

    /// 실제 안내판을 창 없이 배치해 찍는다. `HEJO_GROUP_SHOTS`에 폴더를 주면 그림도 남긴다.
    @Test(arguments: [0, 3], [true, false]) func theBoardDrawsTwoHundredTopics(pins: Int, dark: Bool) async throws {
        let rows = (0..<200).reversed().map { no in
            let json = Self.topic(no == 199 ? 1000 : no, status: no == 150 ? "BOARDING" : no == 140 ? "HOLDING" : "DEPARTED", pin: (1...3).contains(no) && pins > 0 ? no : nil)
            guard no >= 194 || [1, 3, 140, 150].contains(no) else { return json }
            let state = no == 150 ? "boarding" : "departed"
            return json.dropLast() + #","dev_link":{"job_id":"L","topic_id":"t","flight":"HJ042","title":"작업","lead":"atlas","stage":"build","status":"\#(state)"}}"#
        }
        let h = await opened(rows) {
            $0.plugin("GET", "/topics/t1000/messages", .ok(Fixture.page([])))
            $0.plugin("GET", "/recent-topics", .ok(#"{"items":[\#((rows.filter { $0.contains("pin_order") || !$0.contains("DEPARTED") }).joined(separator: ","))],"truncated":true}"#))
        }
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        try #require(await waitUntil { m.displayedTopics.prefix(2).map(\.id) == ["t150", "t140"] })
        #expect(m.displayedTopics.filter { $0.pinOrder != nil }.map(\.id) == (pins > 0 ? ["t1", "t2", "t3"] : []))
        for width in [384.0, 520.0] {
            let view = DeparturesBoard(model: m).frame(width: width, height: 560)
                .environment(\.palette, TerminalPalette.make(isDark: dark)).environment(\.hejoReduceMotion, true)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: width, height: 560), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil; window.close() }
            func shoot(_ name: String) async throws {
                for _ in 0..<6 {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(50))
                }
                let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                #expect(image.pixelsWide >= Int(width))
                guard let folder = ProcessInfo.processInfo.environment["HEJO_GROUP_SHOTS"] else { return }
                try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("mac-\(Int(width))-pins\(pins)-\(dark ? "dark" : "light")-\(name).png"))
            }
            try await shoot("all")
            let scroll = try #require(Self.scrollView(in: host))
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: 600))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await shoot("scrolled")
            m.selectTopicTab(.group("g2"))
            try #require(await waitUntil { m.topicGroups.isComplete })
            m.topicGroups.isSearching = true
            m.topicGroups.find("울리는")
            m.startTopicBulk(checking: "t1")
            try await shoot("search-bulk")
            m.selectTopicTab(.all)
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews { if let found = scrollView(in: child) { return found } }
        return nil
    }
}

@MainActor @Suite struct TopicDevelopmentBlockTests {
    @Test func onlyLinkedTopicsUseTheDisplayedStatus() throws {
        var topic = try JSONDecoder().decode(Topic.self, from: Data(TopicGroupTests.topic(1, title: "개발").utf8))
        #expect(DepartureRow(topic: topic, isSelected: false).blockKind == nil)
        topic.devLink = DevLink(jobID: "j", topicID: "t", flight: "HJ1000", title: "작업", lead: "atlas", status: .departed)
        for kind in BoardDisplayKind.allCases {
            let status: TopicStatus = switch kind {
            case .paging: .holding
            case .boarding: .boarding
            case .error: .delayed
            case .departed, .arrived: .departed
            }
            let row = DepartureRow(topic: topic, isSelected: false, hasUnreadReply: kind == .arrived, status: status)
            #expect(row.blockKind == kind)
            #expect(row.rowLabel.components(separatedBy: "개발 토픽").count == 2)
        }
    }

    @Test func completionOnlyWhileWatchingAndLayersAreReused() {
        let view = DevelopmentBlockView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
        func show(_ kind: BoardDisplayKind, _ visible: Bool = true, id: String = "t", reduce: Bool = false) {
            view.display(id: id, kind: kind, visible: visible, reduce: reduce)
        }
        show(.departed)
        #expect(view.motionCount == 0)
        for kind in BoardDisplayKind.allCases {
            show(kind, reduce: true)
            #expect(view.motionCount == 0)
            show(kind, false)
            #expect(view.motionCount == 0)
        }
        for _ in 0..<20 {
            show(.boarding)
            #expect(view.motionCount > 0)
            show(.departed)
            #expect(view.motionCount == 4)
            show(.departed)
            #expect(view.motionCount == 4)
            show(.boarding, false)
            show(.departed)
            #expect(view.motionCount == 0)
            show(.paging)
            show(.departed, id: "other")
            #expect(view.motionCount == 0)
        }
        #expect(view.layer?.sublayers?.count == 4)
    }

    private final class BlockHost: NSHostingView<AnyView> {
        var layouts = 0
        override func layout() {
            super.layout()
            layouts += 1
        }
    }

    /// 같은 20줄의 상태 글자판은 두 구간 모두 켜 둔다. 시험 창은 화면 밖에 두고 줄에만 보이는 상태를 준다.
    @Test func twentyRowsWithAndWithoutBlocks() async throws {
        guard let folder = ProcessInfo.processInfo.environment["HEJO_GROUP_SHOTS"] else { return }
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 410, height: 800),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        for count in [0, 20] {
            let topics = try (0..<20).map { n in
                var topic = try JSONDecoder().decode(Topic.self, from: Data(TopicGroupTests.topic(1000 + n, pin: n < 3 ? n + 1 : nil).utf8))
                if count > 0 {
                    topic.devLink = DevLink(jobID: "j", topicID: "t", flight: "HJ1000", title: "작업", lead: "atlas")
                }
                return topic
            }
            let board = VStack(spacing: 0) {
                ForEach(topics) { topic in
                    DepartureRow(topic: topic, isSelected: false, status: .boarding)
                }
            }.frame(width: 410).background(Color.black).environment(\.hejoReduceMotion, false)
            let host = BlockHost(rootView: AnyView(board))
            host.sizingOptions = []
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(500))
            // 기존 STATUS 글자판은 7.6초마다 뒤집힌다. 두 구간 모두 뒤집기가 끝난 같은 시점부터 잰다.
            let phase = BoardDisplayKind.boarding.flipPhase(at: Date.timeIntervalSinceReferenceDate)
            let untilQuiet = BoardFlip.activeDuration + 0.7 - phase
            try await Task.sleep(for: .seconds(untilQuiet < 0 ? untilQuiet + BoardFlip.period : untilQuiet))
            func activeBlocks(in view: NSView) -> Int {
                if let block = view as? DevelopmentBlockView { return block.motionCount > 0 ? 1 : 0 }
                return view.subviews.reduce(0) { $0 + activeBlocks(in: $1) }
            }
            #expect(activeBlocks(in: host) == count)
            let layouts = host.layouts
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            try await Task.sleep(for: .seconds(3))
            let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
            print("맥 블록 \(count) 주 스레드 CPU ms \(cpu) 배치 \(host.layouts - layouts)")
        }

        let strip = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 32))
        strip.wantsLayer = true
        window.contentView = strip
        let kinds: [BoardDisplayKind] = [.boarding, .paging, .arrived, .error, .departed]
        for (index, kind) in kinds.enumerated() {
            let mark = DevelopmentBlockView(frame: NSRect(x: 7 + index * 32, y: 7, width: 18, height: 18))
            strip.addSubview(mark)
            if kind == .departed { mark.display(id: "t", kind: .boarding, visible: true, reduce: false) }
            mark.display(id: "t", kind: kind, visible: true, reduce: false)
        }
        for frame in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 960, pixelsHigh: 192, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try #require(NSGraphicsContext(bitmapImageRep: image)).cgContext
            context.scaleBy(x: 6, y: 6)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 32))
            for (index, view) in strip.subviews.enumerated() {
                context.saveGState()
                context.translateBy(x: CGFloat(7 + index * 32), y: 25)
                context.scaleBy(x: 1, y: -1)
                (view.layer?.presentation() ?? view.layer)?.render(in: context)
                context.restoreGState()
            }
            let file = URL(fileURLWithPath: folder).appendingPathComponent(String(format: "mac-motion-%02d.png", frame))
            try image.representation(using: .png, properties: [:])?.write(to: file)
        }
    }
}
