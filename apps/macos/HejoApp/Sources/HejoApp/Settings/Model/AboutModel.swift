// HEJO v1 7단계 신규(갈래 S). 정보 탭(S25): 버전·빌드·커밋, 로그 폴더 열기(같은 Mac일 때만)·진단 정보 복사.
import Foundation

struct AppInfo: Sendable {
    var appVersion: String
    var osVersion: String
    /// 앱 로그 폴더(같은 Mac의 `~/Library/Logs/HEJO`).
    var logFolder: URL
    /// 버전·빌드 번호·커밋(Info.plist). 정보 탭과 메뉴 막대가 같은 글을 쓴다.
    var build: AppBuildInfo = .development
    /// 이 앱의 서명 종류(정보 탭의 '서명').
    var signer: SignerKind = .adHoc

    static func current(bundle: Bundle = .main) -> AppInfo {
        let build = AppBuildInfo.current(bundle: bundle)
        return AppInfo(
            appVersion: build.versionText, osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            logFolder: defaultLogFolder, build: build, signer: SecurityCodeSigning().runningSigner().kind)
    }

    static var defaultLogFolder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/HEJO", isDirectory: true) ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }
}

@MainActor
final class AboutModel: ObservableObject {
    private let info: AppInfo
    private let store: SettingsStore
    private let connection: ConnectionSettingsModel
    private let general: GeneralSettingsModel
    private let clipboard: any SettingsClipboard
    private let revealer: any FileRevealing
    @Published private(set) var message: String?

    init(
        info: AppInfo, store: SettingsStore, connection: ConnectionSettingsModel, general: GeneralSettingsModel,
        clipboard: any SettingsClipboard, revealer: any FileRevealing
    ) {
        self.info = info
        self.store = store
        self.connection = connection
        self.general = general
        self.clipboard = clipboard
        self.revealer = revealer
    }

    var appVersion: String { info.appVersion }
    var buildText: String { info.build.buildText }
    var commitText: String? { info.build.commitText }
    var signerText: String { info.signer.label }
    var hermesVersion: String { connection.status?.hermesVersion ?? "알 수 없음" }
    var contractVersion: String { connection.status?.contractVersion ?? "알 수 없음" }
    /// 서버가 다른 Mac이면 그 Mac의 폴더라 열 수 없다.
    var canOpenLogFolder: Bool { connection.activeIsThisMac }
    static let logFolderDisabledHelp = "서버 Mac에서만 열 수 있어요"

    func openLogFolder() {
        guard canOpenLogFolder else { return }
        revealer.open(folder: info.logFolder)
    }

    var diagnosticsText: String {
        DiagnosticsReport.make(DiagnosticsInput(
            appVersion: info.appVersion,
            hermesVersion: connection.status?.hermesVersion,
            contractVersion: connection.status?.contractVersion,
            loginMode: connection.status?.loginMode,
            connectionState: connection.status == nil ? "확인 안 됨" : "연결됨",
            latencyMilliseconds: connection.latencyMilliseconds,
            serverIsThisMac: connection.activeIsThisMac,
            serverCount: connection.servers.count,
            osVersion: info.osVersion,
            theme: store.theme,
            reducedMotion: general.isMotionReduced,
            enabledNotificationKinds: NotificationKind.allCases.filter(store.notifies),
            notificationDisplay: store.notificationDisplay,
            sendKey: store.sendKey,
            toolDisplay: store.toolDisplay))
    }

    func copyDiagnostics() {
        clipboard.copy(diagnosticsText)
        message = "진단 정보를 복사했어요. 주소·계정·토큰·경로는 들어 있지 않아요."
    }
}
