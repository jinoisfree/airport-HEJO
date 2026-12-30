import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Security

/// 손쉬운 사용의 답. 속성이 없다는 정상 응답과 조회 실패를 구별한다.
enum Reading<Value> {
    case value(Value), absent, failed
}

struct Details<Element> {
    let role, subrole: Reading<String>
    var children = Reading<[Element]>.absent
}

/// 앱·창·요소 하나. 종류와 구조만 읽고 입력값·제목·주소는 읽지 않는다. 시험은 합성 구조를 넣는다.
protocol Node {
    var windows: Reading<[Self]> { get }
    var focusedWindow: Reading<Self> { get }
    var focusedElement: Reading<Self> { get }
    func details(children: Bool) -> Details<Self>?
}

/// 판정에 쓰는 화면 상태 한 벌.
struct Desktop<Element: Node> {
    var permitted = true, awake = true
    let display: CGDirectDisplayID
    let frame: CGRect
    let session: [String: Any]?
    let uid: uid_t
    let secureInput: () -> Bool
    let focused: () -> Reading<(pid: pid_t, app: Element)>
    let rows: () -> [[String: Any]]?
    let owner: (pid_t) -> String?
    let app: (pid_t) -> Element
    /// 부른 때부터 재기 시작해, 브라우저 검사에 쓸 시간이 지났는지 답한다.
    let startTimer: () -> () -> Bool
}

enum Protection {
    // 서명 식별자를 확인한 일반 앱은 허용한다. 인증·로그인·암호 관리 앱과 그 보조 창을 보호한다.
    private static let protectedOwners = [
        "com.apple.loginwindow", "com.apple.securityagent", "com.apple.security.agent",
        "com.apple.localauthentication.uiagent", "com.apple.coreauthui",
        "com.apple.passwords", "com.apple.keychainaccess", "com.1password.1password",
        "com.agilebits.onepassword7", "com.agilebits.onepassword7-osx",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc",
    ]
    private static let browsers: Set<String> = [
        "com.apple.safari", "com.google.chrome", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.browser", "org.chromium.chromium",
    ]

    static func signedIdentifier(_ pid: pid_t) -> String? {
        var code: SecCode?
        var executable: SecStaticCode?
        var info: CFDictionary?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &executable) == errSecSuccess, let executable,
              SecCodeCopySigningInformation(executable, [], &info) == errSecSuccess,
              let values = info as? [String: Any] else { return nil }
        return values[kSecCodeInfoIdentifier as String] as? String
    }

    static func windows(_ rows: [[String: Any]], owner: (pid_t) -> String?,
                        checkedWebPage: (pid_t) -> Exposure) -> (windows: [Window], exposure: Exposure)? {
        var checked = Set<pid_t>()
        var result: [Window] = []
        var exposure = Exposure.clear
        for row in rows {
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid > 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID, id > 0,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: raw), !rect.isInfinite,
                  let alpha = row[kCGWindowAlpha as String] as? Double, (0...1).contains(alpha),
                  let layer = row[kCGWindowLayer as String] as? Int else { return nil }
            if rect.isEmpty || alpha == 0 { continue }
            if exposure < .sensitive, checked.insert(pid).inserted {
                let name = owner(pid)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                if name.isEmpty {
                    exposure = max(exposure, .unknown)
                } else if protectedOwners.contains(where: { name == $0 || name.hasPrefix($0 + ".") }) {
                    exposure = .sensitive
                } else if browsers.contains(name) {
                    exposure = max(exposure, checkedWebPage(pid))
                }
            }
            result.append(Window(pid: pid, id: id, frame: rect, layer: layer))
        }
        return (result, exposure)
    }

    static func activeSession(_ session: [String: Any], uid: uid_t) -> Bool {
        // CGSession.h의 세션 사용자, 현재 콘솔, 로그인 완료 키를 모두 요구한다.
        session["kCGSSessionUserIDKey"] as? uid_t == uid
            && session["kCGSSessionOnConsoleKey"] as? Bool == true
            && session["kCGSessionLoginDoneKey"] as? Bool == true
    }

    static func locked(_ session: [String: Any]) -> Bool {
        // 잠금 표시는 잠겼을 때만 존재할 수 있다. 포커스와 화면의 창도 별도로 확인한다.
        if let locked = session["CGSSessionScreenIsLocked"] { return locked as? Bool != false }
        return false
    }

    static func classify(role: String, subrole: String?) -> Exposure {
        let protected = [kAXSecureTextFieldSubrole, kAXSystemDialogSubrole]
        if protected.contains(role) || protected.contains(subrole ?? "") { return .sensitive }
        return role.isEmpty || role == kAXUnknownRole ? .unknown : .clear
    }

    private static func classify<Element>(_ details: Details<Element>?) -> Exposure {
        guard let details, case .value(let role) = details.role else { return .unknown }
        switch details.subrole {
        case .value(let subrole): return classify(role: role, subrole: subrole)
        case .absent: return classify(role: role, subrole: nil)
        case .failed: return max(classify(role: role, subrole: nil), .unknown)
        }
    }

    /// 한 번의 AX 왕복에 종류와 자식만 요청한다. 확인하지 못한 곳이 있어도 나머지에서 암호 칸을 찾는다.
    static func checkedWebPage(_ app: some Node, expired: () -> Bool) -> Exposure {
        guard !expired(), case .value(let windows) = app.windows, !windows.isEmpty else { return .unknown }
        var result = windows.count > 16 ? Exposure.unknown : .clear
        var remaining = 1024
        for window in windows.prefix(16) {
            var web = false
            var stack = [(window, false)]
            while let (element, inside) = stack.popLast() {
                remaining -= 1
                guard remaining >= 0, !expired() else { return .unknown }
                guard let details = element.details(children: true), case .value(let role) = details.role else {
                    result = .unknown
                    continue
                }
                let area = role == "AXWebArea", page = inside || area
                web = web || page
                if page {
                    result = max(result, classify(details))
                    if result == .sensitive { return .sensitive }
                }
                switch details.children {
                case .value(let children):
                    if area && children.isEmpty { result = .unknown }
                    let room = max(0, remaining - stack.count)
                    if children.count > room { result = .unknown }
                    stack += children.prefix(room).map { ($0, page) }
                case .absent: if area { result = .unknown }
                case .failed: result = .unknown
                }
            }
            if !web { result = .unknown }
        }
        return expired() ? .unknown : result
    }

    /// 포커스된 창이나 요소가 없다는 것만으로는 민감하지 않다. 읽지 못한 것은 확인하지 못한 것이다.
    static func focus(_ app: some Node) -> Exposure {
        func check<Element: Node>(_ reading: Reading<Element>) -> Exposure {
            switch reading {
            case .value(let element): classify(element.details(children: false))
            case .absent: .clear
            case .failed: .unknown
            }
        }
        return max(check(app.focusedWindow), check(app.focusedElement))
    }

    static func inspect<Element>(_ desktop: Desktop<Element>) -> Screen? {
        guard desktop.permitted, desktop.awake, desktop.display != 0,
              !desktop.frame.isInfinite, !desktop.frame.isEmpty,
              let session = desktop.session, activeSession(session, uid: desktop.uid) else { return nil }
        var exposure = locked(session) || desktop.secureInput() ? Exposure.sensitive : .clear
        var pid: pid_t = 0
        if exposure < .sensitive {
            switch desktop.focused() {
            case .value(let front):
                pid = front.pid
                exposure = focus(front.app)
            case .absent: break
            case .failed: exposure = .unknown
            }
        }
        let expired = desktop.startTimer()
        let known = exposure
        let visible = desktop.rows().flatMap { rows in
            windows(rows, owner: desktop.owner) {
                known == .sensitive ? .clear : checkedWebPage(desktop.app($0), expired: expired)
            }
        }
        exposure = max(exposure, visible?.exposure ?? .unknown)
        if desktop.secureInput() { exposure = .sensitive }
        return Screen(display: desktop.display, frame: desktop.frame, focus: pid,
                      windows: visible?.windows ?? [], exposure: exposure)
    }

    @MainActor
    static func inspect() -> Screen? { inspect(liveDesktop()) }
}

/// 실제 화면을 읽는 자리. 판정은 하지 않는다.
struct AXNode: Node {
    let element: AXUIElement

    private static func reading<Value>(_ status: AXError, _ value: CFTypeRef?) -> Reading<Value> {
        switch status {
        case .success: (value as? Value).map { Reading.value($0) } ?? .failed
        case .noValue, .attributeUnsupported: .absent
        default: .failed
        }
    }

    func child(_ key: String) -> Reading<AXNode> {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        guard status == .success else { return Self.reading(status, nil) }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .failed }
        return .value(AXNode(element: value as! AXUIElement))
    }

    var focusedWindow: Reading<AXNode> { child(kAXFocusedWindowAttribute) }
    var focusedElement: Reading<AXNode> { child(kAXFocusedUIElementAttribute) }
    var windows: Reading<[AXNode]> {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
        return Self.nodes(Self.reading(status, value))
    }

    static func nodes(_ reading: Reading<[AXUIElement]>) -> Reading<[AXNode]> {
        switch reading {
        case .value(let elements): .value(elements.map(AXNode.init))
        case .absent: .absent
        case .failed: .failed
        }
    }

    /// 여러 속성을 함께 물으면 없는 속성은 오류를 담은 AXValue로 온다.
    static func item<Value>(_ value: AnyObject) -> Reading<Value> {
        if value is NSNull { return .absent }
        if CFGetTypeID(value) == AXValueGetTypeID() {
            var error = AXError.failure
            let status = value as! AXValue
            guard AXValueGetType(status) == .axError, AXValueGetValue(status, .axError, &error) else { return .failed }
            return reading(error, nil)
        }
        return reading(.success, value)
    }

    func details(children: Bool) -> Details<AXNode>? {
        let names = [kAXRoleAttribute, kAXSubroleAttribute] + (children ? [kAXChildrenAttribute] : [])
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == names.count else { return nil }
        return Details(role: Self.item(values[0]), subrole: Self.item(values[1]),
                       children: children ? Self.nodes(Self.item(values[2])) : .absent)
    }
}

@MainActor
private func liveDesktop() -> Desktop<AXNode> {
    let display = CGMainDisplayID()
    let system = AXNode(element: AXUIElementCreateSystemWide())
    // 한 번의 AX 응답과 전체 브라우저 검사를 모두 제한한다. 이 도우미 프로세스에만 적용된다.
    let bounded = AXUIElementSetMessagingTimeout(system.element, 0.04) == .success
    return Desktop(
        permitted: CGPreflightScreenCaptureAccess() && AXIsProcessTrusted(),
        awake: CGDisplayIsActive(display) != 0 && CGDisplayIsAsleep(display) == 0,
        display: display, frame: CGDisplayBounds(display),
        session: CGSessionCopyCurrentDictionary() as? [String: Any], uid: getuid(),
        secureInput: { IsSecureEventInputEnabled() },
        focused: {
            guard bounded else { return .failed }
            switch system.child(kAXFocusedApplicationAttribute) {
            case .value(let app):
                var pid: pid_t = 0
                guard AXUIElementGetPid(app.element, &pid) == .success, pid > 0 else { return .failed }
                return .value((pid, app))
            case .absent: return .absent
            case .failed: return .failed
            }
        },
        rows: {
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        },
        owner: Protection.signedIdentifier,
        app: { AXNode(element: AXUIElementCreateApplication($0)) },
        startTimer: {
            let deadline = ContinuousClock.now + .milliseconds(120)
            return { !bounded || ContinuousClock.now >= deadline }
        })
}
