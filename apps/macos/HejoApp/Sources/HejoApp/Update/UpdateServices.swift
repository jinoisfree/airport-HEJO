// 앱 자체 업데이트가 쓰는 바깥 기능을 얇은 프로토콜 뒤에 둔다. 실제 구현은 이 파일과 `UpdateInstaller.swift`,
// 시험용 가짜는 시험 폴더에 있다. 시험은 실제 프로세스 실행·앱 종료·/Applications 쓰기를 하지 않는다.
import AppKit
import Foundation
import HejoCore

// MARK: 서버

/// 게시된 빌드를 묻고 압축 파일을 받는 곳(연결된 서버의 플러그인).
protocol AppReleaseSource: Sendable {
    /// 게시된 빌드. 게시된 것이 없으면(`app_release_not_found`) `nil`.
    func release() async throws -> AppRelease?
    /// 압축 파일을 `file`에 쓴다. 빌드가 바뀌었으면 `HejoError.conflict(.appReleaseChanged, _)`.
    func download(build: String, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws
}

struct PluginReleaseSource: AppReleaseSource {
    let client: PluginClient

    func release() async throws -> AppRelease? {
        do {
            return try await client.appRelease()
        } catch HejoError.notFound(.appRelease, _) {
            return nil
        }
    }

    func download(build: String, to file: URL, maxBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await client.downloadAppRelease(build: build, to: file, maxBytes: maxBytes, progress: progress)
    }
}

// MARK: 업데이트마다 쓰는 임시 폴더

/// 업데이트 하나의 전용 폴더(`<임시 폴더>/hejo-update-<UUID>`). 받은 것은 이 폴더 밖에 두지 않는다.
struct UpdateFolder: Equatable, Sendable {
    let url: URL
    var archive: URL { url.appendingPathComponent("HEJO.zip") }
    var extracted: URL { url.appendingPathComponent("extracted", isDirectory: true) }
    var helperScript: URL { url.appendingPathComponent("update-helper.sh") }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

struct UpdateWorkspace: Sendable {
    static let prefix = "hejo-update-"
    /// 폴더를 만드는 곳(기본: 시스템 임시 폴더).
    var base: URL

    static let system = UpdateWorkspace(base: FileManager.default.temporaryDirectory)

    func create() throws -> UpdateFolder {
        let url = base.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return UpdateFolder(url: url)
    }

    /// 지난 실행이 남긴 `hejo-update-*` 폴더 중 `age`보다 오래된 것을 지운다(도우미가 아직 쓰는 새 폴더는 건드리지 않는다).
    func sweep(olderThan age: TimeInterval, now: Date = Date()) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: base.path) else { return }
        for name in names where name.hasPrefix(Self.prefix) {
            let url = base.appendingPathComponent(name, isDirectory: true)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > age { try? fileManager.removeItem(at: url) }
        }
    }
}

// MARK: 외부 명령(ditto·codesign)

protocol UpdateProcessRunning: Sendable {
    /// 명령을 실행하고 종료 코드를 돌려준다. 출력은 버린다(경로가 로그에 남지 않게).
    func run(_ executable: String, _ arguments: [String]) async throws -> Int32
}

struct SystemProcessRunner: UpdateProcessRunning {
    /// 이 시간이 지나면 명령을 끝낸다(200 MiB 압축 풀기·서명 확인에 넉넉한 값).
    var timeout: Duration = .seconds(600)

    private final class Box: @unchecked Sendable {
        let process = Process()
    }

    func run(_ executable: String, _ arguments: [String]) async throws -> Int32 {
        let box = Box()
        box.process.executableURL = URL(fileURLWithPath: executable)
        box.process.arguments = arguments
        box.process.standardInput = FileHandle.nullDevice
        box.process.standardOutput = FileHandle.nullDevice
        box.process.standardError = FileHandle.nullDevice
        let timeout = self.timeout
        let watchdog = Task.detached {
            try await Task.sleep(for: timeout)
            if box.process.isRunning { box.process.terminate() }
        }
        defer { watchdog.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            box.process.terminationHandler = { process in continuation.resume(returning: process.terminationStatus) }
            do {
                try box.process.run()
            } catch {
                box.process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}

// MARK: 앱 종료·기다리기

@MainActor
protocol AppTerminating: AnyObject {
    func terminate()
}

@MainActor
final class SystemAppTerminator: AppTerminating {
    func terminate() { NSApplication.shared.terminate(nil) }
}

protocol UpdateSleeping: Sendable {
    func sleep(for duration: Duration) async throws
}

struct TaskSleeper: UpdateSleeping {
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}

// MARK: 설치 기록(다음 실행에서 결과를 알린다)

/// 앱이 끝나기 직전에 남기는 '설치 중인 업데이트'(버전·빌드만, 비밀 없음). 다음 실행이 읽고 지운다.
struct PendingUpdateMarker: @unchecked Sendable {
    static let key = "hejo.update.pending"
    let defaults: UserDefaults

    struct Value: Equatable, Sendable {
        var version: String
        var build: String
    }

    func record(_ value: Value) {
        defaults.set(["version": value.version, "build": value.build], forKey: Self.key)
    }

    func read() -> Value? {
        guard let dictionary = defaults.dictionary(forKey: Self.key),
              let version = dictionary["version"] as? String, let build = dictionary["build"] as? String else { return nil }
        return Value(version: version, build: build)
    }

    func clear() { defaults.removeObject(forKey: Self.key) }
}
