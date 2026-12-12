// 업데이트 시험용 가짜 부품. 실제 서버·프로세스 실행·앱 종료·/Applications는 쓰지 않는다. 파일은 시험마다 만든 임시 폴더에만 쓴다.
import Foundation
import HejoCore
@testable import HejoApp

/// 시험마다 만드는 임시 폴더(이름에 공백·따옴표·`$`를 넣을 수 있다).
func makeUpdateTestFolder(_ label: String = "hejo-update-test") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}

func sampleRelease(build: String, version: String = "0.2.0", size: Int = 16, sha256: String = String(repeating: "0", count: 64)) -> AppRelease {
    AppRelease(version: version, build: build, commit: "a1b2c3d", size: size, sha256: sha256)
}

/// 게시된 빌드와 내려받기 결과를 정해 두는 서버.
final class FakeReleaseSource: AppReleaseSource, @unchecked Sendable {
    enum DownloadOutcome {
        case bytes(Data)
        case failure(Error)
    }

    private let lock = NSLock()
    private var releases: [Result<AppRelease?, Error>]
    private var downloads: [DownloadOutcome]
    private(set) var releaseCalls = 0
    private(set) var downloadBuilds: [String] = []
    private(set) var downloadFiles: [URL] = []
    private(set) var downloadLimits: [Int64] = []

    init(releases: [Result<AppRelease?, Error>], downloads: [DownloadOutcome] = []) {
        self.releases = releases
        self.downloads = downloads
    }

    func replaceReleases(_ next: [Result<AppRelease?, Error>]) { lock.withLock { releases = next } }

    func release() async throws -> AppRelease? {
        let next: Result<AppRelease?, Error> = lock.withLock {
            releaseCalls += 1
            return releases.count > 1 ? releases.removeFirst() : releases.first ?? .success(nil)
        }
        return try next.get()
    }

    func download(build: String, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let outcome: DownloadOutcome? = lock.withLock {
            downloadBuilds.append(build)
            downloadFiles.append(file)
            downloadLimits.append(maxBytes)
            return downloads.isEmpty ? nil : downloads.removeFirst()
        }
        switch outcome {
        case .bytes(let data)?:
            try data.write(to: file)
            progress(Int64(data.count))
        case .failure(let error)?:
            throw error
        case nil:
            throw HejoError.connectionFailed(.refused)
        }
    }
}

/// 받은 폴더를 확인한 척한다(또는 정해 둔 실패를 던진다). 확인한 번들은 폴더 안에 실제로 만든다.
final class FakePreparer: UpdatePreparing, @unchecked Sendable {
    private let lock = NSLock()
    var failure: UpdateFailure?
    /// 확인 결과에 담을 지금 앱의 서명 종류와 지정 요구 사항.
    var signer: SignerKind = .adHoc
    var requirement: String?
    private(set) var prepared: [UpdateFolder] = []

    func prepare(_ folder: UpdateFolder, release: AppRelease) async throws -> VerifiedBundle {
        lock.withLock { prepared.append(folder) }
        if let failure { throw failure }
        let bundle = folder.extracted.appendingPathComponent("HEJO.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        return VerifiedBundle(url: bundle, signer: signer, requirement: requirement)
    }
}

/// 지금 앱의 서명과 받은 번들 확인 결과를 정해 둔다(Security 프레임워크를 부르지 않는다).
struct FakeSigning: CodeSigningInspecting {
    var signer: RunningSigner
    var result: SignerCheck = .satisfied

    static let adHoc = FakeSigning(signer: .adHoc)

    func runningSigner() -> RunningSigner { signer }
    func check(_ bundle: URL, satisfies requirement: String) -> SignerCheck { result }
}

/// 위치 확인과 도우미 시작을 기록만 한다(스크립트도 실행하지 않는다).
final class FakeInstaller: UpdateInstalling, @unchecked Sendable {
    private let lock = NSLock()
    var locationResult: InstallLocation = .replaceable
    var startError: Error?
    private(set) var started: [HelperPlan] = []

    func location(of bundle: URL) -> InstallLocation { lock.withLock { locationResult } }

    func start(_ plan: HelperPlan, script: URL) throws {
        try lock.withLock {
            if let startError { throw startError }
            started.append(plan)
        }
    }
}

@MainActor final class FakeTerminator: AppTerminating {
    private(set) var count = 0
    func terminate() { count += 1 }
}

/// 기다리기를 시험이 직접 풀어 주는 시계. 요청된 기다림을 순서대로 기록한다. 취소되면 그 기다림 하나만 푼다.
final class ManualSleeper: UpdateSleeping, @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let duration: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var waiters: [Waiter] = []
    private var cancelledEarly: Set<UUID> = []
    private(set) var requested: [Duration] = []

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = lock.withLock { () -> Bool in
                    requested.append(duration)
                    if cancelledEarly.remove(id) != nil { return true }
                    waiters.append(Waiter(id: id, duration: duration, continuation: continuation))
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let pending = lock.withLock { () -> Waiter? in
                guard let index = waiters.firstIndex(where: { $0.id == id }) else {
                    cancelledEarly.insert(id)
                    return nil
                }
                return waiters.remove(at: index)
            }
            pending?.continuation.resume(throwing: CancellationError())
        }
    }

    var pendingDurations: [Duration] { lock.withLock { waiters.map(\.duration) } }

    /// 가장 먼저 기다리는 것 하나를 푼다. 없으면 `false`.
    @discardableResult
    func fireNext() -> Bool {
        let next = lock.withLock { waiters.isEmpty ? nil : waiters.removeFirst() }
        next?.continuation.resume()
        return next != nil
    }

    /// 이 길이로 기다리는 것 중 가장 먼저인 것 하나를 푼다. 없으면 `false`.
    @discardableResult
    func fire(_ duration: Duration) -> Bool {
        let next = lock.withLock { () -> Waiter? in
            guard let index = waiters.firstIndex(where: { $0.duration == duration }) else { return nil }
            return waiters.remove(at: index)
        }
        next?.continuation.resume()
        return next != nil
    }
}

/// 지운 경로와 그때 메인 스레드였는지를 기록하고 실제로 지운다.
final class RecordingRemover: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [(path: String, onMain: Bool)] = []

    func remove(_ url: URL) {
        let onMain = Thread.isMainThread
        lock.withLock { calls.append((url.path, onMain)) }
        try? FileManager.default.removeItem(at: url)
    }
}

/// `release()`를 시험이 풀어 줄 때까지 붙잡아 두는 서버(확인이 도는 중인 순간을 만든다).
final class GatedReleaseSource: AppReleaseSource, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Result<AppRelease?, Error>, Never>?
    private(set) var releaseCalls = 0

    func release() async throws -> AppRelease? {
        let result = await withCheckedContinuation { continuation in
            lock.withLock {
                releaseCalls += 1
                waiting = continuation
            }
        }
        return try result.get()
    }

    var isWaiting: Bool { lock.withLock { waiting != nil } }

    func open(_ result: Result<AppRelease?, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<Result<AppRelease?, Error>, Never>? in
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(returning: result)
    }

    func download(build: String, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        throw HejoError.connectionFailed(.refused)
    }
}

/// 조건이 참이 될 때까지 메인 큐를 몇 번 돌린다(비동기 작업이 이어 가게).
@MainActor
func settle(_ condition: () -> Bool = { false }, rounds: Int = 200) async {
    for _ in 0..<rounds {
        if condition() { return }
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(2))
    }
}

/// `AppUpdater`와 가짜 부품 묶음.
@MainActor
struct UpdaterRig {
    let folder: URL
    let defaults: UserDefaults
    let cleanupDefaults: () -> Void
    let store: SettingsStore
    let source: FakeReleaseSource
    let preparer = FakePreparer()
    let signing: any CodeSigningInspecting
    let installer = FakeInstaller()
    let terminator = FakeTerminator()
    let sleeper = ManualSleeper()
    let remover = RecordingRemover()
    let updater: AppUpdater

    var marker: PendingUpdateMarker { PendingUpdateMarker(defaults: defaults) }
    let bundleURL: URL
    var workspaceBase: URL { folder.appendingPathComponent("tmp", isDirectory: true) }

    /// `signing`은 지금 앱의 서명(정보 탭 안내), `verifier`를 주면 가짜 대신 그것으로 받은 것을 확인한다.
    init(
        build: String = "202601010000", source: FakeReleaseSource, automatic: Bool = true, bundleName: String = "HEJO.app",
        signing: any CodeSigningInspecting = FakeSigning.adHoc, verifier: (any UpdatePreparing)? = nil
    ) throws {
        self.signing = signing
        folder = try makeUpdateTestFolder()
        bundleURL = folder.appendingPathComponent("Apps/\(bundleName)", isDirectory: true)
        (defaults, cleanupDefaults) = makeDefaults()
        store = SettingsStore(defaults: defaults, center: NotificationCenter())
        store.autoUpdate = automatic
        self.source = source
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        updater = AppUpdater(AppUpdater.Dependencies(
            app: AppBuildInfo(version: "0.1.0", build: build, commit: "abc1234"),
            bundleURL: bundleURL, processID: 4242, store: store,
            marker: PendingUpdateMarker(defaults: defaults),
            workspace: UpdateWorkspace(base: folder.appendingPathComponent("tmp", isDirectory: true)),
            preparer: verifier ?? preparer, signing: signing, installer: installer, terminator: terminator, sleeper: sleeper,
            removeItem: { [remover] in remover.remove($0) }))
    }

    /// 연결·조용함 상태를 가변 상자로 잇는다(시험이 바꿀 수 있게).
    func wire(connected: Box<Bool>, quiet: Box<Bool>, notices: Box<[String]>) {
        let source = self.source
        updater.source = { connected.value ? source : nil }
        updater.canInstallQuietly = { quiet.value }
        updater.presentNotice = { notices.value.append($0) }
    }

    /// 지금 번들 옆(가짜 Apps 폴더)의 이름들.
    func appsEntries() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: bundleURL.deletingLastPathComponent().path)) ?? []).sorted()
    }

    /// 가짜 Apps 폴더에 이름 하나를 폴더로 만든다.
    func makeSibling(_ name: String) throws {
        try FileManager.default.createDirectory(
            at: bundleURL.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
    }

    func workFolders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: workspaceBase.path)) ?? []).filter { $0.hasPrefix(UpdateWorkspace.prefix) }
    }

    func cleanup() {
        cleanupDefaults()
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
final class Box<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
