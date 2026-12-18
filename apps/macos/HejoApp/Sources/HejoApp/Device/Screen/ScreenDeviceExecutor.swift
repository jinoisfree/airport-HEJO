import AppKit
import ApplicationServices
import HejoCore

enum ScreenFailure: Error { case denied, unavailable, timeout, failed }

struct ScreenControl {
    let id: String
    let role: String
    let subrole: String
    let perform: (_ text: String?, _ validate: () throws -> Void) throws -> Void

    var operation: String? {
        guard id.range(of: #"^[A-Za-z][A-Za-z0-9_.-]{0,63}\z"#, options: .regularExpression) != nil,
              !["password", "passcode", "secret", "token", "secure", "otp", "creditcard"]
                .contains(where: id.lowercased().contains),
              ["", "AXUnknown", "AXSearchField"].contains(subrole) else { return nil }
        switch role {
        case "AXButton": return "click"
        case "AXTextField", "AXTextArea": return "type"
        default: return nil
        }
    }
}

struct ScreenWindow {
    let focused: () -> Bool
    let controls: (_ validate: () throws -> Void) throws -> [ScreenControl]
}

protocol ScreenAccess: Sendable {
    var trusted: Bool { get }
    var inHejo: Bool { get }
    var idleSeconds: Double { get }
    func frontPID(_ app: String) -> pid_t?
    func focusedWindow(_ pid: pid_t) throws -> ScreenWindow
}

struct ScreenDeviceExecutor: DeviceExecutor {
    private let screen: any ScreenAccess

    init(screen: any ScreenAccess = MacScreenAccess()) { self.screen = screen }

    func execute(_ request: DeviceRequest) async throws -> String {
        let fields: [String: Set<String>] = [
            "observe": ["app"], "click": ["app", "element"], "type": ["app", "element", "text"]
        ]
        guard request.location == "desktop", fields[request.op] == Set(request.payload.keys),
              let app = request.payload["app"],
              request.payload.values.allSatisfy({ !$0.isEmpty && !$0.contains("\0") && $0.unicodeScalars.count <= 4096 })
        else { throw ScreenFailure.denied }

        func check() throws {
            try Task.checkCancellation()
            guard Date().timeIntervalSince1970 < request.expiresAt else { throw ScreenFailure.timeout }
            guard screen.trusted else { throw ScreenFailure.denied }
        }
        try check()
        let deadline = ContinuousClock.now + .seconds(10)
        while screen.inHejo {
            guard ContinuousClock.now < deadline else { throw ScreenFailure.timeout }
            try await Task.sleep(for: .milliseconds(100))
            try check()
        }
        guard let pid = screen.frontPID(app) else { throw ScreenFailure.denied }
        // Allow the activation click to settle. Never wait out further user input.
        let start = ProcessInfo.processInfo.systemUptime
        let window = try screen.focusedWindow(pid)
        if screen.idleSeconds < 1 { try await Task.sleep(for: .seconds(1)) }
        func validate() throws {
            try check()
            guard window.focused(), screen.frontPID(app) == pid,
                  screen.idleSeconds >= max(1, ProcessInfo.processInfo.systemUptime - start)
            else { throw ScreenFailure.denied }
            try check()
        }
        try validate()
        let controls = try window.controls(validate)
        try validate()
        let groups = Dictionary(grouping: controls, by: \.id)
        if request.op == "observe" {
            let rows = controls.compactMap { control -> String? in
                guard groups[control.id]?.count == 1, control.operation != nil else { return nil }
                return "\(control.role) \(control.id)"
            }
            guard !rows.isEmpty else { throw ScreenFailure.unavailable }
            return rows.prefix(48).joined(separator: "\n")
        }
        guard let id = request.payload["element"], let matches = groups[id],
              matches.count == 1, matches[0].operation == request.op else { throw ScreenFailure.denied }
        try matches[0].perform(request.payload["text"], validate)
        return "ok"
    }
}

struct MacScreenAccess: ScreenAccess {
    var trusted: Bool { AXIsProcessTrusted() }
    private var front: NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    var inHejo: Bool { front?.processIdentifier == getpid() }
    func frontPID(_ app: String) -> pid_t? {
        guard let front, front.processIdentifier != getpid(), front.bundleIdentifier == app else { return nil }
        return front.processIdentifier
    }
    var idleSeconds: Double {
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        guard CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty,
              ![CGMouseButton.left, .right, .center].contains(where: {
                  CGEventSource.buttonState(.hidSystemState, button: $0)
              }) else { return 0 }
        let events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved, .scrollWheel,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
            .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        return events.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }

    private func value(_ node: AXUIElement, _ key: String) throws -> CFTypeRef? {
        var result: CFTypeRef?
        switch AXUIElementCopyAttributeValue(node, key as CFString, &result) {
        case .success: return result
        case .attributeUnsupported, .noValue: return nil
        default: throw ScreenFailure.unavailable
        }
    }

    private func window(_ pid: pid_t) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        guard let raw = try value(app, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { throw ScreenFailure.unavailable }
        return raw as! AXUIElement
    }

    func focusedWindow(_ pid: pid_t) throws -> ScreenWindow {
        let original = try window(pid)
        return ScreenWindow(focused: { (try? window(pid)) == original },
                            controls: { try controls(original, pid: pid, validate: $0) })
    }

    private func controls(_ root: AXUIElement, pid: pid_t, validate: () throws -> Void) throws -> [ScreenControl] {
        let nodeLimit = 256
        var pending = [root]
        var results = [ScreenControl]()
        var visited = 0
        while let node = pending.popLast() {
            try validate()
            visited += 1
            var owner: pid_t = 0
            guard AXUIElementGetPid(node, &owner) == .success, owner == pid else { throw ScreenFailure.denied }
            let role = try value(node, kAXRoleAttribute) as? String ?? ""
            let subrole = try value(node, kAXSubroleAttribute) as? String ?? ""
            if let id = try value(node, kAXIdentifierAttribute) as? String {
                results.append(ScreenControl(id: id, role: role, subrole: subrole) { text, check in
                    guard try value(node, kAXIdentifierAttribute) as? String == id,
                          try value(node, kAXRoleAttribute) as? String == role,
                          (try value(node, kAXSubroleAttribute) as? String ?? "") == subrole,
                          try value(node, kAXEnabledAttribute) as? Bool == true,
                          let containing = try value(node, kAXWindowAttribute), CFEqual(containing, root)
                    else { throw ScreenFailure.denied }
                    try check()
                    let status = if let text {
                        AXUIElementSetAttributeValue(node, kAXValueAttribute as CFString, text as CFString)
                    } else {
                        AXUIElementPerformAction(node, kAXPressAction as CFString)
                    }
                    guard status == .success else { throw ScreenFailure.failed }
                })
            }
            if subrole == kAXSecureTextFieldSubrole { continue }
            if let children = try value(node, kAXChildrenAttribute) {
                guard let nodes = children as? [AXUIElement],
                      visited + pending.count + nodes.count <= nodeLimit else { throw ScreenFailure.unavailable }
                pending.append(contentsOf: nodes)
            }
        }
        return results
    }
}
