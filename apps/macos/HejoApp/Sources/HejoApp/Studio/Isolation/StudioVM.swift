import Foundation
import CryptoKit
import Security
import Virtualization

enum IsolationError: Error { case unsupported, signature, image, devices, protocolViolation, timeout }

struct GuestJob: Codable {
    let id: UUID
    let phase, prompt, model, reasoning, mode: String
    let files: [String: Data]
    let assignment: UUID
    var attachments: [String: Data]? = nil

    private func checkAttachments() throws {
        guard let attachments else { return }
        guard (1...20).contains(attachments.count),
              attachments.values.reduce(0, { $0 + $1.count }) <= 256 * 1024
        else { throw IsolationError.protocolViolation }
        let denied = #"(?i)api[\s_-]*key|api\s*키|비밀\s*번호|인증\s*키|토큰|쿠키|password|passwd|authorization|bearer|cookie|secret|token|private\s+key|sk-|gh[pousr]_|github_pat_|[a-z0-9_+=/-]{28,}|@|://|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]"#
        for index in 1...attachments.count {
            guard let bytes = attachments["input-\(index).txt"],
                  (1...64 * 1024).contains(bytes.count),
                  let text = String(data: bytes, encoding: .utf8),
                  text.precomposedStringWithCompatibilityMapping.range(of: denied, options: .regularExpression) == nil
            else { throw IsolationError.protocolViolation }
        }
        try checkArtifacts(files)
    }

    func checkArtifacts(_ artifacts: [String: Data]) throws {
        guard let attachments else { return }
        for (name, bytes) in artifacts {
            guard !name.lowercased().split(separator: "/").contains(where: { attachments[String($0)] != nil }),
                  !attachments.values.contains(where: { bytes.range(of: $0) != nil })
            else { throw IsolationError.protocolViolation }
        }
    }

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

    static func parse(_ data: Data) throws -> GuestJob {
        guard data.count <= StudioVM.limit,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).subtracting(["attachments"]) ==
                  ["id", "phase", "prompt", "model", "reasoning", "mode", "files", "assignment"],
              !(object["attachments"] is NSNull)
        else { throw IsolationError.protocolViolation }
        let job = try JSONDecoder().decode(Self.self, from: data)
        guard ["plan","plan-review","implement","test","result-review"].contains(job.phase),
              ["read-only","approval","full-access"].contains(job.mode),
              job.phase == "implement" || job.mode == "read-only",
              job.prompt.utf8.count <= 65536,
              [job.model, job.reasoning].allSatisfy({
                  $0.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_./:-]{0,95}\z"#, options: .regularExpression) != nil
              }) else { throw IsolationError.protocolViolation }
        try check(job.files)
        try job.checkAttachments()
        return job
    }
}

private struct ImageManifest: Decodable {
    struct Component: Decodable {
        let source, version, sha256: String
    }
    let kernel, root: Component
    let paseo, provider, observer: Component?
    let purpose: String?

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
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verified(tool: Bool) throws -> (URL, URL) {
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
        let resource = tool ? "StudioToolImage.sha256" : "StudioImage.sha256"
        let pin = try String(contentsOf: app.appendingPathComponent("Contents/Resources/" + resource),
                             encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let base: URL
        if tool {
            base = URL(fileURLWithPath: "/private/var/db/hejo-studio/ToolImages")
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
        } else {
            base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: false)
                .appendingPathComponent("Studio/Images")
        }
        let descriptor = base.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: descriptor)
        guard data.count <= 16384, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == pin
        else { throw IsolationError.image }
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        var components = [manifest.kernel, manifest.root]
        if tool {
            guard manifest.purpose == "tool-v1", let observer = manifest.observer,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(object.keys) == ["purpose", "kernel", "root", "observer"] else { throw IsolationError.image }
            components.append(observer)
        } else {
            guard manifest.purpose == nil, let paseo = manifest.paseo, let provider = manifest.provider
            else { throw IsolationError.image }
            components += [paseo, provider]
        }
        for item in components {
            guard !item.source.isEmpty, !item.version.isEmpty,
                  item.sha256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
            else { throw IsolationError.image }
        }
        let kernel = base.appendingPathComponent("Image"), root = base.appendingPathComponent("root.img")
        guard try digest(kernel) == manifest.kernel.sha256, try digest(root) == manifest.root.sha256
        else { throw IsolationError.image }
        return (kernel, root)
    }
}

public enum StudioVM {
    static let limit = 2 << 20

    @MainActor public static func run(_ request: Data) async throws -> Data {
        try await boot(.development(GuestJob.parse(request)))
    }

    // 인증된 서버 전송 전용. 개발 헬퍼의 표준 입력에서는 선택할 수 없다.
    @MainActor static func runTool(_ request: Data, verify: @Sendable () throws -> Void) async throws -> Data {
        try verify()
        return try await boot(.tool(ToolRequest.parse(request)), verify: verify)
    }

    enum Job: Sendable {
        case development(GuestJob)
        case tool(ToolRequest)

        var isTool: Bool {
            if case .tool = self { return true }
            return false
        }
        var port: UInt32 { isTool ? 4051 : 4050 }
    }

    @MainActor private static func boot(_ job: Job, verify: @Sendable () throws -> Void = {}) async throws -> Data {
        #if arch(arm64)
        guard VZVirtualMachine.isSupported else { throw IsolationError.unsupported }
        let (kernel, root) = try ImageManifest.verified(tool: job.isTool)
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

    private struct Hello: Codable {
        let kind: String
        let id: UUID
        let assignment: UUID
        let mode, phase, model, reasoning: String
    }
    private struct Reply: Codable {
        let id: UUID
        let passed: Bool
        let output: String
        let files: [String: Data]
    }

    static func exchange(_ request: Job, fd: Int32, verify: @Sendable () throws -> Void = {}) async throws -> Data {
        let channel = try StudioFrames(fd: fd, timeout: .seconds(60))
        if case .tool(let tool) = request {
            try await channel.send(tool.probe(ready: false))
            let ready = try await channel.receive(maximum: 512)
            guard ready == (try tool.probe(ready: true)) else { throw IsolationError.protocolViolation }
            try verify()
            try await channel.send(tool.payload)
            return try tool.checkedResult(await channel.receive(maximum: 512 * 1024))
        }
        guard case .development(let job) = request else { throw IsolationError.protocolViolation }
        let encoder = JSONEncoder()
        try await channel.send(encoder.encode(Hello(kind: "probe", id: job.id, assignment: job.assignment, mode: job.mode,
                                           phase: job.phase, model: job.model, reasoning: job.reasoning)))
        let ready = try JSONDecoder().decode(Hello.self, from: await channel.receive())
        guard ready.kind == "ready", ready.id == job.id, ready.assignment == job.assignment, ready.mode == job.mode,
              ready.phase == job.phase, ready.model == job.model, ready.reasoning == job.reasoning
        else { throw IsolationError.protocolViolation }
        try await channel.send(encoder.encode(job))
        return try checkedReply(await channel.receive(), job: job)
    }

    static func checkedReply(_ data: Data, job: GuestJob) throws -> Data {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["assignment"] as? String == job.assignment.uuidString
        else { throw IsolationError.protocolViolation }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.id == job.id, reply.files.isEmpty || (job.mode != "read-only" && job.phase == "implement")
        else { throw IsolationError.protocolViolation }
        try GuestJob.check(reply.files)
        try job.checkArtifacts(reply.files)
        return try JSONEncoder().encode(reply)
    }
}
