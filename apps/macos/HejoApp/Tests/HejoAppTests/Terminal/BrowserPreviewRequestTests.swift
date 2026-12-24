import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct BrowserPreviewRequestTests {
    private let topic = ControlRoomScene.topicID
    private var path: String { "/topics/\(topic)/messages" }

    private func room(running: Bool = false) async -> TerminalHarness {
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            let reply = Fixture.message("answer", topic: topic, seq: 1, profile: "default", text: "답변",
                                        state: running ? "streaming" : "completed")
            server.plugin("GET", path, .ok(Fixture.page([reply])))
            server.plugin("POST", path, .created(Fixture.sendResult(
                message: Fixture.message("question", topic: topic, seq: 2, user: true, text: "요청"),
                deliveries: [Fixture.delivery("delivery", message: "question", profile: "default", state: "running")])))
        }
        #expect(await h.model.enterHead())
        #expect(await waitUntil { h.model.messages.items.first?.id == "answer" })
        return h
    }

    private func remember(_ model: TerminalModel) async throws -> BrowserPreview {
        var row = try #require(model.messages.items.first)
        row.state = .streaming
        let history = model.browserHistory
        history.sync(topicID: topic, messages: [row], headProfile: "default")
        let preview = try #require(history.preview(for: row))
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        await preview.refreshFrame { BrowserPreviewFrame(jpeg: jpeg, frameID: "frm_r.1", width: 4, height: 2) }
        row.state = .completed
        history.sync(topicID: topic, messages: [row], headProfile: "default")
        // 더 새 답이 화면을 내야 앞선 화면이 보관된다.
        let next = Message(id: "next", topicID: topic, seq: row.seq + 1, authorKind: .agent, authorProfile: "default",
                           deliveryID: "delivery-next", text: "", state: .streaming, createdAt: row.createdAt)
        history.sync(topicID: topic, messages: [row, next], headProfile: "default")
        await history.preview(for: next)?.refreshFrame {
            BrowserPreviewFrame(jpeg: jpeg, frameID: "frm_r.2", width: 4, height: 2)
        }
        history.sync(topicID: topic, messages: [row, next], headProfile: "default")
        history.sync(topicID: topic, messages: [row], headProfile: "default")
        #expect(preview.finished && preview.collapsed)
        return preview
    }

    @Test func compactRatingRow() async throws {
        let h = await room()
        defer { h.cleanup() }
        var message = try #require(h.model.messages.items.first)
        message.rating = .good
        for dark in [true, false] {
            for width: CGFloat in [260, 600] {
                let row = MessageRow(message: message, members: h.model.crew, gate: "TWR", model: h.model)
                    .padding(10)
                    .background(TerminalPalette.make(isDark: dark).cardBackground)
                let host = ViewProbe.host(row, width: width, dark: dark)
                #expect(host.fittingSize.width == width)
                #expect(host.fittingSize.height > 44)
            }
        }
    }

    @Test func localReplay() async throws {
        let h = await room()
        defer { h.cleanup() }
        let preview = try await remember(h.model)
        for text in ["브라우저 화면 띄워", "아까 보던 화면 보여줘", "브라우저 화면을 다시 보여 주세요!"] {
            #expect(preview.collapsed)
            h.model.setDraftText(text)
            #expect(await h.model.sendDraft())
            #expect(h.model.browserScrollTarget == "answer")
            #expect(preview.frame != nil && !preview.collapsed)
            #expect(h.model.draft.text.isEmpty)
            preview.toggleCollapse()
        }
        #expect(h.server.sent("POST", path).isEmpty)
    }

    @Test func missingReplay() async throws {
        let h = await room()
        defer { h.cleanup() }
        for expired in [false, true] {
            if expired {
                _ = try await remember(h.model)
                h.model.browserHistory.remove(topicID: topic)
            }
            h.model.setDraftText("이전 화면 보여줘")
            #expect(await h.model.sendDraft())
            #expect(h.model.notice == "이 대화에서 다시 볼 브라우저 화면이 없어요.")
        }
        #expect(h.server.sent("POST", path).isEmpty)
    }

    @Test func forwardRealWork() async throws {
        let h = await room()
        defer { h.cleanup() }
        let server = h.server
        server.plugin("POST", "/topics/\(topic)/attachments", .created(
            #"{"id":"att_a","name":"a.txt","mime":"text/plain","size":1,"kind":"file"}"#))
        for saved in [false, true] {
            if saved { _ = try await remember(h.model) }
            for text in ["브라우저 열어줘", "브라우저를 열어 줘!", "브라우저로 영화 찾아 줘",
                         "화면 띄워서 검색해 줘", "브라우저 화면 띄우지 마", "‘브라우저 화면 띄워’",
                         "@default 브라우저 화면 띄워", "브라우저 화면 띄워"] {
                let count = server.sent("POST", path).count
                if text == "브라우저 화면 띄워" {
                    await h.model.attach([PendingFile(name: "a.txt", mime: "text/plain", data: Data([65]))])
                }
                h.model.setDraftText(text)
                try #require(await h.model.sendDraft())
                let requests = server.sent("POST", path)
                #expect(requests.count == count + 1)
                #expect(requests.last?.json["text"] == .string(text))
                if text.hasPrefix("@") { #expect(requests.last?.json["to"] == .array([.string("default")])) }
                if text == "브라우저 화면 띄워" { #expect(requests.last?.json["attachments"] == .array([.string("att_a")])) }
            }
        }
    }

    private var screenshot: PendingFile { PendingFile(name: "브라우저 화면.png", mime: "image/png", data: Data([1, 2, 3])) }

    /// 금융·아티팩트 화면에서는 같은 채팅이 둘 그려진다. 그래도 큰 화면은 하나만 뜬다.
    @Test(.oneWindow, arguments: [false, true]) func chatsOpenOneWindow(wholeScreen: Bool) async throws {
        let h = await room()
        defer { h.cleanup() }
        let model = h.model
        let preview = try await remember(model)
        let chat = wholeScreen
            ? RowInteraction.show(TerminalRootView(model: model), size: CGSize(width: 1280, height: 800))
            : RowInteraction.show(
                HStack { ChatView(model: model); ChatView(model: model) }
                    .background { BrowserPreviewWindowSlot(model: model) }
                    .memoryPhotos()
                    .environment(\.palette, TerminalPalette.make(isDark: true)),
                size: CGSize(width: 900, height: 600))
        defer { RowInteraction.close(chat) }
        func windows() -> Int { NSApp.windows.filter { $0.title == "브라우저 직접 조작" && $0.isVisible }.count }
        preview.toggleCollapse()
        model.browserHistory.enlarge(preview)
        #expect(await waitUntil { windows() > 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(windows() == 1 && preview.enlarged)
        preview.enlarged = false
        #expect(await waitUntil { windows() == 0 })
    }

    /// 큰 화면에서 붙인 사진은 쓰던 글과 첨부를 그대로 두고 더해지기만 한다. 보내지 않는다.
    @Test func attachKeepsDraft() async throws {
        let h = await room()
        defer { h.cleanup() }
        let model = h.model
        h.server.plugin("POST", "/topics/\(topic)/attachments", .created(
            #"{"id":"att_a","name":"a.txt","mime":"text/plain","size":1,"kind":"file"}"#))
        await model.attach([PendingFile(name: "a.txt", mime: "text/plain", data: Data([65]))])
        model.setDraftText("쓰던 글")
        h.server.plugin("POST", "/topics/\(topic)/attachments", .created(
            #"{"id":"att_b","name":"브라우저 화면.png","mime":"image/png","size":3,"kind":"image"}"#))
        let focus = model.composerFocusRevision
        #expect(await model.attachBrowserPhoto(screenshot, topicID: topic) == nil)
        #expect(model.draft.text == "쓰던 글")
        #expect(model.draft.uploadedAttachmentIDs == ["att_a", "att_b"])
        #expect(model.composerFocusRevision == focus + 1)
        #expect(h.server.sent("POST", path).isEmpty)
    }

    /// 붙이지 못하면 이유를 돌려주고, 실패한 칩과 커서 이동을 남기지 않는다.
    @Test func attachFailureGivesReason() async throws {
        let h = await room()
        defer { h.cleanup() }
        let model = h.model
        model.setDraftText("쓰던 글")
        h.server.plugin("POST", "/topics/\(topic)/attachments", .error(413, code: "attachment_too_large"))
        let focus = model.composerFocusRevision
        for target in [topic, "topic_other"] {
            #expect(await model.attachBrowserPhoto(screenshot, topicID: target)?.isEmpty == false)
        }
        #expect(model.draft.text == "쓰던 글" && model.draft.attachments.isEmpty)
        #expect(model.composerFocusRevision == focus)
    }

    /// 권한을 넘기며 남긴 말은 입력칸 초안과 따로 헤드에게 간다. 헤드가 일하는 중이면 끼워 넣는다.
    @Test(arguments: [false, true]) func noteGoesToHead(running: Bool) async throws {
        let h = await room(running: running)
        defer { h.cleanup() }
        let model = h.model
        #expect(model.isRunning == running)
        model.setDraftText("쓰던 글")
        #expect(await model.sendBrowserNote("로그인했어", topicID: topic) == nil)
        let sent = try #require(h.server.sent("POST", path).last)
        #expect(sent.json["text"] == .string("로그인했어"))
        #expect(sent.json["to"] == .array([.string("default")]))
        #expect(sent.json["mode"] == (running ? .string("steer") : nil))
        #expect(model.draft.text == "쓰던 글")
    }

    /// 보내지 못한 말을 다시 보내면 같은 번호를 쓰고, 보낸 뒤에는 같은 말도 새 번호로 간다.
    @Test func noteRetryReusesNumber() async throws {
        let h = await room()
        defer { h.cleanup() }
        h.server.plugin("POST", path, .error(503, code: "hermes_unavailable"))
        #expect(await h.model.sendBrowserNote("로그인했어", topicID: topic)?.isEmpty == false)
        h.server.plugin("POST", path, .created(Fixture.sendResult(
            message: Fixture.message("note", topic: topic, seq: 3, user: true, text: "로그인했어"), deliveries: [])))
        #expect(await h.model.sendBrowserNote("로그인했어", topicID: topic) == nil)
        #expect(await h.model.sendBrowserNote("로그인했어", topicID: topic) == nil)
        let ids = h.server.sent("POST", path).map { $0.json["client_message_id"] }
        #expect(ids.count == 3 && ids[0] == ids[1] && ids[1] != ids[2])
    }

    /// 보내지 못한 사이 헤드가 답을 시작해 끼워 넣기로 바뀌어도 같은 번호를 쓴다(서버에 같은 말이 두 번 남지 않는다).
    @Test func noteRetryReusesNumberWhenHeadStarts() async throws {
        let h = await room()
        defer { h.cleanup() }
        let model = h.model
        h.server.plugin("POST", path, .error(503, code: "hermes_unavailable"))
        #expect(await model.sendBrowserNote("로그인했어", topicID: topic)?.isEmpty == false)
        let reply = Fixture.message("reply", topic: topic, seq: 3, profile: "default", text: "", state: "streaming")
        h.server.emit("message.created", id: "e-reply", data: #"{"topic_id":"\#(topic)","message":\#(reply),"deliveries":[]}"#)
        try #require(await waitUntil { model.runningProfiles == ["default"] })
        h.server.plugin("POST", path, .created(Fixture.sendResult(
            message: Fixture.message("note", topic: topic, seq: 4, user: true, text: "로그인했어"), deliveries: [])))
        #expect(await model.sendBrowserNote("로그인했어", topicID: topic) == nil)
        let sent = h.server.sent("POST", path)
        try #require(sent.count == 2)
        #expect(sent[0].json["mode"] == nil && sent[1].json["mode"] == .string("steer"))
        #expect(sent[0].json["client_message_id"] != nil)
        #expect(sent[0].json["client_message_id"] == sent[1].json["client_message_id"])
    }

    enum NoteEnd: CaseIterable { case closed, reconnected }

    /// 답을 받지 못한 한마디를 창을 닫아 버린 뒤 쓴 말은 문구가 같아도 새 번호로 간다(옛 번호면 서버가 처음 응답만 돌려주고 헤드는 받지 못한다).
    /// 글이 남아 있는 동안 다시 보내면 같은 번호다.
    @Test(arguments: NoteEnd.allCases) func noteAfterLostOneUsesNewNumber(_ end: NoteEnd) async throws {
        let h = await room()
        defer { h.cleanup() }
        let model = h.model
        let preview = BrowserPreview()
        func open() -> BrowserPreviewDraft { BrowserPreviewDraft(preview: preview, onNoteGone: { model.forgetBrowserNote() }) }
        func handOff(_ draft: BrowserPreviewDraft) async {
            await draft.handOff(release: { true }, send: { await model.sendBrowserNote($0, topicID: topic) })
        }
        var draft = open()
        h.server.plugin("POST", path, .failure(.timedOut))
        draft.note = "로그인했어"
        for _ in 0..<2 {
            await handOff(draft)
            #expect(draft.note == "로그인했어" && draft.failure != nil)
        }

        switch end {
        case .closed:
            draft.close()
            draft = open()
        case .reconnected:
            await model.connectAndLoad()
            await h.waitReady()
            #expect(await model.enterHead())
            try #require(await waitUntil { model.selectedTopic?.id == topic && model.messages.items.first?.id == "answer" })
        }
        h.server.plugin("POST", path, .created(Fixture.sendResult(
            message: Fixture.message("note", topic: topic, seq: 3, user: true, text: "로그인했어"), deliveries: [])))
        draft.note = "로그인했어"
        await handOff(draft)
        #expect(draft.note.isEmpty && draft.failure == nil)
        let ids = h.server.sent("POST", path).map { $0.json["client_message_id"] }
        try #require(ids.count == 3)
        #expect(ids[0] != nil && ids[0] == ids[1] && ids[1] != ids[2])
    }
}
