// HEJO v1 7단계 신규(갈래 S). 정보 탭 '진단 정보 복사'(S25). 주소·계정·토큰·경로는 담지 않는다.
// 이중 방어: (1) 보고서는 안전한 필드(버전·모드·켜짐 여부·개수)만으로 만들고, (2) 완성된 글에서 주소·경로·이메일·키체인 계정·긴 비밀 모양을 한 번 더 지운다.
import Foundation

struct DiagnosticsInput: Sendable {
    var appVersion: String
    var hermesVersion: String?
    var contractVersion: String?
    var loginMode: String?
    var connectionState: String
    var latencyMilliseconds: Int?
    var serverIsThisMac: Bool
    var serverCount: Int
    var osVersion: String
    var theme: ThemeChoice
    var reducedMotion: Bool
    var enabledNotificationKinds: [NotificationKind]
    var notificationDisplay: NotificationDisplay
    var sendKey: SendKeyChoice
    var toolDisplay: ToolDisplayMode
}

enum DiagnosticsReport {
    static let redacted = "[지움]"

    static func make(_ input: DiagnosticsInput) -> String {
        var lines = [
            "HEJO 진단 정보",
            "앱 버전: \(safe(input.appVersion))",
            "macOS: \(safe(input.osVersion))",
            "Hermes 버전: \(safe(input.hermesVersion))",
            "계약 버전: \(safe(input.contractVersion))",
            "로그인 모드: \(safe(input.loginMode))",
            "연결 상태: \(safe(input.connectionState))",
            "지연: " + (input.latencyMilliseconds.map { "\($0)ms" } ?? "알 수 없음"),
            "서버 위치: " + (input.serverIsThisMac ? "이 Mac" : "다른 Mac"),
            "저장된 서버 수: \(input.serverCount)",
            "테마: \(input.theme.rawValue)",
            "동작 줄이기 적용: \(input.reducedMotion ? "예" : "아니오")",
            "알림 종류: " + (input.enabledNotificationKinds.isEmpty ? "없음" : input.enabledNotificationKinds.map(\.rawValue).joined(separator: ",")),
            "알림 표시: \(input.notificationDisplay.rawValue)",
            "보내기 키: \(input.sendKey.rawValue)",
            "도구·스킬 표시: \(input.toolDisplay.rawValue)",
        ]
        lines = lines.map(scrub)
        return lines.joined(separator: "\n")
    }

    /// 자유 글 필드는 글자·숫자·공백과 `. - _ + ( )`만 허용한다. 그 밖의 문자(`/ : @ = \\` 등)가 하나라도 있으면 주소·경로·비밀일 수 있어 통째로 지운다.
    static func safe(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "알 수 없음" }
        let allowed = value.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " || ".-_+()".contains($0) }
        return allowed && value.count <= 60 ? value : redacted
    }

    /// 주소·경로·이메일·키체인 계정·토큰 모양을 지운다.
    static func scrub(_ text: String) -> String {
        var result = text
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: redacted, options: .regularExpression)
        }
        return result
    }

    /// 지운 순서가 중요하다: URL → 키체인 계정 → 이메일 → 경로 → `이름=값` 비밀 → IPv4(:포트) → IPv6 → 호스트 이름 → 긴 토큰.
    private static let patterns: [String] = [
        #"[A-Za-z][A-Za-z0-9+.\-]*://[^\s]+"#,                       // 스킴 주소
        #"hermes-connection@[^\s,;]+"#,                                  // 키체인 계정
        #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,           // 이메일
        #"~?(?:/[A-Za-z0-9._\-~@+%]+){2,}/?"#,                          // 경로(두 단계 이상)
        #"(?i)(?:token|secret|password|passwd|cookie|session|authorization|bearer|api[_-]?key)\s*[=:]\s*\S+"#,
        #"\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b"#,                        // IPv4(:포트)
        #"\[?[0-9A-Fa-f:]*:[0-9A-Fa-f:]+\]?(?::\d+)?"#,                  // IPv6
        #"\b(?:[A-Za-z0-9\-]+\.)+[A-Za-z]{2,}(?::\d+)?\b"#,             // 호스트 이름(:포트)
        #"\b[A-Za-z0-9_\-]{24,}\b"#,                                    // 긴 토큰 모양
    ]
}
