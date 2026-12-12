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
//               ──크기·해시·풀기·번들 확인 통과──▶ ready      ──실패──▶ failed(임시 폴더를 지운다)
//   ready ──지금 업데이트, 또는 자동 켬이고 터미널 창이 닫혀 있고 보내기·올리기가 없음──▶ installing
//   installing ──도우미 시작──▶ (앱 종료)      ──시작 실패──▶ failed      ──위치 바뀜──▶ cannotReplace
// 확인·받기는 한 번에 하나만 돈다. 확인은 연결된 지 30초 뒤, 그 뒤 연결된 동안 6시간마다, 그리고 누를 때 한다.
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
        var installer: any UpdateInstalling
        var terminator: any AppTerminating
        var sleeper: any UpdateSleeping
    }

    /// 확인·준비를 마친 새 번들.
    private struct Prepared {
        var release: AppRelease
        var folder: UpdateFolder
        var bundle: URL
    }

    @Published private(set) var state: AppUpdateState
    /// 지난 업데이트의 결과(다음 실행에서 한 번). 정보 탭에도 보인다.
    @Published private(set) var lastResult: String?

    /// 연결된 서버(연결되어 있지 않으면 `nil`).
    var source: @MainActor () -> (any AppReleaseSource)? = { nil }
    /// 조용히 설치해도 되는가: 터미널 창이 보이지 않고(펫만 있음) 보내기·올리기가 없다.
    var canInstallQuietly: @MainActor () -> Bool = { false }
    /// 지난 업데이트 결과 알림을 보인다.
    var presentNotice: @MainActor (String) -> Void = { _ in }

    let app: AppBuildInfo
    private let dependencies: Dependencies
    private var prepared: Prepared?
    private var operation: Task<Void, Never>?
    private var schedule: Task<Void, Never>?
    private var readyWatch: Task<Void, Never>?
    private(set) var isConnected = false
    /// 앱에 이을 때 건 알림 관찰(앱이 사는 동안 유지).
    var observers: [NSObjectProtocol] = []

    init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
        app = dependencies.app
        state = dependencies.app.isDevelopment ? .developmentBuild : .idle
    }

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

    /// 앱 시작 때 한 번: 지난 실행이 남긴 임시 폴더를 치우고, 설치 기록이 있으면 결과를 한 번 알린다.
    func launched() {
        dependencies.workspace.sweep(olderThan: 600)
        guard let pending = dependencies.marker.read() else { return }
        dependencies.marker.clear()
        let text = pending.build == app.build
            ? "\(AppBuildInfo.label(version: pending.version, build: pending.build))로 업데이트했어요"
            : "업데이트하지 못했어요. 이전 버전을 그대로 쓰고 있어요"
        lastResult = text
        presentNotice(text)
    }

    /// 서버 연결이 생기거나 끊겼다. 연결되면 30초 뒤 확인하고 그 뒤 6시간마다 확인한다. 끊기면 예약을 멈춘다.
    func connectionChanged(_ connected: Bool) {
        guard connected != isConnected else { return }
        isConnected = connected
        schedule?.cancel()
        schedule = nil
        guard connected, state != .developmentBuild else { return }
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
    func updateNow() {
        guard operation == nil else { return }
        switch state {
        case .ready:
            install()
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
        run { await self.performCheck(source) }
        return true
    }

    private func performCheck(_ source: any AppReleaseSource) async {
        state = .checking
        let release: AppRelease?
        do {
            release = try await source.release()
        } catch {
            if let prepared {
                state = .ready(prepared.release)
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
                        folder.remove()
                        state = .upToDate
                        return
                    }
                    guard Self.isAcceptable(fresh) else {
                        folder.remove()
                        state = .failed(UpdateFailure.releaseInvalid.message)
                        return
                    }
                    release = fresh
                } catch {
                    folder.remove()
                    state = .failed("업데이트를 받지 못했어요 (\(Self.message(for: error)))")
                    return
                }
            } catch {
                folder.remove()
                state = .failed("업데이트를 받지 못했어요 (\(Self.message(for: error)))")
                return
            }
        }
        state = .downloading(release, percent: 100)
        do {
            let bundle = try await dependencies.preparer.prepare(folder, release: release)
            prepared = Prepared(release: release, folder: folder, bundle: bundle)
            state = .ready(release)
        } catch {
            folder.remove()
            state = .failed(Self.message(for: error))
            return
        }
        if installAfter { install() } else { evaluateAutoInstall() }
    }

    private func progress(_ written: Int64, for release: AppRelease) {
        guard case .downloading(let current, let shown) = state, current == release else { return }
        let percent = AppUpdateState.percent(written: written, of: release.size)
        if percent > shown { state = .downloading(release, percent: percent) }
    }

    // MARK: 설치

    private func evaluateAutoInstall() {
        guard case .ready = state, isAutomatic else { return }
        if canInstallQuietly() {
            stopReadyWatch()
            install()
        } else {
            startReadyWatch()
        }
    }

    /// 조용히 설치할 수 없어 기다리는 동안 1분마다 다시 본다(창 닫힘 알림을 놓쳐도, 보내기가 끝나도 설치되게).
    private func startReadyWatch() {
        guard readyWatch == nil else { return }
        let sleeper = dependencies.sleeper
        readyWatch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleeper.sleep(for: UpdateLimits.readyRecheckInterval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard case .ready = self.state, self.isAutomatic else {
                    self.readyWatch = nil
                    return
                }
                if self.canInstallQuietly() {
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

    private func install() {
        guard let prepared, case .ready = state else { return }
        if case .notReplaceable(let path) = dependencies.installer.location(of: dependencies.bundleURL) {
            discardPrepared()
            state = .cannotReplace(prepared.release, path: path)
            return
        }
        stopReadyWatch()
        state = .installing(prepared.release)
        let plan = HelperPlan.make(
            target: dependencies.bundleURL, newBundle: prepared.bundle, workFolder: prepared.folder.url,
            processID: dependencies.processID, currentBuild: app.build)
        dependencies.marker.record(.init(version: prepared.release.version, build: prepared.release.build))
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
        dependencies.terminator.terminate()
    }

    private func discardPrepared() {
        prepared?.folder.remove()
        prepared = nil
        stopReadyWatch()
    }

    // MARK: 도우미

    private func run(_ work: @escaping @MainActor () async -> Void) {
        operation = Task { @MainActor [weak self] in
            await work()
            self?.operation = nil
        }
    }

    /// 진행 중인 확인·받기가 끝날 때까지 기다린다.
    func waitUntilIdle() async {
        while let operation { await operation.value }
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
