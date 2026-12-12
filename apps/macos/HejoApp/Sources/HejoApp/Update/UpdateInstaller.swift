// 설치: 확인한 새 번들을 지금 앱 자리에 바꿔 끼우는 도우미 셸 스크립트를 만들어 따로 실행한다(앱은 그 뒤 스스로 끝난다).
// 스크립트 글은 고정 틀이고, 바뀌는 것은 셸 따옴표로 감싼 경로와 PID뿐이다. 인증 정보는 스크립트·로그·환경 변수에 넣지 않는다.
// 지금 앱이 고정 인증서로 서명되어 있으면 그 지정 요구 사항 글은 명령줄이 아니라 작업 폴더의 파일에 적고, 도우미는 그 파일 경로로
// 옮겨 둔 사본을 `codesign --verify --deep --strict -R <파일>`로 다시 확인한다(설치할 바로 그 바이트를 확인한다).
//
// 순서: 새 번들을 먼저 지금 번들 옆의 숨은 이름(`.HEJO.app.new-<새 빌드>`)으로 복사해 그 자리에서 서명을 확인하고, 그 뒤에야
// 같은 폴더 안 이름 바꾸기 두 번(`HEJO.app → .HEJO.app.old-<지금 빌드>`, `.new- → HEJO.app`)으로 바꿔 낀다. 앱이 없는 순간은
// 이름 바꾸기 두 번뿐이다. 숨은 백업(`.old-`)은 도우미가 지우지 않는다: 새 앱이 서버에 처음 연결된 뒤 스스로 지운다(`AppUpdater`).
// 도우미는 새 앱을 연 뒤 잠시 지켜보고, 새 앱 프로세스가 살아 있지 않으면 백업을 되돌려 이전 앱을 다시 연다.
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

/// 지금 번들 옆의 숨은 이름들. 백업은 `.<번들 이름>.old-<빌드>`, 옮겨 두는 새 번들은 `.<번들 이름>.new-<빌드>`.
enum BundleSiblingNames {
    static func oldPrefix(for bundle: URL) -> String { ".\(bundle.lastPathComponent).old-" }
    static func newPrefix(for bundle: URL) -> String { ".\(bundle.lastPathComponent).new-" }
    static func backup(for bundle: URL, build: String) -> URL {
        bundle.deletingLastPathComponent().appendingPathComponent(oldPrefix(for: bundle) + build)
    }
    static func staged(for bundle: URL, build: String) -> URL {
        bundle.deletingLastPathComponent().appendingPathComponent(newPrefix(for: bundle) + build)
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
    /// 새 번들을 바꿔 끼우기 전에 복사해 두고 확인하는 곳(`target` 옆의 숨은 이름, 같은 폴더).
    var staged: URL
    /// 옛 번들을 옮겨 둘 곳(`target` 옆의 숨은 이름). 새 앱이 확인을 마칠 때까지 남는다.
    var backup: URL
    /// 업데이트 임시 폴더(끝나면 지운다).
    var workFolder: URL
    /// 지금 앱의 지정 요구 사항(고정 인증서로 서명된 앱일 때만). 있으면 도우미가 옮겨 둔 사본이 이것을 만족하는지 다시 본다.
    var requirement: String? = nil

    /// 요구 사항을 적는 파일(작업 폴더 안). 요구 사항이 없으면 `nil`.
    var requirementFile: URL? {
        requirement == nil ? nil : workFolder.appendingPathComponent(UpdateFolder.requirementFileName)
    }

    static func make(
        target: URL, newBundle: URL, workFolder: URL, processID: Int32, currentBuild: String, newBuild: String,
        requirement: String? = nil
    ) -> HelperPlan {
        HelperPlan(
            processID: processID, target: target, newBundle: newBundle,
            staged: BundleSiblingNames.staged(for: target, build: newBuild),
            backup: BundleSiblingNames.backup(for: target, build: currentBuild), workFolder: workFolder,
            requirement: requirement)
    }

    /// 요구 사항이 있으면 그 파일(600)에 적는다. 도우미를 띄우기 전에 부른다.
    func writeRequirementFile() throws {
        guard let requirement, let file = requirementFile else { return }
        try Data((requirement + "\n").utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

/// 도우미가 부르는 도구 경로. 시험은 가짜 스크립트 경로를 넣는다(진짜 앱을 열지 않게).
struct HelperTools: Equatable, Sendable {
    var open: String
    var codesign: String
    var xattr: String
    var ditto: String = "/usr/bin/ditto"

    static let system = HelperTools(open: "/usr/bin/open", codesign: "/usr/bin/codesign", xattr: "/usr/bin/xattr")
}

/// 도우미의 기다림 시간(초).
struct HelperTimings: Equatable, Sendable {
    /// 앱이 끝나기를 기다리는 최대 시간.
    var appExit = 20
    /// 새 앱을 연 뒤 살아 있는지 지켜보는 시간(1초마다 본다).
    var liveness = 15

    static let standard = HelperTimings()
}

enum HelperScript {
    /// 한 값을 POSIX 셸의 작은따옴표 글자로 만든다. 작은따옴표는 `'\''`로 끊어 넣는다(그 밖의 글자는 셸이 해석하지 않는다).
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 앱이 끝나기를 최대 이 초만큼 기다린다.
    static let waitSeconds = HelperTimings.standard.appExit

    /// 고정 본문. 변수는 `render`가 맨 위에 따옴표 친 값으로 넣는다. 명령의 오류 출력은 버린다(경로가 로그에 남지 않게).
    /// `running_from`은 실행 파일 경로가 그 번들의 `Contents/MacOS/` 안인 프로세스가 있는지 본다. 인자는 보지 않는다
    /// (`ps -o comm=`: 프로세스마다 인자 없이 실행 경로 한 줄. macOS가 앱을 띄우면 실행 파일의 전체 경로다).
    /// 어느 줄이 그 글자로 시작하는지를 글자 그대로 비교한다
    /// (경로의 공백·따옴표·`$`·`(`·`[`·`*`를 패턴으로 해석하지 않는다).
    /// `finish`는 실패로 끝날 때 설치된 앱 자리에 번들이 있는데 거기서 도는 프로세스가 없으면 그 앱을 다시 연다
    /// (도우미가 그만둬서 앱이 하나도 떠 있지 않게 되는 일이 없게).
    static let body = #"""
    log() { printf '%s hejo-update: %s\n' "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1"; }

    exists() { [ -e "$1" ] || [ -L "$1" ]; }

    NL='
    '

    running_from() {
      list=$(/bin/ps -axww -o comm= 2>/dev/null)
      case "$NL$list" in
        *"$NL$1/Contents/MacOS/"*) return 0 ;;
      esac
      return 1
    }

    reopen_old() {
      "$OPEN_TOOL" "$TARGET" >/dev/null 2>&1 || log "이전 앱을 다시 열지 못했다"
    }

    finish() {
      if exists "$STAGED"; then /bin/rm -rf "$STAGED" 2>/dev/null; fi
      /bin/rm -rf "$WORK_DIR" 2>/dev/null
      if [ "$2" -ne 0 ] && [ -d "$TARGET" ] && ! running_from "$TARGET"; then
        log "설치된 앱 다시 열기"
        reopen_old
      fi
      log "끝: $1"
      exit "$2"
    }

    restore() {
      log "되돌리기: $1"
      if [ ! -d "$BACKUP" ] || [ -L "$BACKUP" ]; then finish "되돌릴 백업이 없어 그대로 두었다" 2; fi
      if running_from "$TARGET"; then finish "설치된 앱이 실행 중이라 그대로 두었다(숨은 백업이 남아 있다)" 2; fi
      if exists "$TARGET"; then
        if exists "$STAGED"; then /bin/rm -rf "$STAGED" 2>/dev/null; fi
        if exists "$STAGED"; then finish "새 앱을 치우지 못했다(숨은 백업이 남아 있다)" 2; fi
        if ! /bin/mv "$TARGET" "$STAGED" 2>/dev/null; then finish "새 앱을 치우지 못했다(숨은 백업이 남아 있다)" 2; fi
      fi
      if /bin/mv "$BACKUP" "$TARGET" 2>/dev/null; then finish "이전 버전으로 되돌렸다" 1; fi
      finish "이전 앱을 되돌리지 못했다(숨은 백업이 남아 있다)" 2
    }

    log "시작"
    waited=0
    while /bin/kill -0 "$APP_PID" 2>/dev/null; do
      if [ "$waited" -ge "$WAIT_SECONDS" ]; then finish "앱이 끝나지 않아 그만뒀다" 1; fi
      /bin/sleep 1
      waited=$((waited + 1))
    done
    if running_from "$TARGET"; then finish "다른 HEJO가 실행 중이라 그만뒀다" 1; fi

    if [ ! -d "$NEW_APP" ]; then finish "새 번들이 없다" 1; fi

    log "새 번들 옮겨 두기"
    if exists "$STAGED"; then /bin/rm -rf "$STAGED" 2>/dev/null; fi
    if exists "$STAGED"; then finish "지난 새 번들 사본을 지우지 못했다" 1; fi
    if ! "$DITTO_TOOL" "$NEW_APP" "$STAGED" >/dev/null 2>&1; then finish "새 번들을 옮겨 두지 못했다" 1; fi
    "$XATTR_TOOL" -dr com.apple.quarantine "$STAGED" >/dev/null 2>&1 || true
    if ! "$CODESIGN_TOOL" --verify --deep --strict "$STAGED" >/dev/null 2>&1; then finish "새 앱 서명 확인 실패" 1; fi
    if [ -n "$REQUIREMENT_FILE" ]; then
      if [ ! -f "$REQUIREMENT_FILE" ] || [ -L "$REQUIREMENT_FILE" ]; then finish "서명 요구 사항 파일이 없다" 1; fi
      if ! "$CODESIGN_TOOL" --verify --deep --strict -R "$REQUIREMENT_FILE" "$STAGED" >/dev/null 2>&1; then
        finish "새 앱의 서명한 곳이 지금 앱과 다르다" 1
      fi
    fi
    if exists "$BACKUP"; then /bin/rm -rf "$BACKUP" 2>/dev/null; fi
    if exists "$BACKUP"; then finish "지난 백업을 지우지 못했다" 1; fi

    if running_from "$TARGET"; then finish "다른 HEJO가 실행 중이라 그만뒀다" 1; fi
    log "바꿔 끼우기"
    if ! /bin/mv "$TARGET" "$BACKUP" 2>/dev/null; then finish "기존 앱을 옮기지 못했다" 1; fi
    if exists "$TARGET"; then restore "기존 앱 자리가 비지 않았다"; fi
    /bin/mv "$STAGED" "$TARGET" 2>/dev/null || restore "새 번들을 넣지 못했다"
    if running_from "$BACKUP"; then restore "이전 앱이 실행 중이다"; fi
    "$OPEN_TOOL" "$TARGET" >/dev/null 2>&1 || restore "새 앱을 열지 못했다"

    log "새 앱 지켜보기"
    seen=0
    waited=0
    while [ "$waited" -lt "$LIVENESS_SECONDS" ]; do
      /bin/sleep 1
      waited=$((waited + 1))
      if running_from "$TARGET"; then
        seen=1
      elif [ "$seen" -eq 1 ]; then
        restore "새 앱이 곧 끝났다"
      fi
    done
    running_from "$TARGET" || restore "새 앱이 실행되지 않았다"
    finish "업데이트했다(백업은 새 앱이 연결을 확인한 뒤 지운다)" 0
    """#

    static func render(_ plan: HelperPlan, tools: HelperTools = .system, timings: HelperTimings = .standard) -> String {
        let assignments: [(String, String)] = [
            ("APP_PID", String(plan.processID)),
            ("WAIT_SECONDS", String(timings.appExit)),
            ("LIVENESS_SECONDS", String(timings.liveness)),
            ("TARGET", shellQuote(plan.target.path)),
            ("NEW_APP", shellQuote(plan.newBundle.path)),
            ("STAGED", shellQuote(plan.staged.path)),
            ("BACKUP", shellQuote(plan.backup.path)),
            ("WORK_DIR", shellQuote(plan.workFolder.path)),
            ("REQUIREMENT_FILE", shellQuote(plan.requirementFile?.path ?? "")),
            ("OPEN_TOOL", shellQuote(tools.open)),
            ("CODESIGN_TOOL", shellQuote(tools.codesign)),
            ("XATTR_TOOL", shellQuote(tools.xattr)),
            ("DITTO_TOOL", shellQuote(tools.ditto)),
        ]
        let header = [
            "#!/bin/sh",
            "# HEJO 업데이트 도우미. 앱이 업데이트마다 만들어 한 번 실행한다.",
            "# 앱이 끝나기를 기다린 뒤 새 번들을 옆에 복사해 확인하고, 이름 바꾸기 두 번으로 바꿔 낀 뒤 새 앱을 열어 지켜본다.",
            "# 바꿔 낀 뒤 어느 단계든 실패하거나 새 앱이 살아 있지 않으면 이전 앱을 되돌려 다시 연다. 숨은 백업은 지우지 않는다.",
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
        try plan.writeRequirementFile()
        let text = HelperScript.render(plan, tools: tools)
        try Data(text.utf8).write(to: script, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try launcher.launch(script: script, log: log)
    }
}
