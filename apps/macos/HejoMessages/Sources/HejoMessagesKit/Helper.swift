import Foundation
import IMsgCore
import os

public let helperVersion = "1.0.0"

/// 오류는 종류만 남긴다. 문자 내용·번호·이름과 오류 문장은 적지 않는다(오류 문장에 경로나 값이 섞일 수 있다).
let log = Logger(subsystem: "app.hejo.messages", category: "helper")

/// 소켓으로 나가는 오류.
struct HelperError: Error, Equatable {
    enum Code: String {
        case notService = "not_service"
        case noPermission = "no_permission"
        case noAutomation = "no_automation"
        case notFound = "not_found"
        case badRequest = "bad_request"
        case failed
    }

    let code: Code
    /// 문자가 나갔는지 알 수 없다. 보내기에서만 참이 된다.
    var maybeSent = false
}

/// 요청 한 줄을 받아 답 한 줄을 만든다. 여러 스레드에서 함께 불러도 된다.
public struct Helper: Sendable {
    let databasePath: String
    let contacts: any ContactResolving
    let addresses: Addresses
    let sender: Sender

    /// 이 Mac의 메시지 앱과 연락처를 쓰는 도우미.
    public static func live() async -> Helper {
        // 연락처는 전체 디스크 접근 권한으로 주소록 파일을 읽는다. 연락처 동의 창을 띄우지 않는다.
        setenv("IMSG_CONTACTS_SOURCE", "addressbook", 1)
        let contacts = await ContactResolver.create(region: Addresses.region, accessPolicy: .skipIfNotDetermined)
        return Helper(databasePath: MessageStore.defaultPath, contacts: contacts, transport: Sender.messagesApp)
    }

    /// 시험은 문자 DB, 연락처, 보내는 부분을 바꿔 넣는다.
    init(databasePath: String, contacts: any ContactResolving, transport: @escaping Sender.Transport) {
        self.databasePath = databasePath
        self.contacts = contacts
        self.addresses = Addresses()
        self.sender = Sender(transport: transport)
    }

    public func answer(_ line: Data) -> Data {
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return Self.reply(id: nil, error: HelperError(code: .badRequest))
        }
        do {
            guard let method = request["method"] as? String,
                  let params = (request["params"] ?? [String: Any]()) as? [String: Any]
            else { throw HelperError(code: .badRequest) }
            return Self.encode(["id": request["id"] ?? NSNull(), "result": try result(of: method, Params(values: params))])
        } catch let error as HelperError {
            log.error("요청 실패: \(error.code.rawValue, privacy: .public)")
            return Self.reply(id: request["id"], error: error)
        } catch {
            log.error("요청 실패: \(String(describing: type(of: error)), privacy: .public)")
            return Self.reply(id: request["id"], error: HelperError(code: .failed))
        }
    }

    /// method 허용 목록은 이 `switch` 하나다.
    private func result(of method: String, _ params: Params) throws -> [String: Any] {
        switch method {
        case "status":
            return [
                "version": helperVersion,
                "database": try Database.state(path: databasePath),
                "contacts": !contacts.contactsUnavailable,
            ]
        case "chats":
            return ["chats": try reader().chats(
                limit: params.limit(), unreadOnly: params.flag("unread_only"),
                query: params.text("query"), chatID: params.integer("chat_id"))]
        case "history":
            return ["messages": try reader().history(
                chatID: params.required(params.integer("chat_id")), limit: params.limit(), before: params.integer("before"))]
        case "search":
            return ["messages": try reader().search(params.required(params.text("query")), limit: params.limit())]
        case "after":
            return try reader().after(rowID: params.required(params.integer("since_rowid")), limit: params.limit())
        case "latest":
            return try reader().latest()
        case "find_contact":
            return ["contacts": try findContact(params.required(params.text("name")))]
        case "send":
            try send(params)
            return ["sent": true]
        default:
            throw HelperError(code: .badRequest)
        }
    }

    /// 요청마다 문자 DB를 새로 연다. 나중에 켠 권한과 바뀐 파일이 다음 요청에 바로 반영된다.
    private func reader() throws -> Reader {
        let database = try Database.open(path: databasePath)
        return Reader(store: database.store, generation: database.generation, contacts: contacts, addresses: addresses)
    }

    private func findContact(_ name: String) -> [[String: Any]] {
        if let address = addresses.normalized(name), let found = contacts.displayName(for: address) {
            return [["name": found, "handle": address]]
        }
        var seen = Set<String>()
        return NameQuery(name).forms
            .flatMap { contacts.searchByName($0) }
            .filter { seen.insert("\($0.name)\n\($0.handle)").inserted }
            .prefix(20)
            .map { ["name": $0.name, "handle": $0.handle] }
    }

    private func send(_ params: Params) throws {
        let text = try params.required(params.text("text"))
        let store = try Database.open(path: databasePath).store
        let target: Sender.Target
        switch (try params.integer("chat_id"), try params.text("to")) {
        case (let chatID?, nil):
            guard try store.chatInfo(chatID: chatID) != nil else { throw HelperError(code: .notFound) }
            target = .chat(chatID)
        case (nil, let to?):
            guard let address = addresses.normalized(to) else { throw HelperError(code: .badRequest) }
            target = .address(address)
        default:
            throw HelperError(code: .badRequest)
        }
        try sender.send(text, to: target, databasePath: databasePath)
    }

    // MARK: 답 만들기

    static func reply(id: Any?, error: HelperError) -> Data {
        var body: [String: Any] = ["code": error.code.rawValue]
        if error.maybeSent { body["maybe_sent"] = true }
        return encode(["id": id ?? NSNull(), "error": body])
    }

    private static func encode(_ object: [String: Any]) -> Data {
        // 여기 들어오는 값은 이 파일이 만든 JSON 값과 읽어 들인 id뿐이라 실패하지 않는다.
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        return (data ?? Data(#"{"id": null, "error": {"code": "failed"}}"#.utf8)) + Data("\n".utf8)
    }
}

/// 요청의 인자. 모양이 다르면 `bad_request`다. `null`은 없는 것으로 본다.
struct Params {
    let values: [String: Any]

    func integer(_ name: String) throws -> Int64? {
        guard let value = value(name) else { return nil }
        guard let number = value as? NSNumber, !Self.isBoolean(number), NSNumber(value: number.int64Value) == number
        else { throw HelperError(code: .badRequest) }
        return number.int64Value
    }

    func flag(_ name: String) throws -> Bool {
        guard let value = value(name) else { return false }
        guard let number = value as? NSNumber, Self.isBoolean(number) else { throw HelperError(code: .badRequest) }
        return number.boolValue
    }

    /// 빈 글은 없는 것으로 본다.
    func text(_ name: String) throws -> String? {
        guard let value = value(name) else { return nil }
        guard let text = value as? String else { throw HelperError(code: .badRequest) }
        return text.allSatisfy(\.isWhitespace) ? nil : text
    }

    func limit() throws -> Int {
        let limit = try integer("limit") ?? 50
        guard (1...1000).contains(limit) else { throw HelperError(code: .badRequest) }
        return Int(limit)
    }

    func required<Value>(_ value: Value?) throws -> Value {
        guard let value else { throw HelperError(code: .badRequest) }
        return value
    }

    private func value(_ name: String) -> Any? {
        values[name].flatMap { $0 is NSNull ? nil : $0 }
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}
