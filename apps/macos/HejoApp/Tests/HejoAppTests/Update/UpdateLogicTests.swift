// 업데이트의 순수 판단: 빌드 비교, 빌드 정보 글, 상태 글, 셸 따옴표, 도우미 스크립트 글, 설치 위치, 설치 기록, 임시 폴더 정리.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite struct UpdateLogicTests {
    // 규칙: 빌드는 1~12자리 숫자만 숫자로 본다. 서버 빌드가 클 때만 새것이고, 같거나 낮으면 아니다(되돌리지 않는다). 개발 빌드는 늘 아니다.
    @Test func buildComparisonNeverDowngrades() {
        #expect(UpdateVersioning.buildNumber("202601010000") == 202_601_010_000)
        #expect(UpdateVersioning.buildNumber("0") == 0)
        for bad in ["", "abc", "1.2", "-1", "1234567890123", " 12", "１２"] { #expect(UpdateVersioning.buildNumber(bad) == nil, "\(bad)") }
        let app = AppBuildInfo(version: "0.1.0", build: "202601010000")
        #expect(UpdateVersioning.isNewer(sampleRelease(build: "202601010001"), than: app))
        #expect(!UpdateVersioning.isNewer(sampleRelease(build: "202601010000"), than: app))
        #expect(!UpdateVersioning.isNewer(sampleRelease(build: "202512312359"), than: app))
        #expect(!UpdateVersioning.isNewer(sampleRelease(build: "latest"), than: app))
        // 숫자로 비교한다(글자 비교라면 "9" > "10").
        #expect(UpdateVersioning.isNewer(sampleRelease(build: "10"), than: AppBuildInfo(version: "", build: "9")))
        for dev in ["0", "dev", "", "a1b2c3d"] {
            #expect(!UpdateVersioning.isNewer(sampleRelease(build: "999999999999"), than: AppBuildInfo(version: "0.1.0", build: dev)))
        }
    }

    // 규칙: 정보 탭·메뉴 막대의 글은 Info.plist 한곳에서 나온다. 개발 빌드(0·숫자 아님)는 '개발 빌드'라고 보인다.
    @Test func buildInfoReadsInfoPlistAndLabelsDevelopmentBuilds() {
        let info = AppBuildInfo.read([
            "CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "202612121030", "HejoBuildCommit": "a1b2c3d",
        ])
        #expect(info == AppBuildInfo(version: "0.2.0", build: "202612121030", commit: "a1b2c3d"))
        #expect(!info.isDevelopment && info.buildText == "202612121030" && info.commitText == "a1b2c3d")
        #expect(info.menuLine == "HEJO 0.2.0 (빌드 202612121030)")

        let zero = AppBuildInfo.read(["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "0", "HejoBuildCommit": ""])
        #expect(zero.isDevelopment && zero.buildText == "개발 빌드" && zero.commitText == nil)
        #expect(zero.menuLine == "HEJO 0.2.0 (개발 빌드)")
        #expect(AppBuildInfo.read(["CFBundleVersion": "a1b2c3d"]).isDevelopment)
        let empty = AppBuildInfo.read(nil)
        #expect(empty.isDevelopment && empty.versionText == "개발 빌드" && empty.menuLine == "HEJO 개발 빌드 (개발 빌드)")
    }

    // 규칙: 정보 탭 상태 줄과 메뉴 항목 제목은 상태에서 나온다.
    @Test func stateTextsAndMenuTitles() {
        let r = sampleRelease(build: "202612121030")
        let cases: [(AppUpdateState, String, String, Bool)] = [
            (.idle, "확인 전", "업데이트 확인", true),
            (.checking, "확인 중", "업데이트 확인 중…", false),
            (.upToDate, "최신 버전", "업데이트 확인", true),
            (.available(r), "새 버전 0.2.0 (빌드 202612121030) 있음", "지금 업데이트 (0.2.0, 빌드 202612121030)", true),
            (.downloading(r, percent: 42), "받는 중 (42%)", "업데이트 받는 중 (42%)", false),
            (.ready(r), "설치 준비됨", "지금 업데이트 (0.2.0, 빌드 202612121030)", true),
            (.installing(r), "설치 중", "업데이트 설치 중…", false),
            (.failed("받은 파일의 SHA-256이 서버 정보와 달라요"), "실패: 받은 파일의 SHA-256이 서버 정보와 달라요", "업데이트 확인", true),
            (.cannotReplace(r, path: "/Volumes/Example/HEJO.app"), "이 위치에서는 자동으로 교체할 수 없어요", "이 위치에서는 자동으로 교체할 수 없어요", false),
            (.developmentBuild, "개발 빌드는 자동으로 업데이트하지 않아요", "업데이트 확인", false),
        ]
        for (state, status, menu, enabled) in cases {
            #expect(state.statusText == status)
            #expect(state.menuTitle == menu)
            #expect(state.menuEnabled == enabled, "\(state)")
        }
        #expect(AppUpdateState.cannotReplace(r, path: "/Volumes/Example/HEJO.app").detailText?.hasSuffix("/Volumes/Example/HEJO.app") == true)
        #expect(AppUpdateState.percent(written: 50, of: 200) == 25)
        #expect(AppUpdateState.percent(written: 500, of: 200) == 100)
        #expect(AppUpdateState.percent(written: 5, of: 0) == 0)
    }

    // 규칙: 셸 따옴표는 공백·작은따옴표·큰따옴표·`$`·역따옴표·줄바꿈을 그대로 한 낱말로 넘긴다(셸이 직접 확인한다).
    @Test func shellQuoteRoundTripsThroughShell() throws {
        let values = [
            "/tmp/plain", "/tmp/with space/HEJO.app", "/tmp/it's/HEJO.app", "/tmp/\"double\"/x", "/tmp/$HOME/$(echo nope)/x",
            "/tmp/`echo no`/x", "/tmp/back\\slash", "/tmp/new\nline", "'", "''", "",
        ]
        for value in values {
            let quoted = HelperScript.shellQuote(value)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "printf '%s' \(quoted)"]
            process.environment = ["PATH": "/usr/bin:/bin"]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(String(decoding: output, as: UTF8.self) == value, "\(value)")
        }
        #expect(HelperScript.shellQuote("a'b") == #"'a'\''b'"#)
    }

    // 규칙: 스크립트 글은 고정 틀 + 맨 위 변수 줄이다. 바뀌는 것은 따옴표 친 경로·숫자뿐이고, 인증 정보·환경 값은 들어가지 않는다.
    // 백업·옮겨 둘 사본은 지금 번들과 같은 폴더의 숨은 이름이다. 만든 스크립트는 `sh -n` 문법 검사를 통과한다.
    @Test func helperScriptIsFixedTemplateWithQuotedValues() throws {
        let plan = HelperPlan.make(
            target: URL(fileURLWithPath: "/tmp/A pp's/HEJO.app"), newBundle: URL(fileURLWithPath: "/tmp/w $x/extracted/HEJO.app"),
            workFolder: URL(fileURLWithPath: "/tmp/w $x"), processID: 321, currentBuild: "202601010000", newBuild: "202601020000")
        #expect(plan.backup.path == "/tmp/A pp's/.HEJO.app.old-202601010000")
        #expect(plan.staged.path == "/tmp/A pp's/.HEJO.app.new-202601020000")
        let text = HelperScript.render(plan)
        let lines = text.components(separatedBy: "\n")
        #expect(lines.first == "#!/bin/sh")
        #expect(lines.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
        #expect(lines.contains("APP_PID=321"))
        #expect(lines.contains("WAIT_SECONDS=20"))
        #expect(lines.contains("LIVENESS_SECONDS=15"))
        #expect(lines.contains(#"TARGET='/tmp/A pp'\''s/HEJO.app'"#))
        #expect(lines.contains("NEW_APP='/tmp/w $x/extracted/HEJO.app'"))
        #expect(lines.contains(#"STAGED='/tmp/A pp'\''s/.HEJO.app.new-202601020000'"#))
        #expect(lines.contains(#"BACKUP='/tmp/A pp'\''s/.HEJO.app.old-202601010000'"#))
        #expect(lines.contains("WORK_DIR='/tmp/w $x'"))
        #expect(lines.contains("OPEN_TOOL='/usr/bin/open'"))
        #expect(lines.contains("CODESIGN_TOOL='/usr/bin/codesign'"))
        #expect(lines.contains("XATTR_TOOL='/usr/bin/xattr'"))
        #expect(lines.contains("DITTO_TOOL='/usr/bin/ditto'"))
        #expect(lines.contains("REQUIREMENT_FILE=''"), "ad-hoc 앱은 요구 사항 파일 없이 돈다")
        #expect(text.hasSuffix(HelperScript.body + "\n"))
        // 도우미는 숨은 백업을 지우는 줄이 바꿔 끼우기 앞(지난 백업 치우기) 말고는 없다.
        let afterSwap = HelperScript.body.components(separatedBy: "log \"바꿔 끼우기\"").last ?? ""
        #expect(!afterSwap.contains("rm -rf \"$BACKUP\""), "바꿔 낀 뒤에는 백업을 지우지 않는다")
        // 다른 계획으로 만들어도 본문은 같다(값은 변수 줄에만).
        let other = HelperScript.render(HelperPlan.make(
            target: URL(fileURLWithPath: "/x/HEJO.app"), newBundle: URL(fileURLWithPath: "/y/HEJO.app"),
            workFolder: URL(fileURLWithPath: "/y"), processID: 1, currentBuild: "1", newBuild: "2"))
        #expect(other.components(separatedBy: "\n\n").dropFirst() == text.components(separatedBy: "\n\n").dropFirst())
        for forbidden in ["tok_", "Cookie", "X-Hermes", "session", NSHomeDirectory()] { #expect(!text.contains(forbidden), "\(forbidden)") }
        #expect(!HelperScript.body.contains("@"), "본문에 치환 자리표시가 없다")

        // 고약한 경로로 만들어도 `/bin/sh -n`이 통과한다(따옴표가 깨지지 않는다).
        // 요구 사항 글(따옴표·`$`가 든)은 스크립트에 들어가지 않고, 작업 폴더 안의 파일 경로만 따옴표 쳐 들어간다.
        let requirement = #"identifier "app.hejo.HEJO" and certificate leaf = H"0123456789abcdef0123456789abcdef01234567" $(x) 'q'"#
        let nasty = HelperPlan.make(
            target: URL(fileURLWithPath: "/tmp/a'b \"c\" $(d) `e` \\f\ng/HEJO.app"),
            newBundle: URL(fileURLWithPath: "/tmp/w'$x\"/extracted/HEJO.app"), workFolder: URL(fileURLWithPath: "/tmp/w'$x\""),
            processID: 7, currentBuild: "1", newBuild: "2", requirement: requirement)
        #expect(nasty.requirementFile?.path == "/tmp/w'$x\"/signing-requirement.txt")
        #expect(!HelperScript.render(nasty).contains("certificate leaf"))
        let tools = HelperTools(open: "/t/o'pen", codesign: "/t/co\"de", xattr: "/t/$x", ditto: "/t/`d`")
        for rendered in [text, HelperScript.render(nasty, tools: tools, timings: HelperTimings(appExit: 1, liveness: 2))] {
            let folder = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: folder) }
            let script = folder.appendingPathComponent("helper.sh")
            try Data(rendered.utf8).write(to: script)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-n", script.path]
            process.environment = ["PATH": "/usr/bin:/bin"]
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        // 고약한 값들도 변수 줄에서 셸이 원래 글자 그대로 읽는다.
        let header = HelperScript.render(nasty, tools: tools).components(separatedBy: "\n\n").first ?? ""
        let probe = header + "\nprintf '%s|' \"$TARGET\" \"$NEW_APP\" \"$STAGED\" \"$BACKUP\" \"$WORK_DIR\" \"$OPEN_TOOL\" \"$CODESIGN_TOOL\" \"$XATTR_TOOL\" \"$DITTO_TOOL\" \"$REQUIREMENT_FILE\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", probe]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let expected = [nasty.target.path, nasty.newBundle.path, nasty.staged.path, nasty.backup.path, nasty.workFolder.path,
                        tools.open, tools.codesign, tools.xattr, tools.ditto, nasty.requirementFile?.path ?? "-"].map { $0 + "|" }.joined()
        #expect(output == expected)
    }

    // 규칙: 요구 사항 파일은 작업 폴더 안에 600으로 글 그대로(+줄바꿈) 쓰이고, 설치 단계는 도우미를 띄우기 전에 쓴다.
    // 요구 사항이 없으면 파일을 만들지 않는다.
    @Test func requirementFileIsWrittenBeforeLaunch() throws {
        let folder = try makeUpdateTestFolder("hejo req 'q' $x"); defer { try? FileManager.default.removeItem(at: folder) }
        let requirement = #"identifier "app.hejo.HEJO" and certificate leaf = H"0123456789abcdef0123456789abcdef01234567""#
        let plan = HelperPlan.make(
            target: folder.appendingPathComponent("Apps/HEJO.app"), newBundle: folder.appendingPathComponent("extracted/HEJO.app"),
            workFolder: folder, processID: 1, currentBuild: "1", newBuild: "2", requirement: requirement)
        final class RecordingLauncher: HelperLaunching, @unchecked Sendable {
            var sawRequirement: String?
            let file: URL?
            init(file: URL?) { self.file = file }
            func launch(script: URL, log: URL) throws {
                sawRequirement = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            }
        }
        let launcher = RecordingLauncher(file: plan.requirementFile)
        try HelperInstaller(launcher: launcher, log: folder.appendingPathComponent("log.txt"))
            .start(plan, script: folder.appendingPathComponent("update-helper.sh"))
        #expect(launcher.sawRequirement == requirement + "\n", "도우미를 띄울 때 파일이 이미 있다")
        let file = try #require(plan.requirementFile)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        let script = try String(contentsOf: folder.appendingPathComponent("update-helper.sh"), encoding: .utf8)
        #expect(script.contains("REQUIREMENT_FILE=" + HelperScript.shellQuote(file.path)))
        #expect(!script.contains("certificate leaf"))

        let plain = HelperPlan.make(
            target: folder.appendingPathComponent("Apps/HEJO.app"), newBundle: folder.appendingPathComponent("extracted/HEJO.app"),
            workFolder: folder.appendingPathComponent("other", isDirectory: true), processID: 1, currentBuild: "1", newBuild: "2")
        #expect(plain.requirementFile == nil)
        try plain.writeRequirementFile()
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("other/signing-requirement.txt").path))
    }

    // 규칙: 번들이 아니거나, 앱 번역 위치이거나, 부모 폴더·번들에 쓸 수 없으면 바꿔 끼울 수 없다(경로는 결과에만 담긴다).
    @Test func installLocationNeedsWritableParentAndRealBundle() throws {
        let folder = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let apps = folder.appendingPathComponent("Apps")
        let bundle = apps.appendingPathComponent("HEJO.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        #expect(InstallLocation.check(bundle: bundle) == .replaceable)
        // 번들이 아닌 실행(개발 실행 파일).
        let binary = folder.appendingPathComponent("HejoApp")
        FileManager.default.createFile(atPath: binary.path, contents: Data())
        #expect(InstallLocation.check(bundle: binary) == .notReplaceable(path: binary.path))
        #expect(InstallLocation.check(bundle: apps.appendingPathComponent("Missing.app")) != .replaceable)
        // 번들에 쓸 수 없으면(다른 사용자 소유 등) 옛 번들을 지울 수 없다.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bundle.path)
        #expect(InstallLocation.check(bundle: bundle) == .notReplaceable(path: bundle.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundle.path)
        // 부모 폴더 읽기 전용.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: apps.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apps.path) }
        #expect(InstallLocation.check(bundle: bundle) == .notReplaceable(path: bundle.path))
    }

    // 규칙: 설치 기록은 버전·빌드만 담고 `hejo.settings.` 밖의 키 하나를 쓴다. 읽고 지울 수 있다.
    @Test func pendingMarkerRoundTrips() {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let marker = PendingUpdateMarker(defaults: defaults)
        #expect(marker.read() == nil)
        marker.record(.init(version: "0.2.0", build: "202612121030"))
        #expect(marker.read() == .init(version: "0.2.0", build: "202612121030"))
        #expect(defaults.dictionary(forKey: PendingUpdateMarker.key)?.keys.sorted() == ["build", "version"])
        let full = PendingUpdateMarker.Value(version: "0.2.0", build: "202612121030", backupName: ".HEJO.app.old-1", reported: true)
        marker.record(full)
        #expect(marker.read() == full)
        #expect(defaults.dictionary(forKey: PendingUpdateMarker.key)?.keys.sorted() == ["backup", "build", "reported", "version"])
        marker.clear()
        #expect(marker.read() == nil)
        #expect(SettingsKeys.all.contains(SettingsKeys.autoUpdate))
        #expect(SettingsStore(defaults: defaults, center: NotificationCenter()).autoUpdate, "기본은 켬")
    }

    // 규칙: 업데이트 폴더는 임시 폴더 아래 `hejo-update-`로 시작하고, 정리는 오래된 그 이름 폴더만 지운다.
    @Test func workspaceCreatesPrefixedFoldersAndSweepsOnlyStaleOnes() throws {
        let base = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: base) }
        let workspace = UpdateWorkspace(base: base)
        let fresh = try workspace.create()
        #expect(fresh.url.lastPathComponent.hasPrefix("hejo-update-"))
        #expect(fresh.archive.deletingLastPathComponent() == fresh.url && fresh.helperScript.deletingLastPathComponent() == fresh.url)
        let old = try workspace.create()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.url.path)
        let unrelated = base.appendingPathComponent("other-folder")
        try FileManager.default.createDirectory(at: unrelated, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: unrelated.path)
        workspace.sweep(olderThan: 600)
        #expect(FileManager.default.fileExists(atPath: fresh.url.path))
        #expect(!FileManager.default.fileExists(atPath: old.url.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    // 규칙: 번들 옆 정리는 그 폴더 바로 아래의 `.HEJO.app.new-*`(늘)와 `.HEJO.app.old-*`(남길 것 빼고)만 지우고,
    // 다른 이름은 건드리지 않으며, 심볼릭 링크는 링크만 지운다. 숨은 사본에서 떴으면 아무것도 지우지 않는다.
    @Test func bundleSiblingSweepRules() throws {
        let folder = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let apps = folder.appendingPathComponent("Apps", isDirectory: true)
        let outside = folder.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: outside.appendingPathComponent("inner.txt"))
        let names = ["HEJO.app", ".HEJO.app.old-1", ".HEJO.app.old-2", ".HEJO.app.new-3", ".HEJO.app.old-", ".HEJO.app.oldx",
                     "HEJO.app.old-4", "Other.app", ".Other.app.old-5"]
        for name in names {
            try FileManager.default.createDirectory(at: apps.appendingPathComponent("\(name)/Contents"), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: apps.appendingPathComponent(".HEJO.app.new-link"), withDestinationURL: outside)
        // 지울 이름의 폴더 안에 바깥을 가리키는 링크가 있어도 바깥은 그대로다.
        try FileManager.default.createSymbolicLink(
            at: apps.appendingPathComponent(".HEJO.app.old-2/Contents/out"), withDestinationURL: outside)

        let sweeper = BundleSiblingSweeper(bundle: apps.appendingPathComponent("HEJO.app"))
        #expect(sweeper.isBackupName(".HEJO.app.old-1") && !sweeper.isBackupName(".HEJO.app.old-") && !sweeper.isBackupName("../x"))
        let removed = sweeper.sweep(keeping: ".HEJO.app.old-1")
        #expect(removed == [".HEJO.app.new-3", ".HEJO.app.new-link", ".HEJO.app.old-2"])
        let left = try FileManager.default.contentsOfDirectory(atPath: apps.path).sorted()
        #expect(left == [".HEJO.app.old-", ".HEJO.app.old-1", ".HEJO.app.oldx", ".Other.app.old-5", "HEJO.app", "HEJO.app.old-4", "Other.app"])
        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("inner.txt").path))

        #expect(sweeper.sweep(keeping: nil) == [".HEJO.app.old-1"])

        let hidden = BundleSiblingSweeper(bundle: apps.appendingPathComponent(".HEJO.app.old-9"))
        try FileManager.default.createDirectory(at: apps.appendingPathComponent(".HEJO.app.new-7"), withIntermediateDirectories: true)
        #expect(hidden.isRunningFromHiddenCopy)
        #expect(hidden.sweep(keeping: nil).isEmpty)
        #expect(FileManager.default.fileExists(atPath: apps.appendingPathComponent(".HEJO.app.new-7").path))
    }

    // 규칙: 앱을 끝내면 사라질 것: 보내는 중, 통화 중, 또는 어느 주제·새 주제 카드·아티팩트·개발실이든 글이나 첨부(올리는 중 포함)가 있다.
    // 전달 상태만 남은 주제, 열기만 한 새 주제 카드, 고치지 않은 아티팩트는 아니다.
    // 자동 설치는 터미널·설정 창이 닫혀 있고 사라질 것이 없을 때만 한다.
    @Test func quietMomentNeedsEmptyDraftsAndClosedWindows() {
        var typed = TopicDraft()
        typed.text = "쓰던 글"
        var attached = TopicDraft()
        attached.attachments = [AttachmentChip(id: "a", name: "a.png", mime: "image/png", size: 1, kind: .image, state: .failed("x"))]
        var uploading = TopicDraft()
        uploading.attachments = [AttachmentChip(id: "b", name: "b.png", mime: "image/png", size: 1, kind: .image, state: .uploading)]
        func unsent(
            isSending: Bool = false, inCall: Bool = false, drafts: [TopicDraft] = [], newTopic: TopicStartCard? = nil,
            artifact: ArtifactEditDraft? = nil, newArtifact: String = "", inStudio: Bool = false
        ) -> Bool {
            AppUpdater.hasUnsentWork(
                isSending: isSending, inCall: inCall, drafts: drafts, newTopic: newTopic, artifact: artifact, newArtifact: newArtifact,
                inStudio: inStudio)
        }
        #expect(!unsent())
        #expect(!unsent(drafts: [TopicDraft(), TopicDraft()]))
        #expect(unsent(isSending: true))
        #expect(unsent(drafts: [TopicDraft(), typed]))
        #expect(unsent(drafts: [attached]))
        #expect(unsent(drafts: [uploading]))
        #expect(unsent(inCall: true))
        #expect(unsent(inStudio: true))

        var card = TopicStartCard(clientMessageID: "cmid_1")
        #expect(!unsent(newTopic: card))
        card.edit("쓰던 새 주제")
        #expect(unsent(newTopic: card))
        var artifact = ArtifactEditDraft(artifactID: "art_1", kind: .document, baseVersion: 1, original: "처음 글", text: "처음 글")
        #expect(!unsent(artifact: artifact))
        artifact.text = "고친 글"
        #expect(unsent(artifact: artifact))
        #expect(!unsent(newArtifact: " \n"))
        #expect(unsent(newArtifact: "표로 만들어 줘"))

        #expect(AppUpdater.isQuietMoment(terminalVisible: false, settingsVisible: false, unsentWork: false))
        #expect(!AppUpdater.isQuietMoment(terminalVisible: true, settingsVisible: false, unsentWork: false))
        #expect(!AppUpdater.isQuietMoment(terminalVisible: false, settingsVisible: true, unsentWork: false))
        #expect(!AppUpdater.isQuietMoment(terminalVisible: false, settingsVisible: false, unsentWork: true))
    }
}
