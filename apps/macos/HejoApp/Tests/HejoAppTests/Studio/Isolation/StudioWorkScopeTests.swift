import Foundation
import StudioIPC
import Testing
@testable import StudioIsolation

/// 범위·seed·반출 형식과 상한. 규칙은 guest/executor.py(normalise, check_assignments, MAX_*)와 같다.
struct StudioWorkScopeTests {
    @Test func pathRulesMatchExecutor() {
        let segment128 = String(repeating: "a", count: 128)
        for good in ["a", "src/a.py", "a..b/c", "_x/-y/z.txt", Array(repeating: "d", count: 8).joined(separator: "/"),
                     segment128] {
            #expect(StudioWorkScope.isPath(good), "\(good)")
        }
        for bad in ["", "/a", "a/", "a//b", ".git/config", "a/../b", "a/./b", "..", "a\\b", "a b", "한글.py",
                    Array(repeating: "d", count: 9).joined(separator: "/"), segment128 + "a",
                    String(repeating: "ab/", count: 80) + "c"] {
            #expect(!StudioWorkScope.isPath(bad), "\(bad)")
        }
        #expect(StudioWorkScope.isTestPath("tests/test_a.py") && StudioWorkScope.isTestPath("test.py"))
        #expect(!StudioWorkScope.isTestPath("tests/a_test.py") && !StudioWorkScope.isTestPath("test-a.py"))
        #expect(!StudioWorkScope.isTestPath("test" + String(repeating: "x", count: 61) + ".py"))
    }

    @Test func filesRejectDuplicatesOverlapAndTooMany() {
        #expect(StudioWorkScope.validFiles(["src/a.py", "src/b.py"]))
        #expect(!StudioWorkScope.validFiles([]))
        #expect(!StudioWorkScope.validFiles(["src/A.py", "src/a.py"]))
        #expect(!StudioWorkScope.validFiles(["src", "src/a.py"]))
        #expect(!StudioWorkScope.validFiles(["SRC", "src/a.py"]))
        #expect(StudioWorkScope.validFiles((0..<64).map { "f\($0).py" }))
        #expect(!StudioWorkScope.validFiles((0..<65).map { "f\($0).py" }))
    }

    @Test func seedMustCoverEveryFileWithMatchingHashAndLimits() throws {
        let files = ["a.py", "b.py"]
        #expect(StudioWorkScope.validSeed([seedFile("a.py", "x"), seedFile("b.py", "")], files: files))
        #expect(!StudioWorkScope.validSeed([seedFile("a.py", "x")], files: files))
        #expect(!StudioWorkScope.validSeed([seedFile("a.py", "x"), seedFile("a.py", "x")], files: files))
        #expect(!StudioWorkScope.validSeed([seedFile("a.py", "x"), seedFile("c.py", "")], files: files))
        #expect(!StudioWorkScope.validSeed([StudioSeedFile(path: "a.py", sha256: digest("y"), content: "x"),
                                            seedFile("b.py", "")], files: files))
        // 파일 하나 512 KiB까지, 합계 8 MiB까지.
        let full = String(repeating: "x", count: 512 * 1024)
        #expect(StudioWorkScope.validSeed([seedFile("a.py", full), seedFile("b.py", "")], files: files))
        #expect(!StudioWorkScope.validSeed([seedFile("a.py", full + "x"), seedFile("b.py", "")], files: files))
        let sixteen = (0..<16).map { "f\($0).py" }
        #expect(StudioWorkScope.validSeed(sixteen.map { seedFile($0, full) }, files: sixteen))
        let seventeen = (0..<17).map { "f\($0).py" }
        #expect(!StudioWorkScope.validSeed(seventeen.map { seedFile($0, full) }, files: seventeen))
        // 8 MiB seed도 앱 통로 프레임 한 개에 들어간다.
        let start = StudioJobMessage.start(job: "job-1", generation: "g1", files: sixteen,
                                           seed: sixteen.map { seedFile($0, full) })
        var reader = StudioJobChannel.Reader()
        #expect(try reader.append(StudioJobChannel.frame(start)) == [start])
        // 형식이 틀린 start는 프레임이 되지 않는다.
        let bad = StudioJobMessage.start(job: "job-1", generation: "g1", files: files, seed: [seedFile("a.py", "x")])
        #expect(throws: StudioJobChannel.Failure.self) { try StudioJobChannel.frame(bad) }
    }

    @Test func exportedFramesCarryVerifiedFilesWithinLimits() throws {
        let ok = StudioJobMessage.exported(files: [seedFile("a.py", "x")])
        var reader = StudioJobChannel.Reader()
        #expect(try reader.append(StudioJobChannel.frame(ok)) == [ok])
        let half = String(repeating: "y", count: 512 * 1024)
        #expect(StudioWorkScope.validExport(["a", "b", "c"].map { seedFile($0, half) }))
        #expect(!StudioWorkScope.validExport(["a", "b", "c", "d"].map { seedFile($0, half) }))
        for bad in [[], [StudioSeedFile(path: "a.py", sha256: digest("z"), content: "x")],
                    [seedFile("a.py", "x"), seedFile("a.py", "x")], [seedFile("../a.py", "x")]] {
            #expect(throws: StudioJobChannel.Failure.self) { try StudioJobChannel.frame(.exported(files: bad)) }
        }
    }

    /// 실행기 canonical(json.dumps sort_keys, 공백 없음, ensure_ascii=False)과 같은 바이트.
    @Test func canonicalJSONMatchesPython() throws {
        let value = GuestValue.object(["b": .string("\"\\/\u{8}\u{c}\n\r\t\u{1}\u{1f}\u{7f}é😀"), "a": .list(["x", "y"]),
                                       "c": .object(["z": .string(""), "Z": .string("1")])])
        let swift = GuestValue.canonical(["v": value])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.environment = [:]
        process.arguments = ["-IB", "-c", """
        import json, sys
        value = {"v": {"b": "\\"\\\\/\\b\\f\\n\\r\\t\\u0001\\u001f\\u007f\\u00e9\\U0001F600", "a": ["x", "y"],
                       "c": {"z": "", "Z": "1"}}}
        sys.stdout.buffer.write(json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode())
        """]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let python = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(swift == python)
    }
}
