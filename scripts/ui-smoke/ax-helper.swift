// AX 스모크용 손쉬운 사용(Accessibility) 도우미. run.sh가 임시 폴더에 컴파일해 쓴다.
//   swiftc -O -swift-version 5 ax-helper.swift -o <출력>
//
// 사용법(모든 명령은 종료 코드로 결과를 낸다: 0 성공, 1 못 찾음/실패, 2 인자 오류, 4 찾았으나 비활성):
//   ax-helper trusted                      손쉬운 사용 권한이 있으면 0 (권한 요청 창은 띄우지 않는다)
//   ax-helper probe <pid>                  그 프로세스의 AX 트리를 읽을 수 있으면 0(권한이 실제로 통하는지 확인)
//   ax-helper tree <pid> [깊이]            디버그용 트리 출력(보안 입력칸 값은 출력하지 않는다)
//   ax-helper count <pid> <질의...>        일치하는 요소 수를 출력, 1개 이상이면 0
//   ax-helper press <pid> <질의...>        첫 일치 요소에 AXPress(동작이 없으면 좌표 클릭으로 대신하고 $HEJO_AX_LOG 에 기록)
//   ax-helper set <pid> <질의...>          첫 일치 요소의 AXValue를 표준 입력 내용으로 설정(값은 출력하지 않는다)
//   ax-helper get <pid> <질의...>          첫 일치 요소의 AXValue 출력
//   ax-helper click <pid> <질의...>        첫 일치 요소 가운데를 좌표 클릭(입력칸에 키 입력 포커스를 줄 때). 그 좌표 맨 앞 창이 이 앱 것이 아니면 5
//   ax-helper confirm <pid> <질의...>      첫 일치 요소에 AXConfirm(입력칸에서 Enter와 같은 동작)
//   ax-helper wait <pid> <초> <질의...>    일치 요소가 생길 때까지 기다림(없으면 1). 확인 간격은 환경 변수 HEJO_AX_POLL(초, 기본 0.3).
//                                          약 2초만 보이는 안내(대화 복사 완료 등)는 HEJO_AX_POLL=0.05 로 빠르게 확인한다.
//   ax-helper frames <pid> <질의...>       일치하는 모든 요소를 한 줄씩 `역할 x y 너비 높이`(화면 좌표, 정수)로 출력(읽기 전용). 없으면 1.
//   ax-helper pb-save <파일>               시스템 클립보드 전체(모든 항목·형식)를 파일에 저장(내용은 출력하지 않고 항목 수만 낸다). 파일은 0600.
//   ax-helper pb-restore <파일>            pb-save 로 저장한 클립보드로 되돌린다(저장했던 클립보드가 비었으면 비운다).
//   ax-helper pb-set                       표준 입력 내용을 클립보드(글)로 넣는다(시험이 클립보드를 덮어쓰기 전 표식 값을 넣을 때).
//   ax-helper menubar <pid> <메뉴 막대 항목 제목> [<메뉴 항목 제목>]
//                                          앱의 메뉴 막대 아이콘(Extras)을 눌러 메뉴 항목을 누름
//   ax-helper windows <pid>                창 수 출력
//   ax-helper key <pid> <키>               키 입력을 보낸다. 이 앱이 맨 앞 앱일 때만 보낸다(아니면 앞으로 가져오고, 그래도 아니면 종료 코드 5).
//                                          키: return escape tab up down, 수식어 접두 cmd- shift- opt- (예: cmd-return)
//   ax-helper winframes <pid>              창마다 `n x y 너비 높이`(화면 좌표) 출력(읽기 전용)
//   ax-helper winsize <pid> <n> <w> <h>    n번째 창의 AXSize 설정(L1 창 크기 조절)
//   ax-helper winmove <pid> <n> <x> <y>    n번째 창의 AXPosition 설정
//   ax-helper increment|decrement <pid> <질의...>  조절 가능 요소에 AXIncrement/AXDecrement(L2 손잡이). 동작이 없으면 4
//   ax-helper drag <pid> <x> <y> <dx> <dy> 화면 좌표에서 마우스 끌기(CGEvent, 펫 끌기용 — AX 동작이 없는 끌기). 시작점이 이 앱 창이 아니면 5
//   ax-helper close-window <pid> <n>       n번째 창의 닫기 단추를 누름
//
// 질의 토큰(공백으로 구분된 인자, 모두 일치해야 함):
//   role=AXButton            역할 일치(여러 개는 role=AXTextField|AXTextArea)
//   id=식별자                AXIdentifier가 정확히 일치
//   text=정확히              AXTitle·AXDescription·AXValue·AXHelp·AXIdentifier·AXPlaceholderValue 중 하나가 정확히 일치
//   text~부분                위 속성 중 하나에 부분 문자열 포함
//   enabled=1                활성인 것만
//   nth=2                    일치하는 것 중 2번째(1부터). nth=-1은 마지막
//   window=N                 N번째 창 안에서만 찾음(1부터, 기본은 앱 전체)
//   label=라벨               요소 자체 또는 바로 앞 글자로 표시되는 설정 컨트롤 라벨
//   after=라벨               글자(AXStaticText·AXHeading)가 정확히 라벨인 요소 '뒤'(트리 순서)에 있는 것만. 예: `role=AXStaticText after=Hermes 버전`
//
// 개인정보: 비밀번호 값은 표준 입력으로만 받고 어디에도 출력하지 않는다. tree는 AXSecureTextField 값을 가린다.
import AppKit
import ApplicationServices
import Foundation

let args = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func stringAttr(_ element: AXUIElement, _ name: String) -> String? {
    guard let value = attr(element, name) else { return nil }
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    var result: [AXUIElement] = []
    if let kids = attr(element, kAXChildrenAttribute as String) as? [AXUIElement] { result += kids }
    return result
}

func actions(_ element: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return [] }
    return list
}

struct Query {
    var role: String?
    var identifier: String?
    var exact: [String] = []
    var contains: [String] = []
    var enabledOnly = false
    var nth = 1
    var window: Int?
    var label: String?
    var after: String?
    /// 펫 창도 찾기 대상에 넣는다(`pet=1`). 기본은 뺀다: 펫 버튼 라벨(`hejo · … · 내 답 필요 N개`)과 접힌 말풍선 라벨(`HJ003 · 이륙 · … · 터미널 열기`)이
    /// 터미널 버튼의 글자 일부 조건(`text~내 답 필요`, `text~HJ003 `)에 먼저 걸려, 펫을 누르면 터미널이 닫혀 버리기 때문이다(10단계 보완, 펫이 터미널보다 한 단계 위).
    var includePet = false
}

func parseQuery(_ tokens: [String]) -> Query {
    var query = Query()
    for token in tokens {
        if token.hasPrefix("role=") { query.role = String(token.dropFirst(5)) }
        else if token.hasPrefix("id=") { query.identifier = String(token.dropFirst(3)) }
        else if token.hasPrefix("text=") { query.exact.append(String(token.dropFirst(5))) }
        else if token.hasPrefix("text~") { query.contains.append(String(token.dropFirst(5))) }
        else if token == "enabled=1" { query.enabledOnly = true }
        else if token.hasPrefix("nth=") { query.nth = Int(token.dropFirst(4)) ?? 1 }
        else if token.hasPrefix("window=") { query.window = Int(token.dropFirst(7)) }
        else if token.hasPrefix("label=") { query.label = String(token.dropFirst(6)) }
        else if token.hasPrefix("after=") { query.after = String(token.dropFirst(6)) }
        else if token == "pet=1" { query.includePet = true }
        else { fail("알 수 없는 질의 토큰: \(token)") }
    }
    return query
}

let textAttributes = [kAXTitleAttribute as String, kAXDescriptionAttribute as String, kAXValueAttribute as String,
                      kAXHelpAttribute as String, kAXIdentifierAttribute as String, "AXPlaceholderValue"]

func texts(of element: AXUIElement) -> [String] {
    textAttributes.compactMap { stringAttr(element, $0) }
}

func matches(_ element: AXUIElement, _ query: Query) -> Bool {
    if let role = query.role, !role.split(separator: "|").map(String.init).contains(stringAttr(element, kAXRoleAttribute as String) ?? "") { return false }
    if let identifier = query.identifier, stringAttr(element, kAXIdentifierAttribute as String) != identifier { return false }
    if query.enabledOnly, let enabled = attr(element, kAXEnabledAttribute as String) as? Bool, !enabled { return false }
    if !query.exact.isEmpty || !query.contains.isEmpty {
        let all = texts(of: element)
        for wanted in query.exact where !all.contains(wanted) { return false }
        for part in query.contains where !all.contains(where: { $0.contains(part) }) { return false }
    }
    return true
}

func walk(_ root: AXUIElement, depth: Int = 0, maxDepth: Int = 60, visit: (AXUIElement, Int) -> Bool) {
    var budget = 30000
    func go(_ element: AXUIElement, _ level: Int) -> Bool {
        budget -= 1
        if budget < 0 { return false }
        if !visit(element, level) { return false }
        if level >= maxDepth { return true }
        for child in children(element) { if !go(child, level + 1) { return false } }
        return true
    }
    _ = go(root, depth)
}

func appElement(_ pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 3)
    return app
}

func roots(_ app: AXUIElement, window: Int?) -> [AXUIElement] {
    let windows = (attr(app, kAXWindowsAttribute as String) as? [AXUIElement]) ?? []
    if let window { return window >= 1 && window <= windows.count ? [windows[window - 1]] : [] }
    return windows
}

/// 펫 창인가: 얕은 깊이 안에 라벨이 `hejo · ` 로 시작하는 요소(PetView 의 접근성 라벨)가 있다.
func isPetWindow(_ window: AXUIElement) -> Bool {
    var found = false
    walk(window, maxDepth: 4) { element, _ in
        if texts(of: element).contains(where: { $0.hasPrefix("hejo · ") }) { found = true; return false }
        return true
    }
    return found
}

func findAll(_ pid: pid_t, _ query: Query) -> [AXUIElement] {
    var found: [AXUIElement] = []
    let all = roots(appElement(pid), window: query.window)
    let targets = query.includePet || ProcessInfo.processInfo.environment["HEJO_AX_INCLUDE_PET"] == "1" ? all : all.filter { !isPetWindow($0) }
    for root in targets {
        var seenLabel = query.after == nil   // after= 가 있으면 라벨 글자를 지난 뒤부터만 센다(창마다 새로 시작)
        var precedingLabel = false
        walk(root) { element, _ in
            if seenLabel, matches(element, query) {
                if let label = query.label {
                    if precedingLabel || texts(of: element).contains(label) { found.append(element) }
                    precedingLabel = false
                } else {
                    found.append(element)
                }
            }
            if let label = query.label, ["AXStaticText", "AXHeading"].contains(stringAttr(element, kAXRoleAttribute as String) ?? "") {
                precedingLabel = texts(of: element).contains(label)
            }
            if let label = query.after, !seenLabel, ["AXStaticText", "AXHeading"].contains(stringAttr(element, kAXRoleAttribute as String) ?? ""),
               texts(of: element).contains(label) { seenLabel = true }
            return true
        }
    }
    return found
}

func pickNth(_ list: [AXUIElement], _ query: Query) -> AXUIElement? {
    if query.nth < 0 { return list.count + query.nth >= 0 ? list[list.count + query.nth] : nil }  // -1 = 마지막
    return query.nth >= 1 && query.nth - 1 < list.count ? list[query.nth - 1] : nil
}

/// 요소 가운데 좌표(화면 좌표, 왼쪽 위 원점). 위치·크기를 못 읽으면 nil.
func centerOf(_ element: AXUIElement) -> CGPoint? {
    var posRef: CFTypeRef?, sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
          let posValue = posRef, let sizeValue = sizeRef,
          CFGetTypeID(posValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(unsafeBitCast(posValue, to: AXValue.self), .cgPoint, &point),
          AXValueGetValue(unsafeBitCast(sizeValue, to: AXValue.self), .cgSize, &size) else { return nil }
    return CGPoint(x: point.x + size.width / 2, y: point.y + size.height / 2)
}

/// 요소의 화면 좌표 사각형(왼쪽 위 원점). 위치·크기를 못 읽으면 nil.
func frameOf(_ element: AXUIElement) -> CGRect? {
    var posRef: CFTypeRef?, sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
          let posValue = posRef, let sizeValue = sizeRef,
          CFGetTypeID(posValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(unsafeBitCast(posValue, to: AXValue.self), .cgPoint, &point),
          AXValueGetValue(unsafeBitCast(sizeValue, to: AXValue.self), .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

/// 화면에서 그 좌표를 덮는 맨 앞 창의 소유 프로세스 id.
func topWindowOwner(at point: CGPoint) -> pid_t? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
    for info in list {  // 앞에서 뒤 순서
        guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
              let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
              (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { continue }
        // 화면 전체를 덮는 투명 시스템 창(Dock·알림 센터 등)은 클릭을 가리지 않으므로 건너뛴다.
        if NSScreen.screens.contains(where: { abs($0.frame.width - w) < 2 && abs($0.frame.height - h) < 2 }) { continue }
        if CGRect(x: x, y: y, width: w, height: h).contains(point) { return (info[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) } }
    }
    return nil
}

/// 좌표 클릭(마지막 수단). 그 프로세스에만 보내는 마우스 이벤트(postToPid)는 SwiftUI 창에서 먹히지 않아,
/// 전역 클릭을 쓰되 (1) 그 좌표의 맨 앞 창이 이 앱의 창일 때만 보내고 (2) 끝나면 커서를 원래 자리로 되돌린다.
func clickElement(_ element: AXUIElement, pid: pid_t) -> Bool {
    guard let point = centerOf(element), topWindowOwner(at: point) == pid else { return false }
    let saved = CGEvent(source: nil)?.location
    let source = CGEventSource(stateID: .hidSystemState)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return false }
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.06)
    }
    Thread.sleep(forTimeInterval: 0.1)
    if let saved { CGWarpMouseCursorPosition(saved); CGAssociateMouseAndMouseCursorPosition(1) }
    return true
}

func noteClickFallback(_ element: AXUIElement) {
    guard let path = ProcessInfo.processInfo.environment["HEJO_AX_LOG"] else { return }
    let label = texts(of: element).first ?? "?"
    let role = stringAttr(element, kAXRoleAttribute as String) ?? "?"
    if let handle = FileHandle(forWritingAtPath: path) ?? { FileManager.default.createFile(atPath: path, contents: nil); return FileHandle(forWritingAtPath: path) }() {
        handle.seekToEndOfFile()
        handle.write("\(role) \"\(label.prefix(50))\"\n".data(using: .utf8)!)
        handle.closeFile()
    }
}

func pidArg() -> pid_t {
    guard args.count >= 2, let pid = Int32(args[1]) else { fail("pid 인자가 필요하다") }
    return pid
}

func readStdin() -> String {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    var text = String(data: data, encoding: .utf8) ?? ""
    while text.hasSuffix("\n") || text.hasSuffix("\r") { text.removeLast() }
    return text
}

guard let command = args.first else { fail("명령이 필요하다(trusted|probe|tree|count|press|set|get|confirm|wait|frames|pb-save|pb-restore|pb-set|menubar|windows|key|close-window)") }

switch command {
case "trusted":
    exit(AXIsProcessTrusted() ? 0 : 1)

case "probe":
    let app = appElement(pidArg())
    // 권한이 없으면 창 목록 대신 오류(.apiDisabled)가 온다. 창이 아직 없을 수도 있으므로 역할 읽기로 판단한다.
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &value)
    exit(status == .success ? 0 : 1)

case "tree":
    let pid = pidArg()
    let maxDepth = args.count >= 3 ? (Int(args[2]) ?? 12) : 12
    let app = appElement(pid)
    var topLevel = roots(app, window: nil)
    if let extras = attr(app, "AXExtrasMenuBar") { topLevel.append(extras as! AXUIElement) }
    for root in topLevel {
        walk(root, maxDepth: maxDepth) { element, level in
            let role = stringAttr(element, kAXRoleAttribute as String) ?? "?"
            var line = String(repeating: "  ", count: level) + role
            if let subrole = stringAttr(element, kAXSubroleAttribute as String) { line += "/" + subrole }
            for (label, name) in [("title", kAXTitleAttribute), ("desc", kAXDescriptionAttribute), ("help", kAXHelpAttribute), ("id", kAXIdentifierAttribute), ("ph", "AXPlaceholderValue")] {
                if let value = stringAttr(element, name as String), !value.isEmpty { line += " \(label)=\"\(value.prefix(60))\"" }
            }
            if role != "AXSecureTextField", role != "AXWindow", let value = stringAttr(element, kAXValueAttribute as String), !value.isEmpty {
                line += " value=\"\(value.prefix(40))\""
            }
            if ProcessInfo.processInfo.environment["HEJO_AX_FRAMES"] != nil, let c = centerOf(element) { line += String(format: " @(%.0f,%.0f)", c.x, c.y) }
            let acts = actions(element).filter { $0 != "AXShowMenu" && $0 != "AXScrollToVisible" }
            if !acts.isEmpty { line += " [" + acts.joined(separator: ",") + "]" }
            print(line)
            return true
        }
    }
    exit(0)

case "frames":
    let pid = pidArg()
    let query = parseQuery(Array(args.dropFirst(2)))
    let list = findAll(pid, query)
    for element in list {
        guard let box = frameOf(element) else { continue }
        print(String(format: "%@ %.0f %.0f %.0f %.0f", stringAttr(element, kAXRoleAttribute as String) ?? "?", box.origin.x, box.origin.y, box.size.width, box.size.height))
    }
    exit(list.isEmpty ? 1 : 0)

case "pb-save":
    guard args.count >= 2 else { fail("pb-save <파일>") }
    // 항목마다 {형식: 데이터}. 'dyn.' 으로 시작하는 동적 형식은 시스템이 다시 만들므로 저장하지 않는다. 내용은 출력하지 않는다.
    var saved: [[String: Data]] = []
    for item in NSPasteboard.general.pasteboardItems ?? [] {
        var entry: [String: Data] = [:]
        for type in item.types where !type.rawValue.hasPrefix("dyn.") {
            if let data = item.data(forType: type) { entry[type.rawValue] = data }
        }
        if !entry.isEmpty { saved.append(entry) }
    }
    guard let blob = try? PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0) else { exit(1) }
    FileManager.default.createFile(atPath: args[1], contents: blob, attributes: [.posixPermissions: 0o600])
    print("items=\(saved.count)")
    exit(0)

case "pb-restore":
    guard args.count >= 2 else { fail("pb-restore <파일>") }
    guard let blob = FileManager.default.contents(atPath: args[1]),
          let saved = (try? PropertyListSerialization.propertyList(from: blob, options: [], format: nil)) as? [[String: Data]] else { exit(1) }
    let board = NSPasteboard.general
    board.clearContents()
    var items: [NSPasteboardItem] = []
    for entry in saved {
        let item = NSPasteboardItem()
        for (type, data) in entry { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
        items.append(item)
    }
    if !items.isEmpty, !board.writeObjects(items) { exit(1) }
    print("items=\(items.count)")
    exit(0)

case "pb-set":
    let board = NSPasteboard.general
    board.clearContents()
    exit(board.setString(readStdin(), forType: .string) ? 0 : 1)

case "count", "press", "set", "get", "confirm", "click":
    let pid = pidArg()
    let query = parseQuery(Array(args.dropFirst(2)))
    let list = findAll(pid, query)
    if command == "count" { print(list.count); exit(list.isEmpty ? 1 : 0) }
    guard let element = pickNth(list, query) else { exit(1) }
    switch command {
    case "press":
        if let enabled = attr(element, kAXEnabledAttribute as String) as? Bool, !enabled { exit(4) }
        if !actions(element).contains(kAXPressAction as String) {
            // SwiftUI 의 탭 제스처 행·박스는 AXPress 동작이 없다. 좌표 클릭으로 대신하고 그 사실을 기록한다(화면 쪽에 AXPress 가 필요하다는 보고용).
            // 가려져 있어 클릭할 수 없으면 종료 코드 5.
            // 실제로 클릭을 보낸 경우만 '대체 N건'으로 센다.
            let clicked = clickElement(element, pid: pid)
            if clicked { noteClickFallback(element) }
            exit(clicked ? 0 : 5)
        }
        let ok = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        exit(ok ? 0 : 1)
    case "click":
        exit(clickElement(element, pid: pid) ? 0 : 5)
    case "confirm":
        let ok = AXUIElementPerformAction(element, kAXConfirmAction as CFString) == .success
        exit(ok ? 0 : 1)
    case "set":
        let value = readStdin()
        _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let ok = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString) == .success
        exit(ok ? 0 : 1)
    default:
        print(stringAttr(element, kAXValueAttribute as String) ?? "")
        exit(0)
    }

case "wait":
    let pid = pidArg()
    guard args.count >= 4, let seconds = Double(args[2]) else { fail("wait <pid> <초> <질의...>") }
    let query = parseQuery(Array(args.dropFirst(3)))
    let deadline = Date().addingTimeInterval(seconds)
    let pollInterval = ProcessInfo.processInfo.environment["HEJO_AX_POLL"].flatMap(Double.init).map { max(0.02, $0) } ?? 0.3
    repeat {
        if pickNth(findAll(pid, query), query) != nil { exit(0) }
        Thread.sleep(forTimeInterval: pollInterval)
    } while Date() < deadline
    exit(1)

case "menubar":
    let pid = pidArg()
    guard args.count >= 3 else { fail("menubar <pid> <항목 제목> [<메뉴 항목 제목>]") }
    let app = appElement(pid)
    guard let extras = attr(app, "AXExtrasMenuBar") else { exit(1) }
    let bar = extras as! AXUIElement
    // 메뉴 막대 항목(아이콘)은 제목이 없을 수 있어 일치하는 항목, 없으면 첫 항목을 쓴다.
    var item: AXUIElement?
    for candidate in children(bar) where texts(of: candidate).contains(args[2]) { item = candidate; break }
    if item == nil { item = children(bar).first }
    guard let barItem = item else { exit(1) }
    // 항목 이름이 없으면 메뉴를 열기만 한다(메뉴 항목은 닫힌 메뉴에서도 AX 트리에 있다).
    if args.count < 4 { exit(AXUIElementPerformAction(barItem, kAXPressAction as CFString) == .success ? 0 : 1) }
    func findMenuItem() -> AXUIElement? {
        var target: AXUIElement?
        walk(barItem, maxDepth: 6) { element, _ in
            if stringAttr(element, kAXRoleAttribute as String) == "AXMenuItem", texts(of: element).contains(args[3]) { target = element; return false }
            return true
        }
        return target
    }
    guard let menuItem = findMenuItem() else { exit(1) }
    exit(AXUIElementPerformAction(menuItem, kAXPressAction as CFString) == .success ? 0 : 1)

case "windows":
    let pid = pidArg()
    print(roots(appElement(pid), window: nil).count)
    exit(0)

case "key":
    let pid = pidArg()
    guard args.count >= 3 else { fail("key <pid> <키>") }
    var spec = args[2]
    var flags: CGEventFlags = []
    var progress = true
    while progress {
        progress = false
        for (prefix, flag) in [("cmd-", CGEventFlags.maskCommand), ("shift-", .maskShift), ("opt-", .maskAlternate)] where spec.hasPrefix(prefix) {
            flags.insert(flag); spec.removeFirst(prefix.count); progress = true
        }
    }
    let codes: [String: CGKeyCode] = ["return": 36, "escape": 53, "tab": 48, "up": 126, "down": 125]
    guard let code = codes[spec] else { fail("지원하지 않는 키: \(spec)") }
    // 키 입력은 전역 이벤트로 보내야 SwiftUI 창에 닿는다(postToPid 는 먹히지 않음). 엉뚱한 앱에 글자가 가지 않도록
    // 이 앱을 앞으로 가져온 뒤에도 앞 앱이 이 앱이 아니면 아무것도 보내지 않고 종료 코드 5로 끝낸다.
    if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
        NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateIgnoringOtherApps])
        for _ in 0..<10 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { Thread.sleep(forTimeInterval: 0.1) }
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { exit(5) }
    let source = CGEventSource(stateID: .combinedSessionState)
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { exit(1) }
        event.flags = flags
        event.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.05)
    }
    exit(0)

case "winframes":
    // 앱의 모든 창을 한 줄씩 `n x y 너비 높이`(화면 좌표, 왼쪽 위 원점)로 출력(읽기 전용).
    let pid = pidArg()
    for (index, window) in roots(appElement(pid), window: nil).enumerated() {
        guard let box = frameOf(window) else { continue }
        print(String(format: "%d %.0f %.0f %.0f %.0f", index + 1, box.origin.x, box.origin.y, box.size.width, box.size.height))
    }
    exit(0)

case "winsize", "winmove":
    // winsize <pid> <n> <너비> <높이> : n번째 창의 AXSize 설정. winmove <pid> <n> <x> <y> : AXPosition 설정.
    let pid = pidArg()
    guard args.count >= 5, let number = Int(args[2]), let a = Double(args[3]), let b = Double(args[4]) else { fail("\(command) <pid> <n> <a> <b>") }
    let windows = roots(appElement(pid), window: nil)
    guard number >= 1, number <= windows.count else { exit(1) }
    var value: AXValue?
    if command == "winsize" { var size = CGSize(width: a, height: b); value = AXValueCreate(.cgSize, &size) }
    else { var point = CGPoint(x: a, y: b); value = AXValueCreate(.cgPoint, &point) }
    guard let value else { exit(1) }
    let name = command == "winsize" ? kAXSizeAttribute : kAXPositionAttribute
    exit(AXUIElementSetAttributeValue(windows[number - 1], name as CFString, value) == .success ? 0 : 1)

case "increment", "decrement":
    // 조절 가능 요소(AXIncrement/AXDecrement 동작)를 한 번 누른다.
    let pid = pidArg()
    let query = parseQuery(Array(args.dropFirst(2)))
    guard let element = pickNth(findAll(pid, query), query) else { exit(1) }
    let action = command == "increment" ? kAXIncrementAction : kAXDecrementAction
    guard actions(element).contains(action as String) else { exit(4) }
    exit(AXUIElementPerformAction(element, action as CFString) == .success ? 0 : 1)

case "drag":
    // drag <pid> <x> <y> <dx> <dy> : 화면 좌표 (x,y)에서 (dx,dy)만큼 마우스로 끈다(CGEvent, 펫 끌기처럼 AX 동작이 없는 끌기용).
    // 시작점의 맨 앞 창이 이 앱 것이 아니면 보내지 않고 5. 끝나면 커서를 원래 자리로 되돌린다.
    let pid = pidArg()
    guard args.count >= 6, let x = Double(args[2]), let y = Double(args[3]), let dx = Double(args[4]), let dy = Double(args[5]) else { fail("drag <pid> <x> <y> <dx> <dy>") }
    let start = CGPoint(x: x, y: y)
    guard topWindowOwner(at: start) == pid else { exit(5) }
    let saved = CGEvent(source: nil)?.location
    let source = CGEventSource(stateID: .hidSystemState)
    func post(_ type: CGEventType, _ point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        event.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.03)
    }
    post(.mouseMoved, start)
    post(.leftMouseDown, start)
    let steps = 12
    for step in 1...steps {
        let t = Double(step) / Double(steps)
        post(.leftMouseDragged, CGPoint(x: x + dx * t, y: y + dy * t))
    }
    post(.leftMouseUp, CGPoint(x: x + dx, y: y + dy))
    Thread.sleep(forTimeInterval: 0.2)
    if let saved { CGWarpMouseCursorPosition(saved); CGAssociateMouseAndMouseCursorPosition(1) }
    exit(0)

case "close-window":
    let pid = pidArg()
    guard args.count >= 3, let number = Int(args[2]) else { fail("close-window <pid> <n>") }
    let windows = roots(appElement(pid), window: nil)
    guard number >= 1, number <= windows.count else { exit(1) }
    guard let close = attr(windows[number - 1], kAXCloseButtonAttribute as String) else { exit(1) }
    exit(AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString) == .success ? 0 : 1)

default:
    fail("알 수 없는 명령: \(command)")
}
