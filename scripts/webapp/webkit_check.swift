// 사파리 엔진(WKWebView)으로 웹앱의 핵심 흐름을 확인한다. check-webkit.sh가 띄운 대역 서버에만 쓴다.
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

/// 웹앱보다 먼저 돌며 화면에 드러나지 않는 오류를 모은다.
let recorder = """
window.__problems = [];
{
  const note = (kind, text) => window.__problems.push(`${kind}: ${text}`);
  window.addEventListener('error', (event) => note('오류', event.message || event.target?.src || event.target?.href), true);
  window.addEventListener('unhandledrejection', (event) => note('처리하지 않은 거절', event.reason?.stack || event.reason));
  document.addEventListener('securitypolicyviolation', (event) => note('CSP 위반', `${event.violatedDirective} ${event.blockedURI}`));
  for (const name of ['error', 'warn']) console[name] = (...items) => note(`console.${name}`, items.join(' '));
}
"""

/// 이 맥의 WKWebView에는 PushManager만 없다. 셋 다 없는 브라우저를 흉내 낸다.
let withoutPush = """
delete Navigator.prototype.serviceWorker;
delete window.PushManager;
delete window.Notification;
"""

@MainActor
final class Check {
    let view: WKWebView
    private let window: NSWindow

    init(scripts: [String]) {
        let frame = NSRect(x: 0, y: 0, width: 393, height: 852)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        for script in scripts {
            configuration.userContentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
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

    func close() {
        window.contentView = nil
        window.close()
    }

    // MARK: 도구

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
        let problems = (try? await run("return window.__problems")) as? [String] ?? []
        throw Failure(text: "\(what)\n--- 화면 글 ---\n\(screen)\n--- 화면 오류 ---\n\(problems.joined(separator: "\n"))")
    }

    /// `body`가 돌려준 목록이 지금 바로 비어 있어야 한다. 있으면 무엇인지 적는다.
    func none(_ what: String, _ body: String) async throws {
        guard let found = try await run(body) as? [String] else { throw Failure(text: "\(what): 확인하지 못함") }
        if !found.isEmpty { throw Failure(text: "\(what)\n\(found.prefix(5).joined(separator: "\n"))") }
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
            if (!el?.matches('button:enabled')) return false;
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

    func sheet(_ name: String) async throws {
        try await until("\(name) 창 열림", "return all('sheet').some((el) => el.dataset.name === name)", ["name": name])
    }

    func closeSheet() async throws {
        try await press("sheet-close")
        try await gone("sheet")
    }

    /// 머리를 눌러 서랍을 열고, 다 나올 때까지 기다린다. 뒤의 대화는 막힌다.
    func openDrawer() async throws {
        try await press("header-open")
        try await until("서랍이 다 열림", "return Math.abs(find('drawer', '')?.getBoundingClientRect().left ?? 1) < 0.5")
        try await gone("composer-input")
    }

    /// 서랍의 바깥을 눌러 닫는다. 초점은 서랍을 연 단추로 돌아간다.
    func closeDrawer() async throws {
        try await until("서랍 바깥 누름", """
            const shade = find('drawer-shade', '');
            shade?.click();
            return Boolean(shade);
            """)
        try await until("서랍이 다 닫힘", "return !document.querySelector('.drawer[data-shown]')")
        try await shows("composer-input")
        try await until("연 단추로 초점이 돌아감", "return document.activeElement === find('header-open', '')")
    }

    /// 서랍에서 프로젝트로 들어가 주제를 연다.
    func openTopic(_ title: String, in project: String) async throws {
        try await openDrawer()
        try await press("project-item", project)
        try await shows("drawer-back")
        try await press("topic-item", title)
        try await gone("drawer")
        try await shows("topic-title", title)
        try await shows("composer-input")
    }

    /// 지난 글을 읽거나 서랍을 여닫아도 머리의 높이, 대화의 스크롤 자리와 높이, 글의 자리는 그대로다.
    func headStays() async throws {
        let tools = """
            const scroller = document.querySelector('.chat-scroll');
            const spot = () => [scroller.scrollTop, scroller.scrollHeight, scroller.clientHeight, all('message').at(-1).getBoundingClientRect().top, headHeight()];
            const headHeight = () => find('header-open', '').getBoundingClientRect().height;
            const moved = () => {
              const now = spot();
              return window.__spot.flatMap((before, index) => (Math.abs(now[index] - before) < 0.01 ? [] : [`${['스크롤 자리', '글 높이', '보이는 높이', '마지막 글의 자리', '머리의 높이'][index]} ${before} → ${now[index]}`]));
            };

            """
        try await gone("composer-stop")
        for _ in 0..<4 {
            let isLong = try await run(tools + "return scroller.scrollHeight - scroller.clientHeight > 260") as? Bool
            if isLong == true { break }
            try await say("이어서 알려 줘")
            try await gone("composer-stop")
        }
        try await until("맨 아래에서 멈춤", tools + """
            if (scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop > 1) return false;
            // 새 글이 밀려 올라오는 동안 재면 자리가 달라진다.
            if (scroller.getAnimations({subtree: true}).some(({effect}) => effect.getComputedTiming().endTime !== Infinity)) return false;
            window.__head = headHeight();
            return true;
            """)
        try await until("지난 글로 올림", tools + """
            scroller.scrollTop = Math.round(scroller.scrollHeight - scroller.clientHeight - 200);
            window.__spot = spot();
            return true;
            """)
        try await until("머리의 높이가 그대로임", tools + "return headHeight() === window.__head")
        try await openDrawer()
        try await closeDrawer()
        try await none("서랍을 여닫으며 움직인 것", tools + "return moved()")
        try await slideTopics()
        try await none("오른쪽 서랍을 여닫으며 움직인 것", tools + "return moved()")
    }

    /// 대화를 왼쪽으로 밀면 오른쪽에서 지금 프로젝트의 주제가 나온다. 손가락 대신 같은 포인터 이벤트를 보낸다.
    func slideTopics() async throws {
        _ = try await run("""
            const target = document.querySelector('.chat-scroll');
            for (const [type, clientX] of [['pointerdown', 340], ['pointermove', 320], ['pointermove', 60], ['pointerup', 60]]) {
              target.dispatchEvent(new PointerEvent(type, {bubbles: true, cancelable: true, isPrimary: true, pointerId: 7, pointerType: 'touch', button: 0, clientX, clientY: 400}));
            }
            return true;
            """)
        try await until("오른쪽 서랍이 다 열림", """
            const panel = document.querySelector('.drawer[data-side="right"][data-open] > .drawer-panel');
            return panel !== null && Math.abs(panel.getBoundingClientRect().right - innerWidth) < 0.5;
            """)
        try await shows("topic-item")
        try await none("오른쪽 서랍에 없어야 하는 것", "return ['project-item', 'drawer-search', 'drawer-back', 'drawer-account'].filter((id) => find(id, ''))")
        try await closeDrawer()
    }

    /// 믿을 수 없는 글이 실행되거나 요소로 끼어들지 않았다. SVG는 index.html의 아이콘과 내용이 똑같은 것만 된다.
    func nothingInjected() async throws {
        try await none("실행되거나 끼어든 것", """
            const icons = document.getElementById('icons').content;
            const isIcon = (svg) => [...icons.children].some((icon) => icon.dataset.icon === svg.dataset.icon && icon.innerHTML === svg.innerHTML);
            const untrusted = '[data-testid="message-text"], [data-testid="approval-card"] pre, [data-testid="artifact-body"]';
            const isBad = (el) => el.matches('script, img, iframe, object, embed, [src], a[href]')
              || (el.matches('svg') && (!isIcon(el) || el.closest(untrusted)))
              || el.getAttributeNames().some((name) => name.startsWith('on'));
            const found = [...document.querySelectorAll('#app *')].filter(isBad).map((el) => el.outerHTML);
            return typeof window.__pwned === 'undefined' ? found : ['글 속 스크립트가 실행됨', ...found];
            """)
    }

    func noProblems() async throws {
        try await none("화면 오류", "return window.__problems")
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

    // MARK: 흐름

    func signIn(url: URL, username: String, password: String) async throws {
        view.load(URLRequest(url: url))
        try await until("보이는 페이지로 열림(모니터가 꺼져 있거나 잠겨 있으면 안 됨)", "return document.visibilityState === 'visible'")
        try await fill("login-username", username)
        try await fill("login-password", password)
        try await press("login-submit")
        try await gone("login-form")
    }

    /// 아무것도 누르지 않아도 헤드 프로젝트의 첫 주제가 열려 있다.
    func opensHeadTopic() async throws {
        try await shows("header-open", "오늘 할 일")
        try await shows("topic-title", "오늘 할 일")
        try await shows("composer-input")
        try await until("헤드에게 보내는 입력칸", "return find('composer-input', '').placeholder.includes('Hermes')")
        try await until("연결됨", "return find('stream-state', '')?.dataset.state === 'live'")
        try await none("저절로 열린 창", "return [...all('sheet').map((el) => el.dataset.name), ...all('drawer').map(() => '서랍')]")
    }

    func flow(url: URL, username: String, password: String) async throws {
        try await step("로그인") {
            try await signIn(url: url, username: username, password: password)
        }
        try await step("헤드 프로젝트의 첫 주제가 저절로 열림") {
            try await opensHeadTopic()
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
        try await step("서랍 여닫기와 최근 대화") {
            try await openDrawer()
            try await shows("topic-item", "오늘 할 일")
            try await shows("topic-item", "주간 계획")
            try await shows("project-item", "랜딩 페이지")
            try await closeDrawer()
            try await shows("topic-title", "오늘 할 일")
        }
        try await step("서랍에서 다른 프로젝트의 주제 열기") {
            // 프로젝트에 들어가기만 하면 보던 대화가 그대로다.
            try await openDrawer()
            try await press("project-item", "랜딩 페이지")
            try await shows("drawer-back")
            try await shows("topic-item", "헤드라인 후보")
            try await closeDrawer()
            try await shows("topic-title", "오늘 할 일")

            try await openTopic("주간 계획", in: "랜딩 페이지")
            try await shows("stream-state", "랜딩 페이지")
            try await shows("message-text", "이번 주 할 일을 정리했어요.")
        }
        try await step("승인") {
            try await say("허락이 필요한 일을 해 줘")
            try await shows("approval-card", "rm -rf ./build")
            // 카드가 나타난 뒤 0.4초 동안은 잘못 누름을 막으려고 누름을 받지 않는다.
            try await Task.sleep(nanoseconds: 600_000_000)
            try await press("approval-allow_once")
            try await gone("approval-card")
            try await shows("message-text", "허락을 받아 처리했어요.")
        }
        try await step("결과물 보기") {
            try await say("결과물을 만들어 줘")
            try await press("artifact-chip", "여행 일정")
            try await shows("artifact-view", "여행 일정")
            try await shows("artifact-body", "해변 산책")
            try await press("artifact-close")
            try await gone("artifact-view")
            // 웹페이지는 실행하지 않고 원문 글자로 보인다.
            try await press("artifact-chip", "요금 화면")
            try await shows("artifact-body", "<script>window.__pwned = 5</script>")
            try await nothingInjected()
            try await press("artifact-close")
            try await gone("artifact-view")
            try await shows("composer-input")
        }
        try await step("스크립트 글은 글자로만 보임") {
            try await say("스크립트가 든 글을 보여 줘")
            try await shows("message-text", "<script>window.__pwned = 1</script>")
            try await shows("message-text", "스크립트 글 끝")
            try await nothingInjected()
        }
        try await step("지난 글을 읽어도 머리와 대화의 자리가 그대로임") {
            try await headStays()
        }
        try await step("브라우저 저장소가 비어 있음") {
            try await none("저장소에 남은 것", """
                const counts = {
                  localStorage: localStorage.length, sessionStorage: sessionStorage.length, cookie: document.cookie.length,
                  indexedDB: (await indexedDB.databases()).length, caches: (await caches.keys()).length,
                  serviceWorker: (await navigator.serviceWorker.getRegistrations()).length,
                };
                return Object.entries(counts).filter(([, count]) => count > 0).map(([name, count]) => `${name} ${count}`);
                """)
        }
        try await step("서랍에서 로그아웃") {
            try await fill("composer-input", "보내지 않은 글")
            try await openDrawer()
            try await press("drawer-account")
            try await press("logout")
            try await shows("login-form")
            try await until("이전 대화와 쓰던 글이 지워짐", seconds: 2, """
                const app = document.getElementById('app');
                const written = [...app.querySelectorAll('input, textarea')].map((el) => el.value);
                const left = [app.textContent, ...written].join(' ');
                return !['오늘 할 일', '주간 계획', '진행 상황을 알려 줘', '보내지 않은 글'].some((text) => left.includes(text));
                """)
            let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
            let sessions = cookies.filter { $0.name.contains("hermes_session") }
            if !sessions.isEmpty { throw Failure(text: "로그인 쿠키가 남음") }
        }
        try await step("화면 오류 없음") {
            try await noProblems()
        }
    }

    func flowWithoutPush(url: URL, username: String, password: String) async throws {
        try await step("서비스 워커와 푸시가 없는 브라우저") {
            try await signIn(url: url, username: username, password: password)
            try await none("없어야 하는 기능", """
                return [['serviceWorker', navigator], ['PushManager', window], ['Notification', window]]
                  .filter(([name, owner]) => name in owner).map(([name]) => name);
                """)
            try await opensHeadTopic()
            try await openDrawer()
            try await press("drawer-notify")
            try await sheet("notify")
            try await shows("notify-state")
            // 다른 기기의 알림은 알림을 쓸 수 없는 브라우저에서도 끌 수 있어야 한다.
            try await shows("notify-disable-all")
            try await closeSheet()
            try await closeDrawer()
            try await noProblems()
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
DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
    print("FAIL 2분 안에 끝나지 않음")
    exit(1)
}
Task { @MainActor in
    do {
        let check = Check(scripts: [recorder])
        try await check.flow(url: url, username: arguments[2], password: arguments[3])
        check.close()
        let bare = Check(scripts: [recorder, withoutPush])
        try await bare.flowWithoutPush(url: url, username: arguments[2], password: arguments[3])
        print("PASS 전체")
        exit(0)
    } catch {
        print("FAIL 전체")
        exit(1)
    }
}
app.run()
