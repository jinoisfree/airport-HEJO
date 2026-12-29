import Darwin
import Foundation
import Testing
@testable import HejoApp

struct RecallEgoDownloadTests {
    private func request(approved: Bool = true, verified: Bool = true,
                         expires: Date = Date().addingTimeInterval(60)) -> RecallEgoRequest {
        RecallEgoRequest(id: UUID(), space: "test", tab: "p2", approved: approved,
                         senderVerified: verified, expires: expires)
    }

    private func policy(_ directory: URL, allowed: Bool = true, ssd: Bool = true,
                        redirects: Bool = true) -> RecallEgoDownload.Policy {
        .init(serviceAllowed: allowed, temporarySSDVerified: ssd, redirectsBlocked: redirects,
              privateDirectory: directory, exportPage: "https://example.com/export",
              downloadAddress: "https://example.com/archive", button: "Download")
    }

    private func temporary(_ run: (URL) async throws -> Void) async throws {
        let manager = FileManager.default
        let canonical = try #require(realpath(manager.temporaryDirectory.path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        try await run(root)
        #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func blockedBeforeAnyRound() async throws {
        let error = RecallEgoDownload.Failure.unavailable
        await #expect(throws: error) { try await RecallEgoDownload.shared.download(request()) }
        try await temporary { root in
            let never: RecallEgoDownload.Round = { _ in Issue.record("unexpected round") }
            for denied in [policy(root, allowed: false), policy(root, ssd: false), policy(root, redirects: false)] {
                let driver = RecallEgoDownload(policy: denied, round: never)
                await #expect(throws: error) { try await driver.download(request()) }
            }
            let driver = RecallEgoDownload(policy: policy(root), round: never)
            for denied in [request(approved: false), request(verified: false), request(expires: .distantPast)] {
                await #expect(throws: error) { try await driver.download(denied) }
            }
        }
    }

    private func fixture(in directory: URL, body: String) throws -> URL {
        let url = directory.appendingPathComponent("fixture")
        try Data(("#!/bin/sh\nset -eu\n" + body).utf8).write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @Test func processReceivesOnlyStandardInput() async throws {
        try await temporary { root in
            let executable = try fixture(in: root, body: #"""
            test "$#" = 1
            test "$1" = nodejs
            test "$PWD" = "$TMPDIR"
            test -z "${NODE_OPTIONS-}"
            test "$(cat)" = 'const input = "sample";'
            echo discarded
            echo discarded >&2
            """#)
            defer { try? FileManager.default.removeItem(at: executable) }
            try await RecallEgoProcess(executable: executable, directory: root).run(#"const input = "sample";"#)
        }
    }

    @Test func processFailureRemovesStagingFile() async throws {
        try await temporary { root in
            let executable = try fixture(in: root, body: "cat >/dev/null\nexit 7")
            defer { try? FileManager.default.removeItem(at: executable) }
            let driver = RecallEgoDownload(policy: policy(root), executable: executable)
            let item = request()
            await #expect(throws: RecallEgoDownload.Failure.rejected) { try await driver.download(item) }
            await #expect(throws: RecallEgoDownload.Failure.duplicate) { try await driver.download(item) }
        }
    }

    @Test func processDeadlineEvenWithBlockedInput() async throws {
        try await temporary { root in
            let executable = try fixture(in: root, body: "trap '' TERM\nexec /bin/sleep 10")
            defer { try? FileManager.default.removeItem(at: executable) }
            let process = RecallEgoProcess(executable: executable, directory: root, timeout: .milliseconds(150))
            let start = ContinuousClock.now
            await #expect(throws: RecallEgoDownload.Failure.rejected) {
                try await process.run(String(repeating: "x", count: 64 << 10))
            }
            #expect(ContinuousClock.now - start < .seconds(5))
        }
    }

    @Test func exitWaitEndsEvenWhenProcessKeepsRunning() async throws {
        // 종료 신호 뒤에도 실행 중으로 보이는 상황을 재현한다.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { if child.isRunning { child.terminate() } }

        let start = ContinuousClock.now
        await RecallEgoProcess.waitForExitDuringGracePeriod(child)
        let elapsed = ContinuousClock.now - start
        #expect(elapsed >= .milliseconds(200))
        #expect(elapsed < .seconds(2))
        #expect(child.isRunning)
    }

    @Test func cancelInFlightRemovesStagingFile() async throws {
        try await temporary { root in
            let executable = try fixture(in: root, body: "cat >/dev/null\ntouch started\nexec /bin/sleep 10")
            let started = root.appendingPathComponent("started")
            defer { try? FileManager.default.removeItem(at: started) }
            let driver = RecallEgoDownload(policy: policy(root), executable: executable)
            let item = request()
            let operation = Task { try await driver.download(item) }
            let deadline = ContinuousClock.now + .seconds(3)
            while !FileManager.default.fileExists(atPath: started.path), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(FileManager.default.fileExists(atPath: started.path))
            operation.cancel()
            await #expect(throws: CancellationError.self) { try await operation.value }
            await #expect(throws: RecallEgoDownload.Failure.duplicate) { try await driver.download(item) }
            // 새 요청이 busy에 막히지 않고 실행 파일을 여는 단계까지 도달해야 한다.
            try FileManager.default.removeItem(at: executable)
            await #expect(throws: RecallEgoDownload.Failure.rejected) { try await driver.download(request()) }
        }
    }

    // Node에서 실제 라운드 스크립트를 실행한다. 브라우저 API는 합성 문서와 파일만 사용한다.
    private func synthetic(_ scenario: String, root: URL) -> RecallEgoDownload {
        RecallEgoDownload(policy: policy(root)) { script in
            let fixture = #"""
            const mode = "\#(scenario)";
            const assert = (await import("node:assert")).strict;
            const files = await import("node:fs/promises");
            const location = { href: "https://example.com/export" };
            const button = {innerText:"Download", checkVisibility:()=>true, closest:()=>null};
            const document = {
              querySelector: () => mode === "login",
              querySelectorAll: () => mode === "multiple" ? [button, button] : [button]
            };
            let waiting = false, clicked = false, deleted = false, finished = false, cancelled = false;
            const pageMock = {
              snapshot: async () => "",
              evaluate: async (fn, arg) => fn(arg),
              url: async () => location.href,
              waitForEvent: async event => {
                assert.equal(event,"download");
                waiting = true;
                if (mode === "timeout") throw Error();
                const payload = mode === "zip" ? Buffer.from([80,75,3,4,255]) :
                                mode === "html" ? "<html>" : "[]";
                await files.writeFile("fake", payload);
                if (mode === "large") await files.truncate("fake", (32<<20)+1);
                return {
                  url: () => mode === "redirect" ? "https://example.com/login" : "https://example.com/archive",
                  failure: async () => mode === "failed" ? "failed" : null,
                  cancel: async () => { cancelled = true; if (mode === "cancelFailure") throw Error(); },
                  path: async () => "fake",
                  delete: async () => { await files.unlink("fake"); deleted = true; if (mode === "cleanup") throw Error(); }
                };
              },
              click: async selector => {
                assert.equal(selector,'loc=role:button[name="Download"]');
                assert(waiting && !clicked);
                clicked = true;
                if (mode === "clickFailure" || mode === "cancelFailure") throw Error();
                if (mode === "navigate") location.href += "/login";
                return {popups:[]};
              }
            };
            const useTaskSpace = async name => {
              assert.equal(name, "test");
              return {
                tabs: async () => [{label: mode === "tab" ? "p1":"p2", active:true, openedBy:"unknown",
                                    url:location.href, targetId:"mock"}],
                page: label => { assert.equal(label,"p2"); return pageMock; },
                finish: async options => { assert.deepEqual(options,{keep:[]}); finished = true; }
              };
            };
            try {
              \#(script)
              assert(finished || (clicked && deleted));
            } catch {
              const before = ["login","multiple","tab"].includes(mode);
              assert.equal(clicked,!before);
              assert.equal(deleted,!before && mode !== "timeout");
              if (["clickFailure", "cancelFailure", "redirect", "failed"].includes(mode)) assert(cancelled);
              process.exitCode = 2;
            }
            """#
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["node", "--input-type=module"]
            process.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? ""]
            process.currentDirectoryURL = root
            let pipe = Pipe()
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            try pipe.fileHandleForWriting.write(contentsOf: Data(fixture.utf8))
            try pipe.fileHandleForWriting.close()
            process.waitUntilExit()
            #expect([0, 2].contains(process.terminationStatus))
            if process.terminationStatus != 0 { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    @Test(arguments: ["json", "zip"])
    func transfersOnce(_ format: String) async throws {
        try await temporary { root in
            let driver = synthetic(format, root: root)
            let item = request()
            let result = try await driver.download(item)
            #expect(result.format == format)
            #expect(result.data == (format == "json" ? Data("[]".utf8) : Data([80, 75, 3, 4, 255])))
            await #expect(throws: RecallEgoDownload.Failure.duplicate) { try await driver.download(item) }
        }
    }

    @Test(arguments: ["login", "multiple", "tab", "timeout", "redirect", "navigate", "failed", "large", "cleanup", "html",
                      "clickFailure", "cancelFailure"])
    func rejectsWithoutRetry(_ scenario: String) async throws {
        try await temporary { root in
            let driver = synthetic(scenario, root: root)
            let item = request()
            await #expect(throws: RecallEgoDownload.Failure.rejected) { try await driver.download(item) }
            await #expect(throws: RecallEgoDownload.Failure.duplicate) { try await driver.download(item) }
        }
    }
}
