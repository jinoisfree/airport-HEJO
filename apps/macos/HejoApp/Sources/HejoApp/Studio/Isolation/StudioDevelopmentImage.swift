import CryptoKit
import Darwin
import Foundation

/// 개발 이미지 승인 형식. purpose=development-v2와 kernel·root·executor·observer 네 구성요소만 받는다.
/// 각 구성요소는 정확히 source·version·sha256을 가진다. 옛 개발 형식(paseo·provider)·tool-v1·혼합·모르는 키는 거절한다.
struct DevelopmentManifest: Equatable, Sendable {
    struct Component: Equatable, Sendable {
        let source, version, sha256: String
    }

    static let purpose = "development-v2"
    let kernel, root, executor, observer: Component

    static func check(_ data: Data, pin: String) throws -> Self {
        guard pin.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
              (1...16384).contains(data.count), ImageManifest.hex(SHA256.hash(data: data)) == pin,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["purpose", "kernel", "root", "executor", "observer"],
              object["purpose"] as? String == purpose
        else { throw IsolationError.image }
        func component(_ name: String) throws -> Component {
            guard let fields = object[name] as? [String: Any], Set(fields.keys) == ["source", "version", "sha256"],
                  let source = fields["source"] as? String, let version = fields["version"] as? String,
                  let sha256 = fields["sha256"] as? String,
                  [source, version].allSatisfy({ (1...256).contains($0.utf8.count) &&
                      !$0.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) }),
                  sha256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
            else { throw IsolationError.image }
            return Component(source: source, version: version, sha256: sha256)
        }
        return Self(kernel: try component("kernel"), root: try component("root"),
                    executor: try component("executor"), observer: try component("observer"))
    }
}

/// 검증한 바이트 그대로의 봉인 사본(0400, 0700 개인 폴더). 부팅은 이 사본으로만 한다.
struct SealedImage: Sendable {
    let directory: URL
    let manifest: DevelopmentManifest
    var kernel: URL { directory.appendingPathComponent("Image") }
    var root: URL { directory.appendingPathComponent("root.img") }
}

enum DevelopmentImage {
    static let manifestLimit = 16384
    static let fileLimit: Int64 = 2 << 30

    private static let readFlags = O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC

    private static func trustedSource(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o222 == 0 && info.st_nlink == 1 &&
            (info.st_uid == geteuid() || info.st_uid == 0)
    }

    /// 원본 폴더의 manifest·Image·root.img를 각각 한 번만 연다. 연 기술자에서 읽은 바이트로 해시를 내고
    /// 같은 바이트를 봉인 사본에 쓴다. 해시가 승인값과 다르면 사본을 지우고 거절한다(검사 후 교체 차단).
    static func seal(from base: URL, pin: String, into directory: URL) throws -> SealedImage {
        var info = stat()
        guard base.isFileURL, lstat(base.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid() || info.st_uid == 0, info.st_mode & 0o022 == 0
        else { throw IsolationError.image }
        let manifest = try DevelopmentManifest.check(readManifest(base.appendingPathComponent("manifest.json")), pin: pin)
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw IsolationError.image }
        defer { close(folder) }
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700
        else { throw IsolationError.image }
        do {
            try copy(base.appendingPathComponent("Image"), to: "Image", in: folder, sha256: manifest.kernel.sha256)
            try copy(base.appendingPathComponent("root.img"), to: "root.img", in: folder, sha256: manifest.root.sha256)
        } catch {
            unlinkat(folder, "Image", 0)
            unlinkat(folder, "root.img", 0)
            throw error
        }
        let sealed = SealedImage(directory: directory, manifest: manifest)
        try verifySealed(sealed)
        return sealed
    }

    private static func readManifest(_ url: URL) throws -> Data {
        let fd = open(url.path, readFlags)
        guard fd >= 0 else { throw IsolationError.image }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, trustedSource(info), info.st_size <= manifestLimit else { throw IsolationError.image }
        var data = Data(count: manifestLimit + 1)
        var total = 0
        while total < data.count {
            let n = data.withUnsafeMutableBytes { read(fd, $0.baseAddress!.advanced(by: total), $0.count - total) }
            if n > 0 { total += n } else if n < 0 && errno == EINTR { continue } else if n == 0 { break }
            else { throw IsolationError.image }
        }
        guard total <= manifestLimit else { throw IsolationError.image }
        return data.prefix(total)
    }

    private static func copy(_ source: URL, to name: String, in folder: Int32, sha256: String) throws {
        let input = open(source.path, readFlags)
        guard input >= 0 else { throw IsolationError.image }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, trustedSource(info), info.st_size > 0, info.st_size <= fileLimit
        else { throw IsolationError.image }
        let output = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw IsolationError.image }
        defer { close(output) }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let n = read(input, &buffer, buffer.count)
            if n == 0 { break }
            if n < 0 { if errno == EINTR { continue }; throw IsolationError.image }
            total += Int64(n)
            guard total <= fileLimit else { throw IsolationError.image }
            hash.update(data: buffer[0..<n])
            var offset = 0
            while offset < n {
                let written = buffer.withUnsafeBytes { write(output, $0.baseAddress!.advanced(by: offset), n - offset) }
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw IsolationError.image }
                offset += written
            }
        }
        guard ImageManifest.hex(hash.finalize()) == sha256, fsync(output) == 0, fchmod(output, 0o400) == 0
        else { throw IsolationError.image }
    }

    /// 봉인 사본을 다시 열어 소유·권한·해시를 확인한다. 부팅 직전과 종료 후에 부른다.
    static func verifySealed(_ image: SealedImage) throws {
        for (url, expected) in [(image.kernel, image.manifest.kernel.sha256), (image.root, image.manifest.root.sha256)] {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw IsolationError.image }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
                  info.st_mode & 0o777 == 0o400, info.st_nlink == 1 else { throw IsolationError.image }
            var hash = SHA256()
            var buffer = [UInt8](repeating: 0, count: 1 << 20)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n == 0 { break }
                if n < 0 { if errno == EINTR { continue }; throw IsolationError.image }
                hash.update(data: buffer[0..<n])
            }
            guard ImageManifest.hex(hash.finalize()) == expected else { throw IsolationError.image }
        }
    }

    /// 제품 경로: 서명·가상화 권한 확인 → 앱 묶음의 StudioImage.sha256 → Application Support/Studio/Images.
    static func verified(into directory: URL) throws -> SealedImage {
        let app = try ImageManifest.signedApp()
        let pin = try ImageManifest.pin(app, resource: "StudioImage.sha256")
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: false)
            .appendingPathComponent("Studio/Images")
        return try seal(from: base, pin: pin, into: directory)
    }
}

/// 작업 VM 한 개의 개인 폴더(봉인 사본). 사용자별 임시 영역 아래 0700이며 작업이 끝나면 지운다.
enum StudioRunDirectory {
    static func defaultBase() throws -> URL {
        try StudioJobSocketBase.userTemporary().appendingPathComponent("hejo-studio-run", isDirectory: true)
    }

    static func create(in base: URL) throws -> URL {
        if mkdir(base.path, 0o700) != 0 && errno != EEXIST { throw IsolationError.devices }
        var info = stat()
        guard lstat(base.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              info.st_mode & 0o777 == 0o700 else { throw IsolationError.devices }
        sweep(base)
        var template = Array(base.appendingPathComponent("run.\(getpid()).XXXXXX").path.utf8CString)
        guard let made = mkdtemp(&template) else { throw IsolationError.devices }
        let path = String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        _ = made
        guard chmod(path, 0o700) == 0 else { throw IsolationError.devices }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// 강제 종료로 남은 폴더 중 만든 프로세스가 이미 없는 것만 지운다.
    static func sweep(_ base: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        for name in names {
            let parts = name.split(separator: ".")
            guard parts.count == 3, parts[0] == "run", let pid = pid_t(parts[1]), pid > 0, pid != getpid(),
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            remove(base.appendingPathComponent(name))
        }
    }

    static func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// 사용자별 임시 영역(confstr). 환경 변수에 의존하지 않는다.
enum StudioJobSocketBase {
    static func userTemporary() throws -> URL {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard count > 1, count <= buffer.count else { throw IsolationError.devices }
        let path = String(decoding: buffer.prefix(count - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
