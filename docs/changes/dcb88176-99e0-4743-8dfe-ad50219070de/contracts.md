# 갈래 사이의 약속 (v3, 2026-12-23)

`design.md`가 정하지 않은 이름과 모양을 여기서 고정한다. 갈래는 이 문서에 없는 이름을 다른 갈래가 만들 것이라고 가정하지 않는다. 함수 모양과 이름이 다른 문서와 다르면 이 문서가 앞선다. 부족하면 멈추고 통합 담당에게 알린다. 통합 담당은 기반 단계에서 `api.js`, `dom.js`, `ui.js`, `views/sheet.js`, `main.js`, `index.html`, `base.css`, `testids.json`을 먼저 만들므로 갈래는 그 실제 코드를 읽고 시작한다.

## 1. 화면 모듈의 공개 함수

`deps`는 design 2절. 따로 적지 않은 것은 `destroy` 함수를 돌려준다.

| 갈래 | 함수 | 붙는 곳 |
| --- | --- | --- |
| HDR | `mountHeader({column, call}, deps)`(`call`은 VUI가 채우는 `#callbutton`), `counts.js`의 `topicSummary(state) → {topics, running, waiting, runningCount, waitingCount, elsewhere}`. 끝까지 읽기 전의 `runningCount`는 `null` | `#headcol` |
| OFP | `mountOffice(root, deps)` | `#office` |
| VUI | `mountCallButton(root, deps)`, `mountVoiceBar(root, deps)`, `sheets` | `#callbutton`, `#voicebar` |
| HED | `mountChatHead(root, deps)`, `sheets`. `copytext.js`의 `conversationText({topic, messages, nameOf}) → string`, `copyConversation(deps, topicId) → Promise<{ok, count, error}>`(누름 처리 안에서 동기로 클립보드 쓰기를 시작한다) | `#chathead` |
| LST | `mountChat(root, deps)` | `#chat` |
| ROW | `createRow(message, deps) → {node, pieces, update(message, context), destroy()}`. `markdown.js`의 기존 공개 함수는 이름과 모양을 유지한다 | LST가 부른다 |
| APR | `mountApprovals(root, deps)` | `#approvals` |
| SEC | `mountSecure(root, deps)` | `#secure` |
| SCR | `sheets`(`securescreen`) | `#sheet` |
| CMP | `mountComposer(root, deps) → {destroy, focus, insert, setText, text}` | `#composer` |
| ATT | `mountStrip(root, deps, readKey) → {pick(), destroy()}`. `readKey() → draftKey`. 숨은 파일 고르기 칸을 가지며 `pick()`은 누름 처리 안에서 부른다. `sheets`(`photo`) | CMP와 NEW가 부른다 |
| SET | `mountSettingChips(root, deps, read)`. `read() → {topicId, profile}|null`, `sheets` | CMP가 부른다 |
| CMD | `createMenu(anchor, options)`(design 4절), `sheets`(`help`, `skills`) | CMP와 NEW가 부른다 |
| PRJ, TOP, NEW | `sheets` | `#sheet` |
| PCL | `mountBanner(root, deps)`, `sheets`(`notify`) | `#banner`. `state.toast`도 여기서 그린다 |

`main.js`는 각 `sheets`를 합쳐 `mountSheet(root, deps, sheets)`에 넘긴다. 창 부품은 `sheet`, `sheet-grip`, `sheet-close`를 만들고 `ui.confirm`의 창도 그린다.

**session에 더하는 것.** design 4절 외에 `onBeforeLogout(fn) → off`가 있다. `fn`은 쿠키가 아직 살아 있을 때 불리고 Promise를 돌려줄 수 있으며, 전체를 3초까지만 기다린 뒤 로그아웃한다. 알림 등록 해제가 쓴다.

**기반 코드가 정한 것(실제 코드가 원본이다. 갈래는 `main.js`, `ui.js`, `views/sheet.js`, `contract.js`, `api.js`, `base.css`를 읽고 시작한다).**

- 동작 모듈의 `create*`는 모두 `main.js`의 `tools` = `{api, store, session, ui, window, now, newId, random(bytes), timers: {set(fn, ms) → id, clear(id)}}`를 받는다. 더 받는 것: `createOutbox`는 `onUnauthorized`, `createStarts`는 `attach`, `createVoice`는 `loadEngine`. `createCommands`만 `{deps}`를 받는다. `createSession`은 `{api, store, createEventStream}`만 받는다. `deps`는 `tools`에 동작 모듈들을 더한 한 객체이고 `deps.composer`는 입력창을 붙인 뒤 채워지므로 쓸 때 읽는다.
- `views/office.js`가 `createOfficePlayer`를 직접 부른다. `main.js`는 `mountOffice(root, deps)`만 부른다.
- `ui`에는 `open close toast confirm` 외에 `answer(boolean)`(확인 창), `canClose()`, `onChange(fn)`이 있다. `ui.close()`는 언제나 닫고, 사용자의 닫기(×, 끌기, 바깥, Esc)는 그 창의 `canClose`가 거짓이면 닫지 않고 안내한다. 다른 모듈이 사용자의 창을 바꿀 때는 `ui.canClose()`를 먼저 본다.
- 창의 `sheets` 항목은 `{title: 글자|(arg, deps) → 글자, kind, head?: false, mount(body, arg, deps) → cleanup, canClose?, onBlocked?}`다. `canClose`가 거짓일 때 사용자가 닫으려 하면 `onBlocked(deps, arg)`를 부르고, 없으면 "아직 처리 중이에요"를 보인다. `head: false`면 머리(제목·`sheet-close`)가 없으므로 닫는 버튼을 스스로 둔다. `cleanup`은 듣기·타이머만 끊는다. DOM은 닫히는 움직임이 끝난 뒤 창 부품이 치운다. 초점은 창에 간다. 입력칸에 바로 초점을 두려면 `mount` 안에서 `focus()`를 부른다. `arg`는 연 뒤 바뀌지 않으며, 창 안에서 다른 창으로 갈 때는 `ui.open`을 그대로 부른다.
- `popover`는 누른 버튼 옆에 폭 320으로 뜨고, 버튼을 모르면(명령으로 연 경우) 아래쪽 가운데에 뜬다.
- `store.subscribe`의 알림은 다음 프레임에 한 번 온다. 화면은 자기가 쓰는 가지의 참조가 바뀌었을 때만 그린다.
- `#card`와 창은 카드 색(`--card`, `--card-ink`, `--card-dim`), `#header`는 바탕 색(`--ink`, `--dim`, `--room`, `--line`)이다. 새 변수: `--bar --press --ticket --stamp --stamp-opacity --track --arc --voice --board --board-tile --board-ink --board-amber --board-green --board-blue --board-dim --board-error`.
- `#cards`, `#voicebar`, `#composer`는 `#dock` 안에서 대화 위에 뜬다. 세 요소와 그 조상에 `transform`·`filter`·`backdrop-filter`를 걸지 않는다. 가린 높이는 `#card`의 `--dock`과 `views/chat.js`의 `dockHeight()`로 읽는다.
- `#cards`는 `#card` 높이의 55%까지만 쓰고 넘으면 안에서 스크롤한다. 키보드가 열리면 `#header`가 사라진다.
- **시험용 이름은 `testid:` 자리에 글자 그대로 적는다**(`testid: isOn ? 'a' : 'b'`는 되고, 변수로 넘기거나 `dataset.testid = …`는 안 된다). 템플릿은 `approval-${choice}` 하나뿐이다. 정적 시험이 이 자리의 글자를 모은다.
- `store.js`의 `waitingCount(state)`는 `views/artifact.js`가 쓰므로 이름과 모양을 유지한다.

**CSS.** 갈래의 클래스는 `<모듈>-`로 시작한다. 함께 쓰는 클래스는 `base.css`의 `btn btn-primary btn-icon btn-danger btn-close dim-text error-text sr-only tone-*`와 새 `press`(누름 반응), `chip`, `tap`(보이는 크기는 두고 누르는 영역만 44px)과 `press-row`(줄·상자의 누름 바탕), `box`(헤더 상자)뿐이다. 맥 색과 크기는 `base.css`의 변수로 쓴다. `.layer`·`.waiting-count`는 `artifact.css`의 것이라 다른 갈래가 쓰지 않는다.

**아이콘.** `icon(name)`의 이름: `airplane archive arrow-down arrow-right attach backspace bad bell bell-off bolt brain check chevron-down chevron-right chevron-up circle circle-filled claude close codex collapse copy cpu file folder globe good hand history hourglass keyboard lock mic mic-off more network-off neutral pencil phone phone-down photo plus question reply retry search send shield shield-check shield-lock shield-off sliders sparkles speaker-off stop trash undo user warning waveform`. 없는 이름이면 오류를 던진다. `icon()`이 만든 요소는 `data-icon`을 가진다. 크기는 글자 크기(1em), 색은 글자색이다. 이름은 되도록 `icon('plus')`처럼 글자 그대로 적는다.

**그림과 SVG.** 지금의 "스크립트 미실행" 시험은 `#app` 안의 `img`·`svg`·`[src]`를 모두 금지한다. 웹앱은 앞으로도 `img`를 쓰지 않고, 직원 사진·첨부 사진·관제실·보안 그림은 모두 `fetch` → `createImageBitmap` → canvas로 그린다. SVG는 아이콘만 예외다. BT1과 CHK의 검사는 `data-icon`이 있고 내용이 `#icons` 템플릿의 같은 이름과 완전히 같은 SVG만 통과시킨다. `message-text`, 허락 카드 본문, `artifact-body` 안의 SVG와 그 밖의 SVG는 지금처럼 0개여야 한다.

**`api.js`에 더하는 함수.** 돌려주는 값은 서버 응답 객체, 실패는 `ApiError`로 기존과 같다. `ApiError`에 `contract: boolean`을 더한다. 본문의 `error`가 객체이고 그 안의 `code`가 문자열일 때만 `true`다(Hermes의 `{error: "session_expired"}`는 `code`가 있어도 `false`). `api.test.mjs`가 두 모양을 확인한다.
`renameTopic(id, title)`, `archiveTopic(id)`, `deleteTopic(id)`, `interrupt(topicId, profiles?)`(통화는 `[헤드]`), `retryDelivery(id)`, `rate(messageId, rating)`, `agentSettings(topicId, profile)`, `putAgentSettings(topicId, profile, body)`, `models(profile)`, `agentConfig(profile)`, `agents()`, `headSkills()`, `context(topicId, profile)`, `compress(topicId, profile)`, `startTopic(projectId, body)`, `createTopic(projectId, body)`, `uploadAttachment(topicId, body)`, `attachment(topicId, id)`, `secureInputs(topicId)`, `submitSecure(id, body, control = null)`, `cancelSecure(id)`, `securePicture(id)`, `secureScreen(id, control)`, `secureScreenInput(id, control, body)`, `headVoice()`, `enableHeadVoice()`, `voiceStatus(profile)`, `voiceSession(profile, body)`, `pushKey()`, `putPush(body)`, `deletePush(body)`, `pushPresence(body)`, `pushTest(body)`, `avatar(profile, version) → Promise<Blob>`. `body`는 계약의 요청 본문 그대로다.

- `submitSecure`의 `control`은 `X-Hejo-Control`로 싣는다. 화면 조작(`screen`)의 완료는 그 카드의 값(design 7절)을 반드시 넘긴다. 빠지면 서버가 언제나 409로 거절한다. `api.test.mjs`가 세 화면 함수의 헤더를 확인한다.
- `pushKey()`는 `{public_key, gate}`를 준다.
- 기존 `send`는 `send(topicId, {text, to, clientMessageId, attachments, mode, voice})`로 넓힌다. `attachments`는 첨부 id 배열이고, 새 칸은 값이 있을 때만 본문에 넣는다. `api.test.mjs`가 각 칸이 본문에 실리는지 확인한다(가짜 `api`를 쓰는 갈래의 시험은 빠진 칸을 찾지 못한다).
- 음성 두 함수는 `?profile=`을 반드시 붙이고 `profile`이 비면 요청하지 않고 오류를 던진다. `voiceSession`은 502의 `detail`에 `(429:`가 있으면 code `voice_quota`, `(401:`·`(403:`이 있거나 상태가 503이면 code `voice_sign_in`인 `ApiError`를 던진다. `detail` 원문은 싣지 않는다. `api.test.mjs`가 네 경우를 확인한다.

## 2. 시험용 이름 (`data-testid`)

원본은 `plugin/tests/webapp/testids.json`(`{이름: {branch, data: []}}`)이며 아래와 같다. 정적 시험은 웹앱 소스가 쓰는 이름의 집합이 이 파일과 정확히 같은지 확인한다. 괄호는 함께 두는 `data-*`다. **굵은 것**은 지금도 있는 이름이라 뜻을 바꾸지 않는다.

| 주인 | 이름 |
| --- | --- |
| 통합 | `sheet`(name) `sheet-grip` `sheet-close` `confirm` `confirm-ok` `confirm-cancel` **`blocked` `blocked-retry` `artifact-view` `artifact-body` `artifact-close` `artifact-retry` `artifact-save` `artifact-save-error` `artifact-pending`** |
| 유지(login.js) | **`logout-retry` `login-form` `login-username` `login-password` `login-submit` `login-error`** |
| HDR | `header-identity` **`stream-state`**(이름 칸 안의 연결 글) `header-elsewhere`(노란 점) `header-running` `header-waiting` **`topic-open` `topic-title`** `header-new` |
| PRJ | **`project-item`**(projectId) `project-stream` `project-reconnect` `project-notify` `project-user` **`logout`** |
| TOP | **`topic-search` `topic-item`**(topicId) **`pending-topic`**(topicId) **`topic-more` `topic-reload`** `topics-empty` `topics-new` |
| NEW | `newtopic` `newtopic-input` `newtopic-recipient`(profile) `newtopic-attach` `newtopic-send` `newtopic-retry` `newtopic-cancel` `newtopic-notice` |
| OFP | `office`(motion, index) `office-canvas` `office-tower` `office-setup` |
| HED | `chathead-code` `chathead-status` `chathead-shield` `chathead-copy` `chathead-menu` `chathead-notice` `topicmenu-rename` `topicmenu-archive` `topicmenu-delete` `rename-input` `rename-save` `rename-error` `shield-guide` |
| LST | **`older` `chat-latest` `chat-reload`** `chat-empty` `chat-connect`(state) `chat-connect-retry` |
| ROW | **`message`**(messageId) **`message-text` `message-state`**(state) `message-copy` `message-avatar` `message-read` `message-voice` `message-deep` `message-activity` `message-cleared` `message-delegation`(topicId) `message-retry` `message-undo` `rate-good` `rate-neutral` `rate-bad` `rate-error` `attachment-chip`(attachmentId) **`artifact-chip`**(artifactId) **`artifact-note`** |
| CMP | **`composer-input` `composer-send`**(mode: send, queue) `composer-stop` `composer-steer`(길게 눌렀을 때 뜨는 "지금 끼워 넣기") `composer-attach` `composer-recall` `composer-notice` **`recipient` `recipient-option`**(profile) **`outbox-item`**(state) **`outbox-retry` `outbox-discard`** |
| ATT | `attach-input`(파일 고르기 칸) `attach-item`(state) `attach-remove` `attach-retry` `attach-error` `photo-view` `photo-error` `photo-retry` |
| SET | `setting-model` `setting-reasoning` `setting-permission` `setting-context` `setting-options` `model-option`(value) `reasoning-option`(value) `permission-option`(value) `context-usage` `context-compress` `setting-notice` `setting-error` |
| CMD | `menu`(kind) `menu-item`(kind, id) `help-item`(id) `skill-item`(id) `skill-empty` |
| APR | `approval-origin`(topicId. "그 대화 보기", `session.selectTopic`으로 연다) **`approval-card`**(pendingId) **`approval-<선택>`** **`payment-guide` `question-card`**(pendingId) **`question-answer`**(qid) **`question-choice`**(qid) **`question-submit` `question-skip` `pending-notice`** |
| SEC | `secure-card`(id, mode) `secure-input` `secure-key`(key) `secure-picture` `secure-submit` `secure-done` `secure-cancel` `secure-open` `secure-notice` |
| SCR | `screen-view`(state) `screen-canvas` `screen-origin` `screen-approve` `screen-text` `screen-send` `screen-key`(key) `screen-done` `screen-close` `screen-error` |
| VUI | `voice-call` `voice-bar`(phase) `voice-caption` `voice-mute` `voice-hangup` `voice-skip`(말 멈추기) `voice-cancel`(답 취소) `voice-deep` `voice-topic` `voice-ended`(reason) `voice-again` `voice-dismiss` `voice-enable` `voice-error` |
| PCL | `notify-state`(state) `notify-enable` `notify-disable` `notify-disable-all` `notify-kind`(kind) `notify-test` `notify-result` `banner`(kind) `banner-open` `banner-close` `toast`(tone) |

없어지는 이름은 둘이다: `list-close`는 `sheet-close`, `pending-count`는 `header-waiting`이 대신한다. BT1은 이 둘과 여는 순서, 1절의 아이콘 예외만 바꾸고 확인하는 내용은 그대로 둔다.

## 3. 브라우저 시험 도구 (TSV가 만들고 BT1·BT2·PRF·CHK가 쓴다)

기존 공개 이름은 모두 유지한다. 주입하는 스크립트는 `goto` 전에 부른다.

```python
# webapp_server.py
MAX_BODY = 24 * 1024 * 1024                       # 16MiB 첨부(base64)를 받는다
ASSET_TYPES[".webp"] = "image/webp"
class WebappServer:
    apple: FakeApple; secure: FakeSecure; voice: FakeVoice      # 만들 때 runtime.push.post를 apple.post로 바꾼다
    def hold(self, method, pattern, *, before=False) -> Hold     # before=True면 라우터에 넘기기 전에 붙잡는다. 브라우저가 연결을 끊어도 release 뒤 처리한다
    def fail(self, method, pattern, status, body, times=1)      # 그 요청에 정한 응답을 준다
    def sent(self, method, pattern) -> list[Any]                # 맞는 요청의 본문을 온 순서대로
# Request에 body: Any를 더한다(JSON을 푼 값, 없으면 None. /auth/password-login은 기록하지 않는다)
    def set_photo(self, profile, png)                           # GET /agents의 avatar_version과 그림 경로
    async def write_answer(self, topic_id, *, chunks=150, per_second=30) -> str   # 답 한 개를 조각으로 흘린다. 메시지 id
    async def restart_push(self, *, new_key=False)              # runtime.push를 닫고(new_key면 열쇠 파일도 지우고) create_push로 새로 만들어 start()한다. post는 다시 apple.post
    async def fill(self, project_id, *, topics=12, messages=200) -> list[str]     # 긴 목록. 주제 id들

class FakeApple:          # 외부로 보내지 않는다. 받은 본문은 이 시험 도구가 직접 푼다(제품의 push/crypto.py를 쓰지 않는다)
    def subscription(self) -> dict                              # {endpoint, p256dh, auth}. 주소는 https://web.push.apple.com/example-…
    sent: list[Sent]                                            # Sent(endpoint, headers, payload: dict)
    def reply(self, status, times=1, retry_after=None)          # status 0은 연결 실패이며 post가 (0, None)을 돌려준다
    async def wait(self, count, timeout=5) -> list[Sent]
    async def post(self, url, headers, body) -> tuple[int, str | None]

class FakeSecure:         # /topics/{id}/secure-inputs와 /secure-inputs/* 를 계약 모양으로 대신 답한다.
                          # screen은 첫 GET의 X-Hejo-Control을 기억하고, 없거나 다른 값의 GET·POST·완료에는 409 secure_input_stale
    def add(self, topic_id, mode, *, label="인증번호", origin="https://example.com", image=False) -> str
    def close(self, id); submitted: list[dict]; cancelled: list[str]
    def confirm(self, id, origin) -> str                        # 다음 화면 GET부터 {state: "confirm", origin, confirmation_id}. 그 번호의 POST에 {applied: true}로 답하고 그림으로 돌아간다. 돌려주는 값은 confirmation_id
    def next_result(self, code)                                 # 다음 제출의 오류 코드(secure_input_stale 등) 또는 "drop"(응답을 끊음)
    screen_inputs: list[dict]; controls: list[str]              # 브라우저 조작 입력과 X-Hejo-Control 값

class FakeVoice:          # /api/audio/voice-live/status, /session
    status: dict; session_status: int; sessions: list[dict]     # 기본 status는 요금 관문을 통과하는 값

# webapp_cdp.py
class Page:
    async def slow_cpu(self, rate)                              # 1이면 원래대로
    async def frames_start(self); async def frames_stop(self) -> Frames   # Frames(count, longest_ms, over_34, stalls_50)
    async def swipe(self, selector, dx, dy, ms=200); async def long_press(self, selector, ms=600)
    async def compose(self, selector, steps, final)             # 한글 조합: 조합 중 글자들을 차례로, 마지막에 확정
    async def attach(self, selector, paths)
    async def clipboard(self) -> str
    async def hide(self); async def show(self)                  # visibilitychange
    async def buttons(self) -> list[Button]                     # 지금 보이고 누를 수 있는 것. Button(testid, name, data, disabled)
    async def home_screen(self, subscription, *, permission="default")   # 홈 화면 앱·PushManager·권한을 흉내 낸다.
        # 등록은 subscribe에 준 options.applicationServerKey를 갖고 goto 뒤에도 남는다
    async def device_subscription(self) -> str | None           # 이 페이지(기기)에 지금 남아 있는 등록의 주소. 페이지를 닫아 둔 동안에도 답한다
    async def push(self, payload); async def notifications(self) -> list[dict]  # {tag, title, body, data}. tag는 본문의 id
     async def press_notification(self, tag)
    async def fake_voice(self); async def voice_state(self) -> dict      # {peers, live_tracks, contexts}
    async def voice_event(self, event)                          # 가짜 데이터 채널로 서버 이벤트를 보낸다
    async def assert_clean(self)                                # 워커는 없거나 webapp/sw.js 하나. 나머지 조건은 지금과 같다
```

`press_notification`은 워커 안에서 `notificationclick`을 직접 일으킨다. 만든 이벤트의 `waitUntil`은 Promise를 모으는 함수로 덮은 뒤 보낸다(스크립트가 만든 이벤트에서는 원래 함수가 오류를 낸다). 사용자 누름으로 인정되지 않아 창 앞으로 가져오기가 거절될 수 있으므로 `sw.js`는 그 거절을 삼키고 주제 전달은 계속한다.

## 4. 핵심 버튼과 기대 요청 (AC 2의 두 번째 층)

버튼 전수 시험은 "아무 일도 없는 버튼"만 찾는 최저선이다. 관제실·보안 입력 읽기·보임 알리기는 누르지 않아도 계속 일어나므로, 누르기 전 같은 시간 동안 아무것도 누르지 않은 대조를 먼저 잰다. `#office` 안의 변화, `GET …/secure-inputs`, `POST /push/presence`, 이벤트 스트림, 누름 표시(초점 포함)는 결과로 세지 않는다. 남은 요청·화면 변화·안내·클립보드·파일 고르기가 있어야 통과다. 일부러 아무 일도 안 하는 버튼을 넣으면 실패하는 자체 시험을 함께 둔다.

 아래 버튼은 BT2가 이름을 지정해 **기대한 요청이 정확히 그 횟수만큼** 갔고 화면이 결과를 보이는지 따로 확인한다.

| 버튼 | 기대 |
| --- | --- |
| `composer-send` | `POST /topics/{id}/messages` 1회. 답하는 중이면 `mode: queue`, 끼워 넣기면 `mode: steer` |
| `composer-stop` | `POST /topics/{id}/interrupt` 1회, 쓰던 답이 중지됨으로 바뀜 |
| `message-retry` | 그 전달의 재시도 요청 1회 |
| `message-undo` | 되돌려 달라는 글을 그 주제에 보내기 1회 |
| `rate-*` | `PUT /messages/{id}/rating` 1회. 같은 것을 다시 누르면 `null` |
| `topicmenu-delete` → `confirm-ok` | 확인 전 요청 0회, 확인 뒤 `DELETE /topics/{id}` 1회. `confirm-cancel`이면 0회 |
| `topicmenu-archive`, `rename-save` | 각각 보관 `POST` 1회, `PATCH` 1회 |
| `newtopic-send`, `newtopic-retry` | 주제 시작 요청. 두 번 보내도 `client_message_id`가 같고 DB의 주제는 1개 |
| `approval-*`, `question-submit`, `question-skip` | 응답 요청 1회와 고른 값. 결제 허락에는 허용 버튼이 없음 |
| `secure-submit`, `secure-cancel`, `secure-open` | 제출 1회(응답을 잃어도 다시 보내지 않음), 취소 1회, 누르기 전 화면 요청 0회 |
| `model-option`, `reasoning-option`, `permission-option`, `context-compress` | 설정 `PUT` 1회와 고른 값, 압축 `POST` 1회. Bypass는 확인 전 0회 |
| `project-item` | 화면의 프로젝트·주제·받는 직원이 모두 바뀜 |
| `voice-call`, `voice-hangup`, `voice-mute`, `voice-enable` | 관문 통과 뒤 연결 1회, 끊으면 열린 마이크 0개, 음소거는 트랙이 꺼짐, 켜기는 `PUT /head/voice` 1회 |
| `notify-enable`, `notify-disable`, `notify-disable-all`, `notify-kind`, `notify-test` | 등록·해제·전체 해제·종류 저장·시험 요청 각 1회. 거부하면 등록 0회와 안내. 전체 해제 뒤의 규칙은 아래 "끈 알림" |
| `message-copy`, `chathead-copy` | 클립보드의 글이 원문과 같음, 요청은 전체 복사의 읽기뿐 |
| `composer-recall`, `chat-latest`, `project-reconnect` | 입력칸에 지난 글, 맨 아래로 이동, 새 이벤트 연결 1개 |
| `voice-skip`, `voice-cancel`, `voice-deep` | 차례로 말하는 중에서 벗어남, `interrupt`에 `[헤드]` 1회, 다음 요청의 `route: deep` |
| `screen-approve`, `screen-key`, `screen-send`, `screen-done` | 입력 요청 1회와 그 값. 완료는 `{action: done}` 1회 |
| `logout` | 등록 해제 뒤 `POST /auth/logout` 1회 |

경로의 정확한 글자는 계약 4·6절을 따른다.

거짓 통과를 막기 위해 BT2가 따로 확인할 것(서버만으로 되는 부분은 PSV의 `test_push.py`, 앱만으로 되는 부분은 PCL의 `push.test.mjs`도 각각 확인한다):
- **앱이 보이는 동안의 알림 0건.** 답이 끝난 뒤 `visible: true`가 한 번 더 도착한 것을 확인하고, `page.hide()`로 `visible: false`까지 도착한 뒤에도 `apple.sent`가 비어 있어야 한다(서버가 최대 40초 붙잡으므로 바로 센 0건은 증거가 아니다).
- **켠 직후.** 알림을 켜고 바로 답을 끝내도 앱이 보이는 동안 `apple.sent`가 늘지 않는다.
- **알림 누름.** 알림 창과 결과물 보기를 각각 연 채 눌러도 닫히고 그 대화가 보인다.
- **헤드 변경.** 통화 중 서버의 헤드를 바꾸면 열린 마이크가 0개가 된다.
- **로그아웃과 사용자 변경.** 첨부를 올리고 통화하며 알림을 켠 상태에서 각각 해 본다. 첨부 칩 0개, 열린 마이크 0개, `push_subscriptions` 0줄, 이후 `apple.sent` 증가 0. 등록 삭제 요청을 `hold(before=True)`로 붙잡은 채 로그아웃해도 3초 안에 `device_subscription()`이 `None`이다.
- **다시 연 앱의 종류.** 끈 종류가 다시 열어도 꺼져 있고 `PUT`이 가지 않는다.
- **끈 알림은 저절로 켜지지 않는다.** 아래 다섯 경우를 **이어서 하지 않고** 매번 두 기기(A, B)를 새로 켠 상태에서 시작한다. A에서 "모든 기기 알림 끄기"를 누른 뒤 두 기기 모두 켜기 `PUT` 0회, `push_subscriptions` 0줄, 답 하나를 끝낸 뒤 `apple.sent` 증가 0을 확인한다.
  1. B를 연 채로 둔다. 다음 보임 알리기 뒤 B가 꺼짐으로 바뀐다.
  2. B를 `about:blank`로 닫아 둔 채 A에서 끈다. `B.device_subscription()`이 **아직 남아 있는 것을 먼저 확인**하고 B를 연다. 꺼짐이 되고 등록이 해제된다. (남은 등록이 없으면 이 시험은 아무것도 증명하지 못한다.)
  3. 2와 같되 B를 열기 전에 `restart_push()`.
  4. 2와 같되 B를 열기 전에 `restart_push(new_key=True)`.
  5. B의 보임 알리기를 `server.fail`로 막은 채 A에서 끄고, 아직 모르는 B에서 종류를 바꾼다. `id`가 든 `PUT` 1회가 가고 줄은 여전히 0, B는 꺼짐이 된다.
- **늦은 켜기.** 한 기기에서 켜기 `PUT`을 `hold(before=True)`로 붙잡아 앱이 시간 초과로 끝내게 한 뒤 "모든 기기 알림 끄기"를 누르고 `release()`한다. 줄 0개, 아이폰 등록 없음, 화면은 꺼짐. 다른 기기의 켜기가 늦은 경우도 같다. "알림 끄기"(한 대)로도 해 아이폰 등록이 없는 것을 확인한다.
- **다시 켜기.** 끈 뒤 열어 둔 B의 배너에서 `banner-open`을 누르면 알림 창만 열리고 `PUT`은 0회다. 창의 `notify-enable`("다시 켜기")을 누르면 켜기 `PUT` 1회, 줄 1개, 그 기기에만 알림이 온다.
- **언제나 끌 수 있음.** 알림을 켠 적 없는 기기에서 누르면 다른 기기의 등록이 0줄이 된다. 서버가 500을 주면 "모든 기기에서 껐어요"가 보이지 않고 "다시 시도"가 보인다. 열쇠 파일의 권한이 틀린 상태에서도 0줄이 된다(`test_push.py`).
- **겹친 동작**(`push.test.mjs`). 켜는 중에 도착한 `id: null` 답이 새 등록을 해제하지 않는다. 옛 주소로 보낸 확인의 늦은 답도 같다. 종류 두 개를 잇달아 끄면 둘 다 꺼진다.
- **늦은 종류 바꾸기**(`test_push.py`). `rev` 1로 만든 요청을 남겨 두고 같은 `id`의 종류를 두 번 바꾼 뒤 처음 요청을 보낸다. 저장된 `kinds`와 `rev`가 그대로다. 보류 중이거나 재시도를 기다리는 알림의 종류를 끄면 그 알림은 가지 않는다.
- **시험 알림.** `visible: true`인 상태에서 `notify-test`를 누르면 `apple.sent`가 바로 1 늘고 아이폰 알림이 표시된다.
- **전체 끄기 없이 열쇠만 바뀜.** `restart_push(new_key=True)` 뒤 다시 열면 `PUT` 0회, 꺼짐 표시와 "다시 켜기"가 보이고, 누르면 등록된다. 알림 창을 열어 둔 채 열쇠가 바뀐 경우도 본다. 첫 누름은 거절되어 "다시 켜기"로 돌아오고, 다시 누르면 등록된다. 새 등록의 `applicationServerKey`는 언제나 서버의 지금 열쇠와 같다.
- **끄기 전에 붙잡힌 알림**(`test_push.py`, 시계를 돌려서). 보류 중일 때와 5초·30초 재시도를 기다릴 때 각각 전체 끄기를 누르고, 시계를 45초와 40초 넘게 돌린 **뒤에** 보낸 수가 늘지 않았는지 센다. 끄지 않은 대조에서는 같은 시간 뒤 1건이 가야 한다.
- **브라우저 조작.** 화면 GET 두 번 이상, 입력, 완료의 `controls`가 모두 같은 값이고 완료가 200이다. 화면을 닫고 바로 다시 연 뒤의 GET도 같은 값이고 200이다. `screen-approve`는 `FakeSecure.confirm`으로 만든 상태에서 누른다.
- **새 주제의 결과 모름.** 응답을 잃으면 글·첨부가 잠기고 "다시 보내기"만 되며, 다시 보낸 본문이 처음과 완전히 같다. 계약 오류 본문이 있는 4xx로 거절된 뒤에만 고칠 수 있고 번호가 바뀐다. 첫 응답을 잃고 `expire_sessions()` 뒤 다시 보내면 401이고 여전히 잠겨 있다. 다시 로그인해 보내면 번호가 같고 DB의 주제는 1개다.

**부드러움 측정(PRF)도 장면이 실제로 일어났는지 함께 확인한다.** 화면이 멈춰 있으면 긴 프레임이 0개라 통과로 보이기 때문이다. 아래를 만족하지 않으면 측정값과 관계없이 실패다.
- 스크롤은 `scrollTop`이 바뀐다. 창은 열림과 닫힘이 각각 3번 이상이다. 주제 전환은 서로 다른 주제 3개 이상이 보인다. 답 표시는 글이 끝까지 늘어난다. 관제실은 `office`의 `index`가 바뀌고 canvas의 픽셀도 달라진다.
- 5초 동안의 프레임 수가 같은 환경의 빈 페이지의 90% 이상이다.
- 60ms 멈춤을 일부러 넣으면 실패하는 자체 시험을 둔다.
