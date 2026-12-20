import Darwin
import Foundation
import StudioIPC
import Testing
@testable import HejoApp

/// 앱 쪽 작업 헬퍼 관리(StudioJobRegistry)의 범위·seed·반출 처리. 헬퍼 대신 통로 규약만 말하는 임시 자식을 쓴다.
struct StudioJobRegistrySeedTests {
    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: T
        init(_ value: T) { stored = value }
        var value: T { lock.withLock { stored } }
        func update(_ change: (inout T) -> Void) { lock.withLock { change(&stored) } }
    }

    private static func file(_ path: String, _ content: String) -> StudioSeedFile {
        StudioSeedFile(path: path, sha256: StudioSeedFile.digest(content), content: content)
    }

    private let launch = StudioJobLaunch(job: "job-1", generation: "g1", files: ["src/a.py", "src/new.py"],
                                         seed: [file("src/a.py", "print('a')\n"), file("src/new.py", "")])

    private func helper(report: URL) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.environment = [:]
        process.arguments = ["-IB", "-c", #"""
        import hashlib, json, os, signal, socket, struct, sys, tempfile
        signal.alarm(20)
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
        def entry(path, content):
            return {'path': path, 'sha256': hashlib.sha256(content.encode()).hexdigest(), 'content': content}
        start = recv()
        send({'kind': 'ready'})
        caller = {'job': start['job'], 'generation': start['generation'], 'session': 'agent-1', 'toolUse': 't1'}
        send({'kind': 'resolve', 'seq': 1, 'caller': caller})
        send({'kind': 'resolve', 'seq': 2, 'caller': dict(caller, toolUse='t2')})
        send({'kind': 'exported', 'outputs': [entry('src/a.py', 'outside'), entry('src/zzz.py', 'x')]})
        send({'kind': 'exported', 'outputs': [entry('src/a.py', "print('b')\n"), entry('src/new.py', 'n\n')]})
        answers = {}
        while len(answers) < 2:
            message = recv()
            answers[message['seq']] = message.get('assignment')
        report = sys.argv[1]
        handle = tempfile.NamedTemporaryFile(mode='w', dir=os.path.dirname(report), delete=False)
        try:
            with handle:
                json.dump({'start': start, 'answers': answers}, handle)
            os.replace(handle.name, report)
        except BaseException:
            os.unlink(handle.name)
            raise
        message = recv()
        assert message['kind'] == 'stop', message
        send({'kind': 'ended', 'reason': 'stopped'})
        """#, report.path]
        return process
    }

    @Test func startCarriesSeedResolvesOnlyWorkAndFiltersExports() async throws {
        let registry = StudioJobRegistry(grace: .seconds(2))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let report = directory.appendingPathComponent("report.json")
        let events = Box<[StudioJobEvent]>([])
        try await registry.start(launch, process: helper(report: report), resolve: { caller in
            caller.toolUse == "t1" ? "work" : "a1"
        }, events: { event in events.update { $0.append(event) } })
        do {
            try await checkReport(report, events: events)
        } catch {
            await registry.stopAll()
            throw error
        }
        await registry.stop(job: "job-1")
        // 범위 밖 경로가 섞인 반출은 버리고, 범위 안 반출만 사건으로 낸다.
        #expect(events.value.filter { if case .exported = $0 { true } else { false } }
                == [.exported(files: [Self.file("src/a.py", "print('b')\n"), Self.file("src/new.py", "n\n")])])
        #expect(events.value.last == .ended("stopped"))
    }

    private func checkReport(_ report: URL, events: Box<[StudioJobEvent]>) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while (try? Data(contentsOf: report)) == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [String: Any]
        let start = written?["start"] as? [String: Any]
        #expect(start?.keys.sorted() == ["files", "generation", "job", "kind", "seed"])
        #expect(start?["files"] as? [String] == launch.files)
        let seed = start?["seed"] as? [[String: String]]
        #expect(seed?.map { $0["path"] ?? "" } == ["src/a.py", "src/new.py"])
        #expect(seed?.first?["content"] == "print('a')\n" && seed?.first?["sha256"] == launch.seed[0].sha256)
        // 판별기 답이 `work`가 아니면 헬퍼에 null을 준다.
        let answers = written?["answers"] as? [String: Any]
        #expect(answers?["1"] as? String == "work" && answers?["2"] is NSNull)
        let settled = ContinuousClock.now + .seconds(5)
        while !events.value.contains(where: { if case .exported = $0 { true } else { false } }) && ContinuousClock.now < settled {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func invalidScopeOrSeedNeverStartsAProcess() async {
        let registry = StudioJobRegistry()
        let ok = [Self.file("src/a.py", "")]
        for bad in [StudioJobLaunch(job: "../x", generation: "g1", files: ["src/a.py"], seed: ok),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: [], seed: []),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: ["src", "src/a.py"],
                                    seed: [Self.file("src", ""), Self.file("src/a.py", "")]),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: ["src/A.py", "src/a.py"],
                                    seed: [Self.file("src/A.py", ""), Self.file("src/a.py", "")]),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: ["src/a.py", "src/b.py"], seed: ok),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: ["src/a.py"],
                                    seed: [StudioSeedFile(path: "src/a.py", sha256: StudioSeedFile.digest("x"), content: "")]),
                    StudioJobLaunch(job: "job-1", generation: "g1", files: ["src/a.py"],
                                    seed: [Self.file("src/a.py", String(repeating: "x", count: 512 * 1024 + 1))])] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            await #expect(throws: (any Error).self) { try await registry.start(bad, process: process, resolve: { _ in nil }) }
            #expect(process.processIdentifier == 0)
        }
    }
}
