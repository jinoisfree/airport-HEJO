// 앱 자체 업데이트의 순수 판단: 빌드 비교, 상태와 그 글, 한도. 부수 효과가 없다.
import Foundation
import HejoCore

enum UpdateVersioning {
    /// `^[0-9]{1,12}$`이면 그 숫자, 아니면 `nil`.
    static func buildNumber(_ text: String) -> UInt64? {
        guard (1...12).contains(text.count), text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return UInt64(text)
    }

    /// 서버 빌드가 이 앱보다 새것인가. 같거나 낮으면 아니다(되돌리지 않는다). 개발 빌드는 늘 아니다.
    static func isNewer(_ release: AppRelease, than app: AppBuildInfo) -> Bool {
        guard let own = app.buildNumber, let offered = buildNumber(release.build) else { return false }
        return offered > own
    }
}

enum UpdateLimits {
    /// 압축 파일 상한(계약 `APP_RELEASE_MAX_BYTES`).
    static let maxArchiveBytes: Int64 = 209_715_200
    /// 연결된 뒤 첫 확인까지.
    static let firstCheckDelay: Duration = .seconds(30)
    /// 연결된 동안 확인 간격.
    static let checkInterval: Duration = .seconds(6 * 60 * 60)
    /// 설치 준비됨인데 조용히 설치할 수 없을 때 다시 볼 간격.
    static let readyRecheckInterval: Duration = .seconds(60)
    /// 끝내기를 요청한 뒤 이만큼 지나도 살아 있으면 설치를 그만둔 것으로 본다(도우미는 20초 뒤 그만둔다).
    static let quitTimeout: Duration = .seconds(30)
}

/// 업데이트 상태. 정보 탭의 상태 줄과 메뉴 항목 제목이 이 값에서 나온다.
enum AppUpdateState: Equatable, Sendable {
    /// 개발 빌드: 확인도 설치도 하지 않는다.
    case developmentBuild
    case idle
    case checking
    case upToDate
    /// 새 빌드가 있다(자동 업데이트를 껐거나, 받기를 아직 시작하지 않았다).
    case available(AppRelease)
    case downloading(AppRelease, percent: Int)
    /// 받고 확인까지 끝났다. 설치할 때를 기다린다.
    case ready(AppRelease)
    case installing(AppRelease)
    /// 지금 앱 위치(읽기 전용 폴더, 번들이 아님 등)에서는 바꿔 끼울 수 없다. 경로는 화면에만 보이고 로그에 남기지 않는다.
    case cannotReplace(AppRelease, path: String)
    case failed(String)

    static let cannotReplaceText = "이 위치에서는 자동으로 교체할 수 없어요"

    /// 정보 탭 상태 줄.
    var statusText: String {
        switch self {
        case .developmentBuild: return "\(AppBuildInfo.developmentLabel)는 자동으로 업데이트하지 않아요"
        case .idle: return "확인 전"
        case .checking: return "확인 중"
        case .upToDate: return "최신 버전"
        case .available(let release): return "새 버전 \(release.version) (빌드 \(release.build)) 있음"
        case .downloading(_, let percent): return "받는 중 (\(percent)%)"
        case .ready: return "설치 준비됨"
        case .installing: return "설치 중"
        case .cannotReplace: return Self.cannotReplaceText
        case .failed(let message): return "실패: \(message)"
        }
    }

    /// 상태 줄 아래 보조 글(없으면 `nil`).
    var detailText: String? {
        switch self {
        case .downloading(let release, _), .ready(let release), .installing(let release):
            return AppBuildInfo.label(version: release.version, build: release.build)
        case .cannotReplace(let release, let path):
            return "\(AppBuildInfo.label(version: release.version, build: release.build)) · \(path)"
        default:
            return nil
        }
    }

    /// 지금 들고 있는 새 빌드(있으면).
    var release: AppRelease? {
        switch self {
        case .available(let r), .downloading(let r, _), .ready(let r), .installing(let r), .cannotReplace(let r, _): return r
        default: return nil
        }
    }

    /// 확인·받기·설치가 진행 중이다(다른 일을 시작하지 않는다).
    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    /// '업데이트 확인'을 누를 수 있다.
    var canCheck: Bool { self != .developmentBuild && !isBusy }

    /// '지금 업데이트'를 누를 수 있다.
    var canUpdateNow: Bool {
        switch self {
        case .available, .ready: return true
        default: return false
        }
    }

    /// 메뉴 막대의 업데이트 항목 제목.
    var menuTitle: String {
        switch self {
        case .developmentBuild, .idle, .upToDate, .failed: return "업데이트 확인"
        case .checking: return "업데이트 확인 중…"
        case .available(let r), .ready(let r): return "지금 업데이트 (\(r.version), 빌드 \(r.build))"
        case .downloading(_, let percent): return "업데이트 받는 중 (\(percent)%)"
        case .installing: return "업데이트 설치 중…"
        case .cannotReplace: return Self.cannotReplaceText
        }
    }

    /// 메뉴 항목을 누를 수 있다(확인 또는 지금 업데이트).
    var menuEnabled: Bool { canUpdateNow || (canCheck && self.release == nil) }

    static func percent(written: Int64, of size: Int) -> Int {
        guard size > 0 else { return 0 }
        return Int(min(100, max(0, written * 100 / Int64(size))))
    }
}
