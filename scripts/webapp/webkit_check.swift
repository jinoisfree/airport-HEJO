// 사파리 엔진(WKWebView)으로 웹앱의 핵심 흐름을 확인한다. 대역 서버(webapp_server.py --demo)에만 쓴다.
// 사용법: swift webkit_check.swift <주소> <아이디> <비밀번호>
import AppKit
import WebKit

struct Failure: Error { let text: String }

/// 화면에 보이는 요소만 찾는 도우미. 페이지 안에서 돌고 실패하면 null을 준다.
let helpers = """
const visible = (el) => {
  const box = el.getBoundingClientRect();
  return box.width > 0 && box.height > 0 && getComputedStyle(el).visibility !== 'hidden' && !el.closest('[inert]');
};
const all = (id) => [...document.querySelectorAll(`[data-testid="${id}"]`)].filter(visible);
const find = (id, text) => all(id).find((el) => !text || el.innerText.includes(text));
"""

@MainActor
final class Check {
    let view: WKWebView
    private let window: NSWindow

    init() {
        let frame = NSRect(x: 0, y: 0, width: 393, height: 852)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: frame, configuration: configuration)
        // 창이 없거나 화면 밖이면 WebKit이 숨은 페이지로 보고 프레임을 멈추고 타이머를 늦춘다.
        // 완전히 투명하고 클릭이 통과하며 초점을 받지 않는 창에 두면 보이는 페이지처럼 돈다.
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = view
        window.orderFrontRegardless()
    }

    func run(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await view.callAsyncJavaScript(helpers + body, arguments: arguments, in: nil, contentWorld: .page)
    }

    /// `body`가 true를 돌려줄 때까지 되묻는다.
    func until(_ what: String, seconds: Double = 12, _ body: String, _ arguments: [String: Any] = [:]) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            // 페이지가 바뀌는 중이면 실행이 실패할 수 있어 다시 묻는다.
            if let value = try? await run(body, arguments), value as? Bool == true { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let screen = (try? await run("return document.body.innerText")) as? String ?? ""
        throw Failure(text: "\(what)\n--- 화면 글 ---\n\(screen)")
    }

    func shows(_ id: String, _ text: String = "") async throws {
        try await until("\(id) 보임 \(text)", "return Boolean(find(id, text))", ["id": id, "text": text])
    }

    func gone(_ id: String) async throws {
        try await until("\(id) 사라짐", "return !find(id, '')", ["id": id])
    }

    func press(_ id: String, _ text: String = "") async throws {
        try await until("\(id) 누름 \(text)", """
            const el = find(id, text);
            if (!el || el.disabled) return false;
            el.click();
            return true;
            """, ["id": id, "text": text])
    }

    func fill(_ id: String, _ value: String) async throws {
        try await until("\(id) 입력", """
            const el = find(id, '');
            if (!el) return false;
            el.focus();
            el.value = value;
            el.dispatchEvent(new InputEvent('input', {bubbles: true, inputType: 'insertText', data: value}));
            return true;
            """, ["id": id, "value": value])
    }

    func say(_ text: String) async throws {
        try await fill("composer-input", text)
        try await press("composer-send")
        try await shows("message-text", text)
    }

    func step(_ name: String, _ work: () async throws -> Void) async throws {
        do {
            try await work()
            print("PASS \(name)")
        } catch {
            print("FAIL \(name): \((error as? Failure)?.text ?? "\(error)")")
            throw error
        }
    }

    func flow(url: URL, username: String, password: String) async throws {
        try await step("로그인") {
            view.load(URLRequest(url: url))
            try await until("보이는 페이지로 열림(모니터가 꺼져 있거나 잠겨 있으면 안 됨)", "return document.visibilityState === 'visible'")
            try await fill("login-username", username)
            try await fill("login-password", password)
            try await press("login-submit")
            try await gone("login-form")
        }
        try await step("주제 열기와 읽기") {
            try await until("주제 목록", "if (find('topic-search', '')) return true; find('topic-open', '')?.click(); return false")
            try await press("project-item", "랜딩 페이지")
            try await press("topic-item", "주간 계획")
            try await shows("message-text", "이번 주 할 일을 정리했어요.")
            try await until("연결됨", "return find('stream-state', '')?.dataset.state === 'live'")
        }
        try await step("전송과 실시간 답") {
            try await say("진행 상황을 알려 줘")
            // 끝나기 전의 중간 글이 보여야 실시간이다.
            try await until("중간 글", """
                const text = all('message-text').at(-1)?.innerText ?? '';
                return text.includes('읽었어요.') && !text.includes('됐어요.');
                """)
            try await shows("message-text", "하나씩 답하는 중이에요. 다 됐어요.")
        }
        try await step("승인") {
            try await say("허락이 필요한 일을 해 줘")
            try await shows("approval-card", "rm -rf ./build")
            try await press("approval-allow_once")
            try await gone("approval-card")
            try await shows("message-text", "허락을 받아 처리했어요.")
        }
        try await step("스크립트 글은 글자로만 보임") {
            try await say("스크립트가 든 글을 보여 줘")
            try await shows("message-text", "<script>window.__pwned = 1</script>")
            try await shows("message-text", "스크립트 글 끝")
            try await until("실행·삽입 없음", """
                const nodes = [...document.querySelectorAll('#app *')];
                return typeof window.__pwned === 'undefined'
                  && !nodes.some((el) => el.matches('script, img, svg, iframe, a[href]')
                    || el.getAttributeNames().some((name) => name.startsWith('on')));
                """)
        }
        try await step("브라우저 저장소가 비어 있음") {
            try await until("저장소", """
                return localStorage.length === 0 && sessionStorage.length === 0 && document.cookie === ''
                  && (await indexedDB.databases()).length === 0;
                """)
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count == 4, let url = URL(string: arguments[1]), url.host == "127.0.0.1" else {
    print("사용법: swift webkit_check.swift <127.0.0.1 주소> <아이디> <비밀번호>")
    exit(2)
}
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)  // Dock에 나타나지 않고 앞으로 나오지 않는다
DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
    print("FAIL 1분 안에 끝나지 않음")
    exit(1)
}
Task { @MainActor in
    let check = Check()
    do {
        try await check.flow(url: url, username: arguments[2], password: arguments[3])
        print("PASS 전체")
        exit(0)
    } catch {
        print("FAIL 전체")
        exit(1)
    }
}
app.run()
