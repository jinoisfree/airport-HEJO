// 앱 자체 업데이트의 상태 기계. 앱에 하나만 두고(`App/`가 만든다) 정보 탭·메뉴 막대가 함께 본다.
//
// 상태와 전이(`AppUpdateState`):
//   developmentBuild: 개발 빌드. 아무것도 하지 않는다.
//   idle·upToDate·failed·available·ready·cannotReplace ──확인──▶ checking
//   checking ──게시 없음·같거나 낮은 빌드──▶ upToDate
//            ──새 빌드, 지금 위치에서 못 바꿈──▶ cannotReplace
//            ──새 빌드, 자동 켬──▶ downloading      ──새 빌드, 자동 끔──▶ available
//            ──이미 준비한 것과 같은 빌드──▶ ready     ──확인 실패──▶ failed (준비한 것이 있으면 ready)
//   available ──지금 업데이트──▶ downloading(받은 뒤 바로 설치)
//   downloading ──409 app_release_changed(한 번)──▶ 빌드 정보를 다시 읽고 downloading
//               ──크기·해시·풀기·번들·서명한 곳 확인 통과──▶ ready      ──실패──▶ failed(임시 폴더를 지운다)
//   ready ──지금 업데이트(통화·보내기·쓰던 글처럼 사라질 것이 있으면 먼저 묻는다)──▶ installing
//         ──자동 켬이고 조용함(터미널·설정 창 닫힘, 사라질 것 없음)──▶ installing
//   installing ──도우미 시작──▶ (앱 종료)      ──시작 실패──▶ failed      ──위치 바뀜──▶ cannotReplace
//              ──30초 지나도 앱이 살아 있음──▶ failed(설치 기록을 지운다, 임시 폴더는 도우미가 이미 지웠다)
// 확인·받기는 한 번에 하나만 돈다. 확인은 연결된 지 30초 뒤, 그 뒤 연결된 동안 6시간마다, 그리고 누를 때 한다.
// 확인에 실패한 빌드(빌드·SHA-256 쌍)는 이 실행 동안 자동으로 다시 받지 않는다(누르면 다시 받는다).
// 새 빌드로 뜬 뒤에는 서버에 처음 연결될 때까지 숨은 백업을 지키고, 연결되면 지운다. 큰 폴더 지우기는 메인 액터 밖에서 한다.
// 서명한 곳: 지금 앱이 고정 인증서로 서명되어 있으면 받은 번들은 지금 앱의 지정 요구 사항을 만족해야 한다(`UpdateVerifier`).
// ad-hoc·서명 없는 앱은 확인하지 않고, 정보 탭에 그 사실을 한 줄로 보인다(`signerCaption`).
import Foundation
import HejoCore

@MainActor
final class AppUpdater: ObservableObject {
    struct Dependencies {
        var app: AppBuildInfo
        /// 지금 실행 중인 번들 위치(바꿔 끼울 자리).
        var bundleURL: URL
        var processID: Int32
        var store: SettingsStore
        var marker: PendingUpdateMarker
        var workspace: UpdateWorkspace
        var preparer: any UpdatePreparing
        /// 지금 앱의 서명 종류(정보 탭에 보인다). 받은 번들의 서명한 곳 확인은 `preparer`가 한다.
        var signing: any CodeSigningInspecting
        var installer: any UpdateInstalling
        var terminator: any AppTerminating
        var sleeper: any UpdateSleeping
        /// 큰 폴더를 지운다. 늘 메인 액터 밖에서 부른다.
        var removeItem: @Sendable (URL) -> Void = { try? FileManager.default.removeItem(at: $0) }
    }

    /// 확인에 실패한 게시(이 실행 동안만 기억한다).
    private struct FailedRelease: Hashable {
        var build: String
        var sha256: String

        init(_ release: AppRelease) {
            build = release.build
            sha256 = release.sha256.lowercased()
        }
    }

    /// 확인·준비를 마친 새 번들.
    private struct Prepared {
        var release: AppRelease
        var folder: UpdateFolder
        var bundle: URL
        /// 확인할 때 쓴 지금 앱의 지정 요구 사항(ad-hoc이면 `nil`). 도우미가 설치 직전에 다시 확인한다.
        var requirement: String?
    }

    @Published private(set) var state: AppUpdateState
    /// 지난 업데이트의 결과(다음 실행에서 한 번). 정보 탭에도 보인다.
    @Published private(set) var lastResult: String?
    /// 지금 앱의 서명 종류. 시작할 때 읽고, 업데이트를 확인할 때마다 그때 본 것으로 바꾼다.
    @Published private(set) var signer: SignerKind

    /// 연결된 서버(연결되어 있지 않으면 `nil`).
    var source: @MainActor () -> (any AppReleaseSource)? = { nil }
    /// 조용히 설치해도 되는가: 터미널·설정 창이 닫혀 있고 `hasUnsentWork`가 거짓이다.
    var canInstallQuietly: @MainActor () -> Bool = { false }
    /// 통화·보내기·올리기 중이거나 채팅·새 주제 카드·아티팩트·개발실에 쓰던 글이 있다(지금 끝내면 사라진다).
    var hasUnsentWork: @MainActor () -> Bool = { false }
    /// 확인 질문(제목, 내용, 확인 단추). 승인하면 `true`.
    var confirm: @MainActor (String, String, String) async -> Bool = { _, _, _ in false }
    /// 지난 업데이트 결과 알림을 보인다.
    var presentNotice: @MainActor (String) -> Void = { _ in }

    let app: AppBuildInfo
    private let dependencies: Dependencies
    private var prepared: Prepared?
    private var operation: Task<Void, Never>?
    private var schedule: Task<Void, Never>?
    private var readyWatch: Task<Void, Never>?
    private var installWatch: Task<Void, Never>?
    /// 메인 액터 밖에서 차례로 도는 파일 정리(임시 폴더·숨은 사본).
    private var housekeeping: Task<Void, Never>?
    private var failedReleases: [FailedRelease: String] = [:]
    /// 새 빌드로 떴고 아직 서버 연결로 확인하지 않은 업데이트의 숨은 백업 이름. 연결되면 지운다.
    private(set) var unconfirmedBackup: String?
    private var isConfirming = false
    private(set) var isConnected = false
    /// 앱에 이을 때 건 알림 관찰(앱이 사는 동안 유지).
    var observers: [NSObjectProtocol] = []

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        app = dependencies.app
        state = dependencies.app.isDevelopment ? .developmentBuild : .idle
        signer = dependencies.signing.runningSigner().kind
    }

    static let unpinnedCaption = "이 앱은 고정 서명이 없어 업데이트의 서명을 확인하지 않아요"

    /// 서명한 곳을 확인하지 않는 설치(ad-hoc·서명 없음)면 정보 탭의 업데이트 구역에 보일 한 줄.
    var signerCaption: String? { signer == .adHoc ? Self.unpinnedCaption : nil }

    var isAutomatic: Bool { dependencies.store.autoUpdate }

    func setAutomatic(_ on: Bool) {
        objectWillChange.send()
        dependencies.store.autoUpdate = on
        guard on else {
            stopReadyWatch()
            return
        }
        if case .available(let release) = state, operation == nil, let source = source() {
            run { await self.download(release, source: source, installAfter: false) }
        } else {
            evaluateAutoInstall()
        }
    }

    // MARK: 시작·연결

    /// 앱 시작 때 한 번: 지난 실행이 남긴 임시 폴더와 번들 옆 숨은 사본을 치우고, 설치 기록이 있으면 결과를 한 번 알린다.
    /// 새 빌드로 떴으면 그 업데이트의 숨은 백업은 서버에 처음 연결될 때까지 남긴다. 숨은 사본에서 떴으면 아무것도 치우지 않는다.
    func launched() {
        let workspace = dependencies.workspace
        housekeep { workspace.sweep(olderThan: 600) }
        let siblings = BundleSiblingSweeper(bundle: dependencies.bundleURL)
        guard !siblings.isRunningFromHiddenCopy else { return }
        var keep: String?
        if let pending = dependencies.marker.read() {
            let succeeded = pending.build == app.build
            if !pending.reported {
                let text = succeeded
                    ? "\(AppBuildInfo.label(version: pending.version, build: pending.build))로 업데이트했어요"
                    : "업데이트하지 못했어요. 이전 버전을 그대로 쓰고 있어요"
                lastResult = text
                presentNotice(text)
            }
            if succeeded, let name = pending.backupName, siblings.isBackupName(name) {
                keep = name
                unconfirmedBackup = name
                var reported = pending
                reported.reported = true
                dependencies.marker.record(reported)
            } else {
                dependencies.marker.clear()
            }
        }
        let kept = keep
        housekeep { siblings.sweep(keeping: kept) }
    }

    /// 새 빌드가 서버에 연결됐다: 업데이트가 제대로 됐으니 설치 기록을 지우고 숨은 백업을 지운다.
    private func confirmUpdate() {
        guard unconfirmedBackup != nil else { return }
        unconfirmedBackup = nil
        dependencies.marker.clear()
        let siblings = BundleSiblingSweeper(bundle: dependencies.bundleURL)
        housekeep { siblings.sweep(keeping: nil) }
    }

    /// 서버 연결이 생기거나 끊겼다. 연결되면 30초 뒤 확인하고 그 뒤 6시간마다 확인한다. 끊기면 예약을 멈춘다.
    func connectionChanged(_ connected: Bool) {
        guard connected != isConnected else { return }
        isConnected = connected
        if connected { confirmUpdate() }
        startSchedule()
    }

    /// 연결된 동안의 확인 예약을 (다시) 시작한다. 연결되어 있지 않으면 멈추기만 한다.
    private func startSchedule() {
        schedule?.cancel()
        schedule = nil
        guard isConnected, state != .developmentBuild else { return }
        let sleeper = dependencies.sleeper
        schedule = Task { [weak self] in
            var delay = UpdateLimits.firstCheckDelay
            while !Task.isCancelled {
                do { try await sleeper.sleep(for: delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                await self.scheduledCheck()
                delay = UpdateLimits.checkInterval
            }
        }
    }

    private func scheduledCheck() async {
        check(manual: false)
        await waitUntilIdle()
    }

    /// 터미널 창이 닫혔다(또는 보이기가 바뀌었다). 설치 준비됨이면 지금 조용히 설치할 수 있는지 본다.
    func terminalVisibilityChanged() { evaluateAutoInstall() }

    // MARK: 누르는 동작

    /// '업데이트 확인'.
    func checkNow() { check(manual: true) }

    /// '지금 업데이트': 준비됐으면 설치하고, 새 빌드만 알고 있으면 받고 확인한 뒤 바로 설치한다.
    /// 끝내면 사라질 것(`hasUnsentWork`)이 있으면 앱을 끝내기 전에 묻는다.
    func updateNow() {
        guard operation == nil else { return }
        switch state {
        case .ready:
            installAfterAsking()
        case .available(let release):
            guard let source = source() else {
                state = .failed(UpdateFailure.notConnected.message)
                return
            }
            run { await self.download(release, source: source, installAfter: true) }
        default:
            return
        }
    }

    // MARK: 확인

    @discardableResult
    func check(manual: Bool) -> Bool {
        guard state.canCheck, operation == nil else { return false }
        guard let source = source() else {
            if manual { state = .failed(UpdateFailure.notConnected.message) }
            return false
        }
        run { await self.performCheck(source, manual: manual) }
        return true
    }

    private func performCheck(_ source: any AppReleaseSource, manual: Bool) async {
        state = .checking
        let release: AppRelease?
        do {
            release = try await source.release()
        } catch {
            if let prepared {
                state = .ready(prepared.release)
                evaluateAutoInstall()
            } else {
                state = .failed("업데이트를 확인하지 못했어요 (\(Self.message(for: error)))")
            }
            return
        }
        guard let release, UpdateVersioning.isNewer(release, than: app) else {
            discardPrepared()
            state = .upToDate
            return
        }
        if let prepared, prepared.release == release {
            state = .ready(release)
            evaluateAutoInstall()
            return
        }
        discardPrepared()
        if case .notReplaceable(let path) = dependencies.installer.location(of: dependencies.bundleURL) {
            state = .cannotReplace(release, path: path)
            return
        }
        if !manual, isAutomatic, let message = failedReleases[FailedRelease(release)] {
            // 이번 실행에서 확인에 실패한 바로 그 게시: 예약 확인으로는 다시 받지 않는다.
            state = .failed(message)
            return
        }
        if isAutomatic {
            await download(release, source: source, installAfter: false)
        } else {
            state = .available(release)
        }
    }

    // MARK: 받기·확인

    private static func isAcceptable(_ release: AppRelease) -> Bool {
        release.size > 0 && Int64(release.size) <= UpdateLimits.maxArchiveBytes
            && UpdateVersioning.buildNumber(release.build) != nil
    }

    private func download(_ offered: AppRelease, source: any AppReleaseSource, installAfter: Bool) async {
        var release = offered
        guard Self.isAcceptable(release) else {
            state = .failed(UpdateFailure.releaseInvalid.message)
            return
        }
        failedReleases[FailedRelease(release)] = nil
        let folder: UpdateFolder
        do {
            folder = try dependencies.workspace.create()
        } catch {
            state = .failed(UpdateFailure.workspace.message)
            return
        }
        var retried = false
        while true {
            state = .downloading(release, percent: 0)
            let current = release
            do {
                try await source.download(build: release.build, to: folder.archive, maxBytes: Int64(release.size)) { [weak self] written in
                    Task { @MainActor in self?.progress(written, for: current) }
                }
                break
            } catch let error as HejoError where !retried && Self.isReleaseChanged(error) {
                // 받는 사이에 게시가 바뀌었다: 빌드 정보를 한 번 다시 읽고 처음부터 받는다.
                retried = true
                try? FileManager.default.removeItem(at: folder.archive)
                do {
                    guard let fresh = try await source.release(), UpdateVersioning.isNewer(fresh, than: app) else {
                        discard(folder)
                        state = .upToDate
                        return
                    }
                    guard Self.isAcceptable(fresh) else {
                        discard(folder)
                        state = .failed(UpdateFailure.releaseInvalid.message)
                        return
                    }
                    release = fresh
                } catch {
                    discard(folder)
                    state = .failed("업데이트를 받지 못했어요 (\(Self.message(for: error)))")
                    return
                }
            } catch {
                discard(folder)
                state = .failed("업데이트를 받지 못했어요 (\(Self.message(for: error)))")
                return
            }
        }
        state = .downloading(release, percent: 100)
        do {
            let verified = try await dependencies.preparer.prepare(folder, release: release)
            signer = verified.signer
            prepared = Prepared(release: release, folder: folder, bundle: verified.url, requirement: verified.requirement)
            state = .ready(release)
        } catch {
            discard(folder)
            let message = Self.message(for: error)
            failedReleases[FailedRelease(release)] = message
            state = .failed(message)
            return
        }
        if installAfter { installAfterAsking() } else { evaluateAutoInstall() }
    }

    private func progress(_ written: Int64, for release: AppRelease) {
        guard case .downloading(let current, let shown) = state, current == release else { return }
        let percent = AppUpdateState.percent(written: written, of: release.size)
        if percent > shown { state = .downloading(release, percent: percent) }
    }

    // MARK: 설치

    private func evaluateAutoInstall() {
        guard case .ready = state, isAutomatic else { return }
        if canInstallQuietly(), !isConfirming {
            stopReadyWatch()
            install()
        } else {
            startReadyWatch()
        }
    }

    /// 조용히 설치할 수 없어 기다리는 동안 1분마다 다시 본다(창 닫힘 알림을 놓쳐도, 보내기가 끝나도 설치되게).
    /// 준비한 번들이 있는 동안은 확인이 도는 중이어도 멈추지 않는다(그때는 그 1분을 건너뛴다).
    private func startReadyWatch() {
        guard readyWatch == nil else { return }
        let sleeper = dependencies.sleeper
        readyWatch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleeper.sleep(for: UpdateLimits.readyRecheckInterval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.prepared != nil, self.isAutomatic else {
                    self.readyWatch = nil
                    return
                }
                guard case .ready = self.state, self.operation == nil else { continue }
                if self.canInstallQuietly(), !self.isConfirming {
                    self.readyWatch = nil
                    self.install()
                    return
                }
            }
        }
    }

    private func stopReadyWatch() {
        readyWatch?.cancel()
        readyWatch = nil
    }

    /// 직접 누른 설치: 끝내면 사라질 것이 있으면 먼저 묻고, 승인하면 설치한다.
    private func installAfterAsking() {
        guard case .ready = state, prepared != nil else { return }
        guard hasUnsentWork() else {
            install()
            return
        }
        guard !isConfirming else { return }
        isConfirming = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let approved = await self.confirm(
                Self.unsentWorkTitle, Self.unsentWorkMessage, Self.unsentWorkConfirm)
            self.isConfirming = false
            if approved { self.install() }
        }
    }

    static let unsentWorkTitle = "지금 업데이트할까요?"
    static let unsentWorkMessage = "보내는 중이거나 쓰던 글이 있어요. 지금 업데이트하면 사라져요."
    static let unsentWorkConfirm = "업데이트"
    static let quitTimeoutMessage = "앱이 끝나지 않아 업데이트하지 못했어요. 다시 시도해 주세요"

    private func install() {
        guard let prepared, case .ready = state, !isConfirming else { return }
        if case .notReplaceable(let path) = dependencies.installer.location(of: dependencies.bundleURL) {
            discardPrepared()
            state = .cannotReplace(prepared.release, path: path)
            return
        }
        stopReadyWatch()
        state = .installing(prepared.release)
        let plan = HelperPlan.make(
            target: dependencies.bundleURL, newBundle: prepared.bundle, workFolder: prepared.folder.url,
            processID: dependencies.processID, currentBuild: app.build, newBuild: prepared.release.build,
            requirement: prepared.requirement)
        dependencies.marker.record(.init(
            version: prepared.release.version, build: prepared.release.build, backupName: plan.backup.lastPathComponent))
        do {
            try dependencies.installer.start(plan, script: prepared.folder.helperScript)
        } catch {
            dependencies.marker.clear()
            discardPrepared()
            state = .failed(UpdateFailure.launchFailed.message)
            return
        }
        // 임시 폴더는 이제 도우미 몫이다(끝나면 도우미가 지운다).
        self.prepared = nil
        schedule?.cancel()
        schedule = nil
        watchForQuit(folder: prepared.folder)
        dependencies.terminator.terminate()
    }

    /// 끝내기를 요청한 뒤 30초가 지나도 살아 있으면(끝내기가 취소됨) 도우미는 이미 그만두고 임시 폴더를 지웠다.
    /// 설치 기록을 지우고 실패를 보이며, 다시 확인할 수 있게 한다.
    private func watchForQuit(folder: UpdateFolder) {
        installWatch?.cancel()
        let sleeper = dependencies.sleeper
        installWatch = Task { [weak self] in
            do { try await sleeper.sleep(for: UpdateLimits.quitTimeout) } catch { return }
            guard let self, !Task.isCancelled, case .installing = self.state else { return }
            self.installWatch = nil
            self.dependencies.marker.clear()
            self.discard(folder)
            self.state = .failed(Self.quitTimeoutMessage)
            self.startSchedule()
        }
    }

    private func discardPrepared() {
        if let folder = prepared?.folder { discard(folder) }
        prepared = nil
        stopReadyWatch()
    }

    /// 임시 폴더를 메인 액터 밖에서 지운다.
    private func discard(_ folder: UpdateFolder) {
        let remove = dependencies.removeItem
        let url = folder.url
        housekeep { remove(url) }
    }

    /// 파일 정리를 메인 액터 밖에서 앞의 정리 뒤에 차례로 돌린다.
    private func housekeep(_ work: @escaping @Sendable () -> Void) {
        let previous = housekeeping
        housekeeping = Task.detached(priority: .utility) {
            await previous?.value
            work()
        }
    }

    // MARK: 도우미

    private func run(_ work: @escaping @MainActor () async -> Void) {
        operation = Task { @MainActor [weak self] in
            await work()
            self?.operation = nil
        }
    }

    /// 진행 중인 확인·받기와 파일 정리가 끝날 때까지 기다린다.
    func waitUntilIdle() async {
        while let operation { await operation.value }
        await housekeeping?.value
    }

    private static func isReleaseChanged(_ error: HejoError) -> Bool {
        if case .conflict(.appReleaseChanged, _) = error { return true }
        return false
    }

    static func message(for error: Error) -> String {
        if let failure = error as? UpdateFailure { return failure.message }
        if error is DownloadLimitExceeded { return UpdateFailure.sizeMismatch.message }
        guard let error = error as? HejoError else { return "예상하지 못한 오류가 났어요" }
        if isReleaseChanged(error) { return UpdateFailure.releaseChangedAgain.message }
        if error.isConnectionProblem { return "서버에 연결할 수 없어요" }
        if error.isAuthenticationProblem { return "로그인이 필요해요" }
        if case .notFound(.appRelease, _) = error { return "서버에 게시된 빌드가 없어요" }
        return error.description
    }
}
