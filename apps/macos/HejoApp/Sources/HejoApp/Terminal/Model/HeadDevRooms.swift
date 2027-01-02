import HejoCore
import Observation

/// 헤드 주제마다 열어 둔 개발실 연결. 주제를 떠나거나 목록이 잠시 비어도 뒷면의 초안과 고른 탭이 남게 한다.
/// 헤드 주제 하나는 개발 작업 하나와 짝이므로 주제 id로 찾고, 작업이 바뀌면 새로 만든다.
@MainActor @Observable
final class HeadDevRooms {
    static let limit = 4

    private struct Room {
        let topicID: String
        let jobID: String
        let identity: HeadDevRoomIdentity?
        let session: HeadDevSession
    }

    /// 오래 안 쓴 것이 앞이다. 화면이 그리는 값이 아니므로 관찰에서 뺀다(꺼낼 때마다 순서가 바뀌어도 다시 그리지 않는다).
    @ObservationIgnored private var rooms: [Room] = []
    @ObservationIgnored private var observedRooms = Set<ObjectIdentifier>()

    /// 짝의 연결. 한도를 넘으면 비활성이고 지킬 입력이 없는 연결부터 버린다.
    func session(topicID: String, link: DevLink, make: () -> HeadDevSession?) -> HeadDevSession? {
        session(topicID: topicID, jobID: link.jobID, identity: HeadDevRoomIdentity(link), make: make)
    }

    func session(topicID: String, jobID: String, make: () -> HeadDevSession?) -> HeadDevSession? {
        session(topicID: topicID, jobID: jobID, identity: nil, make: make)
    }

    private func session(topicID: String, jobID: String, identity: HeadDevRoomIdentity?,
                         make: () -> HeadDevSession?) -> HeadDevSession? {
        trim()
        if let index = rooms.firstIndex(where: { $0.topicID == topicID }), rooms[index].jobID == jobID,
           identity == nil || rooms[index].identity == identity {
            let room = rooms.remove(at: index)
            rooms.append(room)
            return room.session
        }
        drop(topicID: topicID)
        guard let session = make() else { return nil }
        rooms.append(Room(topicID: topicID, jobID: jobID, identity: identity, session: session))
        trim()
        return session
    }

    private func trim() {
        while rooms.count > Self.limit {
            guard let index = rooms.firstIndex(where: { !$0.session.workspace.protectsRoom }) else {
                for room in rooms { observeProtection(of: room.session) }
                return
            }
            rooms.remove(at: index).session.discard()
        }
    }

    /// 한도를 초과한 동안만 방의 보호 상태를 지켜본다. 관찰 콜백은 값이 바뀌기 전에 오므로 다음 메인 액터 실행에서 정리한다.
    private func observeProtection(of session: HeadDevSession) {
        let id = ObjectIdentifier(session)
        guard observedRooms.insert(id).inserted else { return }
        withObservationTracking {
            _ = session.workspace.protectsRoom
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observedRooms.remove(id)
                self.trim()
            }
        }
    }

    /// 그 헤드 주제의 연결을 detach하고 버린다(짝이 사라졌거나 다른 작업으로 바뀌었을 때).
    func drop(topicID: String) {
        guard let index = rooms.firstIndex(where: { $0.topicID == topicID }) else { return }
        rooms.remove(at: index).session.discard()
    }

    /// 모두 detach하고 버린다.
    func reset() {
        let dropped = rooms
        rooms = []
        for room in dropped { room.session.discard() }
    }
}
