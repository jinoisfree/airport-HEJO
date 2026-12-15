import CryptoKit
import Darwin
import Foundation
import StudioIPC

/// 관측 채널 전용 구성요소. 실행 경로와 분리된 자기 스레드에서 관측 줄을 읽고,
/// 불변식(인터페이스 lo만, 루트 읽기 전용, 게스트 개발 세션 0, 순번 연속)을 확인한 줄에만 `ack <seq>`를 보낸다.
/// 실행 경로는 `refusal`만 읽는다. 1.5초 넘게 확인된 줄이 없거나 위반이 있으면 쓰기·실행·반출을 모두 거절한다.
final class StudioObserverWatch: @unchecked Sendable {
    private let fd: Int32
    private let staleAfter: Duration
    private let record: @Sendable (String) -> Void
    private let violation: @Sendable (String) -> Void
    private let lock = NSLock()
    private var lastSeen: ContinuousClock.Instant?
    private var lastSeq: Int?
    private var violated: String?

    init(fd: Int32, staleAfter: Duration = .milliseconds(1500),
         record: @escaping @Sendable (String) -> Void, violation: @escaping @Sendable (String) -> Void) {
        self.fd = fd
        self.staleAfter = staleAfter
        self.record = record
        self.violation = violation
    }

    func start() {
        Thread.detachNewThread { [self] in loop() }
    }

    private var exited = false
    private var stopping = false

    /// 관측 통로를 끊는다. 읽기 스레드와 이 호출 중 나중 쪽이 기술자를 닫는다.
    func stop() {
        lock.withLock {
            if violated == nil { violated = "stopped" }
            guard !stopping else { return }
            stopping = true
            if exited { close(fd) } else { shutdown(fd, SHUT_RDWR) }
        }
    }

    var refusal: StudioToolRefusal? {
        lock.withLock {
            guard violated == nil, let lastSeen, ContinuousClock.now - lastSeen <= staleAfter else { return .observerLost }
            return nil
        }
    }

    var hasReported: Bool { lock.withLock { lastSeen != nil } }

    func waitFirstReport(timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if hasReported { return true }
            if lock.withLock({ violated != nil }) { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return hasReported
    }

    private func fail(_ reason: String) {
        let first = lock.withLock { () -> Bool in
            guard violated == nil else { return false }
            violated = reason
            return true
        }
        if first { violation(reason) }
    }

    private func loop() {
        defer {
            lock.withLock {
                exited = true
                if stopping { close(fd) }
            }
        }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            buffer.append(contentsOf: chunk[0..<n])
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[(end + 1)...])
                if !line.isEmpty { handle(line) }
            }
            if buffer.count > 64 * 1024 { fail("observer_malformed"); break }
        }
        fail("observer_closed")
    }

    private func handle(_ line: Data) {
        let text = String(decoding: line, as: UTF8.self)
        record(text)
        guard lock.withLock({ violated == nil }) else { return }
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let seq = object["seq"] as? Int, object["files"] is [String: Any], object["agent_procs"] is [Any]
        else { return fail("observer_malformed") }
        guard object["ifaces"] as? [String] == ["lo"], object["root_ro"] as? Bool == true,
              object["dev_sessions"] as? Int == 0 else { return fail("observer_violation") }
        let ordered = lock.withLock { () -> Bool in
            defer { lastSeq = seq }
            return lastSeq.map { seq == $0 + 1 } ?? (seq >= 0)
        }
        guard ordered else { return fail("observer_gap") }
        let ack = Array("ack \(seq)\n".utf8)
        var offset = 0
        while offset < ack.count {
            let written = ack.withUnsafeBytes { write(fd, $0.baseAddress!.advanced(by: offset), ack.count - offset) }
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { return fail("observer_closed") }
            offset += written
        }
        lock.withLock { lastSeen = .now }
    }
}

/// 실행기 요청 값. 요청에는 문자열·문자열 목록·객체만 들어간다.
enum GuestValue: Sendable, Equatable {
    case string(String)
    case list([String])
    case object([String: GuestValue])

    /// 실행기 canonical과 같은 바이트: `json.dumps(sort_keys=True, separators=(",", ":"), ensure_ascii=False)`.
    /// 키는 코드 포인트 순, 비ASCII는 그대로, `"` `\` 와 제어 문자만 이스케이프(\b \f \n \r \t 외에는 \u00xx 소문자).
    func canonical(into out: inout [UInt8]) {
        switch self {
        case .string(let text): Self.quote(text, into: &out)
        case .list(let items):
            out.append(0x5b)
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(0x2c) }
                Self.quote(item, into: &out)
            }
            out.append(0x5d)
        case .object(let fields):
            out.append(0x7b)
            let keys = fields.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) { $0.value < $1.value } }
            for (index, key) in keys.enumerated() {
                if index > 0 { out.append(0x2c) }
                Self.quote(key, into: &out)
                out.append(0x3a)
                fields[key]!.canonical(into: &out)
            }
            out.append(0x7d)
        }
    }

    static func canonical(_ fields: [String: GuestValue]) -> Data {
        var out: [UInt8] = []
        GuestValue.object(fields).canonical(into: &out)
        return Data(out)
    }

    private static func quote(_ text: String, into out: inout [UInt8]) {
        let hex = Array("0123456789abcdef".utf8)
        out.append(0x22)
        for byte in text.utf8 {
            switch byte {
            case 0x22: out += [0x5c, 0x22]
            case 0x5c: out += [0x5c, 0x5c]
            case 0x08: out += [0x5c, 0x62]
            case 0x0c: out += [0x5c, 0x66]
            case 0x0a: out += [0x5c, 0x6e]
            case 0x0d: out += [0x5c, 0x72]
            case 0x09: out += [0x5c, 0x74]
            case 0..<0x20: out += [0x5c, 0x75, 0x30, 0x30, hex[Int(byte >> 4)], hex[Int(byte & 15)]]
            default: out.append(byte)
            }
        }
        out.append(0x22)
    }
}

/// seed를 넣거나 확인하지 못함. 작업 소켓을 열지 않고 끝낸다.
struct StudioSeedFailure: Error, Equatable {
    let path: String
}

/// 게스트 실행기 제어 채널(vsock 4050). 한 줄 JSON 요청과 같은 id의 응답 한 줄을 엄격히 순서대로 주고받는다.
/// 응답을 확인하지 못하면 채널을 버리고 같은 요청을 다시 보내지 않는다.
/// 요청은 실행기 규약(README "실행기")을 따른다: 정확한 키 집합, `executor` 버전, `input`(input을 뺀 정규 JSON의 SHA256),
/// 배정 요청마다 `assignment`와 `step`.
actor StudioGuestControl {
    private let fd: Int32
    private var buffer = Data()
    private var counter = 0
    private var broken = false
    /// 실행기 VERSION. 준비 신호와 모든 요청이 같아야 한다.
    static let executorVersion = "2.0.0"
    /// 요청 줄 상한(실행기 MAX_LINE). 넘으면 보내지 않고 bad_request로 답한다.
    static let requestLimit = 2 << 20
    /// 응답 줄 상한. 실행기는 응답 줄을 자르지 않는다: 반출 1.5 MiB·읽기 512 KiB에 제어 문자 이스케이프(6배)가 붙을 수 있다.
    static let lineLimit = 12 << 20
    static let emptySHA256 = StudioSeedFile.digest("")

    init(fd: Int32) throws {
        self.fd = fd
        var one: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0
        else { throw IsolationError.devices }
    }

    deinit { close(fd) }

    private func readLine(until deadline: ContinuousClock.Instant) async throws -> Data {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[(end + 1)...])
                return line
            }
            guard buffer.count <= Self.lineLimit else { throw IsolationError.protocolViolation }
            try Task.checkCancellation()
            // 먼저 읽어 보고 기다릴 때만 시한을 본다(늦게 깨어나도 이미 온 줄은 받는다).
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]) }
            else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                guard ContinuousClock.now < deadline else { throw IsolationError.timeout }
                try await Task.sleep(for: .milliseconds(5))
            }
            else { throw IsolationError.protocolViolation }
        }
    }

    private func writeAll(_ bytes: Data, until deadline: ContinuousClock.Instant) async throws {
        var offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw IsolationError.timeout }
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress!.advanced(by: offset), bytes.count - offset) }
            if n > 0 { offset += n }
            else if n < 0 && (errno == EAGAIN || errno == EINTR) { try await Task.sleep(for: .milliseconds(5)) }
            else { throw IsolationError.protocolViolation }
        }
    }

    /// 실행기의 첫 줄 `{"event":"ready","executor":<VERSION>,...}`을 기다린다.
    func awaitReady(timeout: Duration) async throws {
        do {
            let line = try await readLine(until: .now + timeout)
            guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["event"] as? String == "ready", object["executor"] as? String == Self.executorVersion
            else { throw IsolationError.protocolViolation }
        } catch {
            broken = true
            throw error
        }
    }

    /// 요청 한 건. 응답 객체에서 id를 뺀 JSON을 돌려준다.
    /// 줄이 실행기 상한을 넘으면 보내지 않고 실행기와 같은 bad_request를 돌려준다(채널은 그대로 쓸 수 있다).
    func call(_ command: String, fields: [String: GuestValue] = [:], timeout: Duration = .seconds(30)) async throws -> Data {
        guard !broken else { throw IsolationError.protocolViolation }
        counter += 1
        let id = "h\(counter)"
        var request = fields
        request["id"] = .string(id)
        request["cmd"] = .string(command)
        request["executor"] = .string(Self.executorVersion)
        let input = ImageManifest.hex(SHA256.hash(data: GuestValue.canonical(request)))
        request["input"] = .string(input)
        var line = GuestValue.canonical(request)
        guard line.count <= Self.requestLimit else { return StudioToolRefusal.badRequest.reply }
        line.append(10)
        broken = true
        let deadline = ContinuousClock.now + timeout
        try await writeAll(line, until: deadline)
        let reply = try await readLine(until: deadline)
        guard var object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
              object["id"] as? String == id, let ok = object["ok"] as? Bool else { throw IsolationError.protocolViolation }
        // 받아들인 요청의 응답은 같은 명령·버전·입력 해시를 되돌려 준다.
        if ok {
            guard object["cmd"] as? String == command, object["executor"] as? String == Self.executorVersion,
                  object["input"] as? String == input else { throw IsolationError.protocolViolation }
        }
        object.removeValue(forKey: "id")
        broken = false
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// 배정 요청 한 건(write·read·list·run·export·revoke). 배정은 `work`, 단계는 `implement`다.
    func bound(_ command: String, assignment: String = StudioWorkScope.assignment, fields: [String: GuestValue] = [:],
               timeout: Duration = .seconds(30)) async throws -> Data {
        var request = fields
        request["assignment"] = .string(assignment)
        request["step"] = .string(StudioWorkScope.step)
        return try await call(command, fields: request, timeout: timeout)
    }

    private func fail() -> IsolationError {
        broken = true
        return .protocolViolation
    }

    /// 배정 `work`(단계 implement)와 허용 파일. 한 번만 보낸다. 실행기는 빈 /work에 배정 파일만 빈 파일로 만든다.
    /// 응답은 `{"assignments":{"work":{"step":"implement","files":{경로: 빈 파일 해시}}}}`여야 한다.
    func configure(files: [String]) async throws {
        let spec = GuestValue.object([StudioWorkScope.assignment: .object([
            "step": .string(StudioWorkScope.step), "files": .list(files)])])
        let reply = try await call("configure", fields: ["assignments": spec])
        guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
              object["ok"] as? Bool == true,
              let assignments = object["assignments"] as? [String: Any], assignments.count == 1,
              let work = assignments[StudioWorkScope.assignment] as? [String: Any],
              Set(work.keys) == ["step", "files"], work["step"] as? String == StudioWorkScope.step,
              let hashes = work["files"] as? [String: String], Set(hashes.keys) == Set(files), hashes.count == files.count,
              hashes.values.allSatisfy({ $0 == Self.emptySHA256 })
        else { throw fail() }
    }

    /// seed 내용을 실행기 write로 넣고, 응답 해시·크기와 list로 다시 읽은 해시가 모두 seed와 같아야 한다.
    func seed(_ files: [StudioSeedFile]) async throws {
        for file in files {
            let reply = try await bound("write", fields: ["path": .string(file.path), "content": .string(file.content)])
            guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
                  object["ok"] as? Bool == true, object["path"] as? String == file.path,
                  object["sha256"] as? String == file.sha256, object["size"] as? Int == file.content.utf8.count
            else { throw StudioSeedFailure(path: file.path) }
        }
        let listed = try await bound("list")
        guard let object = try JSONSerialization.jsonObject(with: listed) as? [String: Any],
              object["ok"] as? Bool == true, let hashes = object["files"] as? [String: String],
              hashes == Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.sha256) })
        else { throw StudioSeedFailure(path: "") }
    }
}

/// 작업 소켓에서 판정을 통과한 호출만 게스트 실행기로 보낸다. 반출 내용은 모델에 돌려주지 않고 앱으로만 보낸다.
struct StudioJobGuest: StudioGuestExecutor {
    let control: StudioGuestControl
    /// 확정 범위 파일. 반출은 이 경로만 받는다.
    let files: Set<String>
    /// 관측 확인. 거절이면 게스트에 보내지 않는다.
    let gate: @Sendable () -> StudioToolRefusal?
    let exported: @Sendable (_ files: [StudioSeedFile]) -> Void

    /// 모델에 돌려주는 필드. 반출 내용(content)은 넣지 않는다.
    private static let passed: [StudioGuestCall.Operation: Set<String>] = [
        .write: ["path", "sha256", "size"],
        .read: ["path", "sha256", "content"],
        .list: ["files"],
        .run: ["test", "exit_code", "signal", "timed_out", "output_limit", "truncated", "output", "output_sha256",
               "leftover", "duration"],
        .export: [],
    ]

    func perform(_ call: StudioGuestCall) async throws -> Data {
        if let refusal = gate() { return refusal.reply }
        var fields: [String: GuestValue] = [:]
        switch call.operation {
        case .write, .read:
            if let path = call.path { fields["path"] = .string(path) }
            if let content = call.content { fields["content"] = .string(content) }
        case .run:
            if let test = call.path { fields["test"] = .string(test) }
        case .list, .export: break
        }
        let reply = try await control.bound(call.operation.rawValue, assignment: call.assignment, fields: fields,
                                            timeout: call.operation == .run ? .seconds(150) : .seconds(30))
        guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
              let ok = object["ok"] as? Bool else { throw IsolationError.protocolViolation }
        var answer: [String: Any] = ["ok": ok]
        if !ok {
            answer["reason"] = object["reason"] as? String ?? "bad_request"
        } else {
            for key in Self.passed[call.operation] ?? [] { answer[key] = object[key] }
            if call.operation == .export {
                let files = try exportedFiles(object["files"])
                exported(files)
                answer["files"] = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.sha256) })
            }
        }
        return try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// 실행기 export 응답 `{"files": {경로: {"sha256", "content"}}}`. 범위 파일 전부가 정확히 한 번씩, 해시가 맞아야 한다.
    private func exportedFiles(_ value: Any?) throws -> [StudioSeedFile] {
        guard let map = value as? [String: Any], Set(map.keys) == files else { throw IsolationError.protocolViolation }
        let result = try map.keys.sorted().map { path -> StudioSeedFile in
            guard let entry = map[path] as? [String: Any], Set(entry.keys) == ["sha256", "content"],
                  let sha256 = entry["sha256"] as? String, let content = entry["content"] as? String
            else { throw IsolationError.protocolViolation }
            return StudioSeedFile(path: path, sha256: sha256, content: content)
        }
        guard StudioWorkScope.validExport(result) else { throw IsolationError.protocolViolation }
        return result
    }
}
