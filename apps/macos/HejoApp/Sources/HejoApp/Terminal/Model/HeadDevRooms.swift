import Observation

/// 헤드 주제마다 열어 둔 개발실 연결. 주제를 떠나거나 목록이 잠시 비어도 뒷면의 초안과 고른 탭이 남게 한다.
/// 헤드 주제 하나는 개발 작업 하나와 짝이므로 주제 id로 찾고, 작업이 바뀌면 새로 만든다.
@MainActor @Observable
final class HeadDevRooms {
    static let limit = 4

    private struct Room {
        let topicID: String
        let jobID: String
        let session: HeadDevSession
    }

    /// 오래 안 쓴 것이 앞이다. 화면이 그리는 값이 아니므로 관찰에서 뺀다(꺼낼 때마다 순서가 바뀌어도 다시 그리지 않는다).
    @ObservationIgnored private var rooms: [Room] = []

    /// 짝의 연결. 없으면 make로 만들어 보관한다(make가 nil이면 nil). 한도를 넘으면 가장 오래 안 쓴 것을 detach하고 버린다.
    func session(topicID: String, jobID: String, make: () -> HeadDevSession?) -> HeadDevSession? {
        if let index = rooms.firstIndex(where: { $0.topicID == topicID }), rooms[index].jobID == jobID {
            let room = rooms.remove(at: index)
            rooms.append(room)
            return room.session
        }
        drop(topicID: topicID)
        guard let session = make() else { return nil }
        rooms.append(Room(topicID: topicID, jobID: jobID, session: session))
        if rooms.count > Self.limit { rooms.removeFirst().session.detach() }
        return session
    }

    /// 그 헤드 주제의 연결을 detach하고 버린다(짝이 사라졌거나 다른 작업으로 바뀌었을 때).
    func drop(topicID: String) {
        guard let index = rooms.firstIndex(where: { $0.topicID == topicID }) else { return }
        rooms.remove(at: index).session.detach()
    }

    /// 모두 detach하고 버린다.
    func reset() {
        let dropped = rooms
        rooms = []
        for room in dropped { room.session.detach() }
    }
}
