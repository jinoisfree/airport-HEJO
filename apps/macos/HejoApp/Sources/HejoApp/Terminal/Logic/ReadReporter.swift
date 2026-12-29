// 기기 사이의 읽은 순번을 맞춰 목록 순서와 새 글 점에 반영한다.
import CoreGraphics
import Foundation
import Observation

/// 주제별로 알린 순번과 아직 알리지 못한 순번을 메모리에만 둔다. 실패는 알리지 않는다.
@Observable @MainActor
final class ReadReporter {
    /// 입력이 이보다 오래 없으면 화면에 보여도 읽은 것으로 치지 않는다.
    static let awayAfter: TimeInterval = 120
    /// 자리를 비운 동안 돌아왔는지 확인하는 간격(초).
    static let checkEvery: TimeInterval = 3

    /// 연결이 바뀌거나 주제를 지우면 통째로 버린다. 늦게 끝난 전송은 버려진 것만 고친다.
    private final class Entry {
        var reported = 0
        /// 읽은 마지막 순번. 보내지 못했으면 `reported`보다 크다.
        var read = 0
        var isSending = false
        /// 자리를 비운 동안 보인 글. 화면에서 사라지면 뺀다.
        var unattended: Set<Int> = []
    }

    /// 마지막 입력 뒤로 지난 초와 기다리기(시험에서 바꾼다).
    var idle: @MainActor () -> TimeInterval = ReadReporter.systemIdle
    var wait: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    private let isOpen: @MainActor (_ topicID: String) -> Bool
    private let send: @MainActor (_ topicID: String, _ seq: Int) async throws -> Void
    private var entries: [String: Entry] = [:]
    private var returnCheck: Task<Void, Never>?
    /// 목록 순서에 쓰는 서버의 새 글 순번. 전달이 없는 고객 글·예약 결과도 포함한다.
    /// `projectID`는 서버의 새 글 목록이 알려 준 값이다. 이벤트로만 온 답은 nil이다.
    private(set) var unread: [String: (projectID: String?, seq: Int)] = [:]

    func arrived(topicID: String, seq: Int, projectID: String? = nil) {
        guard seq > (entries[topicID]?.read ?? 0), seq > (unread[topicID]?.seq ?? 0) else { return }
        unread[topicID] = (projectID ?? unread[topicID]?.projectID, seq)
    }

    /// 조회 중에 도착하거나 읽은 답은 이전 응답으로 되돌리지 않는다.
    func refresh(_ snapshot: [String: (projectID: String, seq: Int)], replacing previous: [String: (projectID: String?, seq: Int)]) {
        for (id, old) in previous where snapshot[id] == nil && unread[id]?.seq == old.seq {
            let record = entry(id)
            record.read = max(record.read, old.seq)
            record.reported = max(record.reported, old.seq)
            unread[id] = nil
        }
        for (id, row) in snapshot {
            arrived(topicID: id, seq: row.seq, projectID: row.projectID)
            // 이벤트로 먼저 온 답은 프로젝트를 모른다. 순번이 같아도 서버가 알려 준 프로젝트는 적는다.
            if let entry = unread[id], entry.projectID == nil { unread[id] = (row.projectID, entry.seq) }
        }
    }

    init(
        isOpen: @escaping @MainActor (String) -> Bool, send: @escaping @MainActor (String, Int) async throws -> Void
    ) {
        self.isOpen = isOpen
        self.send = send
    }

    /// 끝난 직원 글이 화면에 보였다.
    func shown(topicID: String, seq: Int) {
        let entry = entry(topicID)
        guard max(seq, entry.read) > entry.reported else { return }
        guard idle() > Self.awayAfter else { return report(topicID, entry, through: seq) }
        entry.unattended.insert(seq)
        checkReturn()
    }

    /// 그 글이 화면에서 사라졌거나 창이 가려졌다.
    func hidden(topicID: String, seq: Int) {
        entries[topicID]?.unattended.remove(seq)
    }

    /// 통화에서 소리로 들었다. 손을 대지 않고 말하는 중이라 입력이 없어도 읽은 것이다.
    func heard(topicID: String, seq: Int) {
        report(topicID, entry(topicID), through: seq)
    }

    func remove(topicID: String) {
        entries[topicID] = nil
        unread[topicID] = nil
    }

    func reset() {
        entries.removeAll()
        unread.removeAll()
        returnCheck?.cancel()
        returnCheck = nil
    }

    private func entry(_ topicID: String) -> Entry {
        if let entry = entries[topicID] { return entry }
        let entry = Entry()
        entries[topicID] = entry
        return entry
    }

    /// 한 번에 하나만 보내고, 그 사이 읽은 것은 끝난 뒤 가장 큰 순번으로 보낸다. 실패한 순번은 다음에 글이 보일 때 다시 보낸다.
    private func report(_ topicID: String, _ entry: Entry, through seq: Int) {
        entry.read = max(entry.read, seq)
        if let latest = unread[topicID], entry.read >= latest.seq { unread[topicID] = nil }
        guard entry.read > entry.reported, !entry.isSending else { return }
        entry.isSending = true
        Task {
            var tried = 0
            while entries[topicID] === entry, entry.read > max(tried, entry.reported) {
                tried = entry.read
                do {
                    try await send(topicID, tried)
                    entry.reported = tried
                    entry.unattended = entry.unattended.filter { $0 > tried }
                } catch {}
            }
            entry.isSending = false
        }
    }

    /// 자리를 비운 동안 보인 글이 남아 있을 때만 돈다.
    private func checkReturn() {
        guard returnCheck == nil else { return }
        returnCheck = Task { [weak self, wait] in
            repeat { await wait(Self.checkEvery) } while !Task.isCancelled && self?.isStillAway() == true
        }
    }

    private func isStillAway() -> Bool {
        let waiting = entries.filter { !$0.value.unattended.isEmpty }
        if !waiting.isEmpty, idle() > Self.awayAfter { return true }
        returnCheck = nil
        for (topicID, entry) in waiting {
            guard let seq = entry.unattended.max() else { continue }
            entry.unattended = []
            if isOpen(topicID) { report(topicID, entry, through: seq) }
        }
        return false
    }

    /// 권한이 필요 없는 공개 값만 읽는다. 입력을 엿보지 않는다.
    static func systemIdle() -> TimeInterval {
        let inputs: [CGEventType] = [
            .keyDown, .flagsChanged, .mouseMoved, .scrollWheel, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .otherMouseDown,
        ]
        return inputs.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }
}
