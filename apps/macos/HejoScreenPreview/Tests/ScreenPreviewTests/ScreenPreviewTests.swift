import ApplicationServices
import Foundation
import Testing
@testable import ScreenPreview

private let window = Window(pid: 1, id: 2, frame: CGRect(x: 40, y: 20, width: 80, height: 40), layer: 0)
private let screen = Screen(display: 3, frame: CGRect(x: 0, y: 0, width: 160, height: 90), focus: 1, windows: [window])
private let drag = Target(pid: 1, window_id: 2, width: 160, height: 80, x: 80, y: 50, from_x: 0, from_y: 0)

@Suite("서버 맥 미니 모니터")
struct ScreenPreviewTests {
    @Test func testWindowRatiosForRetinaDragAndScaledClick() {
        #expect(screen.pointer(for: drag) == ["x": 0.5, "y": 0.5, "from_x": 0.25, "from_y": 20.0 / 90])
        let click = Target(pid: 1, window_id: 2, width: 60, height: 30, x: 15, y: 15, from_x: nil, from_y: nil)
        #expect(screen.pointer(for: click) == ["x": 0.375, "y": 40.0 / 90])
    }

    @Test func testOffScreenOrOccludedWindowHasNoPointer() {
        let cover = Window(pid: 4, id: 5, frame: CGRect(x: 30, y: 20, width: 20, height: 10), layer: 0)
        let secondary = CGRect(x: -160, y: 0, width: 160, height: 90)
        let partial = CGRect(x: 0, y: 0, width: 90, height: 90)
        for frame in [secondary, partial] {
            #expect(Screen(display: 9, frame: frame, focus: 1, windows: [window]).pointer(for: drag) == nil)
        }
        #expect(Screen(display: 3, frame: screen.frame, focus: 1, windows: [cover, window]).pointer(for: drag) == nil)
        #expect(Screen(display: 3, frame: screen.frame, focus: 1, windows: [window, cover]).pointer(for: drag) != nil)
    }

    @Test func testMonitorRetainsPortraitAspectWithinPixelLimit() {
        let vertical = Screen(display: 3, frame: CGRect(x: 0, y: 0, width: 1080, height: 1920), focus: 1, windows: [])
        #expect(vertical.pixels.width == 540)
        #expect(vertical.pixels.height == 960)
    }

    @Test func testInvalidGeometryHasNoPointer() {
        for target in [
            Target(pid: 3, window_id: 2, width: 80, height: 40, x: 1, y: 0, from_x: nil, from_y: nil),
            Target(pid: 1, window_id: 4, width: 80, height: 40, x: 1, y: 0, from_x: nil, from_y: nil),
            Target(pid: 1, window_id: 2, width: 80, height: 45, x: 1, y: 0, from_x: nil, from_y: nil),
            Target(pid: 1, window_id: 2, width: 80, height: 40, x: 80, y: 0, from_x: nil, from_y: nil),
            Target(pid: 1, window_id: 2, width: 80, height: 40, x: 3, y: 0, from_x: -1, from_y: 0),
            Target(pid: 1, window_id: 2, width: 80, height: 40, x: 3, y: 0, from_x: 0, from_y: nil),
        ] { #expect(screen.pointer(for: target) == nil) }
    }

    @Test func testLockAndInactiveConsole() {
        var session: [String: Any] = ["kCGSSessionUserIDKey": uid_t(2),
                                      "kCGSSessionOnConsoleKey": true,
                                      "kCGSessionLoginDoneKey": true]
        #expect(Protection.activeSession(session, uid: 2))
        #expect(!Protection.activeSession(session, uid: 3))
        for key in session.keys {
            var partial = session
            partial[key] = nil
            #expect(!Protection.activeSession(partial, uid: 2))
        }
        session["CGSSessionScreenIsLocked"] = true
        #expect(Protection.activeSession(session, uid: 2))
        #expect(Protection.locked(session))
        session["CGSSessionScreenIsLocked"] = "unknown"
        #expect(Protection.locked(session))
        session["CGSSessionScreenIsLocked"] = false
        #expect(!Protection.locked(session))
        session["kCGSSessionOnConsoleKey"] = false
        #expect(!Protection.activeSession(session, uid: 2))
    }

    @Test func testSensitiveOwnerAndUnknownWebContentEvenBehindOtherWindow() {
        let row: [String: Any] = [kCGWindowOwnerPID as String: pid_t(1), kCGWindowNumber as String: CGWindowID(2),
                                  kCGWindowBounds as String: window.frame.dictionaryRepresentation,
                                  kCGWindowAlpha as String: 1.0, kCGWindowLayer as String: 0]
        var behind = row
        behind[kCGWindowOwnerPID as String] = pid_t(3)
        let normal = Protection.windows([row], owner: { _ in "com.apple.systempreferences" }, checkedWebPage: { _ in .unknown })
        #expect(normal?.windows == [window])
        #expect(normal?.exposure == .clear)
        for (owner, expected) in [("com.apple.SecurityAgent", Exposure.sensitive), ("com.apple.Passwords", .sensitive),
                                  ("com.apple.loginwindow", .sensitive), ("com.1password.1password", .sensitive),
                                  ("com.bitwarden.desktop", .sensitive), ("com.apple.Safari", .unknown), ("", .unknown), (nil, .unknown)] {
            for rows in [[row, behind], [behind, row]] {
                let result = Protection.windows(rows, owner: { $0 == 1 ? "com.apple.finder" : owner },
                                                checkedWebPage: { _ in .unknown })
                #expect(result?.exposure == expected)
            }
        }
        // 앞 창을 확인하지 못했어도 뒤 창의 암호 앱을 찾는다.
        let both = Protection.windows([row, behind], owner: { $0 == 1 ? nil : "com.apple.Passwords" },
                                      checkedWebPage: { _ in .clear })
        #expect(both?.exposure == .sensitive)
        let browser = Protection.windows([row], owner: { _ in "com.apple.Safari" }, checkedWebPage: { _ in .clear })
        #expect(browser?.exposure == .clear)
        #expect(Protection.windows([row, [:]], owner: { _ in "com.apple.finder" }, checkedWebPage: { _ in .clear }) == nil)
    }

    @Test func testPasswordInputAndSystemDialogsAreSensitive() {
        #expect(Protection.classify(role: kAXButtonRole, subrole: nil) == .clear)
        #expect(Protection.classify(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole) == .sensitive)
        #expect(Protection.classify(role: kAXGroupRole, subrole: kAXSecureTextFieldSubrole) == .sensitive)
        #expect(Protection.classify(role: kAXWindowRole, subrole: kAXSystemDialogSubrole) == .sensitive)
        #expect(Protection.classify(role: kAXUnknownRole, subrole: nil) == .unknown)
    }

    @Test func testOrdinaryIdentifiedWindowDoesNotRequireAllowList() {
        let row: [String: Any] = [kCGWindowOwnerPID as String: pid_t(1), kCGWindowNumber as String: CGWindowID(2),
                                  kCGWindowBounds as String: window.frame.dictionaryRepresentation,
                                  kCGWindowAlpha as String: 1.0, kCGWindowLayer as String: 0]
        for name in ["unrecognized", "com.example.editor", "com.apple.Terminal"] {
            let result = Protection.windows([row], owner: { _ in name }, checkedWebPage: { _ in .unknown })
            #expect(result?.exposure == .clear)
        }
    }

    @Test func testOrdinaryFocusAndSearchFieldDoNotTriggerProtection() {
        #expect(Protection.classify(role: kAXTextFieldRole, subrole: nil) == .clear)
        #expect(Protection.classify(role: kAXTextFieldRole, subrole: kAXSearchFieldSubrole) == .clear)
        #expect(Protection.classify(role: kAXTextAreaRole, subrole: nil) == .clear)
        #expect(Protection.classify(role: kAXComboBoxRole, subrole: nil) == .clear)
        #expect(Protection.classify(role: kAXSheetRole, subrole: nil) == .clear)
        #expect(Protection.classify(role: kAXWindowRole, subrole: kAXDialogSubrole) == .clear)
    }

    private func syntheticImage(level: CGFloat = 0.4) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: level, green: level, blue: level, alpha: 1)
        context.fill(screen.frame)
        return try #require(context.makeImage())
    }

    private func response(_ output: Data?) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: #require(output))
        return try #require(value as? [String: Any])
    }

    @MainActor @Test
    func testSyntheticFrameUsesOnlyMemoryAndNoPointerForUnknownTarget() async throws {
        let image = try syntheticImage()
        let output = await preview(request: Data("{}".utf8), inspect: { screen }, capture: { _ in image })
        let object = try response(output)
        #expect(Set(object.keys) == ["frame", "pointer", "sensitive", "blocked"])
        #expect(object["sensitive"] as? Bool == false)
        #expect(object["blocked"] as? Bool == false)
        #expect(object["pointer"] is NSNull)
        let encoded = try #require(object["frame"] as? String)
        let data = try #require(Data(base64Encoded: encoded))
        #expect(Array(data.prefix(2)) == [255, 216])
        #expect(data.count <= 384 * 1024)
        let request = #"{"pid":1,"window_id":2,"width":160,"height":80,"x":80,"y":50}"#
        let moving = await preview(request: Data(request.utf8), inspect: { screen }, capture: { _ in image })
        let withPoint = try response(moving)
        #expect(withPoint["pointer"] as? [String: Double] == ["x": 0.5, "y": 0.5])
    }

    @MainActor @Test
    func testProbeDoesNotCapture() async throws {
        var locked = screen
        locked.exposure = .sensitive
        var unsure = screen
        unsure.exposure = .unknown
        for (status, expected) in [(nil, nil), (unsure, nil), (locked, true), (screen, false)] as [(Screen?, Bool?)] {
            let output = await preview(request: Data(#"{"probe":true}"#.utf8), inspect: { status }) { _ in
                Issue.record("상태 조회만으로 촬영을 시도했습니다.")
                throw CancellationError()
            }
            let result = try response(output)
            #expect(result.count == 1)
            #expect(result["sensitive"] as? Bool == expected)
            #expect((result["sensitive"] is NSNull) == (expected == nil))
        }
        for invalid in [#"{"probe":false}"#, #"{"probe":1}"#, #"{"probe":true,"x":2}"#,
                        #"{"pid":1,"window_id":2,"width":160,"height":80,"x":1,"y":2,"text":"example"}"#,
                        String(repeating: " ", count: 1024) + "{}"] {
            let output = await preview(request: Data(invalid.utf8), inspect: { screen }) { _ in
                Issue.record("올바르지 않은 요청으로 촬영을 시도했습니다.")
                throw CancellationError()
            }
            #expect(output == nil)
        }
    }

    @MainActor @Test
    func testOrdinaryWindowMotionDiscardsPointerWithoutTriggeringProtection() async throws {
        let image = try syntheticImage()
        let moved = Window(pid: 1, id: 2, frame: window.frame.offsetBy(dx: 2, dy: 1), layer: 0)
        var states = [screen, Screen(display: 3, frame: screen.frame, focus: 1, windows: [moved])]
        let request = #"{"pid":1,"window_id":2,"width":160,"height":80,"x":80,"y":50}"#
        let output = await preview(request: Data(request.utf8), inspect: { states.removeFirst() }) { _ in image }
        let result = try response(output)
        #expect(result["sensitive"] as? Bool == false)
        #expect(result["pointer"] is NSNull)
        #expect(result["frame"] is String)
    }

    @MainActor @Test
    func testSensitiveBeforeOrAfterKeepsPictureForOwner() async throws {
        let image = try syntheticImage()
        var locked = screen
        locked.exposure = .sensitive
        for pair in [[locked, screen], [screen, locked], [locked, locked]] {
            var states = pair
            let output = await preview(request: Data("{}".utf8), inspect: { states.removeFirst() }) { _ in image }
            let result = try response(output)
            #expect(result["sensitive"] as? Bool == true)
            #expect(result["blocked"] as? Bool == false)
            #expect(result["frame"] is String)
        }
    }

    @MainActor @Test
    func testUnavailableBeforeOrAfterDropsEntireFrame() async throws {
        let blocked = await preview(request: Data("{}".utf8), inspect: { nil }) { _ in
            Issue.record("세션을 확인하기 전에 촬영 요청을 보냈습니다.")
            throw CancellationError()
        }
        let result = try response(blocked)
        #expect(result["blocked"] as? Bool == true)
        #expect(result["sensitive"] is NSNull)
        #expect(result["frame"] is NSNull)
        let black = try syntheticImage(level: 0)
        let blank = await preview(request: Data("{}".utf8), inspect: { screen }) { _ in black }
        #expect(blank == blocked)
        let image = try syntheticImage()
        for after in [nil, Screen(display: 4, frame: screen.frame, focus: 1, windows: [window])] {
            var states: [Screen?] = [screen, after]
            let output = await preview(request: Data("{}".utf8), inspect: { states.removeFirst() }) { _ in image }
            #expect(output == blocked)
            #expect(states.isEmpty)
        }
    }

    @MainActor @Test
    func testUncheckedStateIsNullButNeverHidesPrivateInput() async throws {
        let image = try syntheticImage()
        var locked = screen, unsure = screen
        locked.exposure = .sensitive
        unsure.exposure = .unknown
        for (pair, expected) in [([unsure, screen], nil), ([screen, unsure], nil), ([unsure, locked], true)] as [([Screen], Bool?)] {
            var states = pair
            let output = await preview(request: Data("{}".utf8), inspect: { states.removeFirst() }) { _ in image }
            let result = try response(output)
            #expect(result["sensitive"] as? Bool == expected)
            #expect((result["sensitive"] is NSNull) == (expected == nil))
            #expect(result["frame"] is String)
        }
        // 그림이 막혀도 이미 확인한 비밀 입력은 그대로 알린다.
        let refused = try response(await preview(request: Data("{}".utf8), inspect: { locked }) { _ in throw CancellationError() })
        #expect(refused["sensitive"] as? Bool == true)
        #expect(refused["blocked"] as? Bool == true)
    }
}

/// 손쉬운 사용 구조의 대역. 실제 화면을 읽지 않는다.
private final class Fake: Node {
    var windows = Reading<[Fake]>.absent
    var focusedWindow = Reading<Fake>.absent
    var focusedElement = Reading<Fake>.absent
    let role: Reading<String>
    let subrole: Reading<String>
    let children: Reading<[Fake]>
    let answers: Bool

    init(_ role: Reading<String> = .value(kAXGroupRole), _ subrole: Reading<String> = .absent,
         children: Reading<[Fake]> = .absent, answers: Bool = true) {
        (self.role, self.subrole, self.children, self.answers) = (role, subrole, children, answers)
    }

    convenience init(_ role: String, _ children: [Fake]) { self.init(.value(role), children: .value(children)) }

    func details(children wanted: Bool) -> Details<Fake>? {
        answers ? Details(role: role, subrole: subrole, children: wanted ? children : .absent) : nil
    }

    static func app(_ windows: [Fake]) -> Fake {
        let app = Fake()
        app.windows = .value(windows)
        return app
    }

    /// 웹 영역 하나가 든 브라우저 창.
    static func page(_ content: [Fake]) -> Fake { Fake(kAXWindowRole, [Fake("AXWebArea", content)]) }
}

@Suite("화면 상태 판정")
struct ProtectionTests {
    private let text = Fake(.value(kAXTextFieldRole))
    private let secret = Fake(.value(kAXTextFieldRole), .value(kAXSecureTextFieldSubrole))
    private let broken = Fake(answers: false)

    private func web(_ windows: [Fake]) -> Exposure { Protection.checkedWebPage(Fake.app(windows), expired: { false }) }

    @Test func testWebPageDistinguishesPasswordFromUncheckedPage() {
        #expect(web([.page([text])]) == .clear)
        #expect(web([.page([Fake(kAXGroupRole, [text, secret])])]) == .sensitive)
        #expect(web([.page([text]), .page([secret])]) == .sensitive)
        #expect(web([]) == .unknown)
        #expect(web([.page([])]) == .unknown)
        #expect(web([Fake(kAXWindowRole, [Fake(.value("AXWebArea"))])]) == .unknown)
        #expect(web([Fake(kAXWindowRole, [text])]) == .unknown)
        #expect(web([.page([text, broken])]) == .unknown)
        #expect(web([.page([Fake(.failed), text])]) == .unknown)
        #expect(web([.page([Fake(.value(kAXGroupRole), .failed), text])]) == .unknown)
        #expect(web([.page([Fake(.value(kAXGroupRole), children: .failed), text])]) == .unknown)
        #expect(web([.page([Fake(.value(kAXUnknownRole))])]) == .unknown)
        for unread in [Reading<[Fake]>.absent, .failed] {
            let app = Fake()
            app.windows = unread
            #expect(Protection.checkedWebPage(app, expired: { false }) == .unknown)
        }
    }

    @Test func testUncheckedPartDoesNotHidePassword() {
        #expect(web([.page([secret, broken])]) == .sensitive)
        #expect(web([.page([broken, secret])]) == .sensitive)
        #expect(web([Fake(kAXWindowRole, [text]), .page([secret])]) == .sensitive)
        #expect(web(Array(repeating: .page([text]), count: 16)) == .clear)
        #expect(web(Array(repeating: .page([text]), count: 17)) == .unknown)
        #expect(web([.page([secret])] + Array(repeating: .page([text]), count: 16)) == .sensitive)
    }

    @Test func testLimitsAndLateAnswersAreUnchecked() {
        #expect(web([.page(Array(repeating: text, count: 1000))]) == .clear)
        #expect(web([.page(Array(repeating: text, count: 1100))]) == .unknown)
        for limit in 0..<4 {
            var asked = 0
            let result = Protection.checkedWebPage(Fake.app([.page([text])])) { asked += 1; return asked > limit }
            #expect(result == .unknown)
        }
    }

    @Test func testReplyDistinguishesMissingAttributeFromError() throws {
        // 요소 참조를 만들기만 한다. 다른 앱이나 화면에 묻지 않는다.
        func kind<Value>(_ reading: Reading<Value>) -> String {
            switch reading {
            case .value: "value"
            case .absent: "absent"
            case .failed: "failed"
            }
        }
        let elements = [AXUIElementCreateSystemWide(), AXUIElementCreateSystemWide()] as CFArray
        guard case .value(let nodes) = AXNode.nodes(AXNode.item(elements)) else {
            Issue.record("요소 목록을 읽지 못했습니다.")
            return
        }
        #expect(nodes.count == 2)
        #expect(kind(AXNode.item("AXButton" as NSString) as Reading<String>) == "value")
        #expect(kind(AXNode.item(3 as NSNumber) as Reading<String>) == "failed")
        #expect(kind(AXNode.item(NSNull()) as Reading<String>) == "absent")
        for (code, expected) in [(AXError.noValue, "absent"), (.attributeUnsupported, "absent"),
                                 (.cannotComplete, "failed"), (.failure, "failed")] {
            var error = code
            let value = try #require(AXValueCreate(.axError, &error))
            #expect(kind(AXNode.item(value) as Reading<String>) == expected)
        }
    }

    @Test func testMissingFocusIsNotPrivateInput() {
        func focus(_ window: Reading<Fake>, _ element: Reading<Fake>) -> Exposure {
            let app = Fake()
            (app.focusedWindow, app.focusedElement) = (window, element)
            return Protection.focus(app)
        }
        let window = Fake(.value(kAXWindowRole))
        #expect(focus(.absent, .absent) == .clear)
        #expect(focus(.value(window), .absent) == .clear)
        #expect(focus(.absent, .value(text)) == .clear)
        #expect(focus(.value(window), .value(text)) == .clear)
        #expect(focus(.failed, .value(text)) == .unknown)
        #expect(focus(.value(window), .failed) == .unknown)
        #expect(focus(.value(window), .value(broken)) == .unknown)
        #expect(focus(.failed, .value(secret)) == .sensitive)
        #expect(focus(.value(Fake(.value(kAXWindowRole), .value(kAXSystemDialogSubrole))), .absent) == .sensitive)
    }

    private func inspect(
        permitted: Bool = true, awake: Bool = true, session changes: [String: Any?] = [:], input: [Bool] = [false],
        focused: Reading<(pid: pid_t, app: Fake)> = .absent, owner: String? = "com.apple.finder", listed: Bool = true,
        app: Fake = Fake()
    ) -> Screen? {
        var session: [String: Any] = ["kCGSSessionUserIDKey": uid_t(2), "kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true]
        for (key, value) in changes { session[key] = value }
        var input = input
        let row: [String: Any] = [kCGWindowOwnerPID as String: pid_t(1), kCGWindowNumber as String: CGWindowID(2),
                                  kCGWindowBounds as String: window.frame.dictionaryRepresentation,
                                  kCGWindowAlpha as String: 1.0, kCGWindowLayer as String: 0]
        return Protection.inspect(Desktop(
            permitted: permitted, awake: awake, display: 3, frame: screen.frame, session: session, uid: 2,
            secureInput: { input.count > 1 ? input.removeFirst() : input[0] }, focused: { focused },
            rows: { listed ? [row] : nil }, owner: { _ in owner }, app: { _ in app }, startTimer: { { false } }))
    }

    @Test func testInspectReportsWhatItCouldConfirm() {
        // 맨 앞 앱에 창이 없거나 포커스가 비어 있어도 확인한 화면은 민감하지 않다.
        #expect(inspect()?.exposure == .clear)
        #expect(inspect(focused: .value((9, Fake())))?.exposure == .clear)
        #expect(inspect(focused: .value((9, Fake())))?.focus == 9)
        #expect(inspect()?.windows == [window])
        // 권한 없음·꺼진 화면·다른 사용자는 확인할 수 없다.
        #expect(inspect(permitted: false) == nil)
        #expect(inspect(awake: false) == nil)
        #expect(inspect(session: ["kCGSSessionOnConsoleKey": false]) == nil)
        #expect(inspect(focused: .failed)?.exposure == .unknown)
        #expect(inspect(owner: nil)?.exposure == .unknown)
        #expect(inspect(listed: false)?.exposure == .unknown)
        #expect(inspect(owner: "com.google.Chrome", app: .app([broken]))?.exposure == .unknown)
        #expect(inspect(owner: "com.google.Chrome", app: .app([.page([text])]))?.exposure == .clear)
    }

    @Test func testInspectKeepsPrivateInputAboveUnchecked() {
        #expect(inspect(session: ["CGSSessionScreenIsLocked": true])?.exposure == .sensitive)
        #expect(inspect(input: [true])?.exposure == .sensitive)
        #expect(inspect(input: [false, true])?.exposure == .sensitive, "검사 도중 시작된 보호 입력도 잡는다")
        #expect(inspect(input: [true, false], focused: .failed, listed: false)?.exposure == .sensitive)
        #expect(inspect(focused: .failed, owner: "com.apple.Passwords")?.exposure == .sensitive)
        #expect(inspect(focused: .failed, owner: "com.google.Chrome", app: .app([.page([secret])]))?.exposure == .sensitive)
        let front = Fake()
        front.focusedElement = .value(secret)
        #expect(inspect(focused: .value((1, front)), owner: nil)?.exposure == .sensitive)
    }
}
