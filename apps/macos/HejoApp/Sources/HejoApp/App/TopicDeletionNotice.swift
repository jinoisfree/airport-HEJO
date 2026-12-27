import Foundation

@MainActor
protocol TopicDeletionObserver: AnyObject {
    func topicWasDeleted(_ notice: TopicDeletionNotice)
}

/// 다른 창의 같은 연결에만 삭제를 반영한다. 계정, 주소, 대화 내용은 전달하지 않는다.
struct TopicDeletionNotice: Hashable, Sendable {
    let connectionID: UUID
    let topicID: String?
    let jobID: String?

    @MainActor private static let observers = NSHashTable<AnyObject>.weakObjects()
    @MainActor private static var inFlight = Set<Self>()

    /// 일반 채팅은 주제 ID만 알며, 개발 세션 단독 작업에는 작업 ID만 있다.
    @MainActor var isDeleting: Bool {
        Self.inFlight.contains {
            connectionID == $0.connectionID &&
            ((topicID != nil && topicID == $0.topicID) || (jobID != nil && jobID == $0.jobID))
        }
    }

    @MainActor func begin() -> Bool {
        guard !isDeleting else { return false }
        return Self.inFlight.insert(self).inserted
    }

    @MainActor func finish() {
        Self.inFlight.remove(self)
    }

    @MainActor static func observe(_ observer: any TopicDeletionObserver) {
        observers.add(observer)
    }

    /// 지금 살아 있는 개발실 모델(AI 개발실 화면과 헤드 채팅의 개발실).
    @MainActor static var studios: [StudioWorkspaceModel] {
        observers.allObjects.compactMap { $0 as? StudioWorkspaceModel }
    }

    @MainActor func post(from sender: any TopicDeletionObserver) {
        for case let observer as any TopicDeletionObserver in Self.observers.allObjects where observer !== sender {
            observer.topicWasDeleted(self)
        }
    }
}
