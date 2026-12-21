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
    /// 그림 없는 인증 대기를 끝낸다. 돌려주는 값은 사용자에게 보일 결과 안내(값·그림 없음)이고, 아무것도 하지 못했으면 nil.
    func finishSecureInput(id: String) async -> String?
    /// 그림 없는 인증 대기를 취소한다. 돌려주는 값은 `finishSecureInput`과 같다.
    func cancelSecureInput(id: String) async -> String?
}

/// 인증 말풍선을 다루지 않는 구현(시험용 틀 등)의 기본값: 아무것도 하지 않는다.
extension PetActions {
    func finishSecureInput(id: String) async -> String? { nil }
    func cancelSecureInput(id: String) async -> String? { nil }
}
