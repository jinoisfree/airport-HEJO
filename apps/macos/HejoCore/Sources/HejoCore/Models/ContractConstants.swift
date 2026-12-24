import Foundation

/// 계약 3절 상수 표(이름이 계약이다). 서버(B)와 같은 이름·값을 쓴다.
public enum ContractConstants {
    public static let projectsLimitDefault = 20
    public static let projectsLimitMax = 50
    public static let topicsLimitDefault = 30
    public static let topicsLimitMax = 100
    public static let messagesLimitDefault = 30
    public static let messagesLimitMax = 100
    /// 한 페이지 응답의 `items` JSON(UTF-8) 바이트 상한(256 KiB).
    public static let pageMaxBytes = 262_144
    public static let cursorTTLSeconds = 3_600
    public static let pendingMaxItems = 200
    public static let sendTextMaxChars = 20_000
    public static let projectNameMaxChars = 60
    public static let topicTitleMaxChars = 120
    public static let sseKeepaliveSeconds = 15
    public static let sseRetryMilliseconds = 3_000
    /// 첨부 하나의 디코드 크기 상한(16 MiB).
    public static let attachmentMaxBytes = 16 * 1024 * 1024
    /// 한 메시지에 붙일 수 있는 이미지 수.
    public static let attachmentMaxImages = 10
    /// 한 메시지에 붙일 수 있는 첨부 총수(파일 포함).
    public static let attachmentMaxTotal = 20
    /// 직원 사진 파일 크기 상한(1 MiB). 서버는 이보다 큰 사진을 없는 것으로 본다.
    public static let avatarMaxBytes = 1024 * 1024
    /// 활동 `context`의 최대 글자 수(넘으면 119자 + `…`).
    public static let activityContextMax = 120
    /// 메시지 하나가 가지는 활동 최대 수.
    public static let activitiesMax = 50
    /// 승인·질문 대기 시간(`approvals.timeout`·`approvals.question_timeout`, 초)으로 저장할 수 있는 범위.
    public static let approvalTimeoutMin = 1
    public static let approvalTimeoutMax = 3_600
    /// 직원 설정 `reasoning`이 받는 값(계약 1.5절). `nil`은 프로필 기본.
    public static let agentReasoningValues = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    /// 플러그인 마운트 접두(계약 1.3절).
    public static let pluginMountPath = "/api/plugins/hejo_app"
    /// 계약 버전(`/health`의 `contract_version`).
    public static let contractVersion = "1"
}
