import Foundation
import HejoCore
import Observation

/// 연결 범위 안에서 안내판의 접힘과 순서대로 접수한 미확인 지시를 기억한다.
@MainActor @Observable
final class SubtaskBoardMemory {
    private struct Recovery {
        let id = UUID()
        var inFlight = true
        var awaitingReopen: Bool
    }

    private var user: String?
    private var server: String?
    @ObservationIgnored private var folds: [String: SubtaskFold] = [:]
    @ObservationIgnored private var projects: [String: String] = [:]
    @ObservationIgnored private var streamedTopics: Set<String> = []
    @ObservationIgnored private var seenEvents: Set<String> = []
    @ObservationIgnored private var recentEventIDs: [String] = []
    private(set) var inboxes: [String: InstructionInbox] = [:]
    private var unavailable: Set<String> = []
    private var recoveries: [String: Recovery] = [:]

    var isAttached: Bool { server != nil && user?.isEmpty == false }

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
        projects = [:]
        streamedTopics = []
        seenEvents = []
        recentEventIDs = []
        inboxes = [:]
        unavailable = []
        recoveries = [:]
    }

    func allows(_ id: String) -> Bool { !unavailable.contains(id) }

    func recovery(for project: String?) -> UUID? { project.flatMap { recoveries[$0]?.id } }

    func isRecovering(_ project: String?) -> Bool { project.flatMap { recoveries[$0]?.inFlight } == true }

    func isAwaitingReopen(_ project: String) -> Bool { recoveries[project]?.awaitingReopen == true }

    func streamDidReopen() {
        let waiting = recoveries.filter { $0.value.awaitingReopen }.keys
        for project in waiting { recoveries[project]?.awaitingReopen = false }
    }

    func beginRecovery(project: String, awaitingReopen: Bool = false) -> UUID {
        if var current = recoveries[project] {
            current.inFlight = true
            current.awaitingReopen = current.awaitingReopen || awaitingReopen
            recoveries[project] = current
            return current.id
        }
        let current = Recovery(awaitingReopen: awaitingReopen)
        recoveries[project] = current
        for (topic, knownProject) in projects where knownProject == project {
            inboxes[topic]?.stop()
            inboxes[topic]?.beginRecovery(current.id)
        }
        return current.id
    }

    func pauseRecovery(_ id: UUID) {
        guard let project = recoveries.first(where: { $0.value.id == id })?.key else { return }
        recoveries[project]?.inFlight = false
    }

    func endRecovery(_ id: UUID) {
        guard let project = recoveries.first(where: { $0.value.id == id })?.key else { return }
        recoveries[project] = nil
        for (topic, knownProject) in projects where knownProject == project {
            inboxes[topic]?.endRecovery(id)
        }
    }

    func revoke(project: String) {
        recoveries[project] = nil
        let topics = projects.filter { $0.value == project }.keys
        for topic in topics {
            discardTopic(topic)
            unavailable.remove(topic)
        }
    }

    func forgetTopic(_ id: String) {
        discardTopic(id)
        unavailable.insert(id)
    }

    private func discardTopic(_ id: String) {
        projects[id] = nil
        folds[id] = nil
        inboxes[id] = nil
        streamedTopics.remove(id)
    }

    func revoke(_ id: String) {
        folds[id] = nil
        hide(id)
    }

    private func hide(_ id: String) {
        unavailable.insert(id)
        inboxes[id]?.discardUnread()
    }

    func seed(_ topic: Topic) {
        guard Self.eligible(topic) else {
            if inboxes[topic.id] != nil { revoke(topic.id) }
            return
        }
        guard inboxes[topic.id] == nil, allows(topic.id), let tasks = topic.subtasks else { return }
        projects[topic.id] = topic.projectID
        var inbox = InstructionInbox()
        inbox.receive(tasks, animate: false, now: 0)
        inboxes[topic.id] = inbox
    }

    func accept(_ topic: Topic, eventID: String) {
        let id = topic.id
        guard projects[id] == nil || projects[id] == topic.projectID else { return }
        guard topic.subtasks != nil || inboxes[id] != nil, seenEvents.insert(eventID).inserted else { return }
        recentEventIDs.append(eventID)
        if recentEventIDs.count > TakeoffTracker.rememberedEventLimit { seenEvents.remove(recentEventIDs.removeFirst()) }
        update(topic, ordered: true)
    }

    /// 커서가 끊긴 뒤 새로 읽은 페이지에서 확인한 현재 지시를 복구한다.
    func recover(_ topic: Topic, during recovery: UUID? = nil) {
        guard projects[topic.id] == nil || projects[topic.id] == topic.projectID else { return }
        guard topic.subtasks != nil || inboxes[topic.id] != nil else { return }
        if let recovery {
            guard self.recovery(for: topic.projectID) == recovery, allows(topic.id), var inbox = inboxes[topic.id] else { return }
            guard Self.eligible(topic), let tasks = topic.subtasks else {
                if !inbox.sawLiveDuringRecovery { hide(topic.id) }
                return
            }
            inbox.receive(tasks, animate: false, now: 0, recoveryInput: .page(recovery))
            if inboxes[topic.id] != inbox { inboxes[topic.id] = inbox }
            return
        }
        update(topic, ordered: false)
    }

    private func update(_ topic: Topic, ordered: Bool) {
        let id = topic.id
        guard Self.eligible(topic) else { revoke(id); return }
        guard let tasks = topic.subtasks else { hide(id); return }
        projects[id] = topic.projectID
        unavailable.remove(id)
        if !streamedTopics.contains(id) && tasks.items.allSatisfy({ $0.instructionID == nil }) {
            seed(topic)
            return  // 구판의 시각 표시는 기존 안내판 스냅숏에서 이어 간다.
        }
        streamedTopics.insert(id)
        var inbox = inboxes[id] ?? InstructionInbox()
        let recovery = ordered ? recovery(for: topic.projectID).map(InstructionInbox.RecoveryInput.live) : nil
        inbox.receive(tasks, animate: false, now: 0, ordered: ordered, recoveryInput: recovery)
        if inboxes[id] != inbox { inboxes[id] = inbox }
    }

    nonisolated static func eligible(_ topic: Topic) -> Bool {
        !topic.archived && !topic.secret && topic.origin == nil
    }

    func receive(_ rows: [String: TopicSubtasks?], animate: Bool, now: TimeInterval) -> [String: SubtaskFold] {
        var shown: [String: SubtaskFold] = [:]
        var next = inboxes
        for (id, tasks) in rows {
            guard let tasks, allows(id) else { continue }
            var fold = folds[id] ?? SubtaskFold(tasks)
            if fold.tasks != tasks { fold.update(tasks) }
            folds[id] = fold
            shown[id] = fold

            var inbox = next[id] ?? InstructionInbox()
            let visible = animate && fold.open && !isRecovering(projects[id])
            // 화면 페이지에서는 기준과 구판 시각만 받는다. 확인된 번호는 SSE를 읽는 자리에서 순서대로 받는다.
            if next[id] == nil || (!streamedTopics.contains(id) && tasks.items.allSatisfy({ $0.instructionID == nil })) {
                inbox.receive(tasks, animate: visible, now: now)
            }
            if visible { inbox.present(tasks.items.map(\.id), now: now) }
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

    func read(topic: String, item: String, notice: InstructionNotice, nextStart: TimeInterval? = nil) {
        if allows(topic) && !isRecovering(projects[topic]) { inboxes[topic]?.read(item, notice: notice, nextStart: nextStart) }
    }
}
