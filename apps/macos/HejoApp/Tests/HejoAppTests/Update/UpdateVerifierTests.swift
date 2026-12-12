// 받은 압축 파일·번들 확인. 압축은 진짜 `ditto`로 임시 폴더 안에서만 만들고 풀며, `codesign`은 대개 정해 둔 결과를 돌려주는 가짜다.
// 성공 경로 하나는 임시 폴더에서 `codesign -s -`로 임시 서명한 작은 번들을 진짜 `/usr/bin/codesign`이 확인한다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

/// `ditto`는 진짜로 돌리고 `codesign`은 정해 둔 종료 코드를 돌려준다. 부른 명령을 기록한다.
final class ScriptedProcessRunner: UpdateProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    var codesignStatus: Int32 = 0
    private(set) var calls: [(String, [String])] = []

    func run(_ executable: String, _ arguments: [String]) async throws -> Int32 {
        let codesign = lock.withLock { () -> Int32 in
            calls.append((executable, arguments))
            return codesignStatus
        }
        if executable == UpdateVerifier.codesign { return codesign }
        precondition(executable == UpdateVerifier.ditto, "시험은 ditto 밖의 명령을 실제로 돌리지 않는다")
        return try await SystemProcessRunner().run(executable, arguments)
    }
}

/// 가짜 HEJO.app을 만들어 zip으로 묶는다. `finish`로 묶기 직전의 번들을 서명하거나 망가뜨릴 수 있다.
struct FakeBundleArchive: Sendable {
    let root: URL
    let archive: URL
    let data: Data
    let release: AppRelease

    static func make(
        in folder: URL, name: String = "HEJO.app", bundleID: String = "app.hejo.HEJO", version: String = "0.2.0",
        build: String = "202612121030", executable: String? = "HejoApp", extraTopLevel: String? = nil,
        machOExecutable: Bool = false, adHocSign: Bool = false, symlink: (path: String, destination: String)? = nil,
        finish: ((URL) throws -> Void)? = nil
    ) throws -> FakeBundleArchive {
        let fileManager = FileManager.default
        let root = folder.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        let bundle = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version, "CFBundleVersion": build,
            "HejoBuildCommit": "a1b2c3d",
        ]
        if let executable {
            plist["CFBundleExecutable"] = executable
            let exe = bundle.appendingPathComponent("Contents/MacOS/\(executable)")
            if machOExecutable {
                // 서명할 수 있는 진짜 실행 파일(시스템의 `true` 사본). 실행하지는 않는다.
                try fileManager.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: exe)
            } else {
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
            }
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        }
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        if let symlink {
            let link = bundle.appendingPathComponent(symlink.path)
            try fileManager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: symlink.destination)
        }
        if adHocSign {
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["-s", "-", "--force", bundle.path]
            sign.standardOutput = FileHandle.nullDevice
            sign.standardError = FileHandle.nullDevice
            try sign.run()
            sign.waitUntilExit()
            precondition(sign.terminationStatus == 0, "임시 서명 실패")
        }
        // 묶기 직전에 번들을 손본다(고정 인증서로 서명하기, 서명 뒤 고치기).
        try finish?(bundle)
        let archive = folder.appendingPathComponent("made-\(UUID().uuidString).zip")
        var arguments = ["-c", "-k", "--keepParent", bundle.path, archive.path]
        if let extraTopLevel {
            let stage = root.appendingPathComponent("stage", isDirectory: true)
            try fileManager.createDirectory(at: stage, withIntermediateDirectories: true)
            try fileManager.moveItem(at: bundle, to: stage.appendingPathComponent(name))
            try Data("x".utf8).write(to: stage.appendingPathComponent(extraTopLevel))
            arguments = ["-c", "-k", stage.path, archive.path]
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)
        let data = try Data(contentsOf: archive)
        let sha = try UpdateVerifier.sha256(of: archive)
        return FakeBundleArchive(
            root: root, archive: archive, data: data,
            release: AppRelease(version: "0.2.0", build: "202612121030", commit: "a1b2c3d", size: data.count, sha256: sha))
    }
}

@Suite struct UpdateVerifierTests {
    private func preparedFolder(_ base: URL, with data: Data) throws -> UpdateFolder {
        let folder = try UpdateWorkspace(base: base).create()
        try data.write(to: folder.archive)
        return folder
    }

    // 규칙: 크기·해시가 맞고 HEJO.app 하나, 번들 id·버전·빌드·실행 파일·서명이 맞으면 풀어 낸 번들 위치를 돌려준다. 압축 파일은 지운다.
    @Test func goodArchivePassesAndReturnsExtractedBundle() async throws {
        let base = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: base) }
        let fake = try FakeBundleArchive.make(in: base)
        let folder = try preparedFolder(base, with: fake.data)
        let runner = ScriptedProcessRunner()
        let verified = try await UpdateVerifier(processes: runner, signing: FakeSigning.adHoc).prepare(folder, release: fake.release)
        let bundle = verified.url
        #expect(bundle == folder.extracted.appendingPathComponent("HEJO.app", isDirectory: true))
        #expect(verified.signer == .adHoc && verified.requirement == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.archive.path))
        #expect(runner.calls.map(\.0) == ["/usr/bin/ditto", "/usr/bin/codesign"])
        #expect(runner.calls[0].1 == ["-x", "-k", folder.archive.path, folder.extracted.path])
        #expect(runner.calls[1].1 == ["--verify", "--deep", "--strict", bundle.path])
    }

    // 규칙: 크기·해시가 다르면 풀기 전에 멈춘다(ditto를 부르지 않는다).
    @Test func sizeAndHashMismatchStopBeforeUnzip() async throws {
        let base = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: base) }
        let fake = try FakeBundleArchive.make(in: base)
        let runner = ScriptedProcessRunner()
        let verifier = UpdateVerifier(processes: runner, signing: FakeSigning.adHoc)

        var wrongSize = fake.release
        wrongSize.size += 1
        await #expect(throws: UpdateFailure.sizeMismatch) {
            _ = try await verifier.prepare(try preparedFolder(base, with: fake.data), release: wrongSize)
        }
        var wrongHash = fake.release
        wrongHash.sha256 = String(repeating: "a", count: 64)
        await #expect(throws: UpdateFailure.hashMismatch) {
            _ = try await verifier.prepare(try preparedFolder(base, with: fake.data), release: wrongHash)
        }
        var flipped = fake.data
        flipped[flipped.count / 2] ^= 0xFF
        await #expect(throws: UpdateFailure.hashMismatch) {
            _ = try await verifier.prepare(try preparedFolder(base, with: flipped), release: fake.release)
        }
        #expect(runner.calls.isEmpty)
    }

    // 규칙: 압축이 아니면 풀기 실패, 번들 하나가 아니거나 id·버전·빌드·실행 파일·서명이 틀리면 각각의 실패.
    @Test func bundleChecksRejectEachProblem() async throws {
        let base = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: base) }
        func attempt(_ fake: FakeBundleArchive, release: AppRelease? = nil, codesign: Int32 = 0) async throws -> UpdateFailure? {
            let runner = ScriptedProcessRunner()
            runner.codesignStatus = codesign
            do {
                _ = try await UpdateVerifier(processes: runner, signing: FakeSigning.adHoc).prepare(try preparedFolder(base, with: fake.data), release: release ?? fake.release)
                return nil
            } catch let failure as UpdateFailure {
                return failure
            }
        }
        #expect(try await attempt(try FakeBundleArchive.make(in: base, name: "Other.app")) == .bundleMissing)
        #expect(try await attempt(try FakeBundleArchive.make(in: base, extraTopLevel: "README.txt")) == .bundleMissing)
        #expect(try await attempt(try FakeBundleArchive.make(in: base, bundleID: "com.example.other")) == .wrongBundleIdentifier)
        #expect(try await attempt(try FakeBundleArchive.make(in: base, version: "0.3.0")) == .versionMismatch)
        #expect(try await attempt(try FakeBundleArchive.make(in: base, build: "202612121031")) == .versionMismatch)
        #expect(try await attempt(try FakeBundleArchive.make(in: base, executable: nil)) == .executableMissing)
        #expect(try await attempt(try FakeBundleArchive.make(in: base, executable: "../../evil")) == .executableMissing)
        #expect(try await attempt(try FakeBundleArchive.make(in: base), codesign: 1) == .signatureInvalid)

        // zip이 아닌 바이트(크기·해시는 맞춘다).
        let junk = Data("not a zip".utf8)
        let junkFile = base.appendingPathComponent("junk.bin")
        try junk.write(to: junkFile)
        var junkRelease = try FakeBundleArchive.make(in: base).release
        junkRelease.size = junk.count
        junkRelease.sha256 = try UpdateVerifier.sha256(of: junkFile)
        let runner = ScriptedProcessRunner()
        await #expect(throws: UpdateFailure.unzipFailed) {
            _ = try await UpdateVerifier(processes: runner, signing: FakeSigning.adHoc).prepare(try preparedFolder(base, with: junk), release: junkRelease)
        }
    }

    // 규칙: 임시 서명(`codesign -s -`)한 작은 번들은 진짜 `ditto`로 풀고 진짜 `/usr/bin/codesign --verify --deep --strict`로 확인해 통과한다.
    @Test func realCodesignAcceptsAdHocSignedBundle() async throws {
        let base = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: base) }
        let fake = try FakeBundleArchive.make(in: base, machOExecutable: true, adHocSign: true)
        let folder = try preparedFolder(base, with: fake.data)
        let bundle = try await UpdateVerifier(processes: SystemProcessRunner(timeout: .seconds(60)), signing: FakeSigning.adHoc).prepare(folder, release: fake.release).url
        #expect(bundle == folder.extracted.appendingPathComponent("HEJO.app", isDirectory: true))
        // 같은 번들을 서명 뒤에 고치면 진짜 codesign이 거부한다(확인이 실제로 일어난다).
        try Data("changed".utf8).write(to: bundle.appendingPathComponent("Contents/Info.plist"), options: .atomic)
        await #expect(throws: UpdateFailure.self) {
            _ = try await UpdateVerifier(processes: SystemProcessRunner(), signing: FakeSigning.adHoc).verifyBundle(in: folder.extracted, against: fake.release)
        }
    }

    // 규칙: 번들 안에 번들 밖을 가리키는 심볼릭 링크가 있으면(서명 확인이 통과해도) 거부한다. 번들 안을 가리키는 상대 링크는 괜찮다.
    @Test func symlinkPointingOutsideIsRejected() async throws {
        let base = try makeUpdateTestFolder(); defer { try? FileManager.default.removeItem(at: base) }
        func attempt(_ link: (path: String, destination: String)) async throws -> UpdateFailure? {
            let fake = try FakeBundleArchive.make(in: base, symlink: link)
            do {
                _ = try await UpdateVerifier(processes: ScriptedProcessRunner(), signing: FakeSigning.adHoc).prepare(try preparedFolder(base, with: fake.data), release: fake.release)
                return nil
            } catch let failure as UpdateFailure {
                return failure
            }
        }
        #expect(try await attempt(("Contents/Resources/escape", "../../../../outside")) == .linkOutsideBundle)
        #expect(try await attempt(("Contents/Resources/absolute", "/etc")) == .linkOutsideBundle)
        #expect(try await attempt(("Contents/Resources/root", "../..")) == .linkOutsideBundle)
        #expect(try await attempt(("Contents/Resources/inside", "../MacOS/HejoApp")) == nil)
    }
}
