import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct BrowserPreviewRequestTests {
    private let topic = ControlRoomScene.topicID
    private var path: String { "/topics/\(topic)/messages" }

    private func room() async -> TerminalHarness {
        let h = await TerminalHarness.make { server in
            ControlRoomScene.install(server)
            let reply = Fixture.message("answer", topic: topic, seq: 1, profile: "default", text: "답변")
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
}
