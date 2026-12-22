# HEJO 웹앱 1차 계획 (아이폰 채팅)

- 기준: `origin/main` c26f8d6 (0.8.12), 브랜치 `hejo/webapp-ios`, 2026-12-22
- 위험도: 고위험. 로그인 쿠키와 승인 응답(권한)을 다룬다. 되돌리기는 `plugin/dashboard/webapp/` 삭제로 끝난다(DB·API 변경 없음).
- 판정 한계: 병렬개발의 점검은 자체 점검이다. 구현에 참여하지 않은 다른 모델의 최종 검증 증거가 붙기 전까지 이 작업의 최대 판정은 **부분 완료**다. 구현 전 계획 검증은 최종 검증을 대신하지 않는다.
- 작업 문서 폴더는 이 폴더 하나다: `plan.md`, `plan-review.md`, `iphone-check.md`(실제 아이폰 확인 순서), `test-report.md`(실행한 시험과 건수).
- 표기: [확인]은 코드로 읽은 사실, [제안]은 설계 결정, [미확정]은 실제 기기에서만 알 수 있는 것.

## 1. 사용자 결정

1. 1차 범위: 로그인, 주제 선택, 채팅 보기, 메시지 전송, 승인 응답. 알림은 2차.
2. 헤드 대화(관제실 주제)도 목록에 넣는다. 관제실 그림·펫·헤드 설정은 만들지 않는다.
3. 직원 질문(PAGING)에도 답할 수 있다.
4. `docs/api-contract.md`에 웹앱 절 추가를 승인했다. API와 응답 모양은 바꾸지 않는다.

넣지 않는 것: 요청서의 제외 목록 전부, 새 주제 만들기, 첨부 올리기·사진 보기(이름만 표시), 실행 중단, 답 평가.

## 2. 조사 결과 (Hermes 소스 bfc3c81caa, 읽기만)

| 질문 | 결과 | 근거 |
| --- | --- | --- |
| 1. 같은 주소에서 파일 제공 | [확인] 가능. 플러그인 라우터(`/api/plugins/…`)는 로그인 전 401 JSON이라 첫 화면에 못 쓴다. 대신 Hermes가 문서화한 `/dashboard-plugins/<name>/<path>`가 플러그인 `dashboard/` 아래의 `.html .js .css .json .png .svg`를 내보낸다. `Cache-Control: no-store`. 폴더 색인은 없어 `index.html`까지 적어야 한다. `.webmanifest`는 허용 목록에 없어 `manifest.json`을 쓴다. | `hermes_cli/web_routers/dashboard_ui.py` 370~455, `extending-the-dashboard.md` 914 |
| 2. 로그인 전 첫 화면 | [확인] 가능. `/dashboard-plugins/`는 게이트 공개 접두다. Hermes `/login?next=/dashboard-plugins/hejo_app/webapp/index.html`로 갔다 돌아오는 방식도 가능하다(`next` 거절 대상은 `/login`, `/auth/`, `/api`뿐). | `dashboard_auth/middleware.py` 44~50, `request_utils.py` `is_safe_next_path` |
| 3. 쿠키·CSRF | [확인] 쿠키는 HttpOnly, SameSite=Lax, https에서 Secure. 쿠키를 실은 쓰기는 `Sec-Fetch-Site`가 same-site·cross-site면 403이다(대시보드). 공유 게이트웨이 웹앱에서는 Origin까지 같아야 한다. 요구하는 별도 헤더는 없다. | `cookies.py` `_common_attrs`, `middleware.py` `_cookie_write_refusal`, `web_server_surface.py` |
| 4. SSE 이어받기 | [확인] 서버는 `since` 뒤의 보관 이벤트를 순서대로 보내고 구독과 재생 범위를 같은 루프 차례에 확정한다. `message.delta`는 재생하지 않는다. 그래서 빠진 조각은 메시지 페이지와 `message.completed`로 맞춘다. | `plugin/hejo_app/events.py` `stream`, 계약 11.1 |
| 5. 설치·배포 | [확인] `install.sh`가 `git archive <커밋> plugin`으로 폴더째 복사하므로 자동 포함된다. 앱 ZIP과 개발실 묶음에는 원래 플러그인이 없고 이번에도 바꾸지 않는다. | `scripts/hermes/install.sh`, `scripts/package/` |

운영 전제: 아이폰은 Tailscale에 연결돼 있고 기존 HTTPS 주소로 접속한다(계약 1.8절).

## 3. 설계 결정

- **로그인 화면 [제안]:** 웹앱 안의 입력칸이 Hermes의 기존 `POST /auth/password-login`을 부른다(맥 앱과 같은 경로, 새 인증 없음). Hermes 로그인 화면으로 이동하는 방식은 가능하지만 페이지를 떠나면서 쓰던 글이 사라져 완료 조건과 맞지 않고, 외부 글꼴(Google Fonts)도 부른다.
- **빌드 도구·프레임워크 없음.** 브라우저 표준 ES 모듈과 CSS만 쓴다. 대안(Vite+React)은 빌드 단계와 의존성이 생기는데 화면 네 개에 비해 이득이 작다.
- **서비스 워커 없음.** 홈 화면 설치에 필요하지 않다. 2차 알림 때 추가한다.
- **저장 금지:** localStorage, sessionStorage, IndexedDB, Cache API를 쓰지 않는다. 쓰던 글과 재전송 대기는 메모리에만 둔다. 다른 계정으로 로그인하면 모두 지운다.
- **본문 표시:** `innerHTML`·`insertAdjacentHTML`·`document.write`·`eval`을 쓰지 않는다. DOM 노드와 `textContent`만 쓴다. CSP(meta): `default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; manifest-src 'self'; base-uri 'none'; form-action 'none'`. 인라인 스크립트·style 속성을 쓰지 않는다(`el.style.setProperty`는 허용).
- **틀 안 실행 거부:** 다른 페이지의 iframe 안이면 화면을 그리지 않는다(승인 버튼 가로채기 방지. CSP meta의 frame-ancestors는 동작하지 않는다).
- **SSE는 `EventSource` 대신 `fetch` 스트림.** EventSource는 401·410을 구별하지 못한다.

### 3.1 소유 칸

| 칸 | 원본 위치 | 둘 것 | 두지 않을 것 | 쓰기 주체 | 수명 |
| --- | --- | --- | --- | --- | --- |
| 웹앱 정적 파일 (공용) | `plugin/dashboard/webapp/`, 설치 뒤 `/dashboard-plugins/hejo_app/webapp/` | HTML·CSS·JS·아이콘. **로그인 없이 누구나 읽는다** | 주소·계정·토큰·대화·프로젝트 이름 등 설치별 값 | 개발자(커밋), 설치 스크립트가 복사 | 저장소와 같음. 플러그인 갱신 때 교체, 제거 때 삭제 |
| 웹앱 로그인 쿠키 (개인, Hermes 소유) | 그 브라우저(홈 화면 앱은 사파리와 별도일 수 있음)의 쿠키 저장소 | Hermes 세션 쿠키(HttpOnly) | 비밀번호. 웹앱 코드는 쿠키를 읽지도 쓰지도 못한다 | Hermes 응답의 `Set-Cookie`만 | Hermes 만료·로그아웃까지. 사용자가 웹 데이터를 지우면 삭제 |
| 웹앱 화면 메모리 (개인) | 열린 페이지의 JS 메모리 | 대화·목록·대기의 사본, 쓰던 글, 재전송 대기 글. 원본은 플러그인 DB | 디스크 저장(localStorage·sessionStorage·IndexedDB·Cache API), 로그 출력, 비밀번호(전송 뒤 입력칸을 비움) | `store.js`(session·outbox를 통해서만) | 페이지가 닫힐 때까지. **로그아웃, 다른 `user_id` 로그인 때 즉시 폐기.** 세션 만료만으로는 지우지 않는다 |

이 세 행을 `docs/ARCHITECTURE.md` 4절 칸 표에 그대로 넣고, 3절 책임 흐름에 `웹앱(브라우저) → Hermes 정적 경로·같은 API` 한 줄을 더한다. 5절에는 설치·갱신·제거가 플러그인 폴더와 함께 움직인다고 적는다. 경계 검사는 정적 검사(6절 AC6)와 `check-private.sh`다.

로그아웃: ① 스트림과 진행 중 요청을 멈춘다 ② `clearPrivate`로 메모리를 비우고 로그인 화면을 그린다 ③ `POST /auth/logout`. 서버 응답을 받지 못해도 메모리는 이미 비워져 있고, 쿠키가 남아 있을 수 있음을 "서버에서 로그아웃됐는지 확인하지 못했어요"로 알리고 다시 시도하게 한다. 비운 뒤 늦게 도착한 응답·이벤트는 버린다(세션 세대 번호로 구별).

## 4. 파일 구조

`plugin/dashboard/webapp/` 아래. 담당은 7절.

```
index.html  manifest.json  icons/{icon-180,icon-192,icon-512}.png   공유
css/base.css                                                        공유 (색·크기 토큰, 안전 영역, 공용 버튼)
css/{login,topics,chat,markdown,composer,approvals}.css             갈래별
js/main.js  js/contract.js  js/dom.js                               공유 (조립, 상수·자료형, DOM 도우미)
js/api.js                                                           A1
js/events.js                                                        E1
js/store.js  js/session.js                                          S1
js/views/login.js  js/views/topics.js                               L1
js/views/chat.js  js/markdown.js                                    C1
js/outbox.js  js/viewport.js  js/views/composer.js                  O1
js/views/approvals.js                                               P1
```

시험은 `plugin/tests/webapp/`(JS는 `node --test`, `*.test.mjs`)와 `plugin/tests/test_webapp_*.py`.

## 5. 고정 인터페이스

JSDoc으로 같은 모양을 `js/contract.js`에 적는다. 이름을 바꾸려면 멈추고 보고한다.

### 5.1 api.js

```js
export class ApiError extends Error { kind; status; code; details }
// kind: 'network' | 'unauthorized' | 'forbidden' | 'plugin_off' | 'expired' | 'conflict'
//     | 'not_found' | 'invalid' | 'rate_limited' | 'server'
export function originBase(moduleUrl)          // '/dashboard-plugins/' 앞부분. 하위 경로 프록시 대응
export function createApi({ fetch, base, timeoutMs = 20000 }) => {
  status(), providers(), login({provider, username, password}), me(), logout(),
  projects(),                                  // 모든 페이지를 모아 Project[]
  project(id), head(),                         // head(): Head
  topics(projectId, {before, after, limit}),   // Page<Topic>
  topic(id),
  messages(topicId, {before, after, limit}),   // Page<Message>
  pending(),                                   // {items, count, truncated, card_topics}
  send(topicId, {text, to, clientMessageId}),  // {message, deliveries, recipient_rule}
  respond(pendingId, body),
  openEvents({since, signal}),                 // Response(본문 스트림). 오류 상태면 ApiError
}
```
분류: 401→unauthorized, 403→forbidden, 404 `Plugin not found`→plugin_off, 410·`invalid_cursor`→expired, 409→conflict, 422·400→invalid, 429→rate_limited, 5xx→server, 응답 없음·시간 초과→network. 단 `login()`의 401은 `invalid`, code `invalid_credentials`. `logout()`의 `POST /auth/logout`은 `/login`으로 가는 302를 주므로 `redirect: 'manual'`로 보내고 `opaqueredirect`(또는 2xx·3xx)를 성공으로 본다. HTML을 따라가 읽지 않는다. 403·5xx·무응답은 ApiError다. `?profile=`을 붙이지 않는다. 모든 요청은 `credentials: 'same-origin'`, `cache: 'no-store'`.

### 5.2 events.js

```js
export function createSseParser(onEvent)       // push(text). onEvent({id, type, data})
export function createEventStream({ openEvents, onReady, onEvent, onReset, onState, onUnauthorized,
                                    now, setTimer, clearTimer }) => { start(), stop(), wake(), lastId() }
// onState: 'connecting' | 'live' | 'reconnecting' | 'stopped'
```
- 준비 시점은 HTTP 200이 아니라 **첫 바이트**다(서버는 첫 바이트를 내기 직전에 구독한다). 그때 `onReady({resumed})`.
- `id`의 순번이 마지막보다 크지 않으면 버린다. `lastId`는 delta로도 전진한다.
- 35초 동안 바이트가 없으면 끊고 다시 연결한다(서버 keepalive 15초). 대기 1,2,4,8,16,30초.
- `wake()`(화면 복귀·`pageshow`·`online`): 마지막 바이트가 20초보다 오래됐거나 재연결 대기 중이면 즉시 `since`로 다시 연결한다.
- 410·`invalid_cursor`: `lastId`를 버리고 `since` 없이 연결, 첫 바이트 뒤 `onReset()`.
- 401: `onUnauthorized()` 뒤 멈춘다. `start()`는 남은 `lastId`로 이어받는다.

### 5.3 store.js · session.js

```js
state = {
  phase: 'boot'|'login'|'ready'|'blocked', blockedReason, expired: bool, user, stream,
  projects: Project[], headProjectId, projectId, topicId, listOpen: bool,
  topics: {items, after, loading, error}, chat: {topicId, items, before, loading, loadingOlder, error},
  pending: Pending[], cardTopicIds: string[], responding: {[pendingId]: true}, notices: {[pendingId]: string},
  sends: Send[], drafts: {[topicId]: {text, to}},
}
Send = {id, topicId, text, to, state: 'sending'|'failed', maybeDelivered: bool, error, createdAt}
createStore() => { get(), subscribe(fn), update(fn) }       // 갱신은 한 프레임에 한 번 알린다
applyEvent(state, event), mergeMessagePage(state, topicId, page, mode), clearPrivate(state)   // 순수 함수
createSession({ api, store, createEventStream }) => {
  boot(), login({username, password}), logout(), selectProject(id), selectTopic(id), openList(), closeList(),
  loadMoreTopics(), loadOlder(), reload(), respond(pendingId, body), setDraft(topicId, draft), wake(),
  onUnauthorized(), onLive(fn)
}
```
동기화 규칙:
1. 스트림의 첫 바이트를 받은 **뒤** 목록·메시지·대기를 읽는다. 그 사이 온 이벤트도 바로 적용한다. `since`로 이어받은 때(`resumed`)에도 열린 주제의 최신 페이지와 `pending()`을 다시 읽어 합친다(끊긴 동안의 delta는 재생되지 않으므로 진행 중인 답이 멈춰 보이지 않게).
2. 메시지는 `id`로 합치고 `seq`로 정렬한다. 끝난 메시지를 `streaming`으로 되돌리지 않는다.
3. `message.delta`는 메시지별 `index`로 한 번만 붙인다. 번호가 건너뛰면 최신 페이지를 다시 읽는다. 페이지 본문과 받은 조각이 겹치면, 페이지 본문의 끝과 일치하는 가장 긴 조각 묶음까지를 이미 반영된 것으로 본다. 반복 문자열에서는 이 판정이 어긋나 진행 중 글이 잠시 다를 수 있다. 최종본은 항상 `message.completed`이고 본문 전체를 바꿔 쓴다.
4. `onReset`: 최신 페이지로 바꾸고 이전 커서를 버린다. 보이던 내용은 새 응답이 올 때까지 둔다.
5. `respond`가 409 `already_resolved`면 카드를 닫고 "이미 처리됐어요"를 알린다. 네트워크 실패면 `pending()`을 다시 읽어 실제 상태를 확인하고 자동으로 다시 보내지 않는다.
6. 만료(401): `expired = true`로 로그인 창을 위에 덮고 `drafts`·`sends`·대화 화면을 유지한다. 다시 로그인한 `user_id`가 다르면 `clearPrivate`.
7. 헤드 대화: `head().project_id`가 있으면 `project(id)`를 읽어 목록 맨 앞에 "헤드"로 넣는다. 실패해도 일반 프로젝트는 보인다.

### 5.4 outbox.js · viewport.js

```js
createOutbox({ api, store, onUnauthorized, newId, now }) => { send(topicId, {text, to}), retry(id), discard(id), onLive() }
bindViewport({ window, root }) => unbind    // --app-height, --app-top 설정, 키보드가 열리면 root.dataset.keyboard = 'open'
```
- `client_message_id`는 보내기를 누를 때 한 번 만들고 재시도에도 그대로 쓴다. `network`·`server`·`unauthorized` 실패만 다시 보낼 수 있다. 연결 복귀 때 자동 재시도는 한 번. 만든 지 23시간이 지나면 다시 보내지 않고 확인을 안내한다(서버 보관 24시간).
- 보내는 중인 글은 대화 목록이 아니라 입력칸 위에 보인다. 대화 목록에는 서버 메시지만 `id`로 한 번 보인다.
- 응답을 잃은 글: `Message`에는 `client_message_id`가 없어 어느 글인지 확정할 수 없다. 대기 중(`sending`·`failed`)인 글과 같은 주제·같은 본문의 사용자 `message.created`가 전송 시작 뒤에 오면 `maybeDelivered = true`로 두고, 대기 칸은 본문을 접고 "전달 확인 중"만 보인다. 본문 일치만으로 항목을 지우지 않는다. 같은 `client_message_id` 재시도가 처음 응답(201)을 돌려주면 그 `message.id`로 확정하고 항목을 없앤다.

### 5.5 화면

`mountX(root, { store, session, outbox }) => unmount`. X = Login, Topics, Chat, Composer, Approvals. 자기 `root` 안만 그린다. 입력칸은 다시 그리지 않는다(한글 조합 보호). `markdown.js`는 `renderMarkdown(text) => DocumentFragment`(계약 1.11 서식, 20000자 이상은 일반 글, 링크는 http·https만, `rel="noopener noreferrer"`).

시험이 쓰는 `data-testid`: `login-form login-username login-password login-submit login-error topic-open project-item topic-item topic-search topic-title message message-text older composer-input composer-send recipient outbox-item outbox-retry outbox-discard approval-card approval-allow_once approval-allow_always_topic approval-deny question-card question-answer question-submit stream-state`. `message`에는 `data-message-id`, `topic-item`에는 `data-topic-id`, `approval-card`·`question-card`에는 `data-pending-id`를 붙인다.

화면 기준: 맥 라이트 화면(위 정보·주제 버튼, 아래 채팅)과 `TerminalPalette`의 색. 밝은·어두운 모드. 누르는 곳은 44px 이상, 입력 글자 16px 이상(사파리 자동 확대 방지).

승인 카드: 대기의 `topic_id` 또는 `origin.topic_id`가 지금 주제면 보인다. 버튼은 `choices`에 있는 것만. `pattern_key`가 `vault-payment`면 허락 버튼 없이 맥 앱 안내만 보인다(서버도 거절한다). 누른 뒤 응답이 올 때까지 잠근다.

## 6. 수락 기준과 시험

시험 수준: 1 단위(node), 2 대역 통합(실제 플러그인 라우터 + 가짜 Hermes), 3 실제 Hermes 후보(`check-compat.sh`), 4 실제 아이폰(사용자).

| AC | 내용 | 시험 (수준) |
| --- | --- | --- |
| 1 | 393×852에서 로그인→주제→읽기→전송→실시간 답→승인. 로그아웃하면 화면과 메모리가 비고 늦은 응답이 되살리지 않음 | `test_webapp_browser.py` 전체 흐름·로그아웃, 화면 캡처 (2) |
| 2 | 키보드·노치·홈 막대 | `viewport.test.mjs` (1), 줄어든 화면에서 입력칸 위치 (2), `iphone-check.md` (4, [미확정]) |
| 3 | 끊김·잠금·앱 전환 뒤 빠짐·중복 없음 | `events.test.mjs`, `store.test.mjs`(반복 문자열 조각, completed가 덮어씀, 이어받은 뒤 다시 읽기) (1), 스트림 끊기·멈춤·410 (2) |
| 4 | 재시도로 두 번 가지 않음 | 서버가 저장한 뒤 응답을 끊는 시험. 실제 플러그인 DB의 `messages` 1건·`deliveries` 1건, 화면에도 1건 (2), 응답 분실 표시 규칙 (1) |
| 5 | 만료 시 로그인 안내, 쓰던 글 유지. 다른 계정이면 폐기 | 브라우저 시험 (2), `session.test.mjs` (1) |
| 6 | 스크립트가 실행되지 않음 | `markdown.test.mjs` (1), `<script>`·`onerror`·`javascript:`·`<svg onload>` 본문 (2), 금지 API·저장소·외부 주소 정적 검사 |
| 7 | 실제 Hermes 게이트: 로그인 없이 첫 화면 200, API 401, 로그인 뒤 같은 출처 쓰기 성공, `/events` 첫 바이트 수신, same-site·cross-site 쓰기 403, `next` 유지 | `check-compat.sh --hermes-ref v1.0.2`를 이번 작업에서 실행 (3) |
| 8 | 기존 동작 유지 | 플러그인 전체 시험, `check-examples.py`, `check-private.sh`(일반·self-test) |
| 9 | 헤드 대화: 목록 맨 앞에 보이고, 열기·읽기·전송·실시간 답이 됨 | 브라우저 시험 (2) |
| 10 | 헤드 조회가 실패하거나 미지정이어도 일반 프로젝트와 대화는 동작 | `session.test.mjs` (1), `/head` 503·`project_id: null` 브라우저 시험 (2) |
| 11 | 질문 카드: 선택지·여러 개 선택·직접 입력·건너뛰기로 답하고, 모든 `qid`가 든 `answers`가 가짜 Hermes까지 도달 | 브라우저 시험, `FakeHermes`의 기록 대조 (2) |
| 12 | 승인 경계: 결제(`vault-payment`) 카드에는 허락 버튼이 없음, `choices`에 없는 버튼 없음, 다른 기기가 먼저 답해 409 `already_resolved`면 카드를 닫고 알림, `origin` 주제에서도 응답 | 브라우저 시험 (2), 409는 `session.test.mjs`에도 (1) |

**대역 서버 고정(T1):** `webapp_server.py`는 `harness.load_dashboard_plugin`·`build_runtime`으로 **실제 `hejo_app` 라우터·저장소·이벤트 버스**를 임시 `HERMES_HOME`에 올리고 `FakeHermes`만 대역으로 쓴다. HEJO API를 흉내 내지 않는다. 손으로 쓰는 것은 Hermes 쪽 세 가지뿐이다: 로그인 게이트(2절의 공개 접두·401·Sec-Fetch-Site 403), `/dashboard-plugins/` 파일 제공(같은 확장자 목록), HTTP 소켓↔ASGI 연결. 장애 주입(응답 끊기, 스트림 끊기·멈춤, 세션 만료, `/head` 실패)은 라우터 **바깥**에서 한다. 손으로 쓴 게이트가 실제와 같은지는 AC7이 확인한다.

**거짓 통과 방지:** `HEJO_TEST_BROWSER`나 node가 없으면 기존 관례대로 건너뛰지만, 건너뛴 시험이 하나라도 있으면 그 AC는 **미충족**이다. 마무리 실행은 `HEJO_TEST_BROWSER`를 지정하고, 웹앱 시험의 통과·실패·건너뜀 건수와 node 시험 건수를 `test-report.md`에 적는다. 건너뜀 0이 아니면 완료로 보고하지 않는다. AC7을 실행하지 못하면 미실행으로 적고 그 항목의 증거 수준을 2로 낮춰 보고한다.

사파리 엔진은 `WKWebView`(Swift 스크립트, `scripts/webapp`)로 전체 흐름을 한 번 더 확인한다. 실제 아이폰 사파리와는 다르므로 AC2의 근거로 쓰지 않는다.

**아이폰 확인 순서(`iphone-check.md`):** Tailscale 연결과 주소 열기 → 홈 화면에 추가 → 로그인 → 주제 열기와 노치·홈 막대 → 한글 입력과 키보드 → 전송과 실시간 답 → 승인·질문 → 1분 잠금과 앱 전환 뒤 복귀 → 비행기 모드에서 전송 뒤 복구. 항목마다 기대 결과와 결과 칸(처음 값은 미확인)을 둔다.

## 7. 갈래

| ID | 내용 | 난이도 |
| --- | --- | --- |
| A1 | API 호출·오류 분류 | 보통 |
| E1 | SSE 해석·재연결 | 어려움 |
| S1 | 상태·동기화·세션 | 어려움 |
| L1 | 로그인·주제 목록 화면 | 보통 |
| C1 | 채팅 표시·서식 | 어려움 |
| O1 | 입력·전송·키보드 | 어려움 |
| P1 | 승인·질문 카드 | 보통 |
| T1 | 대역 서버·브라우저 시험·정적 검사 | 어려움 |
| H1 | 실제 Hermes 게이트 확인 | 단순 |

모두 동시에 시작한다. 선행 사슬은 없다. 공유 파일(5절 인터페이스를 옮긴 `contract.js`·`dom.js`·`base.css`·`index.html`)은 이 대화가 갈래를 시작하기 전에 만든다. 통합·브라우저 시험 실행·문서·커밋도 이 대화가 한다.

커밋: ① `contract:` 계약 문서 ② `feat:` 웹앱과 시험·문서. 푸시는 화면 승인을 기다린다. 보고에는 자체 점검이며 최대 부분 완료임을 적는다.
