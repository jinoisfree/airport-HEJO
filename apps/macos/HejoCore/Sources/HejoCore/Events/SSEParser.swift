import Foundation

/// SSE 블록 하나(빈 줄로 끝난 이벤트).
public struct SSEMessage: Sendable, Equatable {
    /// `id:` 필드(없으면 `nil`).
    public var id: String?
    /// `event:` 필드(없으면 `nil`; SSE 표준에서는 `message`로 취급).
    public var event: String?
    /// `data:` 줄들을 `\n`으로 이은 값.
    public var data: String

    public init(id: String? = nil, event: String? = nil, data: String) {
        self.id = id
        self.event = event
        self.data = data
    }
}

/// 바이트 조각을 임의 경계로 받아도 같은 이벤트를 내는 증분 SSE 파서(WHATWG EventSource 처리 모델).
///
/// - 줄 끝은 `\n`, `\r\n`, `\r` 모두 인정한다. 조각 경계가 `\r`과 `\n` 사이에 와도 한 줄 끝으로 본다.
/// - 빈 줄이 이벤트를 끝낸다. `data:` 줄이 없으면 이벤트를 내지 않는다.
/// - `:`로 시작하는 줄은 주석(keepalive 등)이라 무시한다. `retry:`는 `retryMilliseconds`에 담는다.
/// - 값은 첫 `:` 뒤 공백 한 칸을 뗀 나머지다.
/// - 스트림 끝에서 빈 줄로 닫히지 않은 이벤트는 버린다(표준 동작).
public struct SSEParser: Sendable {
    /// 마지막으로 처리한 `id:` 값. 끊긴 뒤 `since`로 쓴다(표준의 last event ID).
    public private(set) var lastEventID: String?
    /// 서버가 알린 재연결 대기(`retry:`, 밀리초).
    public private(set) var retryMilliseconds: Int?

    private var buffer = [UInt8]()
    private var skipLeadingLF = false
    private var atStreamStart = true
    private var dataLines: [String] = []
    private var eventName: String?
    private var idBuffer: String?

    public init() {}

    /// 바이트 조각을 넣고, 그 조각으로 완성된 이벤트들을 순서대로 돌려준다.
    public mutating func feed(_ chunk: Data) -> [SSEMessage] {
        var messages: [SSEMessage] = []
        for byte in chunk {
            if skipLeadingLF {
                skipLeadingLF = false
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0A:
                processLine(&messages)
            case 0x0D:
                processLine(&messages)
                skipLeadingLF = true
            default:
                buffer.append(byte)
            }
        }
        return messages
    }

    private mutating func processLine(_ messages: inout [SSEMessage]) {
        var bytes = buffer
        buffer.removeAll(keepingCapacity: true)
        if atStreamStart {
            atStreamStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        }
        if bytes.isEmpty {
            dispatch(&messages)
            return
        }
        let line = String(decoding: bytes, as: UTF8.self)
        if line.hasPrefix(":") { return }
        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
        } else {
            field = line
            value = ""
        }
        switch field {
        case "data": dataLines.append(value)
        case "event": eventName = value
        case "id": if !value.contains("\0") { idBuffer = value }
        case "retry":
            if value.allSatisfy({ $0.isASCII && $0.isNumber }), let ms = Int(value) {
                retryMilliseconds = ms
            }
        default: break
        }
    }

    private mutating func dispatch(_ messages: inout [SSEMessage]) {
        lastEventID = idBuffer ?? lastEventID
        let blockID = idBuffer
        defer {
            dataLines.removeAll()
            eventName = nil
            idBuffer = nil
        }
        guard !dataLines.isEmpty else { return }
        messages.append(SSEMessage(id: blockID, event: eventName, data: dataLines.joined(separator: "\n")))
    }
}
