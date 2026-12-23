import AppKit
import HejoCore
import Testing

@testable import HejoApp

@Suite(.serialized, .oneWindow) @MainActor struct VisionAttachmentTests {
    private let upload = "/topics/topic_a/attachments"
    private let messages = "/topics/topic_a/messages"

    // 1×1 RGB PNG. 같은 이름으로 붙여넣어도 색상 바이트로 순서와 중복을 구별한다.
    private let red = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC")!
    private let blue = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC")!

    private func uploaded(_ index: Int, size: Int) -> MockReply {
        .created(#"{"id":"att_\#(index)","name":"image.png","mime":"image/png","size":\#(size),"kind":"image"}"#)
    }

    @Test(arguments: [1, 2], [true, false])
    func imagesReachBothTopicRequests(count: Int, paste: Bool) async throws {
        let images = Array([red, blue].prefix(count))
        if count == 2 { try #require(images[0] != images[1]) }
        let question = "사진에 어떤 색이 보여?"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rig = ComposerEditRig()
        defer { rig.tearDown() }
        var files: [URL] = []
        if paste {
            rig.focusComposer()
            for image in images {
                rig.board.clearContents()
                rig.board.setData(image, forType: .png)
                rig.key("v", code: KeyCode.v, .command)
            }
            #expect(rig.recorder.pastedURLs.isEmpty)
            #expect(rig.composer.string.isEmpty)
        } else {
            let urls = try images.enumerated().map { index, image in
                let url = folder.appendingPathComponent("image-\(index).png")
                try image.write(to: url)
                return url
            }
            rig.board.writeObjects(urls as [NSURL])
            guard case .files(let dropped) = ChatDropContent.read(rig.board) else {
                Issue.record("PNG 드롭을 파일로 인식하지 못했다")
                return
            }
            files = ChatDropFiles.split(dropped).files
        }
        let expected: [JSONValue] = images.enumerated().map { index, image in
            .object(["name": .string(paste ? "붙여넣은 이미지.png" : "image-\(index).png"),
                     "mime": .string("image/png"), "data_base64": .string(image.base64EncodedString())])
        }
        let replies = SequenceResponder(images.enumerated().map { uploaded($0.offset, size: $0.element.count) })
        let h = await TerminalHarness.make { server in
            server.plugin("POST", upload) { replies.next($0) }
            server.plugin("POST", messages, .created(Fixture.sendResult(
                message: Fixture.message("msg_u9", seq: 9, user: true, text: question),
                deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "running")])))
            server.plugin("POST", StartFixture.path, .created(StartFixture.result(text: question)))
            StartFixture.install(server, text: question)
        }
        defer { h.cleanup() }
        let model = h.model
        model.setDraftText(question)
        if paste {
            for image in rig.recorder.pastedImages { await model.attach([image]) }
        } else {
            await model.attach(urls: files)
        }
        #expect(await model.sendDraft())
        await model.perform(.showOverlay(.newTopic))
        await model.perform(.setTopicStartText(question))
        if paste {
            for image in rig.recorder.pastedImages { await model.perform(.attachToTopicStart([image])) }
        } else {
            await model.perform(.attachURLsToTopicStart(files))
        }
        #expect(await model.perform(.sendTopicStart) == nil)
        #expect(h.server.sent("POST", upload).map { JSONValue.object($0.json) } == expected)
        let sent = h.server.sent("POST", messages)
        #expect(sent.map { $0.json["text"] } == [.string(question)])
        #expect(sent.first?.json["attachments"] == .array(images.indices.map { .string("att_\($0)") }))
        let started = h.server.sent("POST", StartFixture.path)
        #expect(started.map { $0.json["text"] } == [.string(question)])
        #expect(started.first?.json["attachments"] == .array(expected))
    }

    @Test func eleventhImageIsRejectedBeforeUpload() async {
        let data = red
        let replies = SequenceResponder((1...10).map { uploaded($0, size: data.count) })
        let h = await TerminalHarness.make { server in
            server.plugin("POST", upload) { replies.next($0) }
        }
        defer { h.cleanup() }
        await h.model.attach((1...11).map { PendingFile(name: "\($0).png", mime: "image/png", data: data) })
        #expect(h.server.sent("POST", upload).count == 10)
        #expect(h.model.draft.uploadedAttachmentIDs == (1...10).map { "att_\($0)" })
        #expect(h.model.notice == AttachmentRejection.tooManyImages.text)
    }
}
