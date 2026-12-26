import Foundation
import IMsgCore

/// 요청 하나 동안 쓰는 읽기.
struct Reader {
    let store: MessageStore
    let generation: String
    let contacts: any ContactResolving
    let addresses: Addresses

    // MARK: 대화

    /// 최근 문자 순서.
    func chats(limit: Int, unreadOnly: Bool, query: String?, chatID: Int64?) throws -> [[String: Any]] {
        if let chatID {
            guard let chat = try store.listChats(limit: .max).first(where: { $0.id == chatID }),
                  let face = try face(of: chatID)
            else { throw HelperError(code: .notFound) }
            return [Self.object(chat, face)]
        }
        // 찾을 때는 모든 대화에서 찾은 뒤 `limit`으로 자른다.
        let chats = try store.listChats(limit: query == nil ? limit : .max, unreadOnly: unreadOnly)
        let address = query.flatMap(addresses.normalized)
        let nameQuery = query.map(NameQuery.init)
        var found: [[String: Any]] = []
        for chat in chats {
            guard let face = try face(of: chat.id) else { continue }
            if let nameQuery {
                let sameAddress = address.map { address in face.handles.contains { addresses.isSame($0, as: address) } }
                guard sameAddress == true || face.knownNames.contains(where: nameQuery.matches) else { continue }
            }
            found.append(Self.object(chat, face))
            if found.count == limit { break }
        }
        return found
    }

    /// 대화의 이름과 상대.
    private struct Face {
        let name: String
        let handles: [String]
        let isGroup: Bool
        /// 사람이 붙인 이름만(번호로 대신한 것은 뺀다).
        let knownNames: [String]
    }

    private func face(of chatID: Int64) throws -> Face? {
        guard let info = try store.chatInfo(chatID: chatID) else { return nil }
        let isGroup = info.guid.contains(";+;") || info.identifier.contains(";+;")
        var handles = try store.participants(chatID: chatID)
        if handles.isEmpty, !isGroup { handles = [info.identifier] }
        let names = contacts.displayNames(for: handles)
        let title = info.name.isEmpty || info.name == info.identifier ? nil : info.name
        let people = handles.map { names[$0] ?? $0 }.joined(separator: ", ")
        let name = isGroup ? title ?? people : names[handles[0]] ?? title ?? people
        return Face(
            name: name.isEmpty ? info.identifier : name, handles: handles, isGroup: isGroup,
            knownNames: (title.map { [$0] } ?? []) + names.values)
    }

    private static func object(_ chat: Chat, _ face: Face) -> [String: Any] {
        [
            "chat_id": chat.id,
            "name": face.name,
            "handles": face.handles,
            "is_group": face.isGroup,
            "unread": chat.unreadCount ?? 0,
            "last_at": time(chat.lastMessageAt),
        ]
    }

    // MARK: 문자

    /// 오래된 것부터.
    func history(chatID: Int64, limit: Int, before: Int64?) throws -> [[String: Any]] {
        guard try store.chatInfo(chatID: chatID) != nil else { throw HelperError(code: .notFound) }
        let newestFirst = try before.map { try messages(chatID: chatID, limit: limit, before: $0) }
            ?? store.messages(chatID: chatID, limit: limit)
        return try objects(newestFirst.reversed())
    }

    /// 엔진은 시각으로만 자를 수 있다. 그 문자의 시각까지 읽은 뒤 같은 시각의 문자를 id로 가른다.
    private func messages(chatID: Int64, limit: Int, before id: Int64) throws -> [Message] {
        guard id > 0,
              let mark = try store.messagesAfterPage(afterRowID: id - 1, chatID: chatID, limit: 1, includeReactions: true)
                  .messages.first, mark.rowID == id
        else { throw HelperError(code: .notFound) }
        let filter = MessageFilter(endDate: mark.date.addingTimeInterval(0.001))
        var count = limit + 1
        while true {
            let page = try store.messages(chatID: chatID, limit: count, filter: filter)
            let earlier = page.filter { ($0.date, $0.rowID) < (mark.date, mark.rowID) }
            if earlier.count >= limit || page.count < count { return Array(earlier.prefix(limit)) }
            count *= 2
        }
    }

    /// 최근 것부터.
    func search(_ query: String, limit: Int) throws -> [[String: Any]] {
        try objects(store.searchMessages(query: query, match: "contains", limit: limit))
    }

    /// `rowid` 오름차순. 반응과 내가 보낸 것도 준다.
    func after(rowID: Int64, limit: Int) throws -> [String: Any] {
        let page = try store.messagesAfterPage(afterRowID: rowID, chatID: nil, limit: limit, includeReactions: true)
        return [
            "messages": try objects(page.messages),
            "next_rowid": page.nextRowID,
            "has_more": page.hasMore,
            "generation": generation,
        ]
    }

    func latest() throws -> [String: Any] {
        ["rowid": try store.maxRowID(), "generation": generation]
    }

    private func objects(_ messages: [Message]) throws -> [[String: Any]] {
        let senders = contacts.displayNames(for: Array(Set(messages.map(\.sender))))
        var chatNames: [Int64: String] = [:]
        return try messages.map { message in
            let sender = message.isFromMe ? "" : senders[message.sender] ?? message.sender
            if chatNames[message.chatID] == nil {
                chatNames[message.chatID] = try face(of: message.chatID)?.name
            }
            return [
                "id": message.rowID,
                "chat_id": message.chatID,
                "chat_name": chatNames[message.chatID] ?? sender,
                "sender": sender,
                "from_me": message.isFromMe,
                "at": Self.time(message.date),
                "text": message.text.replacingOccurrences(of: "\u{FFFC}", with: ""),
                "attachments": message.attachmentsCount,
                "is_reaction": message.isReaction,
            ]
        }
    }

    /// `2026-01-02T03:04:05Z` 모양.
    private static func time(_ date: Date) -> String {
        date.formatted(.iso8601)
    }
}
