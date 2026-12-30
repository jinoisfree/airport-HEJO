// 예약 화면의 오류 안내. Hermes의 글에는 서버의 경로가 섞일 수 있어 옮기지 않고, 아는 까닭만 정해 둔 말로 보인다.
import Foundation
import HejoCore

/// 이미 쉬운 말로 적은 실패. 그대로 보인다.
struct ScheduleNotice: Error, Equatable {
    let text: String
    init(_ text: String) { self.text = text }

    static let offline = ScheduleNotice("Hermes와 연결이 끊겼어요. 다시 연결된 뒤에 해 주세요.")
    static let unconfirmed = ScheduleNotice("저장됐는지 확인하지 못했어요. 다시 저장하면 먼저 만들어진 예약이 있는지 찾아봐요.")
}

enum ScheduleErrorText {
    static func korean(_ error: any Error) -> String {
        if let notice = error as? ScheduleNotice { return notice.text }
        if let error = error as? ScheduleError {
            switch error {
            case .unavailable: return "이 Hermes에서는 예약을 쓸 수 없어요."
            case .jobGone: return "이미 지워진 예약이에요."
            case .savedNotRegistered: return "저장은 됐지만 실행기에 알리지 못했어요. 잠시 뒤에 목록을 확인해 주세요."
            case .profileMismatch: return "다른 직원의 예약이 돌아와서 멈췄어요. 목록을 다시 읽었어요."
            }
        }
        guard let error = error as? HejoError else { return "요청을 처리하지 못했어요. 다시 해 주세요." }
        if error.isUnsupportedByServer, case .http(405, _) = error { return outdated }
        switch error {
        case .notFound(.topic, _): return "결과를 받을 대화가 없어졌어요. 다른 대화를 골라 주세요."
        case .notFound(.profile, _): return "이 직원을 찾지 못했어요."
        case .conflict(.topicArchived, _): return "보관한 대화로는 결과를 받을 수 없어요. 다른 대화를 골라 주세요."
        case .invalidValue(let message) where message.details["field"] == .string("topic_id"):
            return "이 직원이 없는 대화예요. 다른 대화를 골라 주세요."
        case .invalidRequest, .invalidValue: return "저장할 수 없는 값이 있어요. 적은 내용을 확인해 주세요."
        case .conflict(_, let message): return reason(message.message) ?? "지금은 할 수 없어요. 목록을 확인하고 다시 해 주세요."
        case .hermesError: return "이 Hermes에서 지원하지 않거나 Hermes가 거절했어요."
        case .http(404, let message):
            // `Not Found`는 옛 플러그인에 경로가 없다는 뜻이고, 나머지는 없는 직원이다.
            return message.message?.hasPrefix("Profile ") == true ? "이 직원을 찾지 못했어요." : outdated
        case .http(429, _): return "요청이 너무 많아요. 잠시 뒤에 다시 해 주세요."
        case .http(let status, let message) where status < 500:
            return reason(message.message) ?? "Hermes가 이 설정을 받지 않았어요. 바꾼 칸을 확인해 주세요."
        case .http(503, _): return "예약 실행기에 연결하지 못했어요. 잠시 뒤에 다시 해 주세요."
        default: return SkillServerText.korean(error) + "."
        }
    }

    private static let outdated = "HEJO 플러그인이 이 기능을 아직 몰라요. 플러그인을 업데이트해 주세요."

    /// Hermes가 거절한 까닭. 사용자가 고칠 수 있으면 어느 칸인지 말한다. 앞의 것이 이긴다.
    private static func reason(_ message: String?) -> String? {
        guard let message = message?.lowercased() else { return nil }
        return reasons.first { message.contains($0.0) }?.1
    }

    private static let reasons = [
        ("예약을 옮기거나 정리하는 중", "예약을 옮기거나 정리하는 중이에요. 잠시 뒤에 다시 해 주세요."),
        ("지난 한 번짜리 예약", "언제: 이미 지난 시각이에요. ‘다시 예약’에서 시각을 정해 주세요."),
        ("금융 예약은 헤드에게", "금융 예약은 헤드에게 다시 켜 달라고 해 주세요."),
        ("신호 예약의 이름과 결과 주제", "이 예약의 이름과 받을 곳은 여기서 바꿀 수 없어요. 헤드에게 요청해 주세요."),
        ("이미 시작한 금융·아티팩트 작업", "이미 시작한 일은 결과를 받는 대화에서 멈춰 주세요."),
        ("금융·아티팩트 예약", "금융·아티팩트 예약은 여기서 바꿀 수 없어요. 헤드에게 요청해 주세요."),
        ("already running", "이미 실행 중이에요."),
        ("runs elsewhere", "이 직원의 예약은 다른 컴퓨터에서 돌아서 여기서 바꿀 수 없어요."),
        ("has finished", "이미 끝난 예약이에요."),
        ("cannot activate terminal", "이미 끝난 예약이라 일정을 바꿀 수 없어요. ‘다시 예약’을 눌러 주세요."),
        ("blocked: prompt", "할 일: Hermes가 위험하다고 보는 표현이 있어요. 다르게 적어 주세요."),
        ("require a prompt", "할 일을 적어 주세요."),
        ("grace_minutes", "늦어도 되는 시간: 매일이나 매주처럼 시각이 정해진 예약에만 0분부터 1440분까지 쓸 수 있어요."),
        ("timezone", "시간대: 알 수 없는 시간대예요."),
        ("in the past", "언제: 이미 지난 시각이에요."),
        ("invalid cron", "언제: Hermes가 읽지 못하는 일정이에요."),
        ("invalid schedule", "언제: Hermes가 읽지 못하는 일정이에요."),
        ("invalid timestamp", "언제: Hermes가 읽지 못하는 시각이에요."),
        ("invalid duration", "언제: Hermes가 읽지 못하는 간격이에요."),
        ("repeat", "실행 횟수: 1번 이상으로 적어 주세요."),
        ("context_from", "다른 예약의 결과: 이 직원에게 없는 예약이에요."),
        ("base_url", "모델 서버 주소: 고른 제공자와 함께 쓸 수 없는 주소예요."),
        ("reasoning", "생각 깊이: Hermes가 모르는 값이에요."),
        ("monitor", "바뀔 때만 실행: 다른 설정과 함께 쓸 수 없어요."),
        ("interpreter", "파이썬 위치: 찾을 수 없는 위치예요."),
        ("script", "스크립트: Hermes의 scripts 폴더에 있는 파일 이름인지 확인해 주세요."),
        ("workdir", "작업 폴더: 서버에 있는 폴더인지 확인해 주세요."),
        ("toolset", "쓸 수 있는 도구: Hermes가 모르는 도구가 있어요."),
        ("deliver", "받을 곳: Hermes가 모르는 곳이에요."),
        ("provider", "모델 제공자: 쓸 수 없는 제공자예요."),
    ]

    /// 요청이 확실히 거절됐다. 거짓이면 서버에서 됐는지 모른다.
    static func isRefusal(_ error: any Error) -> Bool {
        if let error = error as? ScheduleError { return error == .unavailable || error == .jobGone }
        guard let error = error as? HejoError else { return false }
        switch error {
        case .unauthorized, .forbidden, .invalidRequest, .invalidValue, .notFound, .conflict, .pluginNotEnabled: return true
        case .http(let status, _): return (400..<500).contains(status)
        default: return false
        }
    }
}
