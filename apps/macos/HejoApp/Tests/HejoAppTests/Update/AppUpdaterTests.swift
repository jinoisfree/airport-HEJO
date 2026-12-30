// 업데이트 상태 기계. 서버·확인·설치·종료·시계는 모두 가짜이고, 임시 폴더만 시험마다 만든다.
// 실제 도우미 실행·앱 종료·/Applications 쓰기는 없다(설치는 `FakeInstaller`가 계획만 기록한다).
import AppKit
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite(.serialized) struct AppUpdaterTests {
    private let newer = sampleRelease(build: "202601020000")

    private func rig(
        releases: [Result<AppRelease?, Error>], downloads: [FakeReleaseSource.DownloadOutcome] = [], automatic: Bool = true,
        build: String = "202601010000", bundleName: String = "HEJO.app"
    ) throws -> (UpdaterRig, Box<Bool>, Box<Bool>, Box<[String]>) {
        let rig = try UpdaterRig(
            build: build, source: FakeReleaseSource(releases: releases, downloads: downloads), automatic: automatic, bundleName: bundleName)
        let connected = Box(true), quiet = Box(true), notices = Box<[String]>([])
        rig.wire(connected: connected, quiet: quiet, notices: notices)
        return (rig, connected, quiet, notices)
    }

    // 규칙: 개발 빌드는 확인하지 않고 예약도 하지 않는다.
    @Test func developmentBuildNeverChecks() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], build: "0")
        defer { rig.cleanup() }
        #expect(rig.updater.state == .developmentBuild)
        rig.updater.checkNow()
        rig.updater.connectionChanged(true)
        await settle(rounds: 20)
        #expect(rig.source.releaseCalls == 0)
        #expect(rig.sleeper.requested.isEmpty)
        #expect(!rig.updater.state.canCheck)
    }

    // 규칙: 같거나 낮은 빌드·게시 없음은 최신 버전. 자동을 끄면 새 빌드는 알려만 준다(받지 않는다).
    @Test func checkOutcomes() async throws {
        for (offered, expected) in [
            (sampleRelease(build: "202601010000"), AppUpdateState.upToDate),
            (sampleRelease(build: "202512310000"), .upToDate),
        ] {
            let (rig, _, _, _) = try rig(releases: [.success(offered)])
            rig.updater.checkNow()
            await rig.updater.waitUntilIdle()
            #expect(rig.updater.state == expected)
            #expect(rig.source.downloadBuilds.isEmpty)
            rig.cleanup()
        }
        let (none, _, _, _) = try rig(releases: [.success(nil)])
        none.updater.checkNow()
        await none.updater.waitUntilIdle()
        #expect(none.updater.state == .upToDate)
        none.cleanup()

        let (manual, _, _, _) = try rig(releases: [.success(newer)], automatic: false)
        defer { manual.cleanup() }
        manual.updater.checkNow()
        await manual.updater.waitUntilIdle()
        #expect(manual.updater.state == .available(newer))
        #expect(manual.source.downloadBuilds.isEmpty)
        #expect(manual.workFolders().isEmpty)
    }

    // 규칙: 연결되어 있지 않으면 확인하지 않는다(누르면 이유를 보인다). 확인 실패는 실패 상태다.
    @Test func notConnectedAndCheckFailure() async throws {
        let (rig, connected, _, _) = try rig(releases: [.failure(HejoError.connectionFailed(.timeout))])
        defer { rig.cleanup() }
        connected.value = false
        rig.updater.check(manual: false)
        #expect(rig.updater.state == .idle)
        rig.updater.checkNow()
        #expect(rig.updater.state == .failed("서버에 연결되어 있지 않아요"))
        #expect(rig.source.releaseCalls == 0)
        connected.value = true
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .failed("업데이트를 확인하지 못했어요 (서버에 연결할 수 없어요)"))
    }

    // 규칙: 한 번에 하나만 돈다(확인 중에 다시 눌러도 요청은 한 번).
    @Test func onlyOneOperationAtATime() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(nil)])
        defer { rig.cleanup() }
        #expect(rig.updater.check(manual: true))
        #expect(!rig.updater.check(manual: true))
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.source.releaseCalls == 1)
    }

    // 규칙: 자동 켬 + 터미널 닫힘 + 보내기 없음이면 받기 → 확인 → 설치 기록 → 도우미 시작 → 앱 종료.
    // 도우미 계획: 지금 번들 자리, 임시 폴더 안 새 번들, 옆의 숨은 백업, 지금 PID.
    @Test func automaticUpdateInstallsWhenQuiet() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .installing(newer))
        #expect(rig.source.downloadBuilds == ["202601020000"])
        #expect(rig.source.downloadLimits == [16])
        let file = try #require(rig.source.downloadFiles.first)
        #expect(file.deletingLastPathComponent().deletingLastPathComponent() == rig.workspaceBase)
        #expect(file.deletingLastPathComponent().lastPathComponent.hasPrefix("hejo-update-"))
        let plan = try #require(rig.installer.started.first)
        #expect(plan.processID == 4242)
        #expect(plan.target == rig.bundleURL)
        #expect(plan.backup == rig.bundleURL.deletingLastPathComponent().appendingPathComponent(".HEJO.app.old-202601010000"))
        #expect(plan.newBundle.path.hasPrefix(plan.workFolder.path + "/"))
        #expect(plan.workFolder == file.deletingLastPathComponent())
        #expect(plan.staged == rig.bundleURL.deletingLastPathComponent().appendingPathComponent(".HEJO.app.new-202601020000"))
        #expect(rig.marker.read() == .init(version: "0.2.0", build: "202601020000", backupName: ".HEJO.app.old-202601010000"))
        #expect(rig.terminator.count == 1)
    }

    // 규칙: 터미널 창이 보이거나 보내기·올리기 중이면 설치 준비됨에서 기다리고, 창이 닫히면(조용해지면) 설치한다.
    @Test func readyWaitsForTerminalToClose() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        quiet.value = false
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .ready(newer))
        #expect(rig.installer.started.isEmpty && rig.terminator.count == 0)
        await settle { !rig.sleeper.pendingDurations.isEmpty }
        #expect(rig.sleeper.pendingDurations == [UpdateLimits.readyRecheckInterval])
        rig.updater.terminalVisibilityChanged()
        #expect(rig.terminator.count == 0, "아직 창이 보인다")
        // 1분 뒤 다시 봐도 여전히 바쁘면 기다린다.
        rig.sleeper.fireNext()
        await settle { rig.sleeper.pendingDurations.count == 1 }
        #expect(rig.terminator.count == 0)
        quiet.value = true
        rig.updater.terminalVisibilityChanged()
        #expect(rig.updater.state == .installing(newer))
        #expect(rig.terminator.count == 1)
        #expect(rig.installer.started.count == 1)
    }

    // 규칙: 1분마다 다시 보는 것만으로도(창 닫힘 알림을 놓쳐도) 조용해지면 설치한다.
    @Test func readyRecheckInstallsWithoutVisibilityEvent() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        quiet.value = false
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        quiet.value = true
        await settle { !rig.sleeper.pendingDurations.isEmpty }
        rig.sleeper.fireNext()
        await settle { rig.terminator.count == 1 }
        #expect(rig.terminator.count == 1)
    }

    // 규칙: 자동을 끄면 아무것도 받지 않고, '지금 업데이트'를 누르면 터미널이 열려 있어도 받고 확인하고 설치한다.
    @Test func manualModeDownloadsAndInstallsOnClick() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))], automatic: false)
        defer { rig.cleanup() }
        quiet.value = false
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .available(newer))
        #expect(rig.updater.state.canUpdateNow)
        rig.updater.updateNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .installing(newer))
        #expect(rig.preparer.prepared.count == 1)
        #expect(rig.terminator.count == 1)
    }

    // 규칙: 자동을 켜면 알려 둔 새 빌드를 곧바로 받기 시작한다.
    @Test func turningAutomaticOnStartsDownload() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))], automatic: false)
        defer { rig.cleanup() }
        quiet.value = false
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        rig.updater.setAutomatic(true)
        await rig.updater.waitUntilIdle()
        #expect(rig.store.autoUpdate)
        #expect(rig.updater.state == .ready(newer))
    }

    // 규칙: 확인에 실패하면 임시 폴더를 지우고 지금 앱은 그대로 둔다(설치·종료 없음).
    @Test func verificationFailureCleansUp() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        rig.preparer.failure = .hashMismatch
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .failed("받은 파일의 SHA-256이 서버 정보와 달라요"))
        #expect(rig.workFolders().isEmpty)
        #expect(rig.installer.started.isEmpty && rig.terminator.count == 0 && rig.marker.read() == nil)
    }

    // 규칙: 받기 실패(상한 초과·연결)도 임시 폴더를 지운다. 서버 크기가 상한을 넘으면 받지 않는다.
    @Test func downloadFailuresCleanUp() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], downloads: [.failure(DownloadLimitExceeded(limit: 16))])
        defer { rig.cleanup() }
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .failed("업데이트를 받지 못했어요 (받은 파일의 크기가 서버 정보와 달라요)"))
        #expect(rig.workFolders().isEmpty)

        let huge = sampleRelease(build: "202601020000", size: 209_715_201)
        let (big, _, _, _) = try self.rig(releases: [.success(huge)])
        defer { big.cleanup() }
        big.updater.checkNow()
        await big.updater.waitUntilIdle()
        #expect(big.updater.state == .failed("서버의 업데이트 정보가 올바르지 않아요"))
        #expect(big.source.downloadBuilds.isEmpty && big.workFolders().isEmpty)
    }

    // 규칙: 409 app_release_changed면 빌드 정보를 한 번 다시 읽고 새 빌드로 처음부터 받는다. 두 번째 409는 실패.
    @Test func releaseChangedRetriesOnce() async throws {
        let changed = HejoError.conflict(.appReleaseChanged, ServerMessage(code: "app_release_changed"))
        let newest = sampleRelease(build: "202601030000", size: 8)
        let (rig, _, quiet, _) = try rig(
            releases: [.success(newer), .success(newest)], downloads: [.failure(changed), .bytes(Data(count: 8))])
        defer { rig.cleanup() }
        quiet.value = false
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.source.downloadBuilds == ["202601020000", "202601030000"])
        #expect(rig.source.releaseCalls == 2)
        #expect(rig.updater.state == .ready(newest))
        #expect(rig.workFolders().count == 1)

        let (twice, _, _, _) = try self.rig(
            releases: [.success(newer), .success(newest)], downloads: [.failure(changed), .failure(changed)])
        defer { twice.cleanup() }
        twice.updater.checkNow()
        await twice.updater.waitUntilIdle()
        #expect(twice.updater.state == .failed("업데이트를 받지 못했어요 (받는 동안 서버의 빌드가 또 바뀌었어요. 잠시 뒤 다시 확인해 주세요)"))
        #expect(twice.workFolders().isEmpty)

        // 다시 읽었더니 더는 새 빌드가 아니면 최신 버전.
        let (gone, _, _, _) = try self.rig(releases: [.success(newer), .success(nil)], downloads: [.failure(changed)])
        defer { gone.cleanup() }
        gone.updater.checkNow()
        await gone.updater.waitUntilIdle()
        #expect(gone.updater.state == .upToDate)
        #expect(gone.workFolders().isEmpty)
    }

    // 규칙: 바꿔 끼울 수 없는 위치면 받지 않고 그 상태(경로는 화면용)를 보인다.
    @Test func unwritableLocationDoesNotDownload() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        rig.installer.locationResult = .notReplaceable(path: "/Volumes/Example/HEJO.app")
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .cannotReplace(newer, path: "/Volumes/Example/HEJO.app"))
        #expect(rig.updater.state.statusText == "이 위치에서는 자동으로 교체할 수 없어요")
        #expect(rig.source.downloadBuilds.isEmpty)
    }

    // 규칙: 도우미를 시작하지 못하면 설치 기록을 지우고 임시 폴더를 지우며 앱을 끝내지 않는다.
    @Test func helperLaunchFailureKeepsAppRunning() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        rig.installer.startError = HelperLaunchError(code: 1)
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .failed("업데이트 도우미를 시작하지 못했어요"))
        #expect(rig.marker.read() == nil)
        #expect(rig.terminator.count == 0)
        #expect(rig.workFolders().isEmpty)
    }

    // 규칙: 준비해 둔 것과 같은 빌드를 다시 확인하면 다시 받지 않는다. 서버 빌드가 바뀌면 준비한 것을 버리고 새로 받는다.
    @Test func recheckWhileReadyReusesOrReplaces() async throws {
        let newest = sampleRelease(build: "202601030000", size: 8)
        let (rig, _, quiet, _) = try rig(
            releases: [.success(newer), .success(newer), .success(newest)], downloads: [.bytes(Data(count: 16)), .bytes(Data(count: 8))])
        defer { rig.cleanup() }
        quiet.value = false
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .ready(newer))
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .ready(newer))
        #expect(rig.source.downloadBuilds.count == 1)
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .ready(newest))
        #expect(rig.source.downloadBuilds == ["202601020000", "202601030000"])
        #expect(rig.workFolders().count == 1, "이전에 준비한 폴더는 지웠다")
    }

    // 규칙: 연결되면 30초 뒤 확인하고, 그 뒤 연결된 동안 6시간마다 확인한다. 끊기면 예약을 멈춘다.
    @Test func scheduleChecksAfterConnectAndEverySixHours() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(nil)])
        defer { rig.cleanup() }
        rig.updater.connectionChanged(true)
        await settle { !rig.sleeper.pendingDurations.isEmpty }
        #expect(rig.sleeper.pendingDurations == [.seconds(30)])
        #expect(rig.source.releaseCalls == 0)
        rig.sleeper.fireNext()
        await settle { rig.sleeper.pendingDurations == [.seconds(21_600)] }
        #expect(rig.source.releaseCalls == 1)
        #expect(rig.sleeper.pendingDurations == [.seconds(21_600)])
        rig.sleeper.fireNext()
        await settle { rig.source.releaseCalls == 2 && rig.sleeper.pendingDurations.count == 1 }
        #expect(rig.source.releaseCalls == 2)
        rig.updater.connectionChanged(false)
        await settle { rig.sleeper.pendingDurations.isEmpty }
        #expect(rig.sleeper.pendingDurations.isEmpty, "끊기면 기다리던 예약이 취소된다")
        // 다시 연결되면 처음처럼 30초부터.
        rig.updater.connectionChanged(true)
        await settle { !rig.sleeper.pendingDurations.isEmpty }
        #expect(rig.sleeper.pendingDurations == [.seconds(30)])
        rig.updater.connectionChanged(false)
    }

    // 규칙: 다음 실행에서 설치 기록의 빌드가 지금 빌드와 같으면 성공, 다르면 실패를 한 번 알리고 기록을 지운다.
    @Test func launchReportsPendingResultOnce() async throws {
        let (ok, _, _, okNotices) = try rig(releases: [], build: "202601020000")
        defer { ok.cleanup() }
        ok.marker.record(.init(version: "0.2.0", build: "202601020000"))
        ok.updater.launched()
        #expect(okNotices.value == ["HEJO 0.2.0 (빌드 202601020000)로 업데이트했어요"])
        #expect(ok.updater.lastResult == okNotices.value.first)
        #expect(ok.marker.read() == nil)
        ok.updater.launched()
        #expect(okNotices.value.count == 1, "한 번만")

        let (failed, _, _, failedNotices) = try rig(releases: [], build: "202601010000")
        defer { failed.cleanup() }
        failed.marker.record(.init(version: "0.2.0", build: "202601020000"))
        failed.updater.launched()
        #expect(failedNotices.value == ["업데이트하지 못했어요. 이전 버전을 그대로 쓰고 있어요"])
        #expect(failed.marker.read() == nil)
    }

    // 규칙: 받는 중 진행률은 줄지 않고 상태 줄에 보인다.
    @Test func progressIsMonotonic() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        quiet.value = false
        var seen: [Int] = []
        let subscription = rig.updater.$state.sink { state in
            if case .downloading(_, let percent) = state { seen.append(percent) }
        }
        defer { subscription.cancel() }
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        await settle(rounds: 20)
        #expect(seen.first == 0)
        #expect(seen == seen.sorted())
        #expect(seen.last == 100)
    }

    // 규칙: 메뉴 막대에는 누를 수 없는 버전 줄과, 상태를 따라 제목이 바뀌는 업데이트 항목이 붙는다.
    @Test func menuItemsFollowState() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], automatic: false)
        defer { rig.cleanup() }
        let items = UpdateMenuItems(updater: rig.updater)
        let menu = NSMenu()
        items.addItems(to: menu)
        #expect(menu.items.map(\.title) == ["", "HEJO 0.1.0 (빌드 202601010000)", "업데이트 확인"])
        #expect(menu.items[0].isSeparatorItem && !menu.items[1].isEnabled)
        let action = menu.items[2]
        #expect(items.validateMenuItem(action))
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(action.title == "지금 업데이트 (0.2.0, 빌드 202601020000)")
        #expect(items.validateMenuItem(action))
    }

    // 규칙: 새 빌드로 뜨면 그 업데이트의 숨은 백업은 서버에 처음 연결될 때까지 남고, 연결되면 지워진다.
    // 시작할 때 `.HEJO.app.new-*`는 늘, 다른 `.HEJO.app.old-*`는 지운다. 다른 이름은 건드리지 않고, 심볼릭 링크는 링크만 지운다.
    @Test func backupKeptUntilFirstConnectionThenDeleted() async throws {
        let (rig, _, _, notices) = try rig(releases: [.success(nil)], build: "202601020000")
        defer { rig.cleanup() }
        let pending = ".HEJO.app.old-202601010000"
        for name in ["HEJO.app", pending, ".HEJO.app.old-202512010000", ".HEJO.app.new-202601020000", ".HEJO.app.new-1",
                     "Other.app", ".HEJO.app.older", "HEJO.app.old-1", ".HEJO.app.old-"] {
            try rig.makeSibling(name)
        }
        let outside = rig.folder.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outside.appendingPathComponent("file.txt"))
        try FileManager.default.createSymbolicLink(
            at: rig.bundleURL.deletingLastPathComponent().appendingPathComponent(".HEJO.app.old-link"), withDestinationURL: outside)
        rig.marker.record(.init(version: "0.2.0", build: "202601020000", backupName: pending))

        rig.updater.launched()
        await rig.updater.waitUntilIdle()
        #expect(notices.value == ["HEJO 0.2.0 (빌드 202601020000)로 업데이트했어요"])
        #expect(rig.appsEntries() == [".HEJO.app.old-", pending, ".HEJO.app.older", "HEJO.app", "HEJO.app.old-1", "Other.app"])
        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("file.txt").path), "링크가 가리키던 곳은 그대로")
        #expect(rig.updater.unconfirmedBackup == pending)
        #expect(rig.marker.read()?.reported == true, "연결 전에는 설치 기록이 남는다")

        // 연결 전에 다시 떠도 백업은 남고, 결과는 다시 알리지 않는다.
        rig.updater.launched()
        await rig.updater.waitUntilIdle()
        #expect(notices.value.count == 1)
        #expect(rig.appsEntries().contains(pending))

        rig.updater.connectionChanged(true)
        await rig.updater.waitUntilIdle()
        #expect(rig.appsEntries() == [".HEJO.app.old-", ".HEJO.app.older", "HEJO.app", "HEJO.app.old-1", "Other.app"])
        #expect(rig.marker.read() == nil)
        #expect(rig.updater.unconfirmedBackup == nil)
        rig.updater.connectionChanged(false)
    }

    // 규칙: 업데이트에 실패해 이전 빌드로 떴으면 결과를 알리고 기록을 지우며, 숨은 사본을 모두 치운다.
    @Test func failedUpdateLaunchSweepsAllHiddenCopies() async throws {
        let (rig, _, _, notices) = try rig(releases: [], build: "202601010000")
        defer { rig.cleanup() }
        for name in ["HEJO.app", ".HEJO.app.old-202512010000", ".HEJO.app.new-202601020000"] { try rig.makeSibling(name) }
        rig.marker.record(.init(version: "0.2.0", build: "202601020000", backupName: ".HEJO.app.old-202601010000"))
        rig.updater.launched()
        await rig.updater.waitUntilIdle()
        #expect(notices.value == ["업데이트하지 못했어요. 이전 버전을 그대로 쓰고 있어요"])
        #expect(rig.appsEntries() == ["HEJO.app"])
        #expect(rig.marker.read() == nil && rig.updater.unconfirmedBackup == nil)
    }

    // 규칙: 숨은 백업 자체에서 떴으면 아무것도 치우지 않고 설치 기록도 건드리지 않는다.
    @Test func launchFromHiddenBackupSweepsNothing() async throws {
        let (rig, _, _, notices) = try rig(releases: [], build: "202601010000", bundleName: ".HEJO.app.old-202601010000")
        defer { rig.cleanup() }
        for name in ["HEJO.app", ".HEJO.app.old-202601010000", ".HEJO.app.old-1", ".HEJO.app.new-2"] { try rig.makeSibling(name) }
        rig.marker.record(.init(version: "0.2.0", build: "202601020000", backupName: ".HEJO.app.old-202601010000"))
        rig.updater.launched()
        rig.updater.connectionChanged(true)
        await rig.updater.waitUntilIdle()
        #expect(rig.appsEntries() == [".HEJO.app.new-2", ".HEJO.app.old-1", ".HEJO.app.old-202601010000", "HEJO.app"])
        #expect(notices.value.isEmpty)
        #expect(rig.marker.read() != nil)
        rig.updater.connectionChanged(false)
    }

    // 규칙: 끝내기를 요청하고 30초가 지나도 앱이 살아 있으면 설치 기록을 지우고 실패를 보이며 다시 확인할 수 있다.
    @Test func stuckInstallingRecoversAfterQuitTimeout() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16)), .bytes(Data(count: 16))])
        defer { rig.cleanup() }
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .installing(newer))
        #expect(rig.terminator.count == 1)
        await settle { rig.sleeper.pendingDurations.contains(UpdateLimits.quitTimeout) }
        #expect(rig.sleeper.fire(UpdateLimits.quitTimeout))
        await settle { rig.updater.state != .installing(newer) }
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .failed("앱이 끝나지 않아 업데이트하지 못했어요. 다시 시도해 주세요"))
        #expect(rig.marker.read() == nil)
        #expect(rig.workFolders().isEmpty, "도우미가 그만둔 임시 폴더는 남지 않는다")
        #expect(rig.updater.state.canCheck && rig.updater.state.menuEnabled)
        // 다시 확인하면 처음부터 받는다(준비한 것이 남아 있다고 착각하지 않는다).
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.source.downloadBuilds.count == 2)
        #expect(rig.terminator.count == 2)
    }

    // 규칙: 보내기·올리기 중이거나 쓰던 글이 있을 때 '지금 업데이트'를 누르면 먼저 묻고, 취소하면 끝내지 않는다.
    @Test func manualUpdateAsksWhenWorkWouldBeLost() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))], automatic: false)
        defer { rig.cleanup() }
        quiet.value = false
        let answers = Box<[Bool]>([false, true])
        let asked = Box<[String]>([])
        rig.updater.hasUnsentWork = { true }
        rig.updater.confirm = { title, message, confirmTitle in
            asked.value.append("\(title)|\(message)|\(confirmTitle)")
            return answers.value.removeFirst()
        }
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        rig.updater.updateNow()
        await rig.updater.waitUntilIdle()
        await settle { asked.value.count == 1 }
        await settle(rounds: 5)
        #expect(asked.value == ["지금 업데이트할까요?|보내는 중이거나 쓰던 글이 있어요. 지금 업데이트하면 사라져요.|업데이트"])
        #expect(rig.updater.state == .ready(newer), "취소하면 준비됨에 머문다")
        #expect(rig.terminator.count == 0 && rig.installer.started.isEmpty && rig.marker.read() == nil)
        rig.updater.updateNow()
        await settle { rig.terminator.count == 1 }
        #expect(asked.value.count == 2)
        #expect(rig.updater.state == .installing(newer))
    }

    // 규칙: 사라질 것이 없으면 묻지 않고 바로 설치한다.
    @Test func manualUpdateWithoutUnsentWorkDoesNotAsk() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))], automatic: false)
        defer { rig.cleanup() }
        quiet.value = false
        let asked = Box(0)
        rig.updater.confirm = { _, _, _ in asked.value += 1; return false }
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        rig.updater.updateNow()
        await rig.updater.waitUntilIdle()
        #expect(asked.value == 0 && rig.terminator.count == 1)
    }

    // 규칙: 1분 다시 보기가 확인 도중에 와도 다시 보기는 멈추지 않고, 확인이 끝나면(실패해도) 자동 설치를 다시 판단한다.
    @Test func readyWatchSurvivesTickDuringCheck() async throws {
        let (rig, _, quiet, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        quiet.value = false
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .ready(newer))
        await settle { rig.sleeper.pendingDurations == [UpdateLimits.readyRecheckInterval] }
        let gated = GatedReleaseSource()
        rig.updater.source = { gated }
        rig.updater.checkNow()
        await settle { gated.isWaiting }
        #expect(rig.updater.state == .checking)
        #expect(rig.sleeper.fire(UpdateLimits.readyRecheckInterval))
        await settle { rig.sleeper.pendingDurations == [UpdateLimits.readyRecheckInterval] }
        #expect(rig.sleeper.pendingDurations == [UpdateLimits.readyRecheckInterval], "확인 중에 온 1분 다시 보기 뒤에도 계속 본다")
        gated.open(.failure(HejoError.connectionFailed(.timeout)))
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .ready(newer))
        #expect(rig.terminator.count == 0)
        quiet.value = true
        #expect(rig.sleeper.fire(UpdateLimits.readyRecheckInterval))
        await settle { rig.terminator.count == 1 }
        #expect(rig.updater.state == .installing(newer))

        // 확인이 실패로 끝날 때 이미 조용하면 그 자리에서 설치한다.
        let (other, _, otherQuiet, _) = try self.rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { other.cleanup() }
        otherQuiet.value = false
        other.updater.checkNow()
        await other.updater.waitUntilIdle()
        let gate2 = GatedReleaseSource()
        other.updater.source = { gate2 }
        other.updater.checkNow()
        await settle { gate2.isWaiting }
        otherQuiet.value = true
        gate2.open(.failure(HejoError.connectionFailed(.timeout)))
        await other.updater.waitUntilIdle()
        #expect(other.terminator.count == 1)
    }

    // 규칙: 확인에 실패한 게시(빌드·SHA-256)는 이 실행 동안 예약 확인으로 다시 받지 않는다. 누르면 다시 받는다.
    @Test func failedReleaseIsNotDownloadedAgainAutomatically() async throws {
        let (rig, _, _, _) = try rig(
            releases: [.success(newer)], downloads: [.bytes(Data(count: 16)), .bytes(Data(count: 16)), .bytes(Data(count: 16))])
        defer { rig.cleanup() }
        rig.preparer.failure = .hashMismatch
        rig.updater.check(manual: false)
        await rig.updater.waitUntilIdle()
        #expect(rig.source.downloadBuilds.count == 1)
        rig.updater.check(manual: false)
        await rig.updater.waitUntilIdle()
        #expect(rig.source.downloadBuilds.count == 1, "같은 빌드·해시는 다시 받지 않는다")
        #expect(rig.updater.state == .failed("받은 파일의 SHA-256이 서버 정보와 달라요"))
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.source.downloadBuilds.count == 2, "누르면 다시 받는다")
        // 해시가 바뀐 같은 빌드(다시 게시)는 자동으로 받는다.
        rig.source.replaceReleases([.success(sampleRelease(build: "202601020000", sha256: String(repeating: "1", count: 64)))])
        rig.updater.check(manual: false)
        await rig.updater.waitUntilIdle()
        #expect(rig.source.downloadBuilds.count == 3)
    }

    // 규칙: 임시 폴더 지우기는 메인 스레드 밖에서 한다.
    @Test func folderRemovalRunsOffMainThread() async throws {
        let (rig, _, _, _) = try rig(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))])
        defer { rig.cleanup() }
        rig.preparer.failure = .hashMismatch
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.workFolders().isEmpty)
        #expect(!rig.remover.calls.isEmpty)
        #expect(rig.remover.calls.allSatisfy { !$0.onMain })
    }
}

/// 실제 터미널 창에 이은 자동 설치. 조용한지는 앱이 스스로 판단한다(`canInstallQuietly`를 바꾸지 않는다).
@Suite(.serialized, .oneWindow) @MainActor struct UnsentWorkUpdateTests {
    enum Work: CaseIterable { case call, newTopic, artifact, newArtifact, studio, studioCard, hubDraft, hubMessage, hubAnswer }

    /// 앱을 끝내면 사라질 것 하나를 만들고, 그것을 없애는 동작을 돌려준다.
    private func begin(_ work: Work, in model: TerminalModel) async -> @MainActor () -> Void {
        switch work {
        case .call:
            let server = FakeVoiceServer()
            let gate = VoiceTestGate()
            server.checkGate = gate
            model.voiceCall.update(context: VoiceCallContext(
                connectionID: UUID(), serverKey: "server-1", head: "default", projectID: "proj_a", server: server))
            model.voiceCall.start()
            return {
                model.voiceCall.hangUp()
                gate.open()
            }
        case .newTopic:
            model.overlay = .newTopic
            model.setTopicStartText("쓰던 새 주제")
            return { model.overlay = nil }
        case .artifact:
            model.artifacts.editing = ArtifactEditDraft(
                artifactID: "art_1", kind: .document, baseVersion: 1, original: "처음 글", text: "고친 글")
            return { model.artifacts.editing = nil }
        case .newArtifact:
            model.artifactScreen.create.text = "표로 만들어 줘"
            return { model.artifactScreen.create = ArtifactCreateDraft() }
        case .hubDraft:
            let hub = DevHub(work: model.hubWork)
            hub.selected = "demo/a"
            hub.draft = "쓰던 지시"
            return { model.hubWork.drafts.removeAll() }
        case .hubMessage:
            model.hubWork.pending.insert("demo/a")
            return { model.hubWork.pending.removeAll() }
        case .hubAnswer:
            model.hubWork.answering = true
            return { model.hubWork.answering = false }
        case .studioCard:
            let studio = StudioWorkspaceModel(client: FakeStudioSessionClient(), inbox: StudioDevRoomInbox())
            await studio.configure(developer: "dev", server: "server-1")
            let key = StudioCardDraftKey(job: "j1", kind: .question, card: "q-1")
            studio.cardDrafts.keep("쓰던 답", for: key)
            return { studio.cardDrafts.clear(key) }
        case .studio:
            let studio = StudioWorkspaceModel(client: FakeStudioSessionClient(), inbox: StudioDevRoomInbox())
            await studio.configure(developer: "dev", server: "server-1")
            studio.newProject()
            studio.text = "쓰던 개발실 글"
            return { studio.text = "" }
        }
    }

    // 규칙: 통화 중이거나 새 주제·아티팩트·개발실에 보내지 않은 글이 있으면 받은 업데이트를 조용히 설치하지 않고, 직접 누르면 한 번 묻는다.
    // 그것이 없어지면 조용히 설치한다.
    @Test(arguments: Work.allCases) func unsentWorkHoldsTheUpdate(_ work: Work) async throws {
        let newer = sampleRelease(build: "202601020000")
        let rig = try UpdaterRig(source: FakeReleaseSource(releases: [.success(newer)], downloads: [.bytes(Data(count: 16))]))
        defer { rig.cleanup() }
        _ = NSApplication.shared
        let dependencies = TerminalDependencies(
            connect: { fatalError("연결 금지") }, login: { _, _, _ in fatalError("로그인 금지") })
        let terminal = TerminalWindowController(
            dependencies: dependencies.memoryPhotos(), sizeSettings: PetSettings(defaults: rig.defaults), startsModel: false)
        rig.updater.attach(terminal: terminal, pet: nil, settingsVisible: { false })
        defer { for token in rig.updater.observers { NotificationCenter.default.removeObserver(token) } }
        let asked = Box(0)
        rig.updater.source = { rig.source }
        rig.updater.confirm = { _, _, _ in
            asked.value += 1
            return false
        }

        let finish = await begin(work, in: terminal.model)
        rig.updater.checkNow()
        await rig.updater.waitUntilIdle()
        #expect(rig.updater.state == .ready(newer))
        #expect(asked.value == 0 && rig.terminator.count == 0 && rig.installer.started.isEmpty)

        rig.updater.updateNow()
        await settle { asked.value == 1 }
        await settle(rounds: 5)
        #expect(asked.value == 1)
        #expect(rig.updater.state == .ready(newer) && rig.terminator.count == 0, "취소하면 준비됨에 머문다")

        finish()
        // 개발실 모델은 앱 전체에서 찾으므로, 함께 도는 다른 개발실 시험이 글을 비울 때까지 기다린다.
        await settle({ rig.updater.canInstallQuietly() }, rounds: 5000)
        rig.updater.terminalVisibilityChanged()
        #expect(rig.updater.state == .installing(newer) && rig.terminator.count == 1)
    }
}
