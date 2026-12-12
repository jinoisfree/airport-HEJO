// 받은 압축 파일과 풀어 낸 번들을 설치된 앱에 손대기 전에 확인한다: 크기·SHA-256 → ditto로 풀기 → 번들 하나·번들 id·
// 버전·빌드·실행 파일·앱 밖을 가리키는 링크 없음·codesign·서명한 곳(지금 앱이 고정 인증서로 서명되어 있으면 그 지정 요구 사항).
// 하나라도 어기면 `UpdateFailure`를 던지고, 폴더 정리는 호출자(`AppUpdater`)가 한다.
import CryptoKit
import Foundation
import HejoCore

/// 업데이트를 멈춘 이유. `message`는 정보 탭에 그대로 보인다(경로·비밀 없음).
enum UpdateFailure: Error, Equatable, Sendable {
    case notConnected
    case releaseInvalid
    case workspace
    case sizeMismatch
    case hashMismatch
    case unzipFailed
    case bundleMissing
    case wrongBundleIdentifier
    case versionMismatch
    case executableMissing
    case linkOutsideBundle
    case signatureInvalid
    case signerMismatch
    case releaseChangedAgain
    case launchFailed

    var message: String {
        switch self {
        case .notConnected: return "서버에 연결되어 있지 않아요"
        case .releaseInvalid: return "서버의 업데이트 정보가 올바르지 않아요"
        case .workspace: return "업데이트를 받을 임시 폴더를 만들지 못했어요"
        case .sizeMismatch: return "받은 파일의 크기가 서버 정보와 달라요"
        case .hashMismatch: return "받은 파일의 SHA-256이 서버 정보와 달라요"
        case .unzipFailed: return "받은 파일을 풀지 못했어요"
        case .bundleMissing: return "받은 파일 안에 HEJO.app 하나만 있어야 해요"
        case .wrongBundleIdentifier: return "받은 앱의 번들 ID가 HEJO가 아니에요"
        case .versionMismatch: return "받은 앱의 버전·빌드가 서버 정보와 달라요"
        case .executableMissing: return "받은 앱에 실행 파일이 없어요"
        case .linkOutsideBundle: return "받은 앱 안에 앱 밖을 가리키는 링크가 있어요"
        case .signatureInvalid: return "받은 앱의 서명을 확인하지 못했어요"
        case .signerMismatch: return "서명한 곳이 지금 앱과 달라서 설치하지 않았어요"
        case .releaseChangedAgain: return "받는 동안 서버의 빌드가 또 바뀌었어요. 잠시 뒤 다시 확인해 주세요"
        case .launchFailed: return "업데이트 도우미를 시작하지 못했어요"
        }
    }
}

/// 확인을 마친 번들.
struct VerifiedBundle: Equatable, Sendable {
    /// 풀어 낸 `HEJO.app`(임시 폴더 안).
    var url: URL
    /// 확인할 때 본 지금 앱의 서명 종류.
    var signer: SignerKind
    /// 지금 앱이 고정 인증서로 서명되어 있으면 그 지정 요구 사항(도우미가 설치 직전에 다시 확인한다). ad-hoc이면 `nil`.
    var requirement: String?
}

/// 받은 압축 파일에서 설치할 번들을 만들어 확인한다. 시험은 가짜를 넣는다.
protocol UpdatePreparing: Sendable {
    /// `folder.archive`를 확인하고 `folder.extracted`에 풀어 확인한 `HEJO.app`을 돌려준다.
    func prepare(_ folder: UpdateFolder, release: AppRelease) async throws -> VerifiedBundle
}

struct UpdateVerifier: UpdatePreparing {
    static let appName = "HEJO.app"
    static let ditto = "/usr/bin/ditto"
    static let codesign = "/usr/bin/codesign"

    var processes: any UpdateProcessRunning
    /// 지금 앱의 서명과 받은 번들의 서명한 곳을 본다.
    var signing: any CodeSigningInspecting

    func prepare(_ folder: UpdateFolder, release: AppRelease) async throws -> VerifiedBundle {
        try await verifyArchive(folder.archive, against: release)
        try await extract(folder.archive, into: folder.extracted)
        // 풀었으면 압축 파일은 필요 없다(임시 폴더 크기를 줄인다).
        try? FileManager.default.removeItem(at: folder.archive)
        return try await verifyBundle(in: folder.extracted, against: release)
    }

    /// 크기가 정확히 같고 SHA-256(소문자 16진)이 같아야 한다. 해시는 메인 스레드 밖에서 조각으로 읽어 계산한다.
    func verifyArchive(_ archive: URL, against release: AppRelease) async throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? NSNumber)?.int64Value
        guard let size, size == Int64(release.size) else { throw UpdateFailure.sizeMismatch }
        let digest = try await Task.detached(priority: .utility) { try Self.sha256(of: archive) }.value
        guard digest == release.sha256.lowercased() else { throw UpdateFailure.hashMismatch }
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func extract(_ archive: URL, into folder: URL) async throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard try await processes.run(Self.ditto, ["-x", "-k", archive.path, folder.path]) == 0 else {
                throw UpdateFailure.unzipFailed
            }
        } catch let failure as UpdateFailure {
            throw failure
        } catch {
            throw UpdateFailure.unzipFailed
        }
    }

    /// 맨 위에 `HEJO.app` 하나만(심볼릭 링크가 아닌 폴더), 번들 id·버전·빌드가 서버 정보와 같고,
    /// `CFBundleExecutable`이 가리키는 실행 파일이 있고, 번들 안의 심볼릭 링크는 모두 번들 안을 가리키며(상대 경로),
    /// `codesign --verify --deep --strict`가 통과해야 한다. 지금 앱이 고정 인증서로 서명되어 있으면 번들은 엄격하게 올바르고
    /// 지금 앱의 지정 요구 사항을 만족해야 한다(아니면 `signerMismatch`, 서명이 깨졌으면 `signatureInvalid`).
    func verifyBundle(in folder: URL, against release: AppRelease) async throws -> VerifiedBundle {
        let fileManager = FileManager.default
        let entries = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        guard entries == [Self.appName] else { throw UpdateFailure.bundleMissing }
        let bundle = folder.appendingPathComponent(Self.appName, isDirectory: true)
        let values = try? bundle.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { throw UpdateFailure.bundleMissing }

        let plistURL = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw UpdateFailure.bundleMissing }
        guard plist["CFBundleIdentifier"] as? String == AppBuildInfo.bundleIdentifier else {
            throw UpdateFailure.wrongBundleIdentifier
        }
        guard plist["CFBundleVersion"] as? String == release.build,
              plist["CFBundleShortVersionString"] as? String == release.version
        else { throw UpdateFailure.versionMismatch }
        guard let executable = plist["CFBundleExecutable"] as? String, Self.isPlainName(executable) else {
            throw UpdateFailure.executableMissing
        }
        let executableURL = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true).appendingPathComponent(executable)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: executableURL.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              fileManager.isExecutableFile(atPath: executableURL.path)
        else { throw UpdateFailure.executableMissing }
        guard Self.linksStayInside(bundle) else { throw UpdateFailure.linkOutsideBundle }

        let status = (try? await processes.run(Self.codesign, ["--verify", "--deep", "--strict", bundle.path])) ?? -1
        guard status == 0 else { throw UpdateFailure.signatureInvalid }
        return try await verifySigner(of: bundle)
    }

    /// 지금 앱의 서명 종류를 확인할 때마다 새로 읽는다. 고정 인증서면 받은 번들이 그 지정 요구 사항을 만족해야 한다.
    /// 번들 전체를 읽는 확인이라 메인 스레드 밖에서 한다.
    func verifySigner(of bundle: URL) async throws -> VerifiedBundle {
        let signing = self.signing
        return try await Task.detached(priority: .utility) { () throws -> VerifiedBundle in
            let running = signing.runningSigner()
            guard running.kind == .identity else { return VerifiedBundle(url: bundle, signer: .adHoc, requirement: nil) }
            guard let requirement = running.requirement else { throw UpdateFailure.signerMismatch }
            switch signing.check(bundle, satisfies: requirement) {
            case .satisfied: return VerifiedBundle(url: bundle, signer: .identity, requirement: requirement)
            case .invalid: throw UpdateFailure.signatureInvalid
            case .otherSigner: throw UpdateFailure.signerMismatch
            }
        }.value
    }

    /// 번들 안의 모든 심볼릭 링크가 상대 경로이고, 링크 자리에서 글자대로 풀었을 때 번들 안에 머문다(링크를 따라 내려가지 않는다).
    static func linksStayInside(_ bundle: URL) -> Bool {
        let fileManager = FileManager.default
        // 상대 경로로 훑는다(임시 폴더 앞부분의 심볼릭 링크와 상관없이 번들 기준으로 판단한다).
        guard let enumerator = fileManager.enumerator(atPath: bundle.path) else { return false }
        while let relative = enumerator.nextObject() as? String {
            guard enumerator.fileAttributes?[.type] as? FileAttributeType == .typeSymbolicLink else { continue }
            guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: bundle.appendingPathComponent(relative).path),
                  !destination.isEmpty, !destination.hasPrefix("/")
            else { return false }
            var stack = relative.split(separator: "/").dropLast().map(String.init)
            for part in destination.split(separator: "/") {
                switch part {
                case ".": continue
                case "..":
                    guard !stack.isEmpty else { return false }
                    stack.removeLast()
                default: stack.append(String(part))
                }
            }
            guard !stack.isEmpty else { return false }
        }
        return true
    }

    /// 경로 구분자·`.`·`..`가 없는 평범한 파일 이름.
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}
