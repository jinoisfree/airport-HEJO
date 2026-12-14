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

/// 게스트 실행기 제어 채널(vsock 4050). 한 줄 JSON 요청과 같은 id의 응답 한 줄을 엄격히 순서대로 주고받는다.
/// 응답을 확인하지 못하면 채널을 버리고 같은 요청을 다시 보내지 않는다.
actor StudioGuestControl {
    private let fd: Int32
    private var buffer = Data()
    private var counter = 0
    private var broken = false
    static let lineLimit = 2 << 20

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
            guard ContinuousClock.now < deadline else { throw IsolationError.timeout }
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]) }
            else if n < 0 && (errno == EAGAIN || errno == EINTR) { try await Task.sleep(for: .milliseconds(5)) }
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

    /// 실행기의 첫 줄 `{"event":"ready",...}`을 기다린다.
    func awaitReady(timeout: Duration) async throws {
        do {
            let line = try await readLine(until: .now + timeout)
            guard let object = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["event"] as? String == "ready" else { throw IsolationError.protocolViolation }
        } catch {
            broken = true
            throw error
        }
    }

    /// 요청 한 건. 응답 객체에서 id를 뺀 JSON을 돌려준다.
    func call(_ command: String, fields: [String: String] = [:], assignments: [String: String]? = nil,
              timeout: Duration = .seconds(30)) async throws -> Data {
        guard !broken else { throw IsolationError.protocolViolation }
        broken = true
        counter += 1
        let id = "h\(counter)"
        var request: [String: Any] = fields
        request["id"] = id
        request["cmd"] = command
        if let assignments { request["assignments"] = assignments }
        let deadline = ContinuousClock.now + timeout
        var line = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys, .withoutEscapingSlashes])
        line.append(10)
        try await writeAll(line, until: deadline)
        let reply = try await readLine(until: deadline)
        guard var object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
              object["id"] as? String == id, object["ok"] is Bool else { throw IsolationError.protocolViolation }
        object.removeValue(forKey: "id")
        broken = false
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// 배정 ID → 허용 파일. 한 번만 보낸다. 실행기가 돌려준 배정이 같아야 한다.
    func configure(_ assignments: [String: String]) async throws {
        let reply = try await call("configure", assignments: assignments)
        guard let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
              object["ok"] as? Bool == true, object["assignments"] as? [String: String] == assignments
        else { broken = true; throw IsolationError.protocolViolation }
    }
}

/// 작업 소켓에서 판정을 통과한 호출만 게스트 실행기로 보낸다. 반출 내용은 모델에 돌려주지 않고 앱으로만 보낸다.
struct StudioJobGuest: StudioGuestExecutor {
    let control: StudioGuestControl
    let observer: StudioObserverWatch
    let exported: @Sendable (_ assignment: String, _ sha256: String, _ content: String) -> Void

    private static let passed: Set<String> = ["ok", "reason", "sha256", "content", "files", "exit_code", "output", "path"]

    func perform(_ call: StudioGuestCall) async throws -> Data {
        if let refusal = observer.refusal { return refusal.reply }
        var fields = ["assignment": call.assignment]
        if let path = call.path { fields["path"] = path }
        if let content = call.content { fields["content"] = content }
        let reply = try await control.call(call.operation.rawValue, fields: fields,
                                           timeout: call.operation == .run ? .seconds(150) : .seconds(30))
        guard var object = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
              let ok = object["ok"] as? Bool else { throw IsolationError.protocolViolation }
        object = object.filter { Self.passed.contains($0.key) }
        if call.operation == .export {
            let content = object.removeValue(forKey: "content") as? String
            if ok {
                guard let content, let sha256 = object["sha256"] as? String,
                      ImageManifest.hex(SHA256.hash(data: Data(content.utf8))) == sha256,
                      content.utf8.count <= 512 * 1024 else { throw IsolationError.protocolViolation }
                exported(call.assignment, sha256, content)
            }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
