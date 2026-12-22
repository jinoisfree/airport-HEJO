// 통화 엔진의 조각(주소 규칙, 파일 읽기, 메시지 변환, 권한, 패널 자리). 웹 보기와 화면 없이 돈다.
import AppKit
import AVFoundation
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@Suite("통화 엔진 조각") @MainActor
struct VoiceEnginePartsTests {
    // MARK: 주소와 파일

    // 규칙: 정해진 파일 이름만 읽는다. 상위 폴더 이동·퍼센트 인코딩·다른 호스트·다른 스킴은 거절한다.
    @Test func onlyListedAddressesAreReadable() throws {
        for path in ["call.html", "bridge.js", "hermes/voice-live.js", "shim/client.js"] {
            #expect(VoicePage.path(for: try #require(URL(string: "hejo-voice://app/" + path))) == path)
        }
        let refused = [
            "hejo-voice://app/", "hejo-voice://app/other.html", "hejo-voice://app/hermes/NOTICE.txt", "hejo-voice://app/hermes/call.html",
            "hejo-voice://app/../Pet/doze.js", "hejo-voice://app/hermes/../bridge.js", "hejo-voice://app/%2e%2e/bridge.js",
            "hejo-voice://app/hermes%2Fvoice-live.js", "hejo-voice://app/bridge%2ejs", "hejo-voice://app//bridge.js",
            "hejo-voice://app/other/bridge.js", "hejo-voice://app/hermes/shim/client.js", "hejo-voice://app/bridge.js?x=1",
            "hejo-voice://app/bridge.js#x", "hejo-voice://app/bridge.js%0A", "hejo-voice://other/bridge.js", "hejo-voice://app:1/bridge.js",
            "hejo-voice://user@app/bridge.js", "hejo-voice:/bridge.js", "https://app/bridge.js", "file:///app/bridge.js",
        ]
        for address in refused {
            #expect(VoicePage.path(for: try #require(URL(string: address))) == nil, "\(address)")
        }
    }

    // 규칙: 앱 리소스에서 읽는다. 심볼릭 링크는 파일이든 폴더든 열지 않고, 폴더·없는 파일은 읽지 않는다.
    @Test func filesComeFromTheFolderWithoutLinks() throws {
        #expect(VoicePageFiles.bundled.read("hermes/voice-live.js")?.isEmpty == false)
        #expect(VoicePageFiles.bundled.read("shim/client.js")?.isEmpty == false)
        #expect(VoicePageFiles.bundled.read("missing.js") == nil)

        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("voice-files-" + UUID().uuidString)
        defer { try? manager.removeItem(at: base) }
        let root = base.appendingPathComponent("Voice"), outside = base.appendingPathComponent("outside")
        for folder in [root.appendingPathComponent("hermes"), root.appendingPathComponent("folder.js"), outside] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("ok".utf8).write(to: root.appendingPathComponent("hermes/a.js"))
        try Data("secret".utf8).write(to: outside.appendingPathComponent("a.js"))
        try manager.createSymbolicLink(at: root.appendingPathComponent("link.js"), withDestinationURL: outside.appendingPathComponent("a.js"))
        try manager.createSymbolicLink(at: root.appendingPathComponent("shim"), withDestinationURL: outside)
        #expect(VoicePageFiles.read("hermes/a.js", in: root) == Data("ok".utf8))
        #expect(VoicePageFiles.read("link.js", in: root) == nil)
        #expect(VoicePageFiles.read("shim/a.js", in: root) == nil)
        #expect(VoicePageFiles.read("folder.js", in: root) == nil)
    }

    // MARK: 메시지

    // 규칙: 앱의 명령은 약속한 이름과 값으로만 나간다. 모르는 활동 이름은 싣지 않는다.
    @Test func commandsBecomeContractObjects() {
        let cases: [(VoiceEngineCommand, NSDictionary)] = [
            (.start(greeting: true, history: [VoiceHistoryItem(role: .user, text: "가")]),
             ["type": "start", "greeting": true, "history": [["role": "user", "text": "가"]]]),
            (.mute(true), ["type": "mute", "on": true]), (.deepNext(false), ["type": "deepNext", "on": false]),
            (.stopSpeaking, ["type": "stopSpeaking"]), (.cancelTurn, ["type": "cancelTurn"]), (.end, ["type": "end"]),
            (.attention(open: true), ["type": "attention", "open": true]),
            (.turn(VoiceTurnUpdate(id: "t1", state: .running, text: "답", activity: "tool")),
             ["type": "turn", "id": "t1", "state": "running", "text": "답", "activity": "tool"]),
            (.turn(VoiceTurnUpdate(id: "t1", state: .done, text: "답", activity: "비밀 도구")),
             ["type": "turn", "id": "t1", "state": "done", "text": "답"]),
        ]
        for (command, expected) in cases { #expect(VoiceBridgeCodec.body(for: command) as NSDictionary == expected) }
    }

    // 규칙: 표의 메시지를 모두 읽는다. SDP는 끝의 CRLF까지 그대로다.
    @Test func contractMessagesAreRead() {
        let cases: [([String: Any], VoiceEngineMessage)] = [
            (["type": "session", "sdp": "v=0\r\n", "history": [["role": "assistant", "text": "나"]]],
             .session(sdp: "v=0\r\n", history: [VoiceHistoryItem(role: .assistant, text: "나")])),
            (["type": "delegate", "prompt": "날씨", "context": "", "route": "deep", "action": "replace"],
             .delegate(prompt: "날씨", context: "", route: .deep, action: .replace)),
            (["type": "cancel", "turnId": "t1"], .cancel(turnID: "t1")),
            (["type": "phase", "name": "asking", "deep": false], .phase(name: "asking", deep: false)),
            (["type": "muted", "on": true], .muted(true)),
            (["type": "caption", "role": "user", "text": "말", "final": true], .caption(VoiceCaption(role: .user, text: "말", final: true))),
            (["type": "ended", "reason": "voice"], .ended(reason: .voice, code: nil)),
            (["type": "ended", "reason": "error", "code": "quota"], .ended(reason: .error, code: "quota")),
            (["type": "ended", "reason": "error", "code": "오류 원문!"], .ended(reason: .error, code: nil)),
        ]
        for (body, expected) in cases { #expect(VoiceBridgeCodec.message(from: body) == expected) }
    }

    // 규칙: 모르는 종류, 틀린 형, 지나치게 큰 값은 버린다.
    @Test func malformedMessagesAreDropped() {
        let big = String(repeating: "가", count: VoiceBridgeCodec.maxTextBytes / 3 + 1)
        let item: [String: Any] = ["role": "user", "text": "가"]
        let bodies: [Any] = [
            "session", 1, [Any](), ["type": 1], ["type": "open"], [String: Any](),
            ["type": "session", "sdp": "", "history": [Any]()], ["type": "session", "sdp": "v=0"], ["type": "session", "sdp": 1, "history": [Any]()],
            ["type": "session", "sdp": String(repeating: "a", count: VoiceBridgeCodec.maxSDPBytes + 1), "history": [Any]()],
            ["type": "session", "sdp": "v=0", "history": [["role": "system", "text": "가"]]],
            ["type": "session", "sdp": "v=0", "history": Array(repeating: item, count: VoiceBridgeCodec.maxHistoryItems + 1)],
            ["type": "delegate", "prompt": "가", "context": "", "route": "other", "action": "new"],
            ["type": "delegate", "prompt": "가", "context": "", "route": "fast", "action": "other"],
            ["type": "delegate", "prompt": "", "context": "", "route": "fast", "action": "new"],
            ["type": "delegate", "prompt": big, "context": "", "route": "fast", "action": "new"],
            ["type": "cancel", "turnId": ""], ["type": "cancel", "turnId": String(repeating: "t", count: VoiceBridgeCodec.maxNameBytes + 1)],
            ["type": "phase", "name": "idle", "deep": false], ["type": "phase", "name": "listening", "deep": 1],
            ["type": "muted", "on": "true"], ["type": "caption", "role": "user", "text": big, "final": true],
            ["type": "caption", "role": "user", "text": "가"], ["type": "ended", "reason": "other"],
        ]
        for body in bodies { #expect(VoiceBridgeCodec.message(from: body) == nil, "\(String(describing: body).prefix(80))") }
        #expect(VoiceBridgeCodec.refusal(for: ["type": "session"]) as NSDictionary == ["ok": false, "code": "start_failed"])
        #expect(VoiceBridgeCodec.refusal(for: ["type": "delegate"]) as NSDictionary == ["error": "invalid_request"])
        #expect(VoiceBridgeCodec.refusal(for: 1).isEmpty)
    }

    // 규칙: 답은 메시지 종류에 맞는 모양으로만 나가고, 맞지 않으면 거절이 된다.
    @Test func repliesMatchTheirMessage() {
        let session = VoiceEngineMessage.session(sdp: "v=0", history: [])
        let delegate = VoiceEngineMessage.delegate(prompt: "가", context: "", route: .fast, action: .new)
        let cases: [(VoiceEngineMessage, VoiceEngineReply, NSDictionary)] = [
            (session, .session(sdp: "a\r\n", protocol: "p"), ["ok": true, "transport": ["type": "answer", "sdp": "a\r\n"], "protocol": "p"]),
            (session, .refused(code: "quota"), ["ok": false, "code": "quota"]), (session, .none, ["ok": false, "code": "start_failed"]),
            (delegate, .turn(id: "t1"), ["turnId": "t1"]), (delegate, .refused(code: "busy"), ["error": "busy"]),
            (delegate, .session(sdp: "a", protocol: "p"), ["error": "invalid_request"]),
            (.muted(true), .refused(code: "x"), [:]), (.muted(true), .session(sdp: "a", protocol: "p"), [:]),
        ]
        for (message, reply, expected) in cases { #expect(VoiceBridgeCodec.body(for: reply, to: message) as NSDictionary == expected) }
    }

    // MARK: 권한과 패널

    // 규칙: 아직 묻지 않았을 때만 묻는다. 거부·제한이면 묻지 않고 막는다.
    @Test func microphoneIsAskedOnlyOnce() async {
        for (status, answer, allowed, asks) in [
            (AVAuthorizationStatus.authorized, false, true, 0), (.denied, true, false, 0), (.restricted, true, false, 0),
            (.notDetermined, true, true, 1), (.notDetermined, false, false, 1),
        ] {
            var asked = 0
            let access = VoiceMicrophoneAccess(status: { status }, request: { asked += 1; return answer })
            #expect(await access.isAllowed() == allowed)
            #expect(asked == asks)
        }
    }

    // 규칙: 패널은 1×1이고 클릭과 포커스를 받지 않으며 모든 Space와 전체 화면 위에 있다.
    @Test func panelStaysOutOfTheWay() {
        let panel = VoiceEnginePanel(content: NSView())
        defer { panel.close() }
        #expect(panel.frame.size == CGSize(width: 1, height: 1))
        #expect(!panel.canBecomeKey && !panel.canBecomeMain && panel.ignoresMouseEvents)
        #expect(panel.styleMask.contains(.nonactivatingPanel) && !panel.hidesOnDeactivate && !panel.canHide)
        #expect(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
        #expect(panel.level.rawValue > NSWindow.Level.popUpMenu.rawValue)
    }

    // 규칙: 화면 배치가 바뀌면 보이는 화면 안으로 옮기고, 이미 안이면 그대로 둔다. 화면이 없으면 옮기지 않는다.
    @Test func panelOriginStaysOnAScreen() {
        let first = CGRect(x: 0, y: 0, width: 1000, height: 800), second = CGRect(x: -1200, y: 100, width: 1200, height: 900)
        let inSecond = CGRect(x: -1196, y: 104, width: 1, height: 1)
        #expect(VoiceEnginePanel.origin(keeping: nil, screens: [first, second]) == CGPoint(x: 4, y: 4))
        #expect(VoiceEnginePanel.origin(keeping: inSecond, screens: [first, second]) == inSecond.origin)
        #expect(VoiceEnginePanel.origin(keeping: inSecond, screens: [first]) == CGPoint(x: 4, y: 4))
        #expect(VoiceEnginePanel.origin(keeping: inSecond, screens: [second.offsetBy(dx: 0, dy: 500)]) == CGPoint(x: -1196, y: 604))
        #expect(VoiceEnginePanel.origin(keeping: inSecond, screens: []) == nil)
    }

    // MARK: 제품 소스

    // 규칙: 음성 제품 소스에 가짜 장치 설정이 없고, 엔진에는 비공개 API를 부르는 길이 없다.
    @Test func productSourceUsesNoPrivateCalls() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        root.appendPathComponent("Sources/HejoApp/Voice")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.contains { $0.lastPathComponent == "WebVoiceEngine.swift" })
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let routes = ["NSSelectorFromString", "Selector((", "perform(", "setValue(", "value(forKey", "unsafeBitCast", "dlsym"]
            for name in ["_setMock", "MockCapture"] + (file.path.contains("/Voice/Engine/") ? routes : []) {
                #expect(!source.contains(name), "\(file.lastPathComponent): \(name)")
            }
        }
    }
}
