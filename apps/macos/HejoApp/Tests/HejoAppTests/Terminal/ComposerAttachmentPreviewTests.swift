import Foundation
import Testing

@testable import HejoApp

@MainActor
@Suite struct ComposerAttachmentPreviewTests {
    private let file = PendingFile(name: "a.png", mime: "image/png", data: Data([1]))

    private func harness() async -> TerminalHarness {
        let reply = Fixture.sendResult(
            message: Fixture.message("msg_u9", seq: 9, user: true, text: "그림"),
            deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "running")])
        return await TerminalHarness.make { server in
            server.plugin("POST", "/topics/topic_a/attachments", .created(
                #"{"id":"att_a","name":"a.png","mime":"image/png","size":1,"kind":"image"}"#))
            server.plugin("POST", "/topics/topic_a/messages", .created(reply))
        }
    }

    @Test func previewUpdatesOnlyOriginalTopicAfterSwitch() async {
        let h = await harness()
        defer { h.cleanup() }
        let model = h.model
        let gate = MockGate()
        let preview = Data([2])
        model.makeAttachmentPreview = { input in
            #expect(input.name == "a.png")
            await gate.wait()
            return preview
        }
        model.setDraftText("그림")
        await model.attach([file, PendingFile(name: "empty.png", mime: "image/png", data: Data())])
        #expect(model.canSendDraft)
        #expect(model.draft.attachments.first?.previewPNG == nil)
        model.selectTopic("topic_b")
        gate.open()
        #expect(await waitUntil { model.drafts["topic_a"]?.attachments.first?.previewPNG == preview })
        #expect(model.drafts["topic_a"]?.uploadedAttachmentIDs == ["att_a"])
        #expect(model.selectedTopicID == "topic_b" && model.draft.attachments.isEmpty)
    }

    @Test(arguments: [false, true])
    func latePreviewCannotReplaceSameNamedChipAfterRemovalOrSend(send: Bool) async throws {
        let h = await harness()
        defer { h.cleanup() }
        let model = h.model
        let gate = MockGate()
        defer { gate.open() }
        var returned = false
        model.makeAttachmentPreview = { _ in
            await gate.wait()
            returned = true
            return Data([2])
        }
        model.setDraftText("그림")
        await model.attach([file])
        if send {
            #expect(await model.sendDraft())
        } else {
            let id = try #require(model.draft.attachments.first?.id)
            model.removeAttachment(chipID: id)
        }
        #expect(model.draft.attachments.isEmpty)
        model.makeAttachmentPreview = { _ in Data([3]) }
        await model.attach([file])
        #expect(await waitUntil { model.draft.attachments.first?.previewPNG == Data([3]) })
        let replacement = model.draft.attachments
        gate.open()
        #expect(await waitUntil { returned })
        #expect(model.draft.attachments == replacement)
    }
}
