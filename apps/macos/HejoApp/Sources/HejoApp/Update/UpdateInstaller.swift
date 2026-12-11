// 설치: 확인한 새 번들을 지금 앱 자리에 바꿔 끼우는 도우미 셸 스크립트를 만들어 따로 실행한다(앱은 그 뒤 스스로 끝난다).
// 스크립트 글은 고정 틀이고, 바뀌는 것은 셸 따옴표로 감싼 경로와 PID뿐이다. 인증 정보는 스크립트·로그·환경 변수에 넣지 않는다.
//
// 백업 위치: 지금 번들 바로 옆의 숨은 이름(`.HEJO.app.old-<지금 빌드>`). 같은 폴더 안 이름 바꾸기라 어느 볼륨이든 원자적이고
// (반쯤 복사된 옛 앱이 생기지 않는다), 되돌리기도 같은 이름 바꾸기 한 번이다. 설치 조건(부모 폴더에 쓸 수 있음)이 이미 이것을 보장한다.
import Darwin
import Foundation

/// 지금 앱 자리에서 바꿔 끼울 수 있는가.
enum InstallLocation: Equatable, Sendable {
    case replaceable
    /// 번들이 아니거나(개발 실행), 앱 번역 위치이거나, 부모 폴더나 번들에 쓸 수 없다(옛 번들을 지울 수 없다). 경로는 화면에만 보인다.
    case notReplaceable(path: String)

    static func check(bundle: URL, fileManager: FileManager = .default) -> InstallLocation {
        let path = bundle.standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard bundle.pathExtension == "app", fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
              !path.contains("/AppTranslocation/")
        else { return .notReplaceable(path: path) }
        let parent = bundle.standardizedFileURL.deletingLastPathComponent().path
        guard fileManager.isWritableFile(atPath: parent), fileManager.isWritableFile(atPath: path) else {
            return .notReplaceable(path: path)
        }
        return .replaceable
    }
}

/// 도우미 하나가 할 일. 모든 경로는 절대 경로다.
struct HelperPlan: Equatable, Sendable {
    /// 지금 앱의 PID(끝나기를 기다린다).
    var processID: Int32
    /// 설치된 번들(그대로 이 경로에 새 번들이 들어간다).
    var target: URL
    /// 확인을 마친 새 번들(임시 폴더 안).
    var newBundle: URL
    /// 옛 번들을 잠시 옮겨 둘 곳(`target` 옆의 숨은 이름).
    var backup: URL
    /// 업데이트 임시 폴더(끝나면 지운다).
    var workFolder: URL

    static func make(target: URL, newBundle: URL, workFolder: URL, processID: Int32, currentBuild: String) -> HelperPlan {
        let backup = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).old-\(currentBuild)")
        return HelperPlan(processID: processID, target: target, newBundle: newBundle, backup: backup, workFolder: workFolder)
    }
}

/// 도우미가 부르는 도구 경로. 시험은 가짜 스크립트 경로를 넣는다(진짜 앱을 열지 않게).
struct HelperTools: Equatable, Sendable {
    var open: String
    var codesign: String
    var xattr: String

    static let system = HelperTools(open: "/usr/bin/open", codesign: "/usr/bin/codesign", xattr: "/usr/bin/xattr")
}

enum HelperScript {
    /// 한 값을 POSIX 셸의 작은따옴표 글자로 만든다. 작은따옴표는 `'\''`로 끊어 넣는다(그 밖의 글자는 셸이 해석하지 않는다).
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 앱이 끝나기를 최대 이 초만큼 기다린다.
    static let waitSeconds = 20

    /// 고정 본문. 변수는 `render`가 맨 위에 따옴표 친 값으로 넣는다. 명령의 오류 출력은 버린다(경로가 로그에 남지 않게).
    static let body = #"""
    log() { printf '%s hejo-update: %s\n' "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1"; }

    finish() {
      /bin/rm -rf "$WORK_DIR" 2>/dev/null
      log "끝: $1"
      exit "$2"
    }

    restore() {
      log "되돌리기: $1"
      if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then /bin/rm -rf "$TARGET" 2>/dev/null; fi
      if /bin/mv "$BACKUP" "$TARGET" 2>/dev/null; then
        "$OPEN_TOOL" "$TARGET" >/dev/null 2>&1 || log "이전 앱을 다시 열지 못했다"
        finish "이전 버전으로 되돌렸다" 1
      fi
      finish "이전 앱을 되돌리지 못했다(숨은 백업이 남아 있다)" 2
    }

    log "시작"
    waited=0
    while /bin/kill -0 "$APP_PID" 2>/dev/null; do
      if [ "$waited" -ge "$WAIT_SECONDS" ]; then finish "앱이 끝나지 않아 그만뒀다" 1; fi
      /bin/sleep 1
      waited=$((waited + 1))
    done

    if [ ! -d "$NEW_APP" ]; then
      "$OPEN_TOOL" "$TARGET" >/dev/null 2>&1 || log "이전 앱을 다시 열지 못했다"
      finish "새 번들이 없다" 1
    fi
    if [ -e "$BACKUP" ] || [ -L "$BACKUP" ]; then /bin/rm -rf "$BACKUP" 2>/dev/null; fi
    if [ -e "$BACKUP" ] || [ -L "$BACKUP" ]; then
      "$OPEN_TOOL" "$TARGET" >/dev/null 2>&1 || log "이전 앱을 다시 열지 못했다"
      finish "지난 백업을 지우지 못했다" 1
    fi
    if ! /bin/mv "$TARGET" "$BACKUP" 2>/dev/null; then
      "$OPEN_TOOL" "$TARGET" >/dev/null 2>&1 || log "이전 앱을 다시 열지 못했다"
      finish "기존 앱을 옮기지 못했다" 1
    fi
    /bin/mv "$NEW_APP" "$TARGET" 2>/dev/null || restore "새 번들을 옮기지 못했다"
    "$XATTR_TOOL" -dr com.apple.quarantine "$TARGET" >/dev/null 2>&1 || true
    "$CODESIGN_TOOL" --verify --deep --strict "$TARGET" >/dev/null 2>&1 || restore "새 앱 서명 확인 실패"
    "$OPEN_TOOL" "$TARGET" >/dev/null 2>&1 || restore "새 앱을 열지 못했다"
    /bin/rm -rf "$BACKUP" 2>/dev/null
    finish "업데이트했다" 0
    """#

    static func render(_ plan: HelperPlan, tools: HelperTools = .system) -> String {
        let assignments: [(String, String)] = [
            ("APP_PID", String(plan.processID)),
            ("WAIT_SECONDS", String(waitSeconds)),
            ("TARGET", shellQuote(plan.target.path)),
            ("NEW_APP", shellQuote(plan.newBundle.path)),
            ("BACKUP", shellQuote(plan.backup.path)),
            ("WORK_DIR", shellQuote(plan.workFolder.path)),
            ("OPEN_TOOL", shellQuote(tools.open)),
            ("CODESIGN_TOOL", shellQuote(tools.codesign)),
            ("XATTR_TOOL", shellQuote(tools.xattr)),
        ]
        let header = [
            "#!/bin/sh",
            "# HEJO 업데이트 도우미. 앱이 업데이트마다 만들어 한 번 실행한다.",
            "# 앱이 끝나기를 기다린 뒤 설치된 번들을 새 번들로 바꾸고, 옮긴 뒤 어느 단계든 실패하면 이전 앱을 되돌려 다시 연다.",
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
        ] + assignments.map { "\($0.0)=\($0.1)" }
        return header.joined(separator: "\n") + "\n\n" + body + "\n"
    }
}

/// 도우미를 이 앱과 떨어진 프로세스로 띄운다.
protocol HelperLaunching: Sendable {
    func launch(script: URL, log: URL) throws
}

struct HelperLaunchError: Error, Equatable {
    let code: Int32
}

/// `/bin/sh <스크립트>`를 새 세션(따라서 새 프로세스 그룹)으로 띄운다. 표준 입력은 `/dev/null`, 출력·오류는 로그 파일에 덧붙이고,
/// 앱의 다른 파일 서술자는 물려주지 않으며(`POSIX_SPAWN_CLOEXEC_DEFAULT`), 환경 변수는 `PATH` 하나만 넘긴다.
struct DetachedShellLauncher: HelperLaunching {
    func launch(script: URL, log: URL) throws {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        let arguments = ["/bin/sh", script.path]
        let environment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin"]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/bin/sh", &actions, &attributes, &argv, &envp)
        guard status == 0 else { throw HelperLaunchError(code: status) }
    }
}

/// 설치 단계를 묶는다: 위치 확인, 스크립트 쓰기, 도우미 띄우기. 시험은 가짜를 넣는다.
protocol UpdateInstalling: Sendable {
    func location(of bundle: URL) -> InstallLocation
    /// 도우미 스크립트를 `script`에 쓰고 띄운다. 성공하면 호출자는 곧바로 앱을 끝낸다.
    func start(_ plan: HelperPlan, script: URL) throws
}

struct HelperInstaller: UpdateInstalling {
    var launcher: any HelperLaunching
    var tools: HelperTools = .system
    /// 도우미 로그(`~/Library/Logs/HEJO/update-helper.log`). 단계와 결과만 적고 경로는 적지 않는다.
    var log: URL

    func location(of bundle: URL) -> InstallLocation { InstallLocation.check(bundle: bundle) }

    func start(_ plan: HelperPlan, script: URL) throws {
        let text = HelperScript.render(plan, tools: tools)
        try Data(text.utf8).write(to: script, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try launcher.launch(script: script, log: log)
    }
}
