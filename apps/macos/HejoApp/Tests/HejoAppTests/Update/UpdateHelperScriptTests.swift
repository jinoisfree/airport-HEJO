// 도우미 스크립트를 진짜 `/bin/sh`로 돌린다. 대상은 임시 폴더 안의 가짜 HEJO.app이고, PID는 이미 끝난 프로세스의 것이며,
// `open`은 받은 인자를 적고 그 번들의 가짜 실행 파일을 뒤에서 띄우는 가짜 스크립트다(진짜 앱을 열지 않는다).
// 가짜 실행 파일은 번들 안에 복사한 진짜 `/bin/sleep`(`stays`)이나 `/usr/bin/true`(`dies`)라서, 프로세스의 실행 파일 경로가
// 번들 안이다(도우미는 인자가 아니라 실행 파일 경로로 앱을 알아본다). 띄운 프로세스는 PID를 적어 두었다가 시험 끝에 모두 끝낸다.
// 경로에는 공백·작은따옴표·큰따옴표·`$`·`.`·`(1)`·`[a]`·`*`를 넣는다(패턴으로 해석되면 틀린다).
import Foundation
import Testing
@testable import HejoApp

@Suite struct UpdateHelperScriptTests {
    private static let fastTimings = HelperTimings(appExit: 3, liveness: 3)

    private struct Scene: Sendable {
        let root: URL
        let target: URL
        let newBundle: URL
        let workFolder: URL
        let openRecord: URL
        let pidRecord: URL
        let tools: URL
        var plan: HelperPlan

        enum Behaviour {
            case stays, dies

            /// 번들의 실행 파일로 복사할 진짜 프로그램. `sleep`은 인자 `60`을 받아 오래 자고, `true`는 곧 끝난다.
            var program: String { self == .stays ? "/bin/sleep" : "/usr/bin/true" }
        }

        /// 60초 자다가 끝나는 셸. TERM을 받으면 자던 자식도 끝내고 끝난다(고아 프로세스를 남기지 않는다).
        static let sleeper = "trap '/bin/kill $! 2>/dev/null; exit 0' TERM; /bin/sleep 60 & wait"

        static func make(newApp: Behaviour = .stays, oldApp: Behaviour = .stays) throws -> Scene {
            let root = try makeUpdateTestFolder("hejo helper 'q' \"d\" $x.*")
            let apps = root.appendingPathComponent("My Apps 'x' $HOME (1).[a]", isDirectory: true)
            let target = apps.appendingPathComponent("HEJO.app", isDirectory: true)
            let work = root.appendingPathComponent("hejo-update-\(UUID().uuidString) \"w\" $(x)", isDirectory: true)
            let newBundle = work.appendingPathComponent("extracted/HEJO.app", isDirectory: true)
            let tools = root.appendingPathComponent("tools $t 'q'", isDirectory: true)
            for (bundle, marker, behaviour) in [(target, "old", oldApp), (newBundle, "new", newApp)] {
                try makeBundle(at: bundle, marker: marker, behaviour: behaviour)
            }
            try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
            let plan = HelperPlan.make(
                target: target, newBundle: newBundle, workFolder: work, processID: try exitedPID(),
                currentBuild: "202601010000", newBuild: "202601020000")
            let scene = Scene(
                root: root, target: target, newBundle: newBundle, workFolder: work,
                openRecord: root.appendingPathComponent("opened 'list'.txt"), pidRecord: root.appendingPathComponent("pids.txt"),
                tools: tools, plan: plan)
            let record = "printf '%s\\n' \"$1\" >> \(HelperScript.shellQuote(scene.openRecord.path))"
            let launch = "\"$1/Contents/MacOS/HejoApp\" 60 </dev/null >/dev/null 2>&1 &\necho $! >> \(HelperScript.shellQuote(scene.pidRecord.path))"
            try scene.tool("open-ok", "\(record)\n\(launch)\nexit 0")
            try scene.tool("open-fail", "\(record)\nexit 1")
            try scene.tool("open-record-only", "\(record)\nexit 0")
            try scene.tool("codesign-ok", "exit 0")
            try scene.tool("codesign-fail", "exit 1")
            // 확인하는 척하며 옮겨 둔 새 번들을 지운다(그다음 이름 바꾸기가 실패하게).
            try scene.tool("codesign-vanish", "eval last=\\${$#}\n/bin/rm -rf \"$last\"\nexit 0")
            return scene
        }

        /// 가짜 번들: `Contents/Resources/marker.txt`와, 진짜 프로그램을 복사한 `Contents/MacOS/HejoApp`.
        /// (표지 파일은 `Resources` 안에 둔다. `Contents` 바로 아래의 파일은 codesign이 안쪽 코드 자리로 보아 번들 전체 서명 확인이 실패할 수 있다.)
        static func makeBundle(at bundle: URL, marker: String, behaviour: Behaviour) throws {
            try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: bundle.appendingPathComponent("Contents/Resources/marker.txt"))
            let exe = bundle.appendingPathComponent("Contents/MacOS/HejoApp")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: behaviour.program), to: exe)
            // 시스템 프로그램 사본은 원래 서명으로는 다른 자리에서 실행이 막힐 수 있어 임시 서명으로 바꾼다(그 파일만).
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--sign", "-", exe.path]
            sign.standardOutput = FileHandle.nullDevice
            sign.standardError = FileHandle.nullDevice
            try sign.run()
            sign.waitUntilExit()
        }

        /// 번들 전체에 서명할 수 있게 Info.plist를 넣는다(고정 인증서 시험용).
        static func addInfoPlist(to bundle: URL) throws {
            let plist: [String: Any] = ["CFBundleIdentifier": "app.hejo.HEJO", "CFBundleExecutable": "HejoApp", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        }

        func tool(_ name: String, _ body: String) throws {
            let url = tools.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func toolPath(_ name: String) -> String { tools.appendingPathComponent(name).path }

        var apps: URL { target.deletingLastPathComponent() }
        var marker: String? { Self.marker(of: target) }
        var backupMarker: String? { Self.marker(of: plan.backup) }
        static func marker(of bundle: URL) -> String? {
            (try? Data(contentsOf: bundle.appendingPathComponent("Contents/Resources/marker.txt"))).map { String(decoding: $0, as: UTF8.self) }
        }
        var opened: [String] {
            ((try? String(contentsOf: openRecord, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        var appsFolderEntries: [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: apps.path))?.sorted() ?? []
        }

        /// 이미 끝나고 거둬진 프로세스의 PID.
        static func exitedPID() throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try process.run()
            process.waitUntilExit()
            return process.processIdentifier
        }

        /// 그 번들의 실행 파일(복사한 `/bin/sleep`)을 진짜로 띄운다(그 번들에서 도는 앱). PID를 적어 두어 `cleanup`이 끝낸다.
        @discardableResult
        func startApp(in bundle: URL) throws -> Int32 {
            try start(executable: bundle.appendingPathComponent("Contents/MacOS/HejoApp").path, arguments: ["60"])
        }

        /// 실행 파일은 `/bin/sh`(그 아래 `/bin/sleep`)이고 인자에만 그 번들의 `Contents/MacOS/HejoApp` 경로가 들어간 미끼
        /// (그 경로를 인자로 받은 `tail`·`pgrep -f` 같은 무관한 도구 흉내). PID를 적어 두어 `cleanup`이 끝낸다.
        @discardableResult
        func startDecoy(mentioning bundle: URL) throws -> Int32 {
            try start(executable: "/bin/sh", arguments: ["-c", Self.sleeper, bundle.appendingPathComponent("Contents/MacOS/HejoApp").path])
        }

        private func start(executable: String, arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            let pid = process.processIdentifier
            let handle = try FileHandle(forWritingTo: pidRecordCreatingIfNeeded())
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(Data("\(pid)\n".utf8))
            return pid
        }

        private func pidRecordCreatingIfNeeded() throws -> URL {
            if !FileManager.default.fileExists(atPath: pidRecord.path) { try Data().write(to: pidRecord) }
            return pidRecord
        }

        static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

        /// 이 시험이 띄운 프로세스(`open` 가짜가 띄운 것, `startApp`·`startDecoy`)를 모두 끝낸다.
        func killLaunched() {
            let text = (try? String(contentsOf: pidRecord, encoding: .utf8)) ?? ""
            for pid in text.split(separator: "\n").compactMap({ Int32($0) }) where pid > 1 {
                kill(pid, SIGTERM)
            }
        }

        /// 이 시험이 띄운 프로세스 중 아직 살아 있는 수.
        var aliveLaunched: Int {
            let text = (try? String(contentsOf: pidRecord, encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { Int32($0) }.filter { $0 > 1 && kill($0, 0) == 0 }.count
        }

        func cleanup() {
            killLaunched()
            // 끝나기를 잠깐 기다린다(남은 프로세스가 지울 폴더를 붙잡지 않게).
            for _ in 0..<100 where aliveLaunched > 0 { usleep(20_000) }
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apps.path)
            try? FileManager.default.removeItem(at: root)
        }

        /// 스크립트를 쓰고 진짜 `/bin/sh`로 끝까지 돌린다. (종료 코드, 로그)
        func run(open: String = "open-ok", codesign: String = "codesign-ok") throws -> (Int32, String) {
            let tools = HelperTools(
                open: open.hasPrefix("/") ? open : toolPath(open),
                codesign: codesign.hasPrefix("/") ? codesign : toolPath(codesign), xattr: "/usr/bin/xattr")
            let script = root.appendingPathComponent("helper 'script'.sh")
            try Data(HelperScript.render(plan, tools: tools, timings: UpdateHelperScriptTests.fastTimings).utf8).write(to: script)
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

        /// 도우미의 함수 부분만 두고 그 뒤에 `call`을 붙여 진짜 `/bin/sh`로 돌린다. (종료 코드, 로그)
        func runFunctions(_ call: String, open: String) throws -> (Int32, String) {
            let rendered = HelperScript.render(plan, tools: HelperTools(
                open: toolPath(open), codesign: toolPath("codesign-ok"), xattr: "/usr/bin/xattr"),
                timings: UpdateHelperScriptTests.fastTimings)
            let functions = rendered.components(separatedBy: "log \"시작\"").first ?? ""
            let script = root.appendingPathComponent("functions only.sh")
            try Data((functions + call + "\n").utf8).write(to: script)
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

    private static let backupName = ".HEJO.app.old-202601010000"

    // 규칙: 새 앱이 살아 있으면 성공이다. 새 번들이 원래 자리에, 옛 번들은 숨은 백업으로 남고(도우미는 지우지 않는다),
    // 옮겨 둔 `.new-` 사본과 임시 폴더는 남지 않으며, 새 앱을 원래 경로로 한 번 연다. 로그에 경로가 없다.
    @Test func successKeepsBackupWhileNewAppStaysAlive() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let (status, log) = try scene.run()
        #expect(status == 0, Comment(rawValue: log))
        #expect(scene.marker == "new")
        #expect(scene.backupMarker == "old")
        #expect(scene.appsFolderEntries == [Self.backupName, "HEJO.app"])
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
        #expect(scene.opened == [scene.target.path])
        #expect(scene.aliveLaunched == 1, "새 앱이 살아 있다")
        #expect(log.contains("끝: 업데이트했다"))
        #expect(!log.contains(scene.root.path) && !log.contains("My Apps"), "로그에 경로를 남기지 않는다")
    }

    // 규칙: 새 앱이 열렸지만 곧 끝나면(실행 직후 죽는 빌드) 옛 번들을 되돌려 다시 열고, 새 번들은 남기지 않는다.
    @Test func newAppDyingRestoresOldBundle() throws {
        let scene = try Scene.make(newApp: .dies); defer { scene.cleanup() }
        let (status, log) = try scene.run()
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(scene.opened == [scene.target.path, scene.target.path], "새 앱 열기 1번 + 되돌린 앱 다시 열기 1번")
        #expect(log.contains("되돌리기: 새 앱이 실행되지 않았다"))
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
    }

    // 규칙: 시험 경로에는 공백·작은따옴표·`$`·`(1)`·`[a]`·`*`가 모두 들어간다(아래 시험들이 그 경로로 돈다).
    @Test func scenePathsContainShellSpecialCharacters() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        for piece in [" ", "'", "$", "(1)", "[a]", "*"] { #expect(scene.target.path.contains(piece), "\(piece)") }
    }

    // 규칙: 앱이 끝난 뒤 실행 파일이 설치된 번들의 `Contents/MacOS/` 안인 프로세스가 있으면(두 번째 실행) 아무것도 옮기지 않고
    // 그만둔다. 그 앱이 떠 있으므로 다시 열지 않는다.
    @Test func runningInstanceFromTargetAbortsWithoutMoving() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let pid = try scene.startApp(in: scene.target)
        let (status, log) = try scene.run()
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(scene.opened.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
        #expect(log.contains("다른 HEJO가 실행 중이라 그만뒀다"))
        #expect(Scene.isAlive(pid))
    }

    // 규칙: 인자에만 설치된 번들(또는 백업)의 `Contents/MacOS/` 경로가 들어간 무관한 프로세스(`pgrep -f`·`tail` 같은 것)는
    // 업데이트를 막지 않는다. 앱은 실행 파일 경로로만 알아본다.
    @Test func processMentioningTargetOnlyInArgumentsDoesNotStopUpdate() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let decoys = [try scene.startDecoy(mentioning: scene.target), try scene.startDecoy(mentioning: scene.plan.backup)]
        let (status, log) = try scene.run()
        #expect(status == 0, Comment(rawValue: log))
        #expect(scene.marker == "new")
        #expect(scene.backupMarker == "old")
        #expect(scene.opened == [scene.target.path])
        #expect(!log.contains("다른 HEJO가 실행 중"))
        #expect(decoys.allSatisfy(Scene.isAlive), "미끼는 도우미가 도는 내내 살아 있었다")
    }

    // 규칙: 바꿔 낀 뒤 새 앱을 열기 직전에 실행 파일이 옛 백업 경로 안인 프로세스가 보이면 되돌린다.
    // (지난 시도가 남긴 같은 이름의 백업에서 도는 프로세스: 도우미가 그 폴더를 지워도 프로세스는 그 경로로 남는다.)
    @Test func runningInstanceFromBackupRestores() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        try Scene.makeBundle(at: scene.plan.backup, marker: "stale", behaviour: .stays)
        try scene.startApp(in: scene.plan.backup)
        let (status, log) = try scene.run()
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(scene.opened == [scene.target.path], "새 앱은 열지 않고 되돌린 앱만 다시 연다")
        #expect(log.contains("되돌리기: 이전 앱이 실행 중이다"))
    }

    // 규칙: 옮겨 두기(복사)가 실패하면 설치된 앱은 그대로이고 `.new-` 사본도 남지 않는다.
    @Test func stagingFailureLeavesInstalledAppUntouched() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: scene.apps.path)
        let (status, log) = try scene.run()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scene.apps.path)
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(log.contains("새 번들을 옮겨 두지 못했다"))
        #expect(scene.opened == [scene.target.path], "이전 앱을 다시 연다")
    }

    // 규칙: 옮겨 둔 사본의 서명 확인이 실패하면 설치된 앱은 그대로이고(옮기지 않는다) 사본·임시 폴더는 남지 않는다.
    @Test func signatureFailureBeforeSwapLeavesInstalledAppUntouched() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let (status, log) = try scene.run(codesign: "codesign-fail")
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
        #expect(scene.opened == [scene.target.path])
        #expect(log.contains("새 앱 서명 확인 실패") && !log.contains("되돌리기"))
    }

    // 규칙: 진짜 `codesign --verify`도 서명 없는 가짜 번들을 거부하고, 그러면 설치된 앱은 그대로다.
    @Test func realCodesignRejectsUnsignedBundleBeforeSwap() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let (status, log) = try scene.run(codesign: "/usr/bin/codesign")
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
    }

    /// 새 번들을 임시 인증서로 서명하고, 지금 앱의 요구 사항(인증서 `pinned`)을 계획과 작업 폴더의 파일에 담은 장면.
    private static func pinnedScene(_ keys: TemporarySigningKeychain, signNewWith signer: String, pinned: String) throws -> Scene {
        var scene = try Scene.make()
        try Scene.addInfoPlist(to: scene.newBundle)
        try keys.sign(scene.newBundle, identity: signer)
        scene.plan.requirement = TemporarySigningKeychain.requirement(for: pinned)
        try scene.plan.writeRequirementFile()
        return scene
    }

    // 규칙: 지금 앱이 고정 인증서로 서명되어 있으면 도우미는 옮겨 둔 사본을 요구 사항 파일로 다시 확인한다
    // (`codesign --verify --deep --strict -R <파일>`). 같은 인증서로 서명한 새 앱은 통과해 바꿔 낀다.
    @Test(.enabled(if: TemporarySigningKeychain.toolsAvailable, "/usr/bin/openssl·security·codesign이 없어 임시 서명 인증서를 만들 수 없다"))
    func requirementFileAcceptsSameSigner() async throws {
        let keys = try await offThePool { try TemporarySigningKeychain() }
        defer { #expect(keys.cleanup(), "키체인 검색 목록이 그대로이고 임시 키체인이 남지 않는다") }
        let identity = try await offThePool { try keys.makeIdentity("HEJO Helper Test A \(UUID().uuidString.prefix(8))") }
        let scene = try await offThePool { try Self.pinnedScene(keys, signNewWith: identity, pinned: identity) }
        defer { scene.cleanup() }
        let requirementFile = try #require(scene.plan.requirementFile)
        #expect(try String(contentsOf: requirementFile, encoding: .utf8) == TemporarySigningKeychain.requirement(for: identity) + "\n")
        let (status, log) = try await offThePool { try scene.run(codesign: "/usr/bin/codesign") }
        #expect(status == 0, Comment(rawValue: log))
        #expect(scene.marker == "new")
        #expect(scene.backupMarker == "old")
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path), "요구 사항 파일도 작업 폴더와 함께 지운다")
        #expect(!log.contains("certificate leaf"), "요구 사항 글은 로그에 남지 않는다")
    }

    // 규칙: 다른 인증서로 서명한 새 앱은 요구 사항 확인에서 멈춘다. 이름 바꾸기 전이라 설치된 앱은 그대로이고(되돌리기 없음)
    // 사본·작업 폴더는 남지 않으며 설치된 앱을 다시 연다. 요구 사항 파일이 없어도 같은 자리에서 멈춘다.
    @Test(.enabled(if: TemporarySigningKeychain.toolsAvailable, "/usr/bin/openssl·security·codesign이 없어 임시 서명 인증서를 만들 수 없다"))
    func requirementFileRejectsOtherSignerBeforeSwap() async throws {
        let keys = try await offThePool { try TemporarySigningKeychain() }
        defer { #expect(keys.cleanup(), "키체인 검색 목록이 그대로이고 임시 키체인이 남지 않는다") }
        let tag = String(UUID().uuidString.prefix(8))
        let pinned = try await offThePool { try keys.makeIdentity("HEJO Helper Test A \(tag)") }
        let other = try await offThePool { try keys.makeIdentity("HEJO Helper Test B \(tag)") }
        let scene = try await offThePool { try Self.pinnedScene(keys, signNewWith: other, pinned: pinned) }
        defer { scene.cleanup() }
        let (status, log) = try await offThePool { try scene.run(codesign: "/usr/bin/codesign") }
        #expect(status == 1, Comment(rawValue: log))
        #expect(log.contains("새 앱의 서명한 곳이 지금 앱과 다르다") && !log.contains("되돌리기") && !log.contains("바꿔 끼우기"))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
        #expect(scene.opened == [scene.target.path], "설치된 앱을 다시 연다")

        let missing = try await offThePool { try Self.pinnedScene(keys, signNewWith: pinned, pinned: pinned) }
        defer { missing.cleanup() }
        try FileManager.default.removeItem(at: try #require(missing.plan.requirementFile))
        let (missingStatus, missingLog) = try await offThePool { try missing.run(codesign: "/usr/bin/codesign") }
        #expect(missingStatus == 1, Comment(rawValue: missingLog))
        #expect(missingLog.contains("서명 요구 사항 파일이 없다") && !missingLog.contains("바꿔 끼우기"))
        #expect(missing.marker == "old")
        #expect(missing.appsFolderEntries == ["HEJO.app"])
    }

    // 규칙: 지난 시도가 남긴 같은 이름의 숨은 백업·`.new-` 사본이 있어도 지우고 진행한다(백업은 이번 옛 번들이 된다).
    @Test func staleBackupAndStagedCopiesAreReplaced() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        for name in [Self.backupName, ".HEJO.app.new-202601020000"] {
            try FileManager.default.createDirectory(at: scene.apps.appendingPathComponent("\(name)/Contents"), withIntermediateDirectories: true)
        }
        let (status, log) = try scene.run()
        #expect(status == 0, Comment(rawValue: log))
        #expect(scene.marker == "new")
        #expect(scene.backupMarker == "old")
        #expect(scene.appsFolderEntries == [Self.backupName, "HEJO.app"])
    }

    // 규칙: 새 앱을 열지 못하면 옛 번들을 되돌린다(다시 열기를 시도한다).
    @Test func openFailureRestoresOldBundle() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let (status, log) = try scene.run(open: "open-fail")
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(scene.opened == [scene.target.path, scene.target.path], "새 앱 열기 1번 + 되돌린 앱 다시 열기 1번")
    }

    // 규칙: 새 번들이 없으면 옛 번들은 옮기지도 않고 그대로 다시 연다.
    @Test func missingNewBundleKeepsOldBundle() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        try FileManager.default.removeItem(at: scene.newBundle)
        let (status, log) = try scene.run()
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(scene.opened == [scene.target.path])
        #expect(!FileManager.default.fileExists(atPath: scene.workFolder.path))
    }

    // 규칙: 옛 번들을 옮긴 뒤 새 번들 넣기가 실패하면(사본이 사라짐) 옛 번들을 되돌린다.
    @Test func stagedCopyVanishingAfterBackupRestoresOldBundle() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let (status, log) = try scene.run(codesign: "codesign-vanish")
        #expect(status == 1, Comment(rawValue: log))
        #expect(scene.marker == "old")
        #expect(scene.appsFolderEntries == ["HEJO.app"])
        #expect(log.contains("되돌리기: 새 번들을 넣지 못했다"))
    }

    // 규칙: 되돌릴 때 설치된 자리에서 도는 프로세스가 있으면 그 번들을 지우지 않고 그대로 둔다(백업도 남긴다).
    @Test func restoreLeavesRunningTargetAlone() throws {
        // 바꿔 낀 뒤의 상태(새 번들이 자리에, 옛 번들은 백업)에서 설치된 자리의 실행 파일이 도는 중에 되돌리기만 부른다.
        let scene = try Scene.make(); defer { scene.cleanup() }
        try FileManager.default.moveItem(at: scene.target, to: scene.plan.backup)
        try FileManager.default.copyItem(at: scene.newBundle, to: scene.target)
        try scene.startApp(in: scene.target)
        let (status, restoreLog) = try scene.runFunctions("restore \"시험\"", open: "open-record-only")
        #expect(status == 2, Comment(rawValue: restoreLog))
        #expect(Scene.marker(of: scene.target) == "new", "실행 중인 자리는 지우지 않는다")
        #expect(Scene.marker(of: scene.plan.backup) == "old", "백업도 남는다")
        #expect(restoreLog.contains("설치된 앱이 실행 중이라 그대로 두었다"))
        #expect(scene.opened.isEmpty, "떠 있는 앱은 다시 열지 않는다")
    }

    // 규칙: 실패로 끝나는데 설치된 자리에 번들이 있고 거기서 도는 프로세스가 없으면 그 앱을 다시 연다
    // (되돌릴 백업이 없어 그만두는 경우도 앱이 하나도 떠 있지 않은 채로 끝나지 않는다).
    @Test func gaveUpWithInstalledAppIdleReopensIt() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let (status, log) = try scene.runFunctions("restore \"시험\"", open: "open-ok")
        #expect(status == 2, Comment(rawValue: log))
        #expect(log.contains("되돌릴 백업이 없어 그대로 두었다"))
        #expect(scene.marker == "old")
        #expect(scene.opened == [scene.target.path])
        #expect(scene.aliveLaunched == 1, "다시 연 앱이 떠 있다")
    }

    // 규칙: 다른 HEJO가 떠 있어 그만둘 때도, 그 앱이 그새 끝났다면 끝내기 전에 설치된 앱을 다시 연다.
    // (그만두기로 한 뒤 `finish`가 다시 확인한다: 떠 있는 동안은 열지 않고, 없으면 연다.)
    @Test func finishReopensOnlyWhenNothingRunsFromTarget() throws {
        let scene = try Scene.make(); defer { scene.cleanup() }
        let pid = try scene.startApp(in: scene.target)
        let (busyStatus, busyLog) = try scene.runFunctions("finish \"시험\" 1", open: "open-record-only")
        #expect(busyStatus == 1, Comment(rawValue: busyLog))
        #expect(scene.opened.isEmpty, "떠 있는 동안은 열지 않는다")
        kill(pid, SIGTERM)
        for _ in 0..<100 where Scene.isAlive(pid) { usleep(20_000) }
        let (idleStatus, idleLog) = try scene.runFunctions("finish \"시험\" 1", open: "open-record-only")
        #expect(idleStatus == 1, Comment(rawValue: idleLog))
        #expect(scene.opened == [scene.target.path], "그 앱이 끝났으면 다시 연다")
        let (okStatus, okLog) = try scene.runFunctions("finish \"시험\" 0", open: "open-record-only")
        #expect(okStatus == 0, Comment(rawValue: okLog))
        #expect(scene.opened == [scene.target.path], "성공으로 끝날 때는 열지 않는다")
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
