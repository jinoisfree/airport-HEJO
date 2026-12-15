import Darwin
import Foundation
import StudioIPC
import Testing
@testable import StudioIsolation

/// 앱 제어 채널 ↔ 실제 게스트 실행기(`scripts/studio/isolation/guest/executor.py`)의 호환 시험.
/// 실행기의 Executor·serve를 그대로 쓰고 리눅스 전용 부분(LinuxOps)만 프로세스 그룹으로 바꾼다(test_guest.py의 FakeOps와 같다).
/// 실제 VM·네트워크·키체인을 쓰지 않는다. 입력 해시(정규 JSON)·키 집합·step·응답 모양이 하나라도 어긋나면 실행기가 거절한다.
struct StudioExecutorWireTests {
    private static let script = #"""
    import importlib.util, os, sys, time
    signal_module = __import__("signal")
    signal_module.alarm(60)
    spec = importlib.util.spec_from_file_location("studio_executor", sys.argv[1])
    ex = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(ex)

    class Ops:
        def __init__(self):
            self.groups = set()
        def enter_agent(self):
            os.setpgid(0, 0)
        def started(self, pid):
            self.groups.add(pid)
        def agent_pids(self):
            alive = []
            for group in sorted(self.groups):
                try:
                    os.killpg(group, 0)
                    alive.append(group)
                except ProcessLookupError:
                    self.groups.discard(group)
                except PermissionError:
                    alive.append(group)
            return alive
        def kill_agent(self):
            for group in list(self.groups):
                try:
                    os.killpg(group, 9)
                except OSError:
                    pass
        def settle(self):
            deadline = time.monotonic() + 5
            while self.agent_pids() and time.monotonic() < deadline:
                self.kill_agent()
                time.sleep(0.02)
        def alive(self):
            return True, 0.1
        def identity(self):
            return {"uid": 100}

    ops = Ops()
    executor = ex.Executor(ops, work=sys.argv[2], python=sys.executable, run_timeout=30)
    ex.serve(executor, 0, 1, {"event": "ready", "executor": ex.VERSION, "identity": ops.identity()})
    """#

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[StudioSeedFile]] = []
        var value: [[StudioSeedFile]] { lock.withLock { stored } }
        func append(_ files: [StudioSeedFile]) { lock.withLock { stored.append(files) } }
    }

    private func executorPath() -> String {
        var root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        for _ in 0..<8 { root.deleteLastPathComponent() }
        return root.appendingPathComponent("scripts/studio/isolation/guest/executor.py").path
    }

    /// 실행기 하나를 띄워 제어 채널(앱 쪽 기술자)을 돌려준다.
    private func spawnExecutor(work: URL) throws -> (Process, Int32) {
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-IB", "-c", Self.script, executorPath(), work.path]
        process.environment = ["HOME": work.deletingLastPathComponent().path, "PATH": "/usr/bin:/bin"]
        process.standardInput = child
        process.standardOutput = child
        process.standardError = FileHandle.nullDevice
        try process.run()
        try child.close()
        return (process, pair[0])
    }

    @Test func appControlMatchesExecutorForConfigureSeedRunAndExport() async throws {
        let base = try shortTemporaryDirectory("hkex")
        defer { try? FileManager.default.removeItem(at: base) }
        let work = base.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        let (process, fd) = try spawnExecutor(work: work)
        defer { if process.isRunning { process.terminate() } }

        // 정규 JSON 해시가 맞는지 보려고 따옴표·역슬래시·슬래시·제어 문자·DEL·비ASCII·U+2028을 섞는다.
        let tricky = "name = \"값\" \\ / \t\u{1}\u{7f} 😀 \u{2028} end\n"
        let files = ["pkg/mod.py", "pkg/test_mod.py", "pkg/new.py", "pkg/data.txt"]
        let seed = [seedFile("pkg/mod.py", "VALUE = 1\n"), seedFile("pkg/test_mod.py", "import unittest\n"),
                    seedFile("pkg/new.py", ""), seedFile("pkg/data.txt", tricky)]
        let control = try StudioGuestControl(fd: fd)
        try await control.awaitReady(timeout: .seconds(20))
        try await control.configure(files: files)
        try await control.seed(seed)
        // 디스크의 실제 내용이 seed와 같다.
        #expect(try Data(contentsOf: work.appendingPathComponent("pkg/data.txt")) == Data(tricky.utf8))

        // 줄 상한(2 MiB)을 넘는 요청은 보내지 않고 bad_request이며 채널은 그대로 쓸 수 있다.
        let huge = String(repeating: "\u{1}", count: 400 * 1024)
        let refused = object(try await control.bound("write", fields: ["path": .string("pkg/new.py"),
                                                                       "content": .string(huge)]))
        #expect(refused["ok"] as? Bool == false && refused["reason"] as? String == "bad_request")

        let exports = Box()
        let guest = StudioJobGuest(control: control, files: Set(files), gate: { nil }) { exports.append($0) }
        let read = object(try await guest.perform(StudioGuestCall(operation: .read, assignment: "work", path: "pkg/data.txt")))
        #expect(read["ok"] as? Bool == true && read["content"] as? String == tricky)
        #expect(read["sha256"] as? String == seed[3].sha256)
        let test = """
        import unittest
        from mod import VALUE
        class T(unittest.TestCase):
            def test_value(self):
                self.assertEqual(VALUE, 1)
        """
        let written = object(try await guest.perform(StudioGuestCall(operation: .write, assignment: "work",
                                                                     path: "pkg/test_mod.py", content: test)))
        #expect(written["ok"] as? Bool == true && written["sha256"] as? String == digest(test))
        let listed = object(try await guest.perform(StudioGuestCall(operation: .list, assignment: "work")))
        #expect((listed["files"] as? [String: String])?["pkg/test_mod.py"] == digest(test))
        let ran = object(try await guest.perform(StudioGuestCall(operation: .run, assignment: "work", path: "pkg/test_mod.py")))
        #expect(ran["ok"] as? Bool == true && ran["exit_code"] as? Int == 0 && ran["test"] as? String == "pkg/test_mod.py")
        #expect(ran["argv"] == nil && ran["inputs"] == nil)
        let outside = object(try await guest.perform(StudioGuestCall(operation: .read, assignment: "work", path: "pkg/other.py")))
        #expect(outside["reason"] as? String == "path_not_assigned")
        let forged = object(try await guest.perform(StudioGuestCall(operation: .list, assignment: "other")))
        #expect(forged["reason"] as? String == "unknown_assignment")

        let exported = object(try await guest.perform(StudioGuestCall(operation: .export, assignment: "work")))
        #expect(exported["ok"] as? Bool == true)
        #expect(exported["files"] as? [String: String] == [
            "pkg/data.txt": seed[3].sha256, "pkg/mod.py": seed[0].sha256, "pkg/new.py": digest(""),
            "pkg/test_mod.py": digest(test)])
        #expect(!String(decoding: try JSONSerialization.data(withJSONObject: exported), as: UTF8.self).contains("VALUE"))
        #expect(exports.value == [[seed[3], seed[0], seed[2], seedFile("pkg/test_mod.py", test)]])
        // 반출은 한 번뿐이다. 그 뒤 배정은 닫힌다.
        let again = object(try await guest.perform(StudioGuestCall(operation: .write, assignment: "work",
                                                                   path: "pkg/mod.py", content: "x")))
        #expect(again["reason"] as? String == "revoked")
        _ = try await control.call("shutdown", timeout: .seconds(5))
        let deadline = ContinuousClock.now + .seconds(10)
        while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!process.isRunning)
    }

    /// 실행기가 configure를 거절하면(빈 /work가 아님) 시작이 멈추고 seed를 넣지 않는다.
    @Test func executorRefusalsStopStartup() async throws {
        let base = try shortTemporaryDirectory("hkex")
        defer { try? FileManager.default.removeItem(at: base) }
        let work = base.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        try Data("left".utf8).write(to: work.appendingPathComponent("stale.txt"))
        let (process, fd) = try spawnExecutor(work: work)
        defer { if process.isRunning { process.terminate() } }
        let control = try StudioGuestControl(fd: fd)
        try await control.awaitReady(timeout: .seconds(20))
        await #expect(throws: IsolationError.self) { try await control.configure(files: ["a.py"]) }
        process.terminate()
    }
}
