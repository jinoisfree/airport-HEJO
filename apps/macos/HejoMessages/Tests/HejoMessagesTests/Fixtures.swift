import Foundation
import IMsgCore
import os
import SQLite3
@testable import HejoMessagesKit

struct SQLError: Error {}

/// 시험마다 새로 만드는 임시 폴더와 그 안의 문자 DB.
///
/// 대화 1: 연락처에 있는 "길동 홍"(+821000000000), 안 읽은 문자 있음
/// 대화 2: 연락처에 없는 +821000000001
/// 대화 3: 이름 붙인 단체 대화 "주말 모임"
/// 대화 4: 이름 없는 단체 대화
final class Fixture {
    /// 소켓 경로 길이 제한(104바이트) 때문에 짧은 자리에 만든다.
    let folder = URL(fileURLWithPath: "/tmp/hejo-messages-\(UUID().uuidString.prefix(8))")
    var databasePath: String { folder.appendingPathComponent("chat.db").path }

    init() throws {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try run(Self.schema + Self.rows)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func run(_ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(databasePath, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
        else { throw SQLError() }
    }

    func helper(
        contacts: any ContactResolving = FakeContacts(),
        transport: @escaping Sender.Transport = { _, _ in fatalError("이 시험은 보내지 않는다") }
    ) -> Helper {
        Helper(databasePath: databasePath, contacts: contacts, transport: transport)
    }

    /// 2026-01-02T03:04:05Z에서 `second`초 뒤를 메시지 앱의 시각(2001년부터의 나노초)으로 적는다.
    static func time(_ second: Int) -> Int { (789_015_845 + second) * 1_000_000_000 }

    static func message(
        _ id: Int, chat: Int, handle: Int, _ text: String, at second: Int,
        fromMe: Bool = false, read: Bool = true, reaction: Int = 0
    ) -> String {
        """
        INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, is_read, service, associated_message_type,
            associated_message_guid)
          VALUES (\(id), 'm\(id)', \(handle), '\(text)', \(time(second)), \(fromMe ? 1 : 0), \(read ? 1 : 0), 'iMessage',
            \(reaction), \(reaction == 0 ? "NULL" : "'p:0/m1'"));
        INSERT INTO chat_message_join VALUES (\(chat), \(id), \(time(second)));

        """
    }

    private static let schema = """
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, handle_id INTEGER, text TEXT, date INTEGER,
            is_from_me INTEGER, is_read INTEGER, service TEXT, associated_message_type INTEGER, associated_message_guid TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, display_name TEXT, service_name TEXT);
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);

        """

    private static let rows = """
        INSERT INTO handle VALUES (1, '+821000000000'), (2, '+821000000001'), (3, 'user@example.com');
        INSERT INTO chat VALUES
          (1, 'any;-;+821000000000', '+821000000000', '', 'iMessage'),
          (2, 'any;-;+821000000001', '+821000000001', NULL, 'SMS'),
          (3, 'any;+;chat3', 'chat3', '주말 모임', 'iMessage'),
          (4, 'any;+;chat4', 'chat4', '', 'iMessage');
        INSERT INTO chat_handle_join VALUES (1, 1), (2, 2), (3, 1), (3, 2), (4, 1), (4, 3);

        """
        + message(1, chat: 1, handle: 1, "점심 먹었어?", at: 0)
        + message(2, chat: 1, handle: 1, "응 먹었어", at: 10, fromMe: true)
        + message(3, chat: 2, handle: 2, "[Web발신] 인증번호 123456", at: 20)
        + message(4, chat: 3, handle: 2, "토요일 점심 어때", at: 30)
        + message(5, chat: 4, handle: 3, "안녕하세요", at: 40)
        + message(6, chat: 1, handle: 1, "좋아요", at: 50, reaction: 2001)
        + message(7, chat: 1, handle: 1, "\u{FFFC}", at: 60, read: false)
        + message(8, chat: 1, handle: 1, "사진 봤어?", at: 60, read: false)
        + "INSERT INTO attachment VALUES (1, 'photo.jpg'); INSERT INTO message_attachment_join VALUES (7, 1);"
}

/// 연락처에는 한 사람만 있다. 이름은 엔진처럼 이름, 성 순서다.
struct FakeContacts: ContactResolving {
    var contactsUnavailable = false
    private var people: [ContactMatch] {
        contactsUnavailable ? [] : [ContactMatch(name: "길동 홍", handle: "+821000000000")]
    }

    init(unavailable: Bool = false) { contactsUnavailable = unavailable }

    func displayName(for handle: String) -> String? { people.first { $0.handle == handle }?.name }

    func displayNames(for handles: [String]) -> [String: String] {
        handles.reduce(into: [:]) { $0[$1] = displayName(for: $1) }
    }

    func searchByName(_ query: String) -> [ContactMatch] { people.filter { $0.name.contains(query) } }
}

struct Reply {
    let object: [String: Any]
    var result: [String: Any]? { object["result"] as? [String: Any] }
    var error: [String: Any]? { object["error"] as? [String: Any] }
    var code: String? { error?["code"] as? String }

    func list(_ name: String) -> [[String: Any]] { result?[name] as? [[String: Any]] ?? [] }
    func ids(_ name: String, _ key: String = "id") -> [Int] { list(name).compactMap { $0[key] as? Int } }
}

extension Helper {
    func call(_ method: String, _ params: [String: Any] = [:]) throws -> Reply {
        let request = try JSONSerialization.data(withJSONObject: ["id": "r1", "method": method, "params": params])
        let object = try JSONSerialization.jsonObject(with: answer(request)) as? [String: Any]
        return Reply(object: object ?? [:])
    }
}

/// 소켓에 붙어 글을 쓰고 끊길 때까지 받은 것을 준다.
func exchange(_ path: String, _ request: Data) throws -> String {
    let connection = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(connection) }
    var on: Int32 = 1
    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(connection, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    request.withUnsafeBytes { bytes in
        var sent = 0
        while sent < bytes.count {
            let count = write(connection, bytes.baseAddress! + sent, bytes.count - sent)
            guard count > 0 else { return }
            sent += count
        }
    }
    var answer = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while case let count = read(connection, &buffer, buffer.count), count > 0 { answer += buffer[..<count] }
    return String(decoding: answer, as: UTF8.self)
}

/// 여러 스레드에서 세는 수.
final class Counter: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, total: 0))
    var most: Int { state.withLock { $0.most } }
    var total: Int { state.withLock { $0.total } }

    func enter() {
        state.withLock {
            $0.now += 1
            $0.total += 1
            $0.most = max($0.most, $0.now)
        }
    }

    func leave() { state.withLock { $0.now -= 1 } }
}
