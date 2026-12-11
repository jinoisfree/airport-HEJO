// 이 앱 번들의 빌드 정보(Info.plist). 정보 탭·메뉴 막대·업데이트 알림이 모두 이 한곳의 글을 쓴다.
import Foundation

struct AppBuildInfo: Equatable, Sendable {
    static let bundleIdentifier = "app.hejo.HEJO"
    static let developmentLabel = "개발 빌드"

    /// `CFBundleShortVersionString`(없으면 빈 문자열).
    var version: String
    /// `CFBundleVersion`. 배포 빌드는 `YYYYMMDDHHMM`(UTC) 숫자, 개발 빌드는 `0`.
    var build: String
    /// `HejoBuildCommit`(짧은 git 해시, 모르면 빈 문자열).
    var commit: String

    init(version: String, build: String, commit: String = "") {
        self.version = version
        self.build = build
        self.commit = commit
    }

    static let development = AppBuildInfo(version: "", build: "0")

    static func read(_ info: [String: Any]?) -> AppBuildInfo {
        func text(_ key: String) -> String {
            (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return AppBuildInfo(version: text("CFBundleShortVersionString"), build: text("CFBundleVersion"), commit: text("HejoBuildCommit"))
    }

    static func current(bundle: Bundle = .main) -> AppBuildInfo { read(bundle.infoDictionary) }

    /// 빌드 번호를 숫자로(1~12자리 숫자이고 0보다 클 때만). 개발 빌드는 `nil`.
    var buildNumber: UInt64? { UpdateVersioning.buildNumber(build).flatMap { $0 > 0 ? $0 : nil } }

    /// 개발 빌드(`0`이거나 숫자가 아님)는 스스로 업데이트하지 않는다.
    var isDevelopment: Bool { buildNumber == nil }

    var versionText: String { version.isEmpty ? Self.developmentLabel : version }
    var buildText: String { isDevelopment ? Self.developmentLabel : build }
    var commitText: String? { commit.isEmpty ? nil : commit }

    /// 메뉴 막대의 한 줄: `HEJO 0.2.0 (빌드 202612121030)`, 개발 빌드는 `HEJO 0.2.0 (개발 빌드)`.
    var menuLine: String {
        isDevelopment ? "HEJO \(versionText) (\(Self.developmentLabel))" : Self.label(version: versionText, build: build)
    }

    static func label(version: String, build: String) -> String { "HEJO \(version) (빌드 \(build))" }
}
