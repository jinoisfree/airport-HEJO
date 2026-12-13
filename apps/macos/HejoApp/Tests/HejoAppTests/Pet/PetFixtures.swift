// 펫 시험이 함께 쓰는 HejoCore 값 만들기(실제 서버·계정 없이 literal 값만 쓴다).
import Foundation
import HejoCore
@testable import HejoApp

/// 스프라이트 시트를 읽는 데 1~2초 동안 메인 액터를 막는다. 펫·창 시험 전체가 이 한 벌을 함께 쓴다(시험 파일마다 따로 읽지 않는다).
@MainActor let sharedPetAtlas = try! SpriteAtlas()

enum PetFixtures {
    static func approval(_ id: String = "p1", topic: String = "t1", profile: String = "alpha", command: String = "rm -rf build\n두 번째 줄",
                         description: String = "빌드 폴더 삭제", choices: [ApprovalChoice] = ApprovalChoice.allCases) -> Pending {
        .approval(ApprovalPending(id: id, projectID: "pr1", topicID: topic, flightCode: "HJ101", profile: profile, deliveryID: "d1",
                                  command: command, description: description, choices: choices, createdAt: "2026-12-11T00:00:00Z"))
    }
    static func question(_ id: String = "q1", topic: String = "t1", profile: String = "alpha", choices: [String]? = ["예", "아니오"],
                         multiSelect: Bool = false) -> Pending {
        .question(QuestionPending(id: id, projectID: "pr1", topicID: topic, flightCode: "HJ101", profile: profile, deliveryID: "d1",
                                  questions: [PendingQuestion(qid: "a", question: "계속할까요?", choices: choices, multiSelect: multiSelect)],
                                  createdAt: "2026-12-11T00:00:00Z"))
    }
    static func message(_ id: String, topic: String = "t1", seq: Int = 1, fromUser: Bool = false, profile: String? = "alpha",
                        text: String = "새 답 첫 줄\n둘째 줄", state: MessageState = .completed) -> PetSnapshot.Message {
        PetSnapshot.Message(id: id, topicID: topic, seq: seq, fromUser: fromUser, profile: fromUser ? nil : profile, text: text, state: state)
    }
    static func project(_ status: ProjectStatus, id: String = "pr1", name: String = "프로젝트 A", boarding: [String] = []) -> PetSnapshot.Project {
        PetSnapshot.Project(id: id, name: name, status: status, boardingMembers: boarding)
    }
    static func snapshot(connected: Bool = true, projects: [PetSnapshot.Project] = [], pending: [Pending] = [],
                         last: PetSnapshot.Message? = nil, streaming: Bool = false, topicStatus: TopicStatus? = nil,
                         takeoff: PetSnapshot.Takeoff? = nil) -> PetSnapshot {
        var value = PetSnapshot()
        value.connected = connected; value.projects = projects; value.pending = pending
        value.names = ["alpha": "직원 A", "beta": "직원 B"]
        value.selectedTopicID = last?.topicID ?? "t1"; value.selectedTopicStatus = topicStatus
        value.lastMessage = last; value.hasStreamingMessage = streaming; value.takeoff = takeoff
        return value
    }
}
