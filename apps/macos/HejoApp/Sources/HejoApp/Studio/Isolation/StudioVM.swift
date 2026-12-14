import Foundation
import CryptoKit
import Security
import Virtualization

enum IsolationError: Error { case unsupported, signature, image, devices, protocolViolation, timeout }

/// 게스트와 주고받는 파일 묶음의 경로 규칙. 도구 전용 요청(tool-v1)이 쓴다.
enum GuestFiles {
    static func check(_ files: [String: Data]) throws {
        var seen = Set<String>()
        guard files.count <= 128 else { throw IsolationError.protocolViolation }
        for (path, bytes) in files {
            guard bytes.count <= 512 * 1024, path.utf8.count <= 240,
                  seen.insert(path.lowercased()).inserted,
                  path.components(separatedBy: "/").allSatisfy({
                      $0.range(of: #"\A[A-Za-z0-9_-][A-Za-z0-9_.-]*\z"#, options: .regularExpression) != nil
                  }) else { throw IsolationError.protocolViolation }
        }
    }
}

/// 도구 전용(tool-v1) 이미지 승인. 개발 이미지는 DevelopmentManifest가 따로 검사한다.
struct ImageManifest: Decodable {
    struct Component: Decodable {
        let source, version, sha256: String
    }
    let kernel, root: Component
    let observer: Component?
    let purpose: String?

    static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func digest(_ url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw IsolationError.image }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o222 == 0, info.st_nlink == 1 else { throw IsolationError.image }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hex(hash.finalize())
    }

    /// 서명된 앱 묶음 안의 서명된 헬퍼이고 가상화 권한이 있을 때만 앱 묶음 위치를 돌려준다.
    static func signedApp() throws -> URL {
        let app = Bundle.main.executableURL!.deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var bundle: SecStaticCode?
        var helper: SecCode?
        let flags = SecCSFlags(rawValue: 0)
        guard app.pathExtension == "app",
              SecStaticCodeCreateWithPath(app as CFURL, flags, &bundle) == errSecSuccess,
              let bundle, SecStaticCodeCheckValidity(bundle, flags, nil) == errSecSuccess,
              SecCodeCopySelf(flags, &helper) == errSecSuccess, let helper,
              SecCodeCheckValidity(helper, flags, nil) == errSecSuccess,
              let task = SecTaskCreateFromSelf(nil),
              SecTaskCopyValueForEntitlement(task, "com.apple.security.virtualization" as CFString, nil) as? Bool == true
        else { throw IsolationError.signature }
        return app
    }

    static func pin(_ app: URL, resource: String) throws -> String {
        try String(contentsOf: app.appendingPathComponent("Contents/Resources/" + resource),
                   encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// tool-v1 manifest 형식 검사(파일 접근 없음). 개발 형식(development-v2)이나 옛 개발 형식은 거절된다.
    static func checkTool(_ data: Data, pin: String) throws -> Self {
        guard data.count <= 16384, hex(SHA256.hash(data: data)) == pin
        else { throw IsolationError.image }
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard manifest.purpose == "tool-v1", let observer = manifest.observer,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["purpose", "kernel", "root", "observer"] else { throw IsolationError.image }
        for item in [manifest.kernel, manifest.root, observer] {
            guard !item.source.isEmpty, !item.version.isEmpty,
                  item.sha256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
            else { throw IsolationError.image }
        }
        return manifest
    }

    static func verifiedTool() throws -> (URL, URL) {
        let app = try signedApp()
        let pin = try pin(app, resource: "StudioToolImage.sha256")
        let base = URL(fileURLWithPath: "/private/var/db/hejo-studio/ToolImages")
        var entry = base
        while entry.path != "/" {
            var info = stat()
            guard lstat(entry.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == 0, info.st_mode & 0o022 == 0 else { throw IsolationError.image }
            entry.deleteLastPathComponent()
        }
        for name in ["manifest.json", "Image", "root.img"] {
            var info = stat()
            guard lstat(base.appendingPathComponent(name).path, &info) == 0,
                  info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & 0o222 == 0, info.st_nlink == 1,
                  name != "manifest.json" || info.st_size <= 16384 else { throw IsolationError.image }
        }
        let data = try Data(contentsOf: base.appendingPathComponent("manifest.json"))
        let manifest = try checkTool(data, pin: pin)
        let kernel = base.appendingPathComponent("Image"), root = base.appendingPathComponent("root.img")
        guard try digest(kernel) == manifest.kernel.sha256, try digest(root) == manifest.root.sha256
        else { throw IsolationError.image }
        return (kernel, root)
    }
}

/// 도구 전용 일회 VM(tool-v1, 포트 4051). 개발 작업은 작업별 장기 VM(StudioJobVM)을 쓴다.
public enum StudioVM {
    static let limit = 2 << 20

    // 인증된 서버 전송 전용. 개발 헬퍼의 표준 입력에서는 선택할 수 없다.
    @MainActor static func runTool(_ request: Data, verify: @Sendable () throws -> Void) async throws -> Data {
        try verify()
        return try await boot(.tool(ToolRequest.parse(request)), verify: verify)
    }

    enum Job: Sendable {
        case tool(ToolRequest)

        var isTool: Bool { true }
        var port: UInt32 { 4051 }
    }

    @MainActor private static func boot(_ job: Job, verify: @Sendable () throws -> Void = {}) async throws -> Data {
        #if arch(arm64)
        guard VZVirtualMachine.isSupported else { throw IsolationError.unsupported }
        let (kernel, root) = try ImageManifest.verifiedTool()
        let configuration = VZVirtualMachineConfiguration()
        let loader = VZLinuxBootLoader(kernelURL: kernel)
        loader.commandLine = "root=/dev/vda ro quiet panic=1"
        configuration.bootLoader = loader
        configuration.cpuCount = 2
        configuration.memorySize = 4096 << 20
        configuration.storageDevices = [VZVirtioBlockDeviceConfiguration(
            attachment: try VZDiskImageStorageDeviceAttachment(url: root, readOnly: true))]
        configuration.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        guard configuration.networkDevices.isEmpty, configuration.directorySharingDevices.isEmpty,
              configuration.consoleDevices.isEmpty, configuration.serialPorts.isEmpty,
              configuration.graphicsDevices.isEmpty else { throw IsolationError.devices }
        if #available(macOS 15, *), !configuration.usbControllers.isEmpty { throw IsolationError.devices }
        try configuration.validate()
        let vm = VZVirtualMachine(configuration: configuration)
        try Task.checkCancellation()
        try verify()
        try await vm.start()
        do {
            guard let socket = vm.socketDevices.first as? VZVirtioSocketDevice else { throw IsolationError.devices }
            let deadline = ContinuousClock.now + .seconds(30)
            var connection: VZVirtioSocketConnection?
            while connection == nil && ContinuousClock.now < deadline {
                try Task.checkCancellation()
                connection = try? await socket.connect(toPort: job.port)
                if connection == nil { try await Task.sleep(for: .milliseconds(250)) }
            }
            guard let connection else { throw IsolationError.timeout }
            let result = try await exchange(job, fd: connection.fileDescriptor, verify: verify)
            withExtendedLifetime(connection) {}
            try await vm.stop()
            try Task.checkCancellation()
            return result
        } catch {
            if vm.canStop { try await vm.stop() }
            throw error
        }
        #else
        throw IsolationError.unsupported
        #endif
    }

    static func exchange(_ request: Job, fd: Int32, verify: @Sendable () throws -> Void = {}) async throws -> Data {
        let channel = try StudioFrames(fd: fd, timeout: .seconds(60))
        switch request {
        case .tool(let tool):
            try await channel.send(tool.probe(ready: false))
            let ready = try await channel.receive(maximum: 512)
            guard ready == (try tool.probe(ready: true)) else { throw IsolationError.protocolViolation }
            try verify()
            try await channel.send(tool.payload)
            return try tool.checkedResult(await channel.receive(maximum: 512 * 1024))
        }
    }
}
