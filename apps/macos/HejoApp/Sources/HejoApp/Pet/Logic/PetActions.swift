// HEJO v1 신규. 말풍선 버튼이 부르는 동작을 진입점이 연결할 수 있게 뽑은 틀(터미널 모델이 주지 못하는 부분을 우회).
import Foundation
import HejoCore

/// 말풍선의 허락·질문 응답과 바로 답하기. 성공하면 `true`.
/// 기본 구현(`TerminalModelPetActions`)은 터미널 모델이 가진 것만 쓰고, 부족한 것은 진입점이 이 틀로 채운다.
@MainActor
protocol PetActions: AnyObject {
    func respond(pendingID: String, choice: ApprovalChoice) async -> Bool
    func answer(pendingID: String, qid: String, choice: String) async -> Bool
    /// 말풍선의 주제(`topicID`)로 보낸다(지금 터미널이 고른 주제와 달라도). `recipients`는 받는 직원 프로필들(없으면 주제의 기본 받는 직원).
    /// `clientMessageID`는 재전송 멱등 키(`client_message_id`).
    func sendReply(topicID: String, text: String, to recipients: [String]?, clientMessageID: String) async -> Bool
}
