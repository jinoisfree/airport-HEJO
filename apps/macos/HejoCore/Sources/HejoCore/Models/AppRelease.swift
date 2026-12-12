import Foundation

/// 서버에 게시된 최신 앱 빌드(계약 5절 `AppRelease`, 6절 앱 자체 갱신). 파일 이름·서버 경로는 없다.
public struct AppRelease: Sendable, Equatable, Codable {
    /// 앱의 `CFBundleShortVersionString`.
    public var version: String
    /// 앱의 `CFBundleVersion`. 1~12자리 숫자 문자열이고 숫자로 비교해 클수록 새 빌드다.
    public var build: String
    /// 짧은 git 해시. 모르면 빈 문자열.
    public var commit: String
    /// 압축 파일 바이트 수.
    public var size: Int
    /// 압축 파일 SHA-256(소문자 16진 64자).
    public var sha256: String

    public init(version: String, build: String, commit: String, size: Int, sha256: String) {
        self.version = version
        self.build = build
        self.commit = commit
        self.size = size
        self.sha256 = sha256
    }
}
