import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct RecallScreenTests {
    private let source = RecallSource(id: "sample", kind: "paseo", device: "test", state: "ready",
                                      count: 1, model: false, backup: false)
    private let item = RecallItem(id: "a", source: "sample", conversation: "group", branch: "main",
                                  role: "user", at: "", text: "합성 대화")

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
        #expect(requests == ["status", "ingest"])
    }
}
