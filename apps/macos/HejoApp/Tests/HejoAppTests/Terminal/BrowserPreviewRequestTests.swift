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
        if !preview.collapsed { preview.toggleCollapse() }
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
}
