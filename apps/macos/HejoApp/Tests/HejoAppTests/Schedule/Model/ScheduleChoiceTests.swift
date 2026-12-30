// 카드 전용 예약은 맡긴 직원이 있는 일반 대화에서만 받는다.
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@MainActor
struct ScheduleChoiceTests {
    private static let id = ScheduleID.job(profile: "mira", jobID: "brief")

    private func rig() async -> ScheduleRig {
        let rig = ScheduleRig([ScheduleFixture.job("brief", profile: "mira")])
        rig.links.edit { $0.choiceSupported = true }
        rig.topics.append(.init(id: "t-alt", projectID: "p-study", flightCode: "HJ030", title: "회의", projectName: "공부", members: ["mira"]))
        return await rig.open()
    }

    private func edit(_ rig: ScheduleRig) async throws -> ScheduleDraft {
        await rig.send(.edit(Self.id, .results))
        return try #require(rig.state.editor?.initial)
    }

    @Test func turnOnMoveAndTurnOffOnlyChangeTheLink() async throws {
        let rig = await rig()
        var draft = try await edit(rig)
        #expect(rig.state.editor?.choiceSupported == true)
        #expect(!draft.choiceOnly)
        draft.destination = .topic("t-study")
        draft.choiceOnly = true
        await rig.send(.save(draft, paused: false))
        draft = try await edit(rig)
        #expect(draft.choiceOnly && draft.destination == .topic("t-study"))
        draft.destination = .topic("t-alt")
        await rig.send(.save(draft, paused: false))
        draft = try await edit(rig)
        #expect(draft.choiceOnly && draft.destination == .topic("t-alt"))
        draft.choiceOnly = false
        await rig.send(.save(draft, paused: false))
        #expect(rig.links.sent == [
            .init(name: draft.name, topicID: .some("t-study"), choiceOnly: true),
            .init(name: draft.name, topicID: .some("t-alt")),
            .init(name: draft.name, choiceOnly: false),
        ])
        #expect(rig.links.link("brief")?.choiceOnly == false)
        #expect(rig.cron.updates.isEmpty && rig.cron.creations.isEmpty)
        #expect(rig.cron.gate.count("resume") + rig.cron.gate.count("pause") == 0)
    }

    @Test func oldServerKeepsOldRequest() async throws {
        let rig = await ScheduleRig([ScheduleFixture.job("brief", profile: "mira")]).open()
        var draft = try await edit(rig)
        #expect(rig.state.editor?.choiceSupported == false)
        draft.destination = .topic("t-study")
        draft.choiceOnly = true
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error != nil)
        #expect(rig.links.sent.isEmpty)
        draft.choiceOnly = false
        await rig.send(.save(draft, paused: false))
        #expect(rig.links.sent == [.init(name: draft.name, topicID: .some("t-study"))])
    }

    @Test func rejectInvalidRecipientsBeforeAnyWrites() async {
        let rig = await rig()
        let draft = await rig.draft {
            $0.profile = "mira"
            $0.destination = .topic("t-study")
            $0.choiceOnly = true
        }
        let edits: [(inout ScheduleDraft) -> Void] = [
            { $0.destination = .none }, { $0.destination = .topic("missing") },
            { $0.profile = "nova" }, { $0.destination = .newTopic(projectID: "p-work") },
            { $0.deliver = ["inbox"] }, { $0.failure = .to("telegram") },
            { $0.script = "test.py"; $0.scriptOnly = true },
        ]
        for change in edits {
            var invalid = draft
            change(&invalid)
            await rig.send(.save(invalid, paused: true))
            #expect(rig.state.editor?.error != nil)
        }
        #expect(rig.links.sent.isEmpty && rig.cron.creations.isEmpty && rig.createdTopics.isEmpty)
        var valid = draft
        valid.destination = .newTopic(projectID: "p-study")
        await rig.send(.save(valid, paused: true))
        #expect(rig.links.sent == [.init(name: valid.name, topicID: .some("t-new1"), choiceOnly: true)])
        #expect(rig.cron.all("mira").last?.enabled == false)
    }

    @Test func disconnectingLeavesCardModeEnabled() async throws {
        let rig = await cardRig()
        var draft = try await edit(rig)
        draft.destination = .none
        await rig.send(.save(draft, paused: false))
        #expect(rig.links.sent == [.init(name: draft.name, topicID: .some(nil))])
        #expect(rig.links.link("brief")?.choiceOnly == true)
    }

    @Test func copiedRunKeepsCardMode() async throws {
        let rig = await rig()
        var draft = try await edit(rig)
        draft.choiceOnly = true
        draft.destination = .topic("t-study")
        await rig.send(.save(draft, paused: false))
        await rig.send(.openPane(.runWith))
        await rig.send(.runWith(Self.id, "짧게"))
        #expect(rig.links.link("made1")?.topicID == "t-study")
        #expect(rig.links.link("made1")?.choiceOnly == true)
    }

    @Test func lostReplyAndChangedMindKeepServerAndEditorInSync() async throws {
        let rig = await rig()
        var draft = try await edit(rig)
        draft.choiceOnly = true
        draft.destination = .topic("t-study")
        rig.links.gate.fail("setLink", HejoError.connectionFailed(.timeout), applied: true)
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error != nil)
        #expect(rig.links.link("brief")?.choiceOnly == true)
        draft.choiceOnly = false
        draft.destination = .none
        await rig.send(.save(draft, paused: false))
        #expect(rig.links.link("brief")?.choiceOnly == false)
        #expect(rig.links.link("brief")?.topicID == nil)
    }

    private func cardRig() async -> ScheduleRig {
        let link = ScheduleLink(profile: "mira", jobID: "brief", name: "아침 브리핑", destination: .topic, topicID: "t-study", choiceOnly: true)
        let rig = ScheduleRig([ScheduleFixture.job("brief", profile: "mira")], links: [link])
        rig.links.edit { $0.choiceSupported = true }
        return await rig.open()
    }

    @Test func cardLinkCannotMoveToHead() async throws {
        let rig = await cardRig()
        await rig.send(.edit(Self.id, .results))
        var draft = try #require(rig.state.editor?.initial)
        draft.destination = .topic("t-head")
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error != nil)
        #expect(rig.links.sent.isEmpty)
        #expect(rig.cron.updates.isEmpty)
    }

    @Test func cannotAddAnotherRecipientWhileInCardMode() async throws {
        let rig = await cardRig()
        await rig.send(.edit(Self.id, .results))
        var draft = try #require(rig.state.editor?.initial)
        draft.deliver = ["inbox"]
        await rig.send(.save(draft, paused: false))
        #expect(rig.state.editor?.error != nil)
        #expect(rig.cron.updates.isEmpty && rig.links.sent.isEmpty)
    }
}
