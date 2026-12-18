import Darwin
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
struct RecallSourcesTests {
    private func source(_ kind: String = "paseo", state: String = "pending") -> RecallSource {
        RecallSource(id: "sample", kind: kind, device: "test", state: state,
                     count: 0, model: false, backup: false)
    }

    private let sample = Data((#"{"sessionId":"one","type":"user","uuid":"x","message":{"role":"user","content":"hello"}}"# + "\n").utf8)

    private func temporary(_ run: (URL) async throws -> Void) async throws {
        let manager = FileManager.default
        // Foundation은 임시 폴더를 다시 심볼릭 링크 경로로 줄이므로 실제 경로를 쓴다.
        let canonical = try #require(realpath(manager.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let url = root.appendingPathComponent("session.jsonl")
        try sample.write(to: url)
        try await run(url)
    }

    @Test func appTransportPreservesBytesAndLimits() async throws {
        try await temporary { url in
            let app = source("claude_app")
            for ext in ["json", "zip"] {
                let archive = url.deletingPathExtension().appendingPathExtension(ext)
                // 내용 검증은 서버가 맡는다. 전송 계층에서 손실 없이 그대로 보존한다.
                let bytes = ext == "zip" ? Data([80, 75, 3, 4, 255, 0]) : Data("[]".utf8)
                try bytes.write(to: archive)
                let request = try await RecallIntake.load(url: archive, source: app, revision: 7)
                #expect(request.format == ext && request.data == bytes.base64EncodedString())
                #expect(throws: CocoaError.self) { try RecallIntake.Selection(url: archive, source: source()) }
                let handle = try FileHandle(forWritingTo: archive)
                try handle.truncate(atOffset: 32 * 1024 * 1024 + 1)
                try handle.close()
                #expect(throws: CocoaError.self) { try RecallIntake.Selection(url: archive, source: app) }
            }
            #expect(throws: CocoaError.self) { try RecallIntake.Selection(url: url, source: app) }
        }
    }

    @Test func preflightAndPendingRefresh() async throws {
        try await temporary { url in
            for kind in ["claude_code", "paseo"] {
                let file = try RecallIntake.Selection(url: url, source: source(kind))
                let ready = RecallResponse(revision: 4, storage: "ready", sources: [source(kind)])
                let device = RecallDevice(center: NotificationCenter())
                for (creation, resume, participated) in [("", "", true), (kind, "automated", true),
                    ("automated", kind, true), (kind, "mixed", true), (kind, kind, false)] {
                    #expect(RecallSessionApproval(file: file, revision: 4, sessionID: "one", creation: creation,
                        resumesAndBranches: resume, participated: participated) == nil)
                }
                let approval = try #require(RecallSessionApproval(file: file, revision: 4, sessionID: "one",
                    creation: kind, resumesAndBranches: kind, participated: true))
                let stale = RecallResponse(revision: 5, storage: "ready", sources: [source(kind)])
                #expect(throws: CocoaError.self) { try approval.pending(in: stale) }
                var requests: [RecallRequest] = []
                device.load { _ in ready }
                await device.operation?.value
                device.authorize(approval) { request in requests.append(request); return ready }
                await device.operation?.value
                #expect(requests.map(\.op) == ["status", "status", "ingest"])
                #expect(requests.last == RecallRequest(op: "ingest", revision: 4, source: "sample", device: "test",
                    format: "jsonl", data: sample.base64EncodedString(), confirmed: true))
                #expect(device.active == nil)
            }
        }
    }

    @Test func revokeWhileCheckingAndRetry() async throws {
        try await temporary { url in
            let file = try RecallIntake.Selection(url: url, source: source())
            let ready = RecallResponse(revision: 4, storage: "ready", sources: [source()])
            let center = NotificationCenter()
            let device = RecallDevice(center: center)
            let approval = try #require(RecallSessionApproval(file: file, revision: 4, sessionID: "one",
                creation: "paseo", resumesAndBranches: "paseo", participated: true))
            for event in [Notification.Name.recallSessionChanged, .recallPermissionChanged] {
                device.load { _ in ready }
                await device.operation?.value
                var requests: [String] = []
                device.authorize(approval) { request in
                    requests.append(request.op)
                    center.post(name: event, object: nil)
                    return ready
                }
                await device.operation?.value
                #expect(requests == ["status"])
                #expect(device.active == nil && device.state == nil)
            }
        }
    }

    @Test func reconnectRechecksPendingAndSendsOnlyOnce() async throws {
        try await temporary { url in
            for kind in ["claude_code", "paseo"] {
                let waiting = source(kind, state: "waiting")
                let file = try RecallIntake.Selection(url: url, source: waiting)
                let approval = try #require(RecallSessionApproval(file: file, revision: 4, sessionID: "one",
                    creation: kind, resumesAndBranches: kind, participated: true))
                let initial = RecallResponse(revision: 4, storage: "ready", sources: [waiting])
                let pending = RecallResponse(revision: 4, storage: "ready", sources: [source(kind)])
                let device = RecallDevice(center: NotificationCenter(), pollInterval: .zero)
                device.load { _ in initial }
                await device.operation?.value
                var requests: [String] = []
                device.authorize(approval) { request in
                    requests.append(request.op)
                    switch requests.count {
                    case 1: return initial
                    case 2, 4, 5: return pending
                    case 3: throw HejoError.connectionFailed(.other(code: NSURLErrorNetworkConnectionLost))
                    case 6: throw HejoError.connectionFailed(.timeout)
                    default: throw HejoError.forbidden(ServerMessage())
                    }
                }
                await device.operation?.value
                #expect(requests == ["status", "status", "status", "status", "status", "ingest"])
                #expect(device.active == nil)
            }
        }
    }

    @Test func reconnectFailsClosedOnChangedAuthorityOrFile() async throws {
        try await temporary { url in
            for cause in ["blocked", "auth", "certificate", "changed", "revoked", "duplicate"] {
                let file = try RecallIntake.Selection(url: url, source: source())
                let approval = try #require(RecallSessionApproval(file: file, revision: 4, sessionID: "one",
                    creation: "paseo", resumesAndBranches: "paseo", participated: true))
                let pending = RecallResponse(revision: 4, storage: "ready", sources: [source()])
                let center = NotificationCenter()
                let device = RecallDevice(center: center, pollInterval: .zero)
                device.load { _ in pending }
                await device.operation?.value
                var requests: [String] = []
                device.authorize(approval) { request in
                    requests.append(request.op)
                    if requests.count == 1 { throw HejoError.connectionFailed(.timeout) }
                    if requests.count == 2 { return pending }
                    guard requests.count == 3 else { throw CancellationError() }
                    switch cause {
                    case "blocked":
                        return RecallResponse(revision: 4, storage: "ready", sources: [source(state: "blocked")])
                    case "auth": throw HejoError.unauthorized(ServerMessage())
                    case "certificate": throw HejoError.connectionFailed(.other(code: NSURLErrorServerCertificateUntrusted))
                    case "duplicate":
                        return RecallResponse(revision: 4, storage: "ready", sources: [source(), source()])
                    case "changed": try sample.write(to: url, options: .atomic)
                    default: center.post(name: .recallPermissionChanged, object: nil)
                    }
                    return pending
                }
                await device.operation?.value
                #expect(requests == ["status", "status", "status"])
                #expect(device.active == nil && device.state == nil)
            }
        }
    }

    @Test func replacementLinksAndResumeNeverOpen() async throws {
        try await temporary { url in
            let manager = FileManager.default
            let root = url.deletingLastPathComponent()
            for change in ["replace", "resume", "symlink", "hardlink", "parent"] {
                try sample.write(to: url, options: .atomic)
                let file = try RecallIntake.Selection(url: url, source: source())
                switch change {
                case "replace": try sample.write(to: url, options: .atomic)
                case "resume": try (sample + sample).write(to: url)
                case "symlink":
                    let target = root.appendingPathComponent("target")
                    try manager.moveItem(at: url, to: target)
                    try manager.createSymbolicLink(at: url, withDestinationURL: target)
                case "hardlink": try manager.linkItem(at: url, to: root.appendingPathComponent("link"))
                default:
                    let link = root.appendingPathComponent("folder")
                    try manager.createSymbolicLink(at: link, withDestinationURL: root)
                    #expect(throws: CocoaError.self) {
                        try RecallIntake.Selection(url: link.appendingPathComponent("session.jsonl"), source: source())
                    }
                    continue
                }
                do {
                    _ = try await file.load(revision: 4) { _, _ in
                        Issue.record("승인 뒤 변경된 파일 열기 시도")
                        return -1
                    }
                    Issue.record("승인 뒤 변경된 파일 허용")
                } catch is CocoaError {}
            }
        }
    }

    @Test func rejectPartialMixedAndWrongIdentity() async throws {
        try await temporary { url in
            for data in [sample.dropLast(), sample + Data("{\"sessionId\":\"two\"}\n".utf8),
                         sample + Data("{\"userParticipated\":1}\n".utf8),
                         sample + Data("{\"userParticipated\":false}\n".utf8),
                         sample + Data("{\"origin\":\"direct\"}\n".utf8),
                         sample + Data("{\"automated\":true}\n".utf8)] {
                try data.write(to: url)
                do {
                    _ = try await RecallIntake.load(url: url, source: source(), revision: 1)
                    Issue.record("부분·혼합 세션 전송 허용")
                } catch is CocoaError {}
            }
            try sample.write(to: url)
            let file = try RecallIntake.Selection(url: url, source: source())
            do {
                _ = try await file.load(revision: 1, sessionID: "other")
                Issue.record("다른 세션 전송 허용")
            } catch is CocoaError {}
        }
    }
}
