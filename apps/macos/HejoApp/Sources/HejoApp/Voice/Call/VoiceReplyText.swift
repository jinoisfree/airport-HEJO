// 헤드 답 하나의 글을 조각(`message.delta`)에서 모은다. 조각은 다시 받을 수 없어, 놓치면 조회한 글로 메운다.
import Foundation

struct VoiceReplyText: Equatable {
    /// 조각 번호 → 글.
    private var pieces: [Int: String] = [:]
    /// 0번부터 빠짐없이 이어진 글과 그다음 번호.
    private var joined = ""
    private var next = 0
    /// 조회한 진행 중 글. `floor`보다 앞선 조각은 모두 들어 있다.
    private var snapshot: String?
    private var floor = 0
    private var pendingFloor = 0
    private(set) var isFinal = false

    /// 같은 번호가 다시 오거나 답이 끝난 뒤 온 조각은 버린다.
    mutating func add(index: Int, text: String) {
        guard !isFinal, pieces[index] == nil else { return }
        pieces[index] = text
        while let piece = pieces[next] {
            joined += piece
            next += 1
        }
    }

    /// 지금까지의 글을 조회하기 직전에 부른다. 여기까지 받은 조각은 조회한 글에 들어 있다.
    mutating func willFetch() { pendingFloor = (pieces.keys.max() ?? -1) + 1 }

    mutating func fetched(_ text: String) {
        guard !isFinal else { return }
        snapshot = text
        floor = pendingFloor
    }

    /// 끝난 답의 전체 본문으로 확정한다.
    mutating func complete(_ text: String) {
        joined = text
        snapshot = nil
        pieces = [:]
        isFinal = true
    }

    var text: String {
        guard !isFinal, let snapshot, snapshot.utf8.count >= joined.utf8.count else { return joined }
        let later = pieces.keys.filter { $0 >= floor && $0 >= next }.sorted()
        guard let first = later.first else { return snapshot }  // 놓친 조각이 없거나 아직 새 조각이 없다
        var ends = [0]
        var tail = ""
        for (offset, index) in later.enumerated() where index == first + offset {
            tail += pieces[index] ?? ""
            ends.append(tail.utf8.count)
        }
        // 조회한 글의 끝이 새 조각의 앞부분과 겹치는 만큼 빼고 잇는다.
        let bytes = Array(tail.utf8)
        let overlap = ends.last { $0 <= snapshot.utf8.count && snapshot.utf8.suffix($0).elementsEqual(bytes[..<$0]) } ?? 0
        return snapshot + String(decoding: bytes[overlap...], as: UTF8.self)
    }
}
