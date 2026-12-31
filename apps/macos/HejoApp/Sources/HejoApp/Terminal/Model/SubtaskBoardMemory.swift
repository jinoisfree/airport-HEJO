import Foundation
import HejoCore
import Observation

/// 같은 서버에 다시 붙어도 터미널이 직접 접은 상태와 알려 준 지시 시각을 기억한다.
@MainActor @Observable
final class SubtaskBoardMemory {
    @ObservationIgnored private var user: String?
    @ObservationIgnored private var server: String?
    @ObservationIgnored private var folds: [String: SubtaskFold] = [:]
    private(set) var inboxes: [String: InstructionInbox] = [:]

    func attach(server: String, user: String) {
        if self.server != server || user.isEmpty || self.user != user { clear() }
        self.server = server
        self.user = user
    }

    func pause() {
        var next = inboxes
        for id in Array(next.keys) { next[id]?.stop() }
        if next != inboxes { inboxes = next }
    }

    func clear() {
        server = nil
        user = nil
        folds = [:]
        inboxes = [:]
    }

    func receive(_ rows: [String: TopicSubtasks?], animate: Bool, now: TimeInterval) -> [String: SubtaskFold] {
        var shown: [String: SubtaskFold] = [:]
        var next = inboxes
        for (id, tasks) in rows {
            guard let tasks else { continue }
            var fold = folds[id] ?? SubtaskFold(tasks)
            if fold.tasks != tasks { fold.update(tasks) }
            folds[id] = fold
            shown[id] = fold

            var inbox = next[id] ?? InstructionInbox()
            inbox.receive(tasks, animate: animate && fold.open, now: now)
            next[id] = inbox
        }
        if next != inboxes { inboxes = next }
        return shown
    }

    func toggle(_ id: String) -> SubtaskFold? {
        folds[id]?.toggle()
        if inboxes[id]?.unread.isEmpty == false { inboxes[id]?.stop() }
        return folds[id]
    }

    func read(topic: String, item: String, notice: InstructionNotice) {
        inboxes[topic]?.read(item, notice: notice)
    }
}
