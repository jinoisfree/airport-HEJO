import Darwin
import CryptoKit
import Foundation
import HejoCore
import Security
import os
import Testing
import StudioIPC
@testable import StudioIsolation
@testable import HejoApp

@Suite(.serialized) @MainActor struct StudioConsentWireTests {
    enum Fault: CaseIterable, Codable, Sendable { case none, clientCode, clientInstance, serverCode, serverInstance }
    private enum Failure: Error {
        case identity, startupTimeout, exitTimeout
        case child(signalled: Bool, status: Int32, longestMainActorWait: Duration)
    }

    // MARK: 기기 서명

    private struct Sample: Decodable {
        let name, profile, canonical, digest, device, nonce, text: String
        let record: StudioApproval
        let messageID: String?
        let expires: Int
        enum CodingKeys: String, CodingKey {
            case name, profile, canonical, digest, device, nonce, text, record, messageID = "message_id", expires
        }
    }

    /// 서버와 함께 쓰는 표본(`plugin/tests/studio/fixtures/approval_digest.json`)과 바이트까지 같다.
    @Test func digestAndTextMatchTheSharedSamples() throws {
        let file = ConsentFixtures.repository.appendingPathComponent("plugin/tests/studio/fixtures/approval_digest.json")
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: file))
        #expect(!samples.isEmpty)
        for sample in samples {
            let body = StudioConsent.Body.push(sample.record, messageID: sample.messageID)
            let canonical = StudioConsent.canonicalJSON(profile: sample.profile, operation: .push, body: body)
            #expect(Data(canonical.utf8) == Data(sample.canonical.utf8), "\(sample.name)")
            let digest = StudioConsent.digest(profile: sample.profile, operation: .push, body: body)
            #expect(digest == sample.digest, "\(sample.name)")
            let text = StudioConsent.text(device: sample.device, digest: digest, nonce: sample.nonce, expires: sample.expires)
            #expect(Data(text.utf8) == Data(sample.text.utf8), "\(sample.name)")
        }
    }

    /// 앱이 만든 서명은 DER의 base64이고, 같은 공개키로 CryptoKit과 서버의 확인 함수가 모두 받는다.
    @Test func signatureIsAcceptedByThePublicKeyAndTheServerCheck() async throws {
        let keys = SoftwareConsentKeys(registered: true), server = PetScriptedServer()
        let key = try #require(try keys.publicKey()), device = StudioDevice(key)
        server.registerDevices([device.id])
        let body = StudioConsent.Body.disconnection(service: "calendar", revision: 2)
        let proof = try await StudioConsentSigner(keys: keys).proof(.disconnect, profile: "atlas", body: body,
                                                                    server: petPluginClient(server))
        let sent = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(proof)) as? [String: Any])
        let digest = StudioConsent.digest(profile: "atlas", operation: .disconnect, body: body)
        #expect(try ConsentFixtures.verifies(sent, digest: digest, key: key))
        let text = StudioConsent.text(device: proof.device, digest: digest, nonce: proof.nonce, expires: proof.expires)
        for (message, status) in [(text, Int32(0)), (text + "\n", 1)] {
            let check = Process(), plugin = ConsentFixtures.repository.appendingPathComponent("plugin")
            check.executableURL = plugin.appendingPathComponent(".venv/bin/python")
            check.arguments = ["-I", "-B", "-c", """
                import base64, sys
                sys.path.insert(0, sys.argv[1])
                from hejo_app.studio.device_check import verify
                key, signature = (base64.b64decode(value, validate=True) for value in sys.argv[2:4])
                sys.exit(0 if verify(key, sys.argv[4].encode(), signature) else 1)
                """, plugin.path, device.publicKey, proof.signature, message]
            check.environment = ["HERMES_HOME": "/nonexistent", "PATH": "/usr/bin:/bin"]
            try check.run()
            check.waitUntilExit()
            #expect(check.terminationStatus == status)
        }
    }

    // MARK: 도구 중계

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
    func toolPeer(_ fault: Fault) async throws {
        try await isolatedExchange(fault)
    }

    @Test func revokedDuringToolExecution() async throws {
        try await isolatedExchange(.none, revoke: true)
    }

    // 양쪽 모두 3초 안에 응답해야 한다. 다른 UI 시험이 메인 액터를 점유해도
    // 실제 소켓과 신원 검사를 같은 시한으로 실행하도록 사례마다 전용 프로세스를 쓴다.
    private func isolatedExchange(_ fault: Fault, revoke: Bool = false) async throws {
        try await #require(processExitsWith: .success) {
            [fault = fault as StudioConsentWireTests.Fault, revoke = revoke as Bool] in
            try await StudioConsentWireTests().exercise(fault, revoke: revoke)
        }
    }

    private func exercise(_ fault: Fault, revoke: Bool) async throws {
        let plugin = ConsentFixtures.repository.appendingPathComponent("plugin")
        let base = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fileManager.removeItem(at: base) }
        let ipc = base.appendingPathComponent("IPC")
        try fileManager.createDirectory(at: ipc, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = plugin.appendingPathComponent(".venv/bin/python")
        child.arguments = ["-I", "-B", plugin.appendingPathComponent("tests/studio/swift_relay_peer.py").path, base.path]
        child.environment = ["HOME": base.path, "HERMES_HOME": base.appendingPathComponent("hermes").path,
                             "PATH": "/usr/bin:/bin"]
        child.standardInput = input
        child.standardOutput = output
        // 자식이 먼저 끝났을 때(자체 alarm·시간 제한) 파이프 쓰기가 SIGPIPE로 시험 프로세스 전체를 죽이지 않고 오류가 되게 한다.
        try #require(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        // 시험에서만 부모가 직접 시작한 자식의 전용 파이프로 양쪽 기준을 전달한다.
        // 이 한도는 멈춤 방지용이다. 자식은 자기 시간 제한(alarm·소켓 3초)으로 먼저 끝나고, 그 결과를 아래에서 검사한다.
        let deadline = ContinuousClock.now + .seconds(60)
        let stdout = output.fileHandleForReading
        var event = pollfd(fd: stdout.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while poll(&event, 1, 0) == 0 {
            guard ContinuousClock.now < deadline else { throw Failure.startupTimeout }
            try await Task.sleep(for: .milliseconds(10))
        }
        let hello = try JSONDecoder().decode([String: String].self, from: stdout.availableData)
        guard let hex = hello["token"], hex.count == 64 else { throw Failure.identity }
        var token = Data()
        for offset in stride(from: 0, to: 64, by: 2) {
            guard let byte = UInt8(hex.dropFirst(offset).prefix(2), radix: 16) else { throw Failure.identity }
            token.append(byte)
        }
        let wrong = String(repeating: "0", count: 40)
        if fault == .clientInstance { token[31] ^= 1 }
        let pin = try StudioPeerPin(token: token, cdhash: fault == .clientCode ? wrong : (hello["cdhash"] ?? ""))
        var (own, hash) = try ownIdentity()
        if fault == .serverInstance { own[31] ^= 1 }
        if fault == .serverCode { hash = wrong }
        let response = try JSONEncoder().encode(["token": own.map { String(format: "%02x", $0) }.joined(),
            "cdhash": hash, "mode": fault == .none && !revoke ? "valid" : "reject"])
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
                try #require(job["input"] as? String == "시험/😀")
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
        } catch let error as ExpectationFailedError {
            throw error
        } catch IsolationError.timeout {
            throw IsolationError.timeout
        } catch {
            if fault == .none && !revoke { throw error }
        }
        try #require(accepted == (fault == .none && !revoke))
        try #require(calls == (fault == .none ? 1 : 0))
        try #require(!fileManager.fileExists(atPath: ipc.appendingPathComponent("tool.sock").path))
        var longestWait = Duration.zero
        while child.isRunning {
            let start = ContinuousClock.now
            guard start < deadline else { throw Failure.exitTimeout }
            try await Task.sleep(for: .milliseconds(10))
            longestWait = max(longestWait, start.duration(to: .now))
        }
        guard child.terminationReason == .exit, child.terminationStatus == 0 else {
            throw Failure.child(signalled: child.terminationReason == .uncaughtSignal,
                                status: child.terminationStatus, longestMainActorWait: longestWait)
        }
    }

    @Test func unsafeDirectoryAndExistingFileAreRejected() throws {
        let base = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        let ipc = base.appendingPathComponent("IPC")
        let file = ipc.appendingPathComponent("tool.sock")
        let manager = FileManager.default
        try manager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: base) }
        try manager.createDirectory(at: ipc, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ipc.path)
        #expect(throws: (any Error).self) { try StudioSocket.bind(.tool, in: base) }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ipc.path)
        let marker = Data("existing".utf8)
        try marker.write(to: file)
        #expect(throws: (any Error).self) { try StudioSocket.bind(.tool, in: base) }
        #expect(try Data(contentsOf: file) == marker)
    }
}
