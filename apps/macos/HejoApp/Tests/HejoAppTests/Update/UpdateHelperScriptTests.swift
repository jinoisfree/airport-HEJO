// 도우미 스크립트를 진짜 `/bin/sh`로 돌린다. 대상은 임시 폴더 안의 가짜 HEJO.app이고, PID는 이미 끝난 프로세스의 것이며,
// `open`은 받은 인자를 적기만 하는 가짜 스크립트다(진짜 앱을 열지 않는다). 경로에는 공백·작은따옴표·큰따옴표·`$`를 넣는다.
import Foundation
import Testing
@testable import HejoApp

@Suite struct UpdateHelperScriptTests {
    private struct Scene {
        let root: URL
        let target: URL
        let newBundle: URL
        let workFolder: URL
        let openRecord: URL
        let tools: URL

        static func make() throws -> Scene {
            let root = try makeUpdateTestFolder("hejo helper 'q' \"d\" $x")
            let apps = root.appendingPathComponent("My Apps 'x' $HOME", isDirectory: true)
            let target = apps.appendingPathComponent("HEJO.app", isDirectory: true)
            let work = root.appendingPathComponent("hejo-update-\(UUID().uuidString) \"w\" $(x)", isDirectory: true)
            let newBundle = work.appendingPathComponent("extracted/HEJO.app", isDirectory: true)
            let tools = root.appendingPathComponent("tools $t 'q'", isDirectory: true)
            for (bundle, marker) in [(target, "old"), (newBundle, "new")] {
                try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
                try Data(marker.utf8).write(to: bundle.appendingPathComponent("Contents/marker.txt"))
            }
            try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
            let scene = Scene(
                root: root, target: target, newBundle: newBundle, workFolder: work,
                openRecord: root.appendingPathComponent("opened 'list'.txt"), tools: tools)
            try scene.tool("open-ok", "printf '%s\\n' \"$1\" >> \(HelperScript.shellQuote(scene.openRecord.path))\nexit 0")
            try scene.tool("open-fail", "printf '%s\\n' \"$1\" >> \(HelperScript.shellQuote(scene.openRecord.path))\nexit 1")
            try scene.tool("codesign-ok", "exit 0")
            try scene.tool("codesign-fail", "exit 1")
            return scene
        }

        func tool(_ name: String, _ body: String) throws {
            let url = tools.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func toolPath(_ name: String) -> String { tools.appendingPathComponent(name).path }

        var marker: String? {
            (try? Data(contentsOf: target.appendingPathComponent("Contents/marker.txt"))).map { String(decoding: $0, as: UTF8.self) }
        }
        var opened: [String] {
            ((try? String(contentsOf: openRecord, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        var appsFolderEntries: [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path))?.sorted() ?? []
        }

        /// 이미 끝나고 거둬진 프로세스의 PID.
        static func exitedPID() throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try process.run()
            process.waitUntilExit()
            return process.processIdentifier
        }

        /// 스크립트를 쓰고 진짜 `/bin/sh`로 끝까지 돌린다. (종료 코드, 로그)
        func run(open: String = "open-ok", codesign: String = "codesign-ok") throws -> (Int32, String) {
            let plan = HelperPlan.make(
                target: target, newBundle: newBundle, workFolder: workFolder, processID: try Self.exitedPID(),
                currentBuild: "202601010000")
            let tools = HelperTools(
                open: open.hasPrefix("/") ? open : toolPath(open),
                codesign: codesign.hasPrefix("/") ? codesign : toolPath(codesign), xattr: "/usr/bin/xattr")
            let script = root.appendingPathComponent("helper 'script'.sh")
            try Data(HelperScript.render(plan, tools: tools).utf8).write(to: script)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path]
            process.environment = ["PATH": "/usr/bin:/bin"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let log = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: log, as: UTF8.self))
        }
    }

    // 규칙: 성공하면 새 번들만 원래 자리에 남고(숨은 백업 없음), 임시 폴더는 지워지며, 새 앱을 원래 경로로 연다. 로그에 경로가 없다.
    @Test func successfulSwapLeavesOnlyNewBundle() throws {
        let scene = try Scene.make(); defer { try? FileManager.default.removeItem(at: scene.root) }
        let (status, log) = try scene.run()
        #expect(status == 0, Comment(rawValue: log))
        #expect(scene.marker == "new")
        #expect(scene.appsFolderEntries == ["HEJO.app"], "옛 번들·백업이 남지 않는다")
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
        #expect(scene.opened == [scene.target.path])
        #expect(log.contains("끝: 업데이트했다"))
        #expect(!log.contains(scene.root.path) && !log.contains("My Apps"), "로그에 경로를 남기지 않는다")
    }

    // 규칙: 지난 실패가 남긴 숨은 백업이 있으면 지우고 진행한다(끝나면 새 번들만 남는다).
    @Test func staleBackupIsReplaced() throws {
        let scene = try Scene.make(); defer { try? FileManager.default.removeItem(at: scene.root) }
        let stale = scene.target.deletingLastPathComponent().appendingPathComponent(".HEJO.app.old-202601010000/Contents")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        let (status, log) = try scene.run()
        #expect(status == 0, Comment(rawValue: log))
        #expect(scene.marker == "new")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
    }

    // 규칙: 옮긴 뒤 서명 확인이 실패하면 옛 번들을 되돌려 다시 연다. 새 번들·백업·임시 폴더는 남지 않는다.
    @Test func signatureFailureAfterMoveRestoresOldBundle() throws {
        let scene = try Scene.make(); defer { try? FileManager.default.removeItem(at: scene.root) }
        let (status, log) = try scene.run(codesign: "codesign-fail")
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
        #expect(scene.opened == [scene.target.path])
        #expect(log.contains("되돌리기: 새 앱 서명 확인 실패"))
    }

    // 규칙: 진짜 `codesign --verify`도 서명 없는 가짜 번들을 거부하고, 그러면 옛 번들이 돌아온다.
    @Test func realCodesignRejectsUnsignedBundleAndRestores() throws {
        let scene = try Scene.make(); defer { try? FileManager.default.removeItem(at: scene.root) }
        let (status, log) = try scene.run(codesign: "/usr/bin/codesign")
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
    }

    // 규칙: 새 앱을 열지 못해도 옛 번들을 되돌린다(다시 열기를 시도한다).
    @Test func openFailureRestoresOldBundle() throws {
        let scene = try Scene.make(); defer { try? FileManager.default.removeItem(at: scene.root) }
        let (status, log) = try scene.run(open: "open-fail")
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(scene.opened == [scene.target.path, scene.target.path], "새 앱 열기 1번 + 되돌린 앱 다시 열기 1번")
    }

    // 규칙: 새 번들이 없으면 옛 번들은 옮기지도 않고 그대로 다시 연다.
    @Test func missingNewBundleKeepsOldBundle() throws {
        let scene = try Scene.make(); defer { try? FileManager.default.removeItem(at: scene.root) }
        try FileManager.default.removeItem(at: scene.newBundle)
        let (status, log) = try scene.run()
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(scene.opened == [scene.target.path])
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
    }

    // 규칙: 옮긴 뒤 새 번들 옮기기가 실패하면(새 번들이 사라짐) 옛 번들을 되돌린다.
    @Test func newBundleVanishingAfterBackupRestoresOldBundle() throws {
        let scene = try Scene.make(); defer { try? FileManager.default.removeItem(at: scene.root) }
        // 새 번들이 든 폴더를 쓰기 금지로 만들어, 옛 번들을 옮긴 다음 단계의 `mv`가 실패하게 한다.
        let extracted = scene.newBundle.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: extracted.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extracted.path) }
        let (status, log) = try scene.run()
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(log.contains("되돌리기: 새 번들을 옮기지 못했다"))
    }

    // 규칙: 떨어진 실행은 새 세션(다른 프로세스 그룹)에서 돌고, 환경 변수는 PATH만 넘기며, 출력은 로그 파일에 덧붙는다.
    // 도우미가 아닌 무해한 스크립트로 확인한다(아무것도 옮기거나 열지 않는다).
    @Test func detachedLauncherUsesOwnSessionMinimalEnvironmentAndLog() async throws {
        let root = try makeUpdateTestFolder("hejo launcher 'q' $x"); defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("probe 'script'.sh")
        let log = root.appendingPathComponent("Logs dir/update-helper.log")
        try Data("""
        #!/bin/sh
        echo "pgid=$(/bin/ps -o pgid= -p $$ | /usr/bin/tr -d ' ')"
        echo "names=$(/usr/bin/env | /usr/bin/cut -d= -f1 | /usr/bin/grep -v -e '^PWD$' -e '^SHLVL$' -e '^_$' -e '^OLDPWD$' | /usr/bin/sort | /usr/bin/tr '\\n' ',')"
        echo done
        """.utf8).write(to: script)
        try DetachedShellLauncher().launch(script: script, log: log)
        var text = ""
        for _ in 0..<200 {
            text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            if text.contains("done") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(text.contains("done"), Comment(rawValue: text))
        #expect(text.contains("names=PATH,"), Comment(rawValue: text))
        let pgid = text.split(separator: "\n").first { $0.hasPrefix("pgid=") }.flatMap { Int32($0.dropFirst(5)) }
        #expect(pgid != nil && pgid != getpgrp(), "도우미는 앱과 다른 프로세스 그룹에서 돈다")
    }
}
