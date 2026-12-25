// 예약 화면에 보이는 이름: 창의 칸과 반복, 받을 곳, 도구, 생각 깊이, 대화, 시간대. 모르는 값은 받은 이름 그대로 보인다.
import Foundation
import HejoCore

enum ScheduleWords {
    static func tab(_ tab: ScheduleEditorState.Tab) -> String {
        switch tab {
        case .basic: "기본"
        case .results: "결과 보내기"
        case .materials: "참고할 것"
        case .ai: "AI"
        case .rules: "실행 규칙"
        }
    }

    static func kind(_ kind: ScheduleRuleDraft.Kind) -> String {
        switch kind {
        case .once: "한 번"
        case .daily: "매일"
        case .weekdays: "평일"
        case .weekly: "매주"
        case .monthly: "매월"
        case .every: "간격마다"
        case .cron: "직접 쓰기"
        }
    }

    static func unit(_ unit: ScheduleRuleDraft.Unit) -> String {
        switch unit {
        case .minutes: "분마다"
        case .hours: "시간마다"
        case .days: "일마다"
        }
    }

    // MARK: 받을 곳

    static func platform(_ token: String) -> String {
        String(token.prefix { $0 != ":" }).trimmingCharacters(in: .whitespaces).lowercased()
    }

    static func place(_ token: String, targets: [DeliveryTarget], staff: [ScheduleStaff]) -> String {
        let platform = platform(token)
        let rest = token.contains(":") ? String(token.drop { $0 != ":" }.dropFirst()) : ""
        switch platform {
        case "local" where rest.isEmpty: return "저장만"
        case "inbox": return "Hermes 받은함"
        case "all": return "연결된 곳 전부"
        case "origin": return "예약을 만든 대화"
        case "room": return "단체 대화방 \(rest)"
        case "bot-chat":
            return rest.isEmpty ? "맡은 직원의 봇 대화" : "\(staff.first { $0.profile == rest }?.name ?? rest)의 봇 대화"
        default:
            let name = platforms[platform] ?? targets.first { $0.id == platform }?.name ?? (rest.isEmpty ? token : platform)
            return rest.isEmpty ? name : "\(name) \(rest)"
        }
    }

    private static let platforms = [
        "telegram": "텔레그램", "discord": "디스코드", "slack": "슬랙", "email": "이메일", "whatsapp": "왓츠앱", "signal": "시그널",
        "sms": "문자", "teams": "팀즈", "matrix": "매트릭스",
    ]

    /// `관제실, 오늘 할 일`, `HJ036 업무, 분기 업무 보고`.
    static func topic(_ topic: ScheduleTopicChoice) -> String {
        topic.isHead ? "관제실, \(topic.title)" : "\(topic.flightCode) \(topic.projectName), \(topic.title)"
    }

    // MARK: AI

    static func effort(_ effort: ScheduleDraft.Effort) -> String {
        switch effort {
        case .none: "안 함"
        case .minimal: "아주 조금"
        case .low: "조금"
        case .medium: "보통"
        case .high: "깊게"
        case .xhigh: "더 깊게"
        case .max: "최대"
        case .ultra: "끝까지"
        }
    }

    static func tool(_ name: String) -> String { tools[name] ?? name }

    private static let tools = [
        "web": "웹 검색", "browser": "브라우저", "file": "파일", "terminal": "터미널", "code_execution": "코드 실행", "vision": "이미지 보기",
        "image_gen": "이미지 만들기", "tts": "음성 만들기", "stt": "음성 받아쓰기", "skills": "스킬", "todo": "할 일 목록", "memory": "기억",
        "session_search": "지난 대화 검색", "connections": "외부 서비스", "clarify": "되묻기", "delegation": "일 나눠 맡기기", "cronjob": "예약",
        "computer_use": "화면 조작", "video": "영상 보기", "video_gen": "영상 만들기",
    ]

    // MARK: 시간대

    static let zones = [
        "Asia/Seoul", "Asia/Tokyo", "Asia/Shanghai", "Asia/Singapore", "Asia/Dubai", "Europe/London", "Europe/Paris",
        "America/New_York", "America/Chicago", "America/Los_Angeles", "Australia/Sydney", "UTC",
    ]

    static func zone(_ identifier: String?) -> String {
        identifier.map { "\(ScheduleRule.zoneName($0)) 시각" } ?? "직원의 기본 시간대"
    }
}
