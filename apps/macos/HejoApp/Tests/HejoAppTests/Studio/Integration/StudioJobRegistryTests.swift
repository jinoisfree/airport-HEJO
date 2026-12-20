import Darwin
import Foundation
import StudioIPC
import Testing
@testable import HejoApp

/// 작업 VM 헬퍼 대신 통로 규약만 말하는 임시 자식. 실제 VM·서명은 쓰지 않는다.
struct StudioJobRegistryTests {
    private let launch = StudioJobLaunch(job: "job-1", generation: "g1", files: ["src/a.py", "src/b.py"], seed: [StudioSeedFile(path: "src/a.py", sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", content: ""), StudioSeedFile(path: "src/b.py", sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", content: "")])

    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: T
        init(_ value: T) { stored = value }
        var value: T { lock.withLock { stored } }
        func update(_ change: (inout T) -> Void) { lock.withLock { change(&stored) } }
    }

    private func helper(_ mode: String, report: URL? = nil) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.environment = [:]
        process.arguments = ["-IB", "-c", #"""
        import json, signal, socket, struct, sys, time
        signal.alarm(20)
        mode, report = sys.argv[1], sys.argv[2]
        sock = socket.socket(fileno=0)
        def readn(n):
            data = b''
            while len(data) < n:
                chunk = sock.recv(n - len(data))
                if not chunk:
                    sys.exit(3)
                data += chunk
            return data
        def recv():
            return json.loads(readn(struct.unpack('!I', readn(4))[0]))
        def send(obj):
            body = json.dumps(obj, separators=(',', ':')).encode()
            sock.sendall(struct.pack('!I', len(body)) + body)
        start = recv()
        assert start['kind'] == 'start' and start['job'] == 'job-1', start
        if mode == 'gone':
            sys.exit(1)
        if mode == 'stubborn':
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
        send({'kind': 'observed', 'line': '{"seq":0}'})
        send({'kind': 'ready'})
        if mode == 'crash':
            sys.exit(1)
        if mode == 'resolve':
            caller = {'job': start['job'], 'generation': start['generation'], 'session': 'agent-1', 'toolUse': 't1'}
            send({'kind': 'resolve', 'seq': 1, 'caller': caller})
            send({'kind': 'resolve', 'seq': 2, 'caller': dict(caller, generation='g0', toolUse='t2')})
            send({'kind': 'resolve', 'seq': 3, 'caller': dict(caller, toolUse='t3')})
            send({'kind': 'exported', 'outputs': [{'path': 'src/a.py', 'sha256': '2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881', 'content': 'x'}]})
            answers = {}
            while len(answers) < 3:
                message = recv()
                answers[message['seq']] = message.get('assignment')
            import os
            pending = report + '.tmp'
            with open(pending, 'x') as handle:
                json.dump(answers, handle)
            os.replace(pending, report)
        message = recv()
        assert message['kind'] == 'stop', message
        if mode == 'stubborn':
            while True:
                time.sleep(1)
        send({'kind': 'ended', 'reason': 'stopped'})
        """#, mode, report?.path ?? "-"]
        return process
    }

    private func gone(_ process: Process) -> Bool {
        process.processIdentifier > 0 && !process.isRunning && kill(process.processIdentifier, 0) != 0
    }

    @Test func resolvesOnlyCurrentGenerationAndAssignedIDs() async throws {
        let registry = StudioJobRegistry(grace: .seconds(2))
        let report = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: report.appendingPathExtension("tmp"))
            try? FileManager.default.removeItem(at: report)
        }
        let asked = Box<[StudioToolCaller]>([])
        let events = Box<[StudioJobEvent]>([])
        let process = helper("resolve", report: report)
        try await registry.start(launch, process: process, resolve: { caller in
            asked.update { $0.append(caller) }
            return caller.toolUse == "t1" ? "work" : "z9"
        }, events: { event in events.update { $0.append(event) } })
        #expect(await registry.generation(of: "job-1") == "g1")
        let answers: [String: Any]?
        do {
            let deadline = ContinuousClock.now + .seconds(10)
            while (try? Data(contentsOf: report)) == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            answers = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [String: Any]
        } catch {
            await registry.stopAll()
            throw error
        }
        // t1: 판별기가 배정 work를 줌. t2: 옛 세대라 판별기에 묻지도 않음. t3: 배정에 없는 ID라 거절.
        #expect(answers?["1"] as? String == "work")
        #expect(answers?["2"] is NSNull && answers?["3"] is NSNull)
        #expect(asked.value.map(\.toolUse).sorted() == ["t1", "t3"])
        await registry.stop(job: "job-1")
        #expect(gone(process))
        #expect(await registry.running.isEmpty)
        #expect(events.value.contains(.observed(#"{"seq":0}"#)))
        #expect(events.value.contains(.exported(files: [StudioSeedFile(path: "src/a.py", sha256: "2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881", content: "x")])))
        #expect(events.value.last == .ended("stopped"))
    }

    @Test(arguments: ["gone", "crash", "stubborn", "revoke", "generation", "appExit", "sameGeneration"])
    func lifecycleMatrix(_ fault: String) async throws {
        let registry = StudioJobRegistry(grace: .milliseconds(300), readyTimeout: .seconds(10))
        let events = Box<[StudioJobEvent]>([])
        let process = helper(fault == "gone" || fault == "crash" || fault == "stubborn" ? fault : "idle")
        let started: Bool
        do {
            try await registry.start(launch, process: process, resolve: { _ in "work" },
                                     events: { event in events.update { $0.append(event) } })
            started = true
        } catch { started = false }
        #expect(started == (fault != "gone"))
        switch fault {
        case "crash":
            // 헬퍼가 사라지면 작업을 끝낸 것으로 보고 다시 보내지 않는다.
            let deadline = ContinuousClock.now + .seconds(5)
            while await !registry.running.isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(events.value.last == .ended("helper_gone"))
        case "stubborn": await registry.stop(job: "job-1")
        case "revoke": await registry.revoke(job: "job-1", current: nil)
        case "generation":
            await registry.revoke(job: "job-1", current: "g1")
            #expect(await registry.running == ["job-1"])
            await registry.revoke(job: "job-1", current: "g2")
        case "appExit": await registry.stopAll()
        case "sameGeneration":
            let second = helper("idle")
            await #expect(throws: (any Error).self) {
                try await registry.start(launch, process: second, resolve: { _ in nil })
            }
            #expect(second.processIdentifier == 0)
            await registry.stop(job: "job-1")
        default: break
        }
        #expect(await registry.running.isEmpty)
        #expect(gone(process))
        // 끝난 (작업, 세대)는 다시 시작하지 않는다. 재개는 새 세대(새 소켓)로만 한다.
        let again = helper("idle")
        await #expect(throws: (any Error).self) { try await registry.start(launch, process: again, resolve: { _ in nil }) }
        #expect(again.processIdentifier == 0)
        if fault == "revoke" {
            let fresh = helper("idle")
            try await registry.start(StudioJobLaunch(job: "job-1", generation: "g2", files: launch.files, seed: launch.seed),
                                     process: fresh, resolve: { _ in nil })
            await registry.stopAll()
            #expect(gone(fresh))
        }
    }

    @Test func concurrentDuplicateStartsOnlyOneProcess() async {
        let registry = StudioJobRegistry(grace: .milliseconds(300))
        let first = helper("idle"), second = helper("idle")
        async let a: Bool = (try? await registry.start(launch, process: first, resolve: { _ in nil })) != nil
        async let b: Bool = (try? await registry.start(launch, process: second, resolve: { _ in nil })) != nil
        let results = await [a, b]
        #expect(results.filter { $0 }.count == 1)
        #expect([first, second].filter { $0.processIdentifier > 0 }.count == 1)
        await registry.stopAll()
    }

    @Test func invalidLaunchAndLegacyPathNeverStartAProcess() async {
        let registry = StudioJobRegistry()
        for bad in [StudioJobLaunch(job: "../x", generation: "g1", files: ["src/a.py"], seed: [StudioSeedFile(path: "src/a.py", sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", content: "")]),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: [], seed: []),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: ["src", "src/a.py"], seed: [StudioSeedFile(path: "src", sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", content: ""), StudioSeedFile(path: "src/a.py", sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", content: "")]),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: ["src/A.py", "src/a.py"], seed: [StudioSeedFile(path: "src/A.py", sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", content: ""), StudioSeedFile(path: "src/a.py", sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", content: "")])] {
            let process = helper("idle")
            await #expect(throws: (any Error).self) { try await registry.start(bad, process: process, resolve: { _ in nil }) }
            #expect(process.processIdentifier == 0)
        }
        let legacy = helper("idle")
        let job = StudioJob(id: UUID(), phase: "test", prompt: "검토", model: "fixture", reasoning: "medium",
                            mode: "read-only", files: [:])
        await #expect(throws: StudioFailure.self) { try await registry.execute(job, process: legacy) }
        await #expect(throws: StudioFailure.self) { try await registry.recover(id: job.id, inputHash: Data()) }
        #expect(legacy.processIdentifier == 0)
    }
}
