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

    /// 플러그인 마운트 접두(계약 1.3절).
    public static let pluginMountPath = "/api/plugins/hejo_app"
    /// 계약 버전(`/health`의 `contract_version`).
    public static let contractVersion = "1"
}
