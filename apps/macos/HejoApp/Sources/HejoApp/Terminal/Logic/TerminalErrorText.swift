// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import Foundation
import HejoCore

/// 화면에 보이는 오류 문구. 409 busy 같은 충돌과 첨부 오류는 무엇을 해야 하는지 알려 주는 문장으로 바꾼다.
enum TerminalErrorText {
    static func text(_ error: Error) -> String {
        guard let error = error as? HejoError else { return "예상하지 못한 오류가 났어요" }
        switch error {
        case .conflict(.memberBusy, _): return CrewManagerText.memberBusy
        case .conflict(.projectBusy, _): return "이 프로젝트에 진행 중이거나 대기 중인 일이 있어 지금은 삭제할 수 없어요."
        case .conflict(.topicBusy, _): return "이 주제에 진행 중이거나 대기 중인 일이 있어 지금은 보관할 수 없어요."
        case .conflict(.topicArchived, _): return "보관된 주제예요."
        case .conflict(.topicPinLimit, _): return "프로젝트마다 주제를 3개까지 고정할 수 있어요."
        case .conflict(.alreadyResolved, _): return "이미 응답된 요청이에요."
        case .conflict(.customerChannelInUse, _): return CustomerChannelText.inUse
        case .invalidValue(let message) where message.details["field"]?.stringValue == "sources": return CustomerChannelText.sourcesRequired
        case .invalidRequest(let message) where message.details["field"]?.stringValue == "settings":
            return "서버가 새 주제 설정을 받지 못했어요. 서버의 HEJO 버전을 확인해 주세요. 글과 선택은 그대로 남아 있어요."
        case .invalidRequest(let message) where message.details["field"]?.stringValue == "secret": return TopicStartText.secretUnsupported
        // 앱은 첨부를 늘 맞는 모양으로 보내므로, 이 필드의 거절은 시크릿 대화일 때뿐이다.
        case .invalidRequest(let message) where message.details["field"]?.stringValue == "attachments": return TopicStartText.secretFiles
        case .attachmentTooLarge: return "첨부 하나는 \(AttachmentRules.limitText)까지 올릴 수 있어요."
        case .tooManyAttachments:
            return "첨부가 너무 많아요. 이미지는 \(ContractConstants.attachmentMaxImages)개, 전체는 \(ContractConstants.attachmentMaxTotal)개까지예요."
        case .notFound(.attachment, _): return "첨부를 찾지 못했어요. 다시 올려 주세요."
        case _ where error.serverMessage?.code == "agent_busy": return "이 직원이 답하는 중이라 지금은 압축할 수 없어요."
        case _ where error.serverMessage?.code == "delivery_not_retryable": return "실패한 전달만 다시 시도할 수 있어요."
        case _ where error.serverMessage?.code == "delivery_not_found": return "다시 시도할 전달을 찾지 못했어요."
        case _ where error.serverMessage?.code == "invalid_workspace":
            switch error.serverMessage?.details["reason"]?.stringValue {
            case "outside_home": return "작업 폴더는 서버 Mac의 홈 폴더 안이어야 해요."
            case "not_found": return "그 폴더를 찾지 못했어요. 이미 있는 폴더를 골라 주세요."
            case "not_a_directory": return "폴더가 아니라 파일이에요. 폴더를 골라 주세요."
            default: return "작업 폴더 경로가 올바르지 않아요."
            }
        case _ where error.serverMessage?.code == "workspace_in_use": return "다른 프로젝트가 이미 쓰는 폴더예요. 다른 폴더를 골라 주세요."
        case .noRecipient: return "받을 직원이 없어요. @직원으로 지정하거나 프로젝트 담당을 정해 주세요."
        case .notAMember(let profiles, _): return "프로젝트 멤버가 아니에요: " + profiles.joined(separator: ", ")
        default: return error.description
        }
    }
}
