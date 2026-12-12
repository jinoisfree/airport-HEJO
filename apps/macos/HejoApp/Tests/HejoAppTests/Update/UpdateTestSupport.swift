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
    private(set) var prepared: [UpdateFolder] = []

    func prepare(_ folder: UpdateFolder, release: AppRelease) async throws -> URL {
        lock.withLock { prepared.append(folder) }
        if let failure { throw failure }
        let bundle = folder.extracted.appendingPathComponent("HEJO.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        return bundle
    }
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

/// 기다리기를 시험이 직접 풀어 주는 시계. 요청된 기다림을 순서대로 기록한다.
final class ManualSleeper: UpdateSleeping, @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [(Duration, CheckedContinuation<Void, Error>)] = []
    private(set) var requested: [Duration] = []

    func sleep(for duration: Duration) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    requested.append(duration)
                    waiters.append((duration, continuation))
                }
            }
        } onCancel: {
            let pending = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
                defer { waiters.removeAll() }
                return waiters.map(\.1)
            }
            for continuation in pending { continuation.resume(throwing: CancellationError()) }
        }
    }

    var pendingDurations: [Duration] { lock.withLock { waiters.map(\.0) } }

    /// 가장 먼저 기다리는 것 하나를 푼다. 없으면 `false`.
    @discardableResult
    func fireNext() -> Bool {
        let next = lock.withLock { waiters.isEmpty ? nil : waiters.removeFirst() }
        next?.1.resume()
        return next != nil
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
    let installer = FakeInstaller()
    let terminator = FakeTerminator()
    let sleeper = ManualSleeper()
    let updater: AppUpdater

    var marker: PendingUpdateMarker { PendingUpdateMarker(defaults: defaults) }
    var bundleURL: URL { folder.appendingPathComponent("Apps/HEJO.app", isDirectory: true) }
    var workspaceBase: URL { folder.appendingPathComponent("tmp", isDirectory: true) }

    init(build: String = "202601010000", source: FakeReleaseSource, automatic: Bool = true) throws {
        folder = try makeUpdateTestFolder()
        (defaults, cleanupDefaults) = makeDefaults()
        store = SettingsStore(defaults: defaults, center: NotificationCenter())
        store.autoUpdate = automatic
        self.source = source
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        updater = AppUpdater(AppUpdater.Dependencies(
            app: AppBuildInfo(version: "0.1.0", build: build, commit: "abc1234"),
            bundleURL: folder.appendingPathComponent("Apps/HEJO.app", isDirectory: true), processID: 4242, store: store,
            marker: PendingUpdateMarker(defaults: defaults),
            workspace: UpdateWorkspace(base: folder.appendingPathComponent("tmp", isDirectory: true)),
            preparer: preparer, installer: installer, terminator: terminator, sleeper: sleeper))
    }

    /// 연결·조용함 상태를 가변 상자로 잇는다(시험이 바꿀 수 있게).
    func wire(connected: Box<Bool>, quiet: Box<Bool>, notices: Box<[String]>) {
        let source = self.source
        updater.source = { connected.value ? source : nil }
        updater.canInstallQuietly = { quiet.value }
        updater.presentNotice = { notices.value.append($0) }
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
