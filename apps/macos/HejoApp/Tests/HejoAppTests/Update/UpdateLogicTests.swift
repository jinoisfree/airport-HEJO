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

    // 규칙: 스크립트 글은 고정 틀 + 맨 위 변수 줄이다. 바뀌는 것은 따옴표 친 경로와 PID뿐이고, 인증 정보·환경 값은 들어가지 않는다.
    @Test func helperScriptIsFixedTemplateWithQuotedValues() {
        let plan = HelperPlan.make(
            target: URL(fileURLWithPath: "/tmp/A pp's/HEJO.app"), newBundle: URL(fileURLWithPath: "/tmp/w $x/extracted/HEJO.app"),
            workFolder: URL(fileURLWithPath: "/tmp/w $x"), processID: 321, currentBuild: "202601010000")
        #expect(plan.backup.path == "/tmp/A pp's/.HEJO.app.old-202601010000")
        let text = HelperScript.render(plan)
        let lines = text.components(separatedBy: "\n")
        #expect(lines.first == "#!/bin/sh")
        #expect(lines.contains("APP_PID=321"))
        #expect(lines.contains("WAIT_SECONDS=20"))
        #expect(lines.contains(#"TARGET='/tmp/A pp'\''s/HEJO.app'"#))
        #expect(lines.contains("NEW_APP='/tmp/w $x/extracted/HEJO.app'"))
        #expect(lines.contains(#"BACKUP='/tmp/A pp'\''s/.HEJO.app.old-202601010000'"#))
        #expect(lines.contains("OPEN_TOOL='/usr/bin/open'"))
        #expect(text.hasSuffix(HelperScript.body + "\n"))
        // 다른 계획으로 만들어도 본문은 같다(값은 변수 줄에만).
        let other = HelperScript.render(HelperPlan.make(
            target: URL(fileURLWithPath: "/x/HEJO.app"), newBundle: URL(fileURLWithPath: "/y/HEJO.app"),
            workFolder: URL(fileURLWithPath: "/y"), processID: 1, currentBuild: "1"))
        #expect(other.components(separatedBy: "\n\n").dropFirst() == text.components(separatedBy: "\n\n").dropFirst())
        for forbidden in ["tok_", "Cookie", "X-Hermes", "session", NSHomeDirectory()] { #expect(!text.contains(forbidden), "\(forbidden)") }
        #expect(!HelperScript.body.contains("@"), "본문에 치환 자리표시가 없다")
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
}
