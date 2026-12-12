// 서명한 곳 고정 시험용: 시험마다 만드는 임시 키체인과 그 안의 자체 서명 코드 서명 인증서.
// 키체인은 시험 폴더 안의 파일이고 모든 명령에 그 경로를 직접 준다(`security … <키체인>`, `codesign --keychain`).
// 로그인 키체인·키체인 검색 목록·기본 키체인·신뢰 설정·파티션 목록은 건드리지 않는다. 끝나면 `security delete-keychain`으로 지운다.
import Foundation
@testable import HejoApp

struct SigningToolError: Error, CustomStringConvertible {
    let description: String
}

/// 프로세스를 기다리는 느린 준비(키 만들기·서명)를 Swift 동시성 스레드 풀 밖(GCD)에서 돌린다.
/// 풀의 스레드를 오래 붙잡으면 같이 도는 다른 시험의 기다림이 시간 안에 끝나지 못한다.
func offThePool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
    }
}

final class TemporarySigningKeychain: @unchecked Sendable {
    static let openssl = "/usr/bin/openssl"
    static let security = "/usr/bin/security"
    static let codesign = "/usr/bin/codesign"

    /// 시험에 필요한 도구가 모두 있는가(없으면 그 시험은 이유를 밝히고 건너뛴다).
    static var toolsAvailable: Bool {
        [openssl, security, codesign].allSatisfy { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let unavailableReason = "/usr/bin/openssl·security·codesign 중 하나가 없어 임시 서명 인증서를 만들 수 없다"

    let folder: URL
    let keychain: URL
    /// 만들기 전의 키체인 검색 목록(`security list-keychains` 출력). `cleanup`이 그대로인지 확인한다.
    let searchListBefore: String
    private let password: String

    init() throws {
        searchListBefore = try Self.run(Self.security, ["list-keychains"])
        folder = try makeUpdateTestFolder("hejo-signing-test")
        keychain = folder.appendingPathComponent("test.keychain-db")
        password = UUID().uuidString + UUID().uuidString
        try Self.run(Self.security, ["create-keychain", "-p", password, keychain.path])
        try Self.run(Self.security, ["set-keychain-settings", keychain.path])
        try Self.run(Self.security, ["unlock-keychain", "-p", password, keychain.path])
    }

    /// 이름 `name`의 RSA 2048 자체 서명 코드 서명 인증서를 만들어 이 키체인에 넣고 SHA-1(대문자 40자)을 돌려준다.
    /// 키 재료는 이 시험 폴더 안에만 잠깐 두고 지운다.
    func makeIdentity(_ name: String) throws -> String {
        let work = folder.appendingPathComponent("identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let config = """
        [req]
        distinguished_name = dn
        prompt = no
        x509_extensions = ext
        [dn]
        CN = \(name)
        [ext]
        basicConstraints = critical,CA:false
        keyUsage = critical,digitalSignature
        extendedKeyUsage = critical,codeSigning
        subjectKeyIdentifier = hash

        """
        let configURL = work.appendingPathComponent("req.cnf")
        let key = work.appendingPathComponent("key.pem")
        let cert = work.appendingPathComponent("cert.pem")
        try Data(config.utf8).write(to: configURL)
        try Self.run(Self.openssl, ["genrsa", "-out", key.path, "2048"])
        try Self.run(Self.openssl, [
            "req", "-x509", "-new", "-key", key.path, "-out", cert.path, "-days", "2", "-sha256", "-config", configURL.path,
        ])
        try Self.run(Self.security, ["import", key.path, "-k", keychain.path, "-t", "priv", "-f", "openssl", "-T", Self.codesign])
        try Self.run(Self.security, ["import", cert.path, "-k", keychain.path, "-t", "cert", "-f", "pemseq"])
        let fingerprint = try Self.run(Self.openssl, ["x509", "-in", cert.path, "-noout", "-fingerprint", "-sha1"])
        let sha1 = fingerprint.split(separator: "=").last.map { $0.replacingOccurrences(of: ":", with: "") }?
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        guard sha1.count == 40 else { throw SigningToolError(description: "인증서 SHA-1을 읽지 못했다") }
        return sha1
    }

    /// build-app.sh(sign-app.sh)와 같은 방식: 찾은 인증서의 SHA-1로 서명하고 지정 요구 사항을 정해 둔다.
    func sign(_ bundle: URL, identity sha1: String) throws {
        try Self.run(Self.codesign, [
            "--force", "--deep", "--sign", sha1, "--keychain", keychain.path,
            "--requirements", "=designated => \(Self.requirement(for: sha1))", bundle.path,
        ])
    }

    /// 빌드가 정하는 지정 요구 사항 글(Security 프레임워크가 돌려주는 모양: 해시는 소문자).
    static func requirement(for sha1: String) -> String {
        "identifier \"app.hejo.HEJO\" and certificate leaf = H\"\(sha1.lowercased())\""
    }

    static func adHocSign(_ bundle: URL) throws {
        try run(codesign, ["--force", "--deep", "--sign", "-", bundle.path])
    }

    /// 지정 요구 사항을 만족하는 서명 가능한 작은 HEJO.app(실행 파일은 `/usr/bin/true` 사본, 실행하지 않는다).
    static func makeApp(at bundle: URL, build: String = "202601010000", version: String = "0.1.0") throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: bundle.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try fileManager.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bundle.appendingPathComponent("Contents/MacOS/HejoApp"))
        try Data("resource".utf8).write(to: bundle.appendingPathComponent("Contents/Resources/data.txt"))
        let plist: [String: Any] = [
            "CFBundleIdentifier": "app.hejo.HEJO", "CFBundleExecutable": "HejoApp", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version, "CFBundleVersion": build, "HejoBuildCommit": "a1b2c3d",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
    }

    /// 임시 키체인을 지우고 폴더를 치운다. 검색 목록이 만들기 전과 글자 그대로 같고 키체인 파일이 남지 않았으면 `true`.
    @discardableResult
    func cleanup() -> Bool {
        _ = try? Self.run(Self.security, ["delete-keychain", keychain.path])
        try? FileManager.default.removeItem(at: folder)
        let after = (try? Self.run(Self.security, ["list-keychains"])) ?? ""
        return after == searchListBefore && !FileManager.default.fileExists(atPath: keychain.path)
    }

    /// 명령을 돌려 표준 출력을 돌려준다. 실패하면 명령 이름과 종료 코드로 던진다(값·경로는 담지 않는다).
    @discardableResult
    static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SigningToolError(description: "\((executable as NSString).lastPathComponent) \(arguments.first ?? "") 실패(\(process.terminationStatus))")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
