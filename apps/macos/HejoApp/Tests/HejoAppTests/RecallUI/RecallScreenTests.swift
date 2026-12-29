import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor
struct RecallScreenTests {
    private let source = RecallSource(id: "sample", kind: "paseo", device: "test", state: "ready",
                                      count: 1, model: false, backup: false)
    private let item = RecallItem(id: "a", source: "sample", conversation: "group", branch: "main",
                                  role: "user", at: "", text: "합성 대화")

    /// 설정 화면에 실제로 그려진 글 가운데 HEJO 자료 백업의 두 줄.
    private func backupLines(_ field: String, trouble: String) async throws -> [String] {
        let body = #"{"revision":0,"storage":"unavailable","sources":[],"items":[],"backups":[]"# + field + "}"
        let state = try JSONDecoder().decode(RecallResponse.self, from: Data(body.utf8))
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let host = NSHostingView(rootView: RecallView { _ in state })
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 400),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = UUID().uuidString
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        var labels: [String] = []
        // 저장소 안내는 응답을 받은 뒤에만 나온다. 나란히 도는 시험의 터미널이 연결을 끊으면 이 화면도 비워지므로 사용자처럼 다시 읽는다.
        try #require(await waitUntil {
            host.layoutSubtreeIfNeeded()
            let nodes = StudioViewLabels.nodes(window)
            labels = nodes.map(\.label)
            if labels.contains("전용 SSD를 확인할 수 없어 대화 기억을 중단했어요.") { return true }
            if let reload = nodes.first(where: { $0.label == "연결 상태 다시 읽기" }) {
                inNestedRunLoop { _ = AXUIElementPerformAction(reload.element, kAXPressAction as CFString) }
            }
            return false
        })
        return labels.filter { $0.hasPrefix("HEJO 자료") || $0 == trouble }
    }

    @Test(.oneWindow) func dataBackupIsShownAsTheServerSentIt() async throws {
        let trouble = "전용 SSD를 쓸 수 없어요. 연결과 준비 상태를 확인해 주세요"
        #expect(try await backupLines(
            #","data_backup":{"day":"2026-12-26","cloud":null,"trouble":"\#(trouble)"}"#, trouble: trouble)
            == ["HEJO 자료 · 마지막 SSD 백업 2026-12-26 · iCloud 없음", trouble])
        #expect(try await backupLines(
            #","data_backup":{"day":"2026-12-27","cloud":"2026-12-25","trouble":null}"#, trouble: trouble)
            == ["HEJO 자료 · 마지막 SSD 백업 2026-12-27 · iCloud 2026-12-25"])
        #expect(try await backupLines("", trouble: trouble).isEmpty)
    }

    @Test func searchUsesServerCharacterLimit() {
        let model = RecallScreenModel()
        model.query = "  대화\n"
        #expect(model.searchRequest == RecallRequest(op: "search", query: "대화", limit: 100))
        model.filter = source.id
        let boundary = String(repeating: "🇰🇷", count: 256)
        model.query = boundary
        #expect(model.searchRequest == RecallRequest(op: "search", source: source.id, query: boundary, limit: 100))
        for invalid in [boundary + "가", "a\0b", " \n", ""] {
            model.query = invalid
            #expect(model.searchRequest == nil)
        }
    }

    @Test func separatePermissions() {
        var entry = RecallRegistration(source: source.id, device: source.device, kind: source.kind)
        #expect(entry.request(revision: 3) == nil)
        entry.store = true
        #expect(entry.request(revision: 3) == nil)
        entry.index = true
        #expect(entry.request(revision: 3) == RecallRequest(op: "configure", revision: 3,
            source: "sample", kind: "paseo", device: "test", consent: true, model: false, backup: false))
        entry.source = "bad/path"
        #expect(entry.request(revision: 3) == nil)
    }

    @Test func expirationDisconnectAndRetry() async {
        let model = RecallScreenModel()
        let sample = RecallResponse(revision: 3, storage: "ready", sources: [source], items: [item])
        let read = RecallRequest(op: "read", id: item.id)
        model.send(read) { _ in sample }
        await model.operation?.value
        #expect(model.detail == item)
        model.send(read) { _ in throw HejoError.unauthorized(ServerMessage(message: "private")) }
        await model.operation?.value
        #expect(model.detail == nil && model.snapshot == nil)
        #expect(model.message?.contains("로그인") == true)
        model.send(read) { _ in sample }
        await model.operation?.value
        #expect(model.detail == item)
        model.query = "대화"
        model.send(RecallRequest(op: "disconnect", revision: 3, source: source.id, confirm: true)) { _ in
            RecallResponse(revision: 4, storage: "ready")
        }
        #expect(model.detail == nil && model.query.isEmpty)
        await model.operation?.value
        #expect(model.snapshot?.sources == [])
    }

    @Test func serverChangeDropsLateResult() async {
        let model = RecallScreenModel()
        model.send(RecallRequest(op: "read", id: item.id)) { _ in
            model.clear()
            return RecallResponse(revision: 3, storage: "ready", sources: [source], items: [item])
        }
        await model.operation?.value
        #expect(model.snapshot == nil && model.detail == nil && !model.busy)
    }

    @Test func importNoticeIsTransientAndDoesNotRevealPrivateData() async throws {
        let model = RecallScreenModel()
        let app = RecallSource(id: "sample", kind: "claude_app", device: "test", state: "ready",
                               count: 19, model: false, backup: false)
        let state = RecallResponse(revision: 3, storage: "ready", sources: [app])
        let summary = RecallImportSummary(conversations: 1, messages: 7, skippedConversations: 0,
                                          blankBlocks: 2, unsupportedBlocks: 3)
        let result = RecallResponse(revision: 3, storage: "ready", sources: [app], items: [item],
                                    importSummary: summary)
        let url = URL(fileURLWithPath: "hidden.zip")
        let load: @MainActor (URL, RecallSource, Int) async throws -> RecallRequest = { _, _, _ in
            RecallRequest(op: "ingest")
        }
        model.send(RecallRequest(op: "status")) { _ in state }
        await model.operation?.value
        model.ingest(url, source: app, revision: 3, confirmed: true, using: {
            $0.op == "status" ? state : result
        }, load: load)
        await model.operation?.value
        let notice = try #require(model.message)
        #expect(notice.contains("이번 파일에서 대화 1개 · 메시지 7건"))
        #expect(notice.contains("제외한 대화 0개"))
        #expect(notice.contains("출처 전체 19건"))
        #expect(!notice.contains(item.text))
        #expect(!notice.contains(url.lastPathComponent))
        model.send(RecallRequest(op: "status")) { _ in state }
        await model.operation?.value
        #expect(model.message == nil)
        model.ingest(url, source: app, revision: 3, confirmed: true, using: {
            if $0.op == "status" { return state }
            throw NSError(domain: "hidden.zip", code: 1, userInfo: [NSLocalizedDescriptionKey: item.text])
        }, load: load)
        await model.operation?.value
        let failure = try #require(model.message)
        #expect(failure.contains("다시 보내기 전에"))
        #expect(failure.contains("연결 상태 다시 읽기"))
        #expect(!failure.contains(item.text))
        #expect(!failure.contains(url.lastPathComponent))
        #expect(model.snapshot == nil)
    }

    @Test func noFileReadBeforeApprovalOrAfterRevocation() async {
        let model = RecallScreenModel()
        let state = RecallResponse(revision: 3, storage: "ready", sources: [source])
        model.send(RecallRequest(op: "status")) { _ in state }
        await model.operation?.value
        let url = URL(fileURLWithPath: "sample.jsonl")
        var reads = 0
        let load: @MainActor (URL, RecallSource, Int) async throws -> RecallRequest = { _, _, _ in
            reads += 1
            return RecallRequest(op: "ingest")
        }
        model.ingest(url, source: source, revision: 3, confirmed: false, using: { _ in state }, load: load)
        await model.operation?.value
        #expect(reads == 0)
        model.ingest(url, source: source, revision: 3, confirmed: true, using: { _ in
            RecallResponse(revision: 4, storage: "ready")
        }, load: load)
        await model.operation?.value
        #expect(reads == 0)
        model.send(RecallRequest(op: "status")) { _ in state }
        await model.operation?.value
        var requests: [String] = []
        model.ingest(url, source: source, revision: 3, confirmed: true, using: {
            requests.append($0.op)
            return state
        }, load: load)
        await model.operation?.value
        #expect(reads == 1)
        #expect(requests == ["status", "status", "ingest"])
        #expect(model.message == "출처 전체 1건 · 마지막 반영 미확인")
    }

    @Test func revocationDuringReadPreventsUpload() async {
        let model = RecallScreenModel()
        var current = RecallResponse(revision: 3, storage: "ready", sources: [source])
        model.send(RecallRequest(op: "status")) { _ in current }
        await model.operation?.value
        var requests: [RecallRequest] = []
        model.ingest(URL(fileURLWithPath: "sample.jsonl"), source: source, revision: 3, confirmed: true, using: {
            requests.append($0)
            return current
        }, load: { _, _, _ in
            current = RecallResponse(revision: 4, storage: "ready")
            return RecallRequest(op: "ingest", revision: 3, data: "e30=")
        })
        await model.operation?.value
        #expect(requests == [RecallRequest(op: "status"), RecallRequest(op: "status")])
        #expect(model.snapshot == nil && model.detail == nil && !model.busy)
    }
}
