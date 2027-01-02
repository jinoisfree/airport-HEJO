import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// MACJOIN의 모델 경계. 창·키 이벤트·화면 효과 자체는 별도 화면 시험에서 관측한다.
@MainActor
struct TransitionBaselineTests {
    private typealias F = StudioFixture

    private func page(_ state: String, questions: Int = 0) throws -> HubList {
        // 표시 이름과 agent_id가 같은 두 서버. 선택과 초안은 전체 ID를 따라야 한다.
        let json = """
        {"state":"connected","items":[
          {"server_id":"X","agent_id":"one","name":"개발","state":"running","permissions":0,"questions":0,"updated_at":"t"},
          {"server_id":"Y","agent_id":"one","name":"개발","state":"\(state)","permissions":0,"questions":\(questions),"updated_at":"t"}
        ]}
        """
        return try JSONDecoder().decode(HubList.self, from: Data(json.utf8))
    }

    @Test func t20_2SearchSurvivesGroupSelectionUntilDismissal() throws {
        let desk = TopicGroupDesk()
        let topics = try [42, 43, 44].map { number in
            let json = TopicGroupTests.topic(number, group: number == 44 ? "\"other\"" : "\"gate\"",
                                             title: number == 43 ? "다른 일" : "비행 일지")
            return try JSONDecoder().decode(Topic.self, from: Data(json.utf8))
        }
        desk.isSearching = true
        desk.find("hj 042")
        #expect(desk.matches(topics).map(\.id) == ["t42"])
        desk.find("비행일지")
        #expect(desk.matches(topics).map(\.id) == ["t42", "t44"])
        desk.select(.group("gate"))
        let preserved = desk.search == "비행일지" && desk.isSearching && desk.matches(topics).map(\.id) == ["t42"]
        #expect(preserved, "T20-2 기존 실패: 기준판은 묶음을 고를 때 검색을 초기화한다.")
        // 묶음 안에서도 명시적으로 닫을 때까지 검색을 적용한다.
        desk.isSearching = true
        desk.find("비행일지")
        #expect(desk.matches(topics).map(\.id) == ["t42"])
        desk.endSearch()
        #expect(!desk.hasSearch && !desk.isSearching)
        #expect(desk.tab == .group("gate"))
        #expect(desk.matches(topics).map(\.id) == ["t42", "t43"])
    }

    @Test(arguments: [false, true])
    func t20_2TenRoundTripsKeepSelectionAndRequestFocusOnce(reduced: Bool) throws {
        let hub = DevHub()
        hub.apply(try page("running"))
        let flip = DevFlipModel()
        hub.choose("X/one", headRequests: [], flip: flip)
        hub.draft = "보낼 글"
        var clears = 0
        flip.sync(topicID: "U", paired: false)
        flip.flip(reduceMotion: reduced) { clears += 1 }
        #expect(clears == 0 && flip.focusRequest == 0 && flip.state.turn == 0)
        #expect(flip.state.side == .tower && !flip.state.blocksInput)
        flip.sync(topicID: "hub", paired: true)
        for step in 1...20 {
            let target: DevSide = step.isMultiple(of: 2) ? .tower : .dev
            let before = flip.state.side
            flip.flip(reduceMotion: reduced) { clears += 1 }
            if !reduced {
                let turn = flip.state.turn
                #expect(flip.state.blocksInput && flip.state.side == before)
                flip.flip(reduceMotion: false) { clears += 1 }
                let swapped = flip.reachHalf(turn: turn)
                #expect(swapped && flip.state.blocksInput && flip.state.side == target)
                flip.backReady()
                #expect(flip.focusRequest == step - 1)
                flip.finish(turn: turn)
                flip.finish(turn: turn)
            }
            #expect(flip.state.side == target && !flip.state.blocksInput)
            #expect(clears == step && flip.focusRequest == step)
            #expect(hub.current?.id == "X/one" && hub.draft == "보낼 글")
        }
    }

    @Test func t20_2CancelledTurnsCannotFinishOnTheNextTopic() {
        let flip = DevFlipModel()
        flip.sync(topicID: "A", paired: true)
        for step in 0..<20 {
            let next = step.isMultiple(of: 2) ? "B" : "A"
            flip.flip(reduceMotion: false) {}
            let cancelled = flip.state.turn
            if step.isMultiple(of: 2) {
                let swapped = flip.reachHalf(turn: cancelled)
                #expect(swapped)
            }
            #expect(flip.state.mounted(topicID: next, paired: true) == .tower)
            flip.sync(topicID: next, paired: true)
            #expect(!flip.state.blocksInput && flip.state.side == .tower)
            let focus = flip.focusRequest
            flip.flip(reduceMotion: false) {}
            let stale = flip.reachHalf(turn: cancelled)
            #expect(!stale && flip.state.phase == .firstHalf)
            let current = flip.state.turn
            let swapped = flip.reachHalf(turn: current)
            #expect(swapped)
            flip.finish(turn: cancelled)
            #expect(flip.state.phase == .secondHalf && flip.focusRequest == focus)
            flip.finish(turn: current)
            #expect(flip.focusRequest == focus + 1 && flip.state.side == .dev)
            flip.flip(reduceMotion: true) {}
        }
    }

    @Test func t20_2TemporaryListGapSettlesAndRestoresFocus() {
        let flip = DevFlipModel()
        flip.sync(topicID: "A", paired: true)
        flip.flip(reduceMotion: true) {}
        let initial = flip.focusRequest
        var cleared = false
        flip.flip(reduceMotion: false) { cleared = true }
        let interrupted = flip.state.turn
        flip.sync(topicID: "A", paired: nil)
        flip.sync(topicID: "A", paired: true)
        #expect(cleared && !flip.state.blocksInput && flip.state.side == .tower)
        let restoredOnce = flip.focusRequest == initial + 1
        #expect(restoredOnce, "T20-2 기존 실패: 기준판은 일시적인 목록 공백 뒤 초점을 다시 요청하지 않는다.")
        let restored = flip.focusRequest
        flip.finish(turn: interrupted)
        #expect(flip.focusRequest == restored)
    }

    @Test func t20_2RestoringToDevAndItsReadyEventShareOneFocus() {
        let flip = DevFlipModel()
        flip.sync(topicID: "A", paired: true)
        flip.flip(reduceMotion: false) {}
        let interrupted = flip.state.turn
        flip.sync(topicID: "A", paired: nil)
        flip.sync(topicID: "A", paired: true)
        #expect(flip.state.side == .dev && flip.focusRequest == 1)
        flip.backReady()
        flip.finish(turn: interrupted)
        #expect(flip.focusRequest == 1)
    }

    @Test func t20_6RevealingASecondHalfTurnAndItsReadyEventShareOneFocus() throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "A", paired: true)
        flip.flip(reduceMotion: false) {}
        let interrupted = flip.state.turn
        let swapped = flip.reachHalf(turn: interrupted)
        try #require(swapped && flip.state.phase == .secondHalf && flip.state.side == .dev)

        flip.setVisible(false)
        #expect(!flip.state.blocksInput && flip.state.side == .dev && flip.focusRequest == 0)
        flip.setVisible(true)
        #expect(flip.focusRequest == 1)
        flip.backReady()
        flip.finish(turn: interrupted)
        #expect(flip.focusRequest == 1)

        flip.backReady()
        #expect(flip.focusRequest == 2)
    }

    @Test(arguments: [false, true])
    func t20_2GapFocusFollowsOnlyTheOriginalSelection(changesTopic: Bool) throws {
        let flip = DevFlipModel()
        flip.sync(topicID: "A", paired: true)
        flip.flip(reduceMotion: true) {}
        let initial = flip.focusRequest
        flip.flip(reduceMotion: false) {}
        let interrupted = flip.state.turn
        let swapped = flip.reachHalf(turn: interrupted)
        try #require(swapped && flip.state.phase == .secondHalf)

        flip.sync(topicID: "A", paired: nil)
        flip.sync(topicID: "A", paired: nil)
        #expect(flip.focusRequest == initial)
        if changesTopic {
            flip.sync(topicID: "B", paired: nil)
            flip.sync(topicID: "B", paired: true)
            #expect(flip.focusRequest == initial)
        }

        flip.sync(topicID: "A", paired: true)
        let expected = initial + (changesTopic ? 0 : 1)
        #expect(flip.state.side == .tower && flip.state.canFlip)
        let restored = flip.focusRequest
        #expect(restored == expected)
        flip.sync(topicID: "A", paired: true)
        flip.finish(turn: interrupted)
        #expect(flip.focusRequest == restored)
    }

    @Test func t20_3MonitorSignalsFollowIdentityThroughReorderingAndDisconnect() throws {
        let hub = DevHub()
        hub.apply(try page("running"))
        let picked = try #require(hub.items.first)
        let gate = hub.gate(picked)
        let flip = DevFlipModel()
        hub.choose(picked.id, headRequests: [], flip: flip)
        hub.draft = "X 초안"
        hub.apply(try page("waiting"))
        #expect(hub.waiting.isEmpty && hub.fresh.isEmpty)
        #expect(hub.items.first { $0.id == "Y/one" }?.statusLine == "대기 중")
        hub.apply(try page("waiting", questions: 1))
        #expect(hub.items.first?.id == "Y/one")
        #expect(hub.waiting.map(\.id) == ["Y/one"] && hub.fresh == ["Y/one"])
        #expect(hub.current?.id == "X/one" && hub.current?.statusLine == "진행 중")
        #expect(OfficeMotion.glasses.frame(at: 0.120) == 1)
        hub.apply(nil)
        #expect(hub.current?.statusLine == "연결 끊김" && !hub.canSend)
        #expect(hub.fresh.isEmpty && hub.waiting.isEmpty)
        hub.apply(try page("running"))
        let resumed = try #require(hub.current)
        #expect(resumed.id == picked.id && hub.gate(resumed) == gate)
        #expect(hub.draft == "X 초안" && hub.canSend)
        #expect(OfficeMotion.work.frame(at: 0.100) == 1)
    }

    @Test func t20_5HeldRequestAndManualSelectionDoNotStealFocus() throws {
        let hub = DevHub()
        hub.apply(try page("running"))
        let flip = DevFlipModel()
        hub.choose("X/one", headRequests: [], flip: flip)
        flip.sync(topicID: "hub", paired: true)
        flip.flip(reduceMotion: true) {}
        var clears = 0
        func follow(_ requests: Set<String>, sheet: Bool = false, enabled: Bool = true,
                    overlay: Bool = false, vault: Bool = false) {
            let held = DevHubView.holdsAutomaticTurn(hub: hub, side: flip.state.side, sheet: sheet, enabled: enabled,
                overlayVisible: overlay, vaultBusy: vault, headHasDraft: false)
            flip.follow(requests: requests, held: held, reduceMotion: true) { clears += 1 }
        }
        follow(["r"], sheet: true)
        follow(["r"], enabled: false)
        follow(["r"], overlay: true)
        follow(["r"], vault: true)
        follow([])
        #expect(flip.state.side == .dev && clears == 0)
        hub.draft = " "
        follow(["next"])
        #expect(flip.state.side == .dev && clears == 0)
        hub.choose("Y/one", headRequests: ["next"], flip: flip)
        #expect(hub.draft.isEmpty)
        follow(["next"])
        #expect(flip.state.side == .dev && clears == 0)
        follow(["new"])
        #expect(flip.state.side == .tower && clears == 1)
        follow([])
        #expect(flip.state.side == .dev && clears == 2)
        #expect(hub.work.drafts == ["X/one": " "])
        #expect(hub.work.pending.isEmpty && hub.work.history.isEmpty)
    }

    @Test func t20_5HubApprovalInFlightMustHoldAutomaticTurn() throws {
        let hub = DevHub()
        hub.apply(try page("waiting"))
        let flip = DevFlipModel()
        hub.choose("Y/one", headRequests: [], flip: flip)
        flip.sync(topicID: "hub", paired: true)
        flip.flip(reduceMotion: true) {}
        hub.work.answering = true
        let held = DevHubView.holdsAutomaticTurn(hub: hub, side: flip.state.side, sheet: false, enabled: true,
            overlayVisible: false, vaultBusy: false, headHasDraft: false)
        var clears = 0
        flip.follow(requests: ["new"], held: held, reduceMotion: true) { clears += 1 }
        #expect(flip.state.side == .dev && clears == 0,
                "V4 기존 실패: 개발실 답변 처리 중만으로는 현재 화면이 자동 전환을 보류하지 않는다.")
    }

    @Test func t20_5AnswerCompletionKeepsTheManualSelection() throws {
        let hub = DevHub()
        hub.apply(try page("waiting"))
        let flip = DevFlipModel()
        hub.choose("X/one", headRequests: [], flip: flip)
        flip.sync(topicID: "hub", paired: true)
        flip.flip(reduceMotion: true) {}
        let initial = flip.focusRequest

        hub.work.answering = true
        let requests: Set<String> = ["head-request"]
        let heldWhileAnswering = DevHubView.holdsAutomaticTurn(hub: hub, side: flip.state.side, sheet: false, enabled: true,
            overlayVisible: false, vaultBusy: false, headHasDraft: false)
        var clears = 0
        flip.follow(requests: requests, held: heldWhileAnswering, reduceMotion: true) { clears += 1 }
        try #require(heldWhileAnswering && flip.state.side == .dev && flip.focusRequest == initial && clears == 0,
                     "답변을 처리하는 동안 새 요청이 와도 수동 선택 전까지 화면과 초점을 유지해야 한다.")

        hub.choose("Y/one", headRequests: requests, flip: flip)
        hub.work.answering = false
        let held = DevHubView.holdsAutomaticTurn(hub: hub, side: flip.state.side, sheet: false, enabled: true,
            overlayVisible: false, vaultBusy: false, headHasDraft: false)
        try #require(!held)
        flip.follow(requests: requests, held: held, reduceMotion: true) { clears += 1 }

        #expect(hub.current?.id == "Y/one" && flip.state.side == .dev)
        #expect(flip.focusRequest == initial && clears == 0)
    }

    @Test func t20_5RapidChangesPreserveEachWorkspaceAndRecipient() async throws {
        let client = FakeStudioSessionClient()
        await client.setJobs([F.leadJob("A", session: "main-A", topicID: "lead-A"),
                              F.leadJob("B", session: "main-B", topicID: "lead-B")])
        let rooms = HeadDevRooms()
        let flip = DevFlipModel()
        var previous: HeadDevSession?
        for step in 0..<22 {
            let id = step.isMultiple(of: 2) ? "A" : "B"
            let recipient = id == "A" ? "paseo" : "lead"
            let topic = "head-" + id
            let link = DevLink(jobID: id, topicID: "lead-" + id, flight: "HJ042", title: "개발", lead: "dev")
            let interrupted = flip.state.turn
            previous?.detach()
            flip.sync(topicID: topic, paired: true)
            let session = try #require(rooms.session(topicID: topic, jobID: id) {
                guard step < 2 else { return nil }
                return HeadDevSession(client: client, server: { "demo" })
            })
            await session.attach(link)
            let model = session.workspace
            try #require(model.selectedID == id)
            if step < 2 {
                model.chooseRecipient(recipient)
                model.text = "초안 " + id
            }
            flip.flip(reduceMotion: false) {}
            flip.finish(turn: interrupted)
            #expect(flip.state.phase == .firstHalf && flip.state.topicID == topic)
            #expect(model.text == "초안 " + id && model.selectedRecipient == recipient)
            previous = session
        }
        flip.sync(topicID: nil, paired: false)
        #expect(!flip.state.blocksInput && !flip.state.canFlip)
        let calls = await client.calls
        #expect(calls.allSatisfy { $0.requestID == nil && $0.text == nil })
    }

    @Test func t20_5LeadTabAndIndependentDraftSurviveCancellation() async throws {
        let client = FakeStudioSessionClient()
        let job = F.amend(F.leadJob("A", capabilities: F.leadCapabilities + ["tab_create"], session: "main", topicID: "lead-A"),
                          archived: false, tabs: [F.tab("main", main: true), F.tab("S")])
        await client.setJobs([job])
        let session = HeadDevSession(client: client, server: { "demo" })
        let link = DevLink(jobID: "A", topicID: "lead-A", flight: "HJ042", title: "개발", lead: "dev")
        await session.attach(link)
        let model = session.workspace
        try #require(model.selectedID == "A")
        model.chooseRecipient("paseo")
        model.text = "팀장 탭 초안"
        await model.selectTab("S")
        try #require(model.selectedTab == "S")
        model.text = "S 초안"
        model.beginNewTab()
        try #require(model.composingNewTab)
        model.text = "취소할 글"
        model.cancelNewTab()
        #expect(model.text == "S 초안" && !model.composingNewTab)
        session.detach()
        let hub = DevHub()
        hub.apply(try page("running"))
        let flip = DevFlipModel()
        hub.choose("X/one", headRequests: [], flip: flip)
        hub.draft = "독립 초안"
        await session.attach(link)
        #expect(model.selectedTab == "S" && model.text == "S 초안")
        await model.selectTab(StudioWorkspaceModel.leadTabID)
        #expect(model.text == "팀장 탭 초안" && model.selectedRecipient == "paseo")
        #expect(hub.draft == "독립 초안")
        let calls = await client.calls
        #expect(calls.contains { $0.command == "status" && $0.jobID == "A" && $0.tab == "S" })
        #expect(calls.allSatisfy { $0.requestID == nil && $0.text == nil })
    }

    @Test(arguments: [false, true])
    func t20_5FifthRoomProtectsDraftsAndPhotoOnlyRoom(cleanB: Bool) async throws {
        let rooms = HeadDevRooms()
        let client = FakeStudioSessionClient()
        let ids = ["A", "B", "C", "D", "E"]
        await client.setJobs(ids.map { F.leadJob($0, session: "session-" + $0, topicID: "lead-" + $0) })
        let photo = StudioPhoto(id: "photo", name: "test.png", mime: "image/png", data: Data([1]), preview: nil)
        var original: [String: HeadDevSession] = [:]
        for id in ids {
            let session = HeadDevSession(client: client, server: { "demo" })
            let room = rooms.session(topicID: "head-" + id, jobID: id) { session }
            try #require(room === session)
            await session.attach(DevLink(jobID: id, topicID: "lead-" + id, flight: "HJ042", title: "개발", lead: "dev"))
            let model = session.workspace
            try #require(model.selectedID == id)
            if id == "A" {
                model.chooseRecipient("paseo")
                model.photoDrafts[id] = [photo]
                try #require(model.text.isEmpty && model.photos == [photo])
            } else if id != "B" || !cleanB {
                model.text = id == "C" ? " " : "초안 " + id
            }
            original[id] = session
            session.detach()
        }
        var keptIDs: [String] = []
        for id in ids {
            guard let kept = rooms.session(topicID: "head-" + id, jobID: id, make: { nil }) else { continue }
            keptIDs.append(id)
            #expect(kept === original[id], "보호 대상 연결 교체 \(id)")
            if id == "A" {
                #expect(kept.workspace.photos == [photo] && kept.workspace.selectedRecipient == "paseo")
            } else if id == "B" && cleanB {
                #expect(kept.workspace.text.isEmpty)
            } else {
                #expect(kept.workspace.text == (id == "C" ? " " : "초안 " + id))
            }
        }
        let expectedIDs = ids.filter { !cleanB || $0 != "B" }
        #expect(keptIDs == expectedIDs, "T20-5 기존 실패: 기준판은 다섯 번째 연결에서 사진 초안이 있는 첫 연결도 밀어낸다.")
        let calls = await client.calls
        #expect(calls.allSatisfy { $0.requestID == nil && $0.text == nil })
    }

    @Test func t20_5NextRoomAccessRestoresTheLimitAfterPhotoRemoval() async throws {
        let rooms = HeadDevRooms()
        let client = FakeStudioSessionClient()
        let ids = ["A", "B", "C", "D", "E"]
        await client.setJobs(ids.map { F.leadJob($0, session: "session-" + $0, topicID: "lead-" + $0) })
        let photo = StudioPhoto(id: "photo", name: "test.png", mime: "image/png", data: Data([1]), preview: nil)
        let photoLink = DevLink(jobID: "B", topicID: "lead-B", flight: "HJ042", title: "개발", lead: "dev")
        for id in ids {
            let room = try #require(rooms.session(topicID: "head-" + id, jobID: id) {
                HeadDevSession(client: client, server: { "demo" })
            })
            let link = DevLink(jobID: id, topicID: "lead-" + id, flight: "HJ042", title: "개발", lead: "dev")
            await room.attach(link)
            try #require(room.workspace.selectedID == id)
            if id == "B" {
                room.workspace.photoDrafts[id] = [photo]
            } else {
                room.workspace.text = "초안 " + id
            }
            room.detach()
        }

        let photoRoom = try #require(rooms.session(topicID: "head-B", jobID: "B", make: { nil }))
        await photoRoom.attach(photoLink)
        try #require(photoRoom.workspace.text.isEmpty && photoRoom.workspace.photos == [photo])
        photoRoom.workspace.removePhoto(photo.id)
        try #require(photoRoom.workspace.photos.isEmpty)
        photoRoom.detach()

        let next = try #require(rooms.session(topicID: "head-E", jobID: "E", make: { nil }))
        #expect(next.workspace.text == "초안 E")
        #expect(rooms.session(topicID: "head-B", jobID: "B", make: { nil }) == nil)
        for id in ["A", "C", "D"] {
            let cached = rooms.session(topicID: "head-" + id, jobID: id, make: { nil })
            #expect(cached?.workspace.text == "초안 " + id)
        }
    }

    @Test func t20_5EvictionPrefersAnInactiveConnectionToAnOlderVisibleOne() async throws {
        let rooms = HeadDevRooms()
        let client = FakeStudioSessionClient()
        await client.setJobs([F.leadJob("A", session: "session-A", topicID: "lead-A"),
                              F.leadJob("B", session: "session-B", topicID: "lead-B")])
        let active = try #require(rooms.session(topicID: "head-A", jobID: "A") {
            HeadDevSession(client: client, server: { "demo" })
        })
        await active.attach(DevLink(jobID: "A", topicID: "lead-A", flight: "HJ042", title: "개발", lead: "dev"))
        let inactive = try #require(rooms.session(topicID: "head-B", jobID: "B") {
            HeadDevSession(client: client, server: { "demo" })
        })
        await inactive.attach(DevLink(jobID: "B", topicID: "lead-B", flight: "HJ042", title: "개발", lead: "dev"))
        inactive.detach()
        try #require(active.workspace.visible && !inactive.workspace.visible)

        for id in ["C", "D", "E"] {
            _ = rooms.session(topicID: "head-" + id, jobID: id) {
                HeadDevSession(client: client, server: { "demo" })
            }
        }

        #expect(rooms.session(topicID: "head-A", jobID: "A", make: { nil }) === active)
        #expect(active.workspace.visible)
        #expect(rooms.session(topicID: "head-B", jobID: "B", make: { nil }) == nil)
    }
}
