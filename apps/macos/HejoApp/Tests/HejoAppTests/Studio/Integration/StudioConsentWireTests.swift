import Darwin
import CryptoKit
import Foundation
import Security
import os
import Testing
import StudioIPC
@testable import StudioIsolation
@testable import HejoApp

@Suite(.serialized) @MainActor struct StudioConsentWireTests {
    enum Fault: CaseIterable { case none, clientCode, clientInstance, serverCode, serverInstance }
    private enum Failure: Error { case identity, timeout, child }

    private func ownIdentity() throws -> (Data, String) {
        var words = [integer_t](repeating: 0, count: 8)
        var count: mach_msg_type_number_t = 8
        let status = task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), &words, &count)
        var code: SecCode?
        var image: SecStaticCode?
        var info: CFDictionary?
        guard status == KERN_SUCCESS, count == 8,
              SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &image) == errSecSuccess, let image,
              SecCodeCopySigningInformation(image, [], &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              hash.count == 20 else { throw Failure.identity }
        return (words.withUnsafeBytes { Data($0) }, hash.map { String(format: "%02x", $0) }.joined())
    }

    @Test(arguments: Fault.allCases)
    func pythonPeer(_ fault: Fault) async throws {
        try await exercise(fault, tool: false)
    }

    @Test(arguments: Fault.allCases)
    func toolPeer(_ fault: Fault) async throws {
        try await exercise(fault, tool: true)
    }

    @Test func revokedDuringToolExecution() async throws {
        try await exercise(.none, tool: true, revoke: true)
    }

    private func exercise(_ fault: Fault, tool: Bool, revoke: Bool = false) async throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 { root.deleteLastPathComponent() }
        let plugin = root.appendingPathComponent("plugin")
        let base = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: base) }
        let ipc = base.appendingPathComponent("IPC")
        try fileManager.createDirectory(at: ipc, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = plugin.appendingPathComponent(".venv/bin/python")
        let script = tool ? "swift_relay_peer.py" : "swift_consent_peer.py"
        child.arguments = ["-I", "-B", plugin.appendingPathComponent("tests/studio/" + script).path, base.path]
        child.environment = ["HOME": base.path, "HERMES_HOME": base.appendingPathComponent("hermes").path,
                             "PATH": "/usr/bin:/bin"]
        child.standardInput = input
        child.standardOutput = output
        // 자식이 먼저 끝났을 때(자체 alarm·시간 제한) 파이프 쓰기가 SIGPIPE로 시험 프로세스 전체를 죽이지 않고 오류가 되게 한다.
        #expect(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        // 시험에서만 부모가 직접 시작한 자식의 전용 파이프로 양쪽 기준을 전달한다.
        // 이 한도는 멈춤 방지용이다. 자식은 자기 시간 제한(alarm·소켓 3초)으로 먼저 끝나고, 그 결과를 아래에서 검사한다.
        let deadline = ContinuousClock.now + .seconds(60)
        let stdout = output.fileHandleForReading
        var event = pollfd(fd: stdout.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while poll(&event, 1, 0) == 0 {
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(10))
        }
        let hello = try JSONDecoder().decode([String: String].self, from: stdout.availableData)
        let hex = try #require(hello["token"])
        guard hex.count == 64 else { throw Failure.identity }
        var token = Data()
        for offset in stride(from: 0, to: 64, by: 2) {
            token.append(try #require(UInt8(hex.dropFirst(offset).prefix(2), radix: 16)))
        }
        let wrong = String(repeating: "0", count: 40)
        if fault == .clientInstance { token[31] ^= 1 }
        let pin = try StudioPeerPin(token: token, cdhash: fault == .clientCode ? wrong : (hello["cdhash"] ?? ""))
        let endpoint = StudioConsentEndpoint(directory: base, serverID: "fixture", peer: pin)
        let session = StudioConsentSession(serverID: "fixture", endpoint: endpoint)
        var (own, hash) = try ownIdentity()
        if fault == .serverInstance { own[31] ^= 1 }
        if fault == .serverCode { hash = wrong }
        let request = StudioConsentChange(profile: "atlas", operation: "connections",
            body: .init(revision: 2, service: "calendar", scopes: ["read"]))
        let response = try JSONEncoder().encode(["token": own.map { String(format: "%02x", $0) }.joined(),
            "cdhash": hash, "mode": fault == .none && !revoke ? "valid" : "reject"])
        if tool {
            let active = OSAllocatedUnfairLock(initialState: true)
            let relay = StudioToolRelay(directory: base, peer: pin, stillTrusted: { active.withLock { $0 } })
            var calls = 0
            var accepted = false
            do {
                try await relay.serveOnce(onListening: {
                    try input.fileHandleForWriting.write(contentsOf: response + Data([10]))
                }, execute: { data, verify in
                    try verify()
                    calls += 1
                    let job = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                    #expect(job["input"] as? String == "시험/😀")
                    if revoke { active.withLock { $0 = false } }
                    let output = "완료/😀"
                    let digest = SHA256.hash(data: Data(output.utf8)).map { String(format: "%02x", $0) }.joined()
                    var result = job.filter { ["id", "commit", "sha256"].contains($0.key) }
                    result["output"] = output
                    result["outputSHA256"] = digest
                    result["exitCode"] = 0
                    result["writersStopped"] = true
                    return try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
                })
                accepted = true
            } catch {
                if fault == .none && !revoke { throw error }
            }
            #expect(accepted == (fault == .none && !revoke))
            #expect(calls == (fault == .none ? 1 : 0))
            #expect(!fileManager.fileExists(atPath: ipc.appendingPathComponent("tool.sock").path))
            while child.isRunning {
                guard ContinuousClock.now < deadline else { throw Failure.timeout }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(child.terminationStatus == 0)
            return
        }
        let path = ipc.appendingPathComponent("consent.sock").path
        do {
            try await session.perform(request, serverID: "fixture", current: { true }) {
                let attributes = try fileManager.attributesOfItem(atPath: path)
                #expect(attributes[.posixPermissions] as? Int == 0o600)
                try input.fileHandleForWriting.write(contentsOf: response + Data([10]))
                while child.isRunning {
                    guard ContinuousClock.now < deadline else { throw Failure.timeout }
                    try await Task.sleep(for: .milliseconds(10))
                }
                guard child.terminationStatus == 0 else { throw Failure.child }
            }
            #expect(fault == .none)
        } catch StudioConsentError.changed {
            #expect(fault != .none)
        }
        #expect(!fileManager.fileExists(atPath: path))
        #expect(try !session.consume(serverID: "fixture", digest: request.digest()))
    }

    @Test func unsafeDirectoryAndExistingFileAreRejected() throws {
        let base = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        let ipc = base.appendingPathComponent("IPC")
        let file = ipc.appendingPathComponent("consent.sock")
        let manager = FileManager.default
        try manager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: base) }
        try manager.createDirectory(at: ipc, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let (token, hash) = try ownIdentity()
        let endpoint = StudioConsentEndpoint(directory: base, serverID: "fixture",
            peer: try StudioPeerPin(token: token, cdhash: hash))
        let session = StudioConsentSession(serverID: "fixture")
        #expect(throws: StudioConsentError.unavailable) {
            try endpoint.listen(session: StudioConsentSession(serverID: "other"))
        }
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ipc.path)
        #expect(throws: StudioConsentError.unavailable) { try endpoint.listen(session: session) }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ipc.path)
        let marker = Data("existing".utf8)
        try marker.write(to: file)
        #expect(throws: StudioConsentError.unavailable) { try endpoint.listen(session: session) }
        #expect(try Data(contentsOf: file) == marker)
    }

    @Test func trustRevocationInvalidatesConfirmation() async throws {
        let (token, hash) = try ownIdentity()
        let base = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: base) }
        try manager.createDirectory(at: base.appendingPathComponent("IPC"), withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        let allowed = OSAllocatedUnfairLock(initialState: true)
        let endpoint = StudioConsentEndpoint(directory: base, serverID: "fixture",
            peer: try StudioPeerPin(token: token, cdhash: hash), stillTrusted: { allowed.withLock { $0 } })
        let session = StudioConsentSession(serverID: "fixture", endpoint: endpoint)
        let change = StudioConsentChange(profile: "atlas", operation: "disconnect",
            body: .init(revision: 2, service: "calendar"))
        let digest = try change.digest()
        for revokeBefore in [true, false] {
            allowed.withLock { $0 = true }
            do {
                try await session.perform(change, serverID: "fixture", current: { true }) {
                    if revokeBefore { allowed.withLock { $0 = false } }
                    #expect(session.consume(serverID: "fixture", digest: digest) == !revokeBefore)
                    allowed.withLock { $0 = false }
                }
                Issue.record("철회된 신뢰 기준으로 변경 성공")
            } catch StudioConsentError.changed {}
            #expect(throws: StudioConsentError.unavailable) { try endpoint.listen(session: session) }
        }
    }
}
