import Foundation

/// 연결에서 마지막으로 처리된 순번. 최초 그림에서만 0을 허용한다.
struct ScreenScroll: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    let id: String
    let seq: Int
    var description: String { "ScreenScroll" }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    init?(id: String, seq: Int) {
        guard id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (0...Int(Int32.max)).contains(seq) else { return nil }
        self.id = id
        self.seq = seq
    }

    private enum Key: String, CodingKey {
        case id = "scroll_id", seq = "scroll_seq"
    }

    static func decode(_ decoder: Decoder) throws -> Self? {
        let fields = try decoder.container(keyedBy: Key.self)
        guard fields.contains(.id) || fields.contains(.seq) else { return nil }
        guard let value = try Self(id: fields.decode(String.self, forKey: .id),
                                   seq: fields.decode(Int.self, forKey: .seq))
        else { throw HejoError.decoding("스크롤 식별자 또는 순번 오류") }
        return value
    }

    static func payload(id: String, seq: Int, scroll: Int, x: Double, y: Double) throws -> [String: JSONValue] {
        guard seq > 0, Self(id: id, seq: seq) != nil else {
            throw HejoError.invalidRequest(ServerMessage(message: "스크롤 식별자 또는 순번 오류"))
        }
        var fields = try BrowserPreviewInput.scroll(scroll, x: x, y: y).fields()
        fields["scroll_id"] = .string(id)
        fields["scroll_seq"] = .number(Double(seq))
        return fields
    }
}

/// 화면 레코드 본문의 그림 형식(계약 6절 **화면 연속 전송**의 `image`). 본문은 Base64가 아닌 원본 바이트다.
public enum ScreenImageFormat: String, Sendable, Equatable {
    case jpeg, png
}

/// AI가 화면에서 실제로 움직이거나 누른 자리(계약 6절 **AI 포인터**). 겹쳐 그리기에만 쓰고 입력에 쓰지 않는다.
/// 좌표는 보이는 영역 왼쪽 위 기준 0 이상 1 미만의 비율이며 메모리에서만 다룬다(설명에 넣지 않는다).
public struct ScreenPointer: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public enum Kind: String, Sendable {
        case move, click
    }

    public let kind: Kind
    public let x: Double
    public let y: Double

    /// 범위 밖이거나 유한수가 아니면 nil(그 레코드는 버린다).
    public init?(kind: Kind, x: Double, y: Double) {
        guard x.isFinite, y.isFinite, (0..<1).contains(x), (0..<1).contains(y) else { return nil }
        self.kind = kind
        self.x = x
        self.y = y
    }

    public var description: String { "ScreenPointer" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    private struct Raw: Decodable {
        let kind: String
        let x: Double
        let y: Double
    }

    private enum Key: String, CodingKey { case pointer }

    /// 레코드 헤더의 `pointer`. 형식·범위가 틀리면 nil이고 레코드를 버린다.
    static func decode(_ decoder: Decoder) -> Self? {
        guard let fields = try? decoder.container(keyedBy: Key.self),
              let raw = try? fields.decode(Raw.self, forKey: .pointer),
              let kind = Kind(rawValue: raw.kind) else { return nil }
        return Self(kind: kind, x: raw.x, y: raw.y)
    }
}

/// 이진 레코드 한 건. 본문이 없으면(`state`·`pointer`) `body`는 비어 있다.
struct ScreenRecord: Sendable {
    let header: Data
    let body: Data
}

/// 조각으로 도착하는 레코드 연속을 완성된 레코드로 나눈다. 레코드 = u32 빅엔디언 헤더 길이(1...65536) + JSON 헤더
/// + u32 빅엔디언 본문 길이 + 본문. 길이 필드만 바이트로 읽고 헤더·본문은 조각을 통째로 한 번만 복사한다.
struct ScreenRecordParser {
    static let mediaType = "application/vnd.hejo.screen-frames"
    static let maxHeader = 65536

    private enum Stage {
        case headerLength, header(Int), bodyLength, body(Int)
    }

    let maxBody: Int
    private var stage = Stage.headerLength
    private var length: UInt32 = 0
    private var lengthBytes = 0
    private var header = Data()
    private var body = Data()

    init(maxBody: Int) {
        self.maxBody = maxBody
    }

    /// 레코드 경계에 있어 남은 바이트가 없는가.
    var isIdle: Bool {
        if case .headerLength = stage { return lengthBytes == 0 }
        return false
    }

    /// 길이 오류. 생기면 그 뒤의 바이트는 읽지 않는다(앞서 완성된 레코드는 돌려준다).
    private(set) var failure: HejoError?

    /// 완성된 레코드를 돌려준다. 길이 오류는 `failure`에 남기고 `finish()`도 그 오류로 끝난다.
    mutating func append(_ chunk: Data) -> [ScreenRecord] {
        var records: [ScreenRecord] = []
        guard failure == nil else { return records }
        do {
            try read(chunk, into: &records)
        } catch {
            failure = error as? HejoError ?? HejoError.decoding("화면 응답 형식 오류")
        }
        return records
    }

    private mutating func read(_ chunk: Data, into records: inout [ScreenRecord]) throws {
        var index = chunk.startIndex
        while index < chunk.endIndex {
            switch stage {
            case .headerLength, .bodyLength:
                length = length << 8 | UInt32(chunk[index])
                lengthBytes += 1
                index += 1
                guard lengthBytes == 4 else { continue }
                let value = Int(length)
                length = 0
                lengthBytes = 0
                if case .headerLength = stage {
                    guard (1...Self.maxHeader).contains(value) else {
                        throw HejoError.decoding("화면 레코드 헤더 길이 오류")
                    }
                    header = Data(capacity: value)
                    stage = .header(value)
                } else if value == 0 {
                    records.append(ScreenRecord(header: header, body: Data()))
                    header = Data()
                    stage = .headerLength
                } else {
                    guard value <= maxBody else { throw HejoError.decoding("화면 응답 크기 초과") }
                    body = Data(capacity: value)
                    stage = .body(value)
                }
            case .header(let total):
                let end = chunk.index(index, offsetBy: min(total - header.count, chunk.endIndex - index))
                header.append(chunk[index..<end])
                index = end
                if header.count == total { stage = .bodyLength }
            case .body(let total):
                let end = chunk.index(index, offsetBy: min(total - body.count, chunk.endIndex - index))
                body.append(chunk[index..<end])
                index = end
                if body.count == total {
                    records.append(ScreenRecord(header: header, body: body))
                    header = Data()
                    body = Data()
                    stage = .headerLength
                }
            }
        }
    }

    /// 응답이 끝났을 때 길이 오류가 있었거나 미완성 레코드가 남았으면 오류다.
    func finish() throws {
        if let failure { throw failure }
        guard isIdle else { throw HejoError.decoding("화면 응답이 도중에 끊겼다") }
    }
}

/// 느린 수신자에게 남겨 둘 칸. 같은 칸의 이전 값은 새 값으로 바뀌고 `click`만 쌓인다.
enum ScreenLane: Sendable, Equatable {
    case display, verified, state, alive, move, click
}

/// 레코드 하나를 해석한 결과.
enum ScreenItem<Frame: Sendable>: Sendable {
    case ready(Frame, ScreenLane)
    /// 표시 전용 그림. 덮어쓰일 수 있으므로 무거운 그림 검증은 수신자가 꺼낼 때 한다.
    case display(@Sendable () throws -> Frame)
    /// 연결 확인·무시할 포인터·모르는 종류.
    case skip
}

/// 수신 작업이 넣고 수신자가 꺼내는 칸. 그림은 최신 한 장, `verified`·`state`는 칸마다 최신 한 개,
/// 누름 포인터는 순서대로 보존한다. 칸 사이의 도착 순서는 유지한다.
final class ScreenMailbox<Frame: Sendable>: @unchecked Sendable {
    private enum Entry: Sendable {
        case ready(Frame)
        case deferred(@Sendable () throws -> Frame)
    }

    private enum End {
        case open, finished, failed(Error)
    }

    // 누름은 수신자가 멈춰 있는 동안 이 수까지만 둔다(오래된 것부터 버린다).
    static var maxClicks: Int { 16 }

    private let lock = NSLock()
    private var pending: [(lane: ScreenLane, entry: Entry)] = []
    private var end = End.open
    private var waiter: CheckedContinuation<Entry?, Error>?
    private var reader: Task<Void, Never>?

    func attach(_ task: Task<Void, Never>) {
        lock.lock()
        guard case .open = end else {
            lock.unlock()
            task.cancel()
            return
        }
        reader = task
        lock.unlock()
    }

    func put(_ item: ScreenItem<Frame>) {
        let lane: ScreenLane
        let entry: Entry
        switch item {
        case .skip: return
        case .ready(let frame, let kind): (lane, entry) = (kind, .ready(frame))
        case .display(let make): (lane, entry) = (.display, .deferred(make))
        }
        lock.lock()
        guard case .open = end else {
            lock.unlock()
            return
        }
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: entry)
            return
        }
        switch lane {
        case .click:
            if pending.count(where: { $0.lane == .click }) >= Self.maxClicks,
               let oldest = pending.firstIndex(where: { $0.lane == .click }) {
                pending.remove(at: oldest)
            }
        case .verified:
            // 확인된 그림보다 먼저 온 표시 전용 그림은 더 오래된 화면이다.
            pending.removeAll { $0.lane == .verified || $0.lane == .display }
        default:
            pending.removeAll { $0.lane == lane }
        }
        pending.append((lane, entry))
        lock.unlock()
    }

    /// 수신 작업의 끝. 남은 칸은 먼저 전달하고 그 뒤에 끝(또는 오류)을 알린다.
    func finish(throwing error: Error?) {
        lock.lock()
        guard case .open = end else {
            lock.unlock()
            return
        }
        let waiter = self.waiter
        self.waiter = nil
        reader = nil
        // 기다리는 수신자가 있으면 칸이 비어 있으므로 끝을 바로 알린다.
        end = waiter == nil ? error.map { .failed($0) } ?? .finished : .finished
        lock.unlock()
        if let error {
            waiter?.resume(throwing: error)
        } else {
            waiter?.resume(returning: nil)
        }
    }

    /// 수신자가 그만 받는다. 남은 칸을 버리고 수신 작업을 취소한다.
    func cancel() {
        lock.lock()
        end = .finished
        pending.removeAll()
        let waiter = self.waiter
        let reader = self.reader
        self.waiter = nil
        self.reader = nil
        lock.unlock()
        waiter?.resume(returning: nil)
        reader?.cancel()
    }

    func next() async throws -> Frame? {
        let entry: Entry? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Entry?, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    cancel()
                    continuation.resume(returning: nil)
                    return
                }
                if !pending.isEmpty {
                    let first = pending.removeFirst().entry
                    lock.unlock()
                    continuation.resume(returning: first)
                    return
                }
                switch end {
                case .open:
                    waiter = continuation
                    lock.unlock()
                case .finished:
                    lock.unlock()
                    continuation.resume(returning: nil)
                case .failed(let error):
                    end = .finished
                    lock.unlock()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancel()
        }
        switch entry {
        case nil:
            return nil
        case .ready(let frame):
            return frame
        case .deferred(let make):
            do {
                return try make()
            } catch {
                cancel()
                throw HejoError.fromTransport(error)
            }
        }
    }
}

/// 스트림이 버려지면 수신 작업도 멈춘다.
private final class ScreenStreamLifetime<Frame: Sendable>: Sendable {
    let mailbox: ScreenMailbox<Frame>
    init(_ mailbox: ScreenMailbox<Frame>) { self.mailbox = mailbox }
    deinit { mailbox.cancel() }
}

extension PluginClient {
    /// 한 번의 GET만 담당한다. 재연결 시점과 제어권의 수명은 화면 쪽에서 정한다.
    /// 새 서버는 이진 레코드(`application/vnd.hejo.screen-frames`)를, 구 서버는 JSON 단건을 준다.
    /// 단건이면 `decode`의 `header`에 JSON 전체가 오고 `body`는 nil이다(그림은 JSON 안의 Base64).
    /// 레코드면 `body`는 nil이 아니며 본문 없는 레코드는 빈 값이다.
    /// `maxBytes`는 단건 JSON 전체, `maxBody`는 레코드 본문 하나의 상한이다.
    func screenStream<Frame: Sendable>(
        path: String, proof: String?, maxBytes: Int, maxBody: Int, small: Bool = false,
        decode: @escaping @Sendable (_ header: Data, _ body: Data?, _ allowsScroll: Bool) throws -> ScreenItem<Frame>
    ) async throws -> AsyncThrowingStream<Frame, Error> {
        var request = try core.makeRequest(method: "GET", path: path, accept: ScreenRecordParser.mediaType)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(proof, forHTTPHeaderField: "X-Hejo-Control")
        if small { request.setValue("small", forHTTPHeaderField: "X-Hejo-Screen-Size") }
        try Task.checkCancellation()
        let response: HTTPStream
        do {
            response = try await core.transport.openStream(request)
            try Task.checkCancellation()
            if response.status != 200 {
                // 오류 본문은 계약 코드 확인에만 쓰고 반사된 내용이 앱에 전달되지 않게 한다.
                var body = Data()
                let errorLimit = 64 * 1024
                for try await chunk in response.chunks {
                    body.append(chunk.prefix(errorLimit - body.count))
                    if body.count == errorLimit { break }
                }
                try Task.checkCancellation()
                try Self.checkScreenStatus(HTTPResponse(status: response.status, body: body))
            }
        } catch {
            throw HejoError.fromTransport(error)
        }
        let headers = HTTPResponse(status: response.status, headers: response.headers)
        try Self.requireScreenNoStore(headers)
        let type = headers.header("Content-Type")?.split(separator: ";", omittingEmptySubsequences: false)
            .first?.trimmingCharacters(in: .whitespaces).lowercased()
        guard type == ScreenRecordParser.mediaType || type == "application/json" else {
            throw HejoError.decoding("화면 응답 종류 오류")
        }
        let single = type == "application/json"
        let allowsScroll = proof != nil
        let mailbox = ScreenMailbox<Frame>()
        mailbox.attach(Task {
            do {
                if single {
                    // 이전 서버의 JSON은 줄바꿈을 포함할 수 있어 EOF에서 한 번만 읽는다.
                    var body = Data()
                    for try await chunk in response.chunks {
                        try Task.checkCancellation()
                        guard chunk.count <= maxBytes - body.count else {
                            throw HejoError.decoding("화면 응답 크기 초과")
                        }
                        body.append(chunk)
                    }
                    try Task.checkCancellation()
                    mailbox.put(try decode(body, nil, false))
                } else {
                    var parser = ScreenRecordParser(maxBody: maxBody)
                    for try await chunk in response.chunks {
                        try Task.checkCancellation()
                        for record in parser.append(chunk) {
                            try Task.checkCancellation()
                            mailbox.put(try decode(record.header, record.body, allowsScroll))
                        }
                        if let failure = parser.failure { throw failure }
                    }
                    try Task.checkCancellation()
                    try parser.finish()
                }
                mailbox.finish(throwing: nil)
            } catch {
                mailbox.finish(throwing: HejoError.fromTransport(error))
            }
        })
        let lifetime = ScreenStreamLifetime(mailbox)
        return AsyncThrowingStream(unfolding: { try await lifetime.mailbox.next() })
    }
}
