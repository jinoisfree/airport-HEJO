# 설계: 고정 인터페이스 (v3, 2026-12-23)

`W/` = `plugin/dashboard/webapp/`, `T/` = `plugin/tests/webapp/`, `M/` = `apps/macos/HejoApp/Sources/HejoApp/`. 이 문서와 `contracts.md`(화면 함수, 시험용 이름, 브라우저 시험 도구)의 이름·모양은 갈래가 바꾸지 않는다. 부족하면 구현을 멈추고 통합 담당에게 알린다.

## 1. 구조

통신(`api.js`) → 상태(`store.js`, 불변 객체 하나) → 화면(`views/`). 기능마다 "동작 모듈 + 화면 모듈 + CSS + 시험"을 한 벌로 둔다. 화면은 상태를 읽고 동작 모듈의 함수만 부른다. 상태의 각 가지는 **주인 모듈 하나만** 쓴다.

서버는 알림만 새로 생긴다. DB 스키마 번호는 4 그대로이고 표 하나를 `CREATE TABLE IF NOT EXISTS`로 더한다. 기존 경로·응답·이벤트는 바꾸지 않는다.

### 화면 뼈대 (`index.html`)

```
#topedge      화면 맨 위의 보이지 않는 띠
#app[data-phase]
  #room
    #header > #hero(#office, #headcol(이름 / 진행 중·확인 필요·#callbutton / 주제·+))
    #card > #chathead, #chat, #dock(#cards(#approvals, #secure), #voicebar, #composer)
  #sheet      아래 창·작은 창·전체 화면 창(한 번에 하나)
  #artifact   결과물 보기(기존)
  #banner     앱 안 알림과 짧은 안내(대화 머리 바로 아래)
  #confirm    확인 창(#sheet 위에 뜰 수 있다)
  #notice, #login  (기존)
<template id="icons"> <svg data-icon="…" viewBox="…"> … </template>
```

- 배치 값은 맥 값: 헤더 138, 이름 칸 38, 개수 48, 주제·`+` 36, 상자 10/12. 본문 15px, 입력 16px, 누르는 영역은 44px 이상(보이는 크기는 맥 값, `::after`로 넓힌다). 색은 지금 웹앱 토큰. 맥과 다른 것(2026-12-24 사용자 요청): 위 막대·배경 격자·카드 테두리를 없애고 말풍선 옆 여백을 20에서 16으로 줄였다. 그림 폭은 최대 47%다. 대화 안의 색(`--card --agent --user --field --voice`)은 `#card`에서만 배경에 맞춰 바꾸고, 창과 결과물 보기는 맥의 카드 색을 쓴다.
- 대화(`#chat`)는 머리 아래부터 화면 바닥까지 닿고, 허락·보안 카드, 통화 줄, 입력창은 `#dock`에 쌓여 그 위에 뜬다. `chat.js`가 셋의 높이를 재서 `#card`의 `--dock`에 넣으면 대화의 아래 여백, '최신 메시지로 이동', 상태 화면이 그만큼 올라간다. 끝난 답은 `#dock`에 가려지지 않은 자리에 보일 때만 읽은 것으로 친다.
- 유리는 입력창에만 쓴다(흐림 9px, 진하기 어두움 48%·밝음 55%). `.composer-card::before`에 걸어야 한다. 카드나 `#dock`에 걸면 화면에 고정된 목록(`.menu`)이 화면 밖으로 나간다. 빨간 오류가 보이는 동안과 흐림을 못 쓰는 브라우저에서는 불투명하다.
- 글은 머리 밑과 홈 막대 뒤에서 서서히 사라진다. 스크롤마다 다시 그리지 않도록 `mask` 대신 배경색 그라데이션을 덮는다.
- iOS 26부터 홈 화면 앱의 맨 위를 시스템이 흐리게 덮는다. 맨 위에 맞닿은 폭 90% 이상·높이 10px 초과의 불투명한 고정 요소가 있으면 덮지 않는다(WebKit `LocalFrameView::fixedContainerEdges`). `#topedge`가 그 요소다. 배경색은 `background-clip: text`로 화면에 칠하지 않아 창과 로그인 화면을 가리지 않는다. 전에 추가한 아이콘에서는 효과가 없다.
- 홈 화면 이름은 `HEJO.`(마침표 포함)이고 아이콘은 관제실 그림 `Pet/Office/sleep-13.heic`의 (80, 150)–(237, 307)을 키운 것이다(2026-12-24 사용자 선택). 원본이 작아 선을 또렷하게 다듬었다. 저작권은 관제실 그림과 같이 `Pet/LICENSE`를 따른다.
- 통화 중 음소거·끊기는 입력창 위에 있다. 음성 주제에서는 통화 줄, 다른 주제에서는 작은 통화 표시(`.voice-away`)다.
- 상태 막대 모양(`black-translucent`)을 지정하지 않는다. 지정한 채 추가한 아이콘은 iOS가 화면을 상태 막대 높이만큼 짧게 주고 맨 아래를 그릴 수 없는 띠로 남긴다(WebKit 313800, 336512). 지정하지 않으면 상태 막대 아래에서 시작해 화면 바닥까지 쓴다. iOS는 이 값을 아이콘을 추가할 때만 읽으므로 전에 추가한 아이콘은 지우고 다시 추가해야 한다. 그 전까지는 `viewport.js`가 띠를 알아보고 홈 막대 여백만 뺀다.
- `:root[data-keyboard="open"]`이면 `#header`를 접는다(높이 애니메이션 없이 한 번에).
- 세로 높이가 520px 이하여도 프로젝트·주제로 가는 길은 남긴다. 답할 카드(허락·질문·보안 입력)가 있는 동안에는 카드와 입력창의 자리가 없으므로 `#header`를 접는다. 가로로 눕히면 `#header`가 왼쪽에 선다.
- 새 줄이 대화를 밀어 올리는 동안 손가락이 닿으면 움직임을 멈추고, 떼면 마저 올라간다. 누른 버튼이 손가락 밑에서 빠져나가지 않게 한다.
- 창(`sheet`·`confirm`·`artifact`)이 열리면 `#room`은 `inert`다. 통화 중에는 창이 열려도 통화가 이어진다.

## 2. 공용 도구 (통합 담당이 먼저 만든다)

```js
// js/dom.js: h, append, shortTime(기존) + icon(name) → SVGElement(aria-hidden). index.html의 템플릿을 복제한다. style은 setProperty만.
// js/ui.js
createUi({store, document}) → {
  open(name, arg = null), close(),          // state.sheet = {name, arg} | null
  toast(text, {tone = 'info'|'error'}),     // state.toast = {id, text, tone}
  confirm({title, body, action, danger}) → Promise<boolean>,   // state.confirm = {id, title, body, action, danger} | null
  answer(boolean), canClose(), onChange(fn) → off,
}
// js/views/sheet.js
mountSheet(root, deps, sheets)  // 끌어 닫기, 초점 가두기, Esc, 바깥 누르기, 연 버튼으로 초점 복귀
// 각 화면 모듈은 export const sheets = { name: {title, kind: 'sheet'|'popover'|'full', mount(body, arg, deps) → cleanup, canClose?(deps, arg) → boolean} }
```

`deps` = `{store, api, session, outbox, ui, attach, starts, settings, commands, secure, screen, voice, push, composer}`. 화면 모듈은 `mountX(root, deps) → destroy`를 내보낸다. `composer`는 `mountComposer`가 돌려준 객체다.

| 창 이름 | 모듈 | arg |
| --- | --- | --- |
| `project`, `notify` | views/projects.js, views/notify.js | – |
| `topics`, `running`, `waiting` | views/topics.js | – |
| `newtopic` | views/newtopic.js | `{projectId}` |
| `topicmenu`, `rename`, `shield` | views/chathead.js | `{topicId}` |
| `model`, `reasoning`, `permission`, `context`, `options` | views/settings.js | `{topicId, profile}` |
| `help`, `skills` | views/menu.js | `{topicId, profile}` |
| `photo` | views/attachments.js | `{topicId, attachment}` |
| `securescreen` | views/securescreen.js | `{id}` |
| `voicesetup` | views/voice.js | – |

## 3. 상태 (기존 State에서 바뀌는 것)

`listOpen`은 없앤다. 쓰던 곳은 S1·TOP·LST·APR이 다시 쓰는 파일과 통합 담당의 `main.js`·`contract.js`·`views/artifact.js`뿐이다. `artifact.js`의 `session.openList()`는 `ui.open('waiting')`이 된다. 새 가지:

| 가지 | 모양 | 주인 |
| --- | --- | --- |
| `sheet`, `toast` | 위 2절 | ui.js |
| `head` | `{state: 'loading'|'ready'|'missing'|'error', profile: string|null, projectId: string|null}`. 기존 헤드 값은 이것으로 합친다 | session.js |
| `photos` | `{[profile]: string|null}`(`GET /agents`의 `avatar_version`). 프로젝트를 읽을 때 함께 읽는다. 모르거나 `null`이면 이니셜 | session.js |
| `topics.complete` | `boolean`. 끝까지 읽음(뒤 페이지를 최대 20쪽까지 이어 읽는다. 넘으면 `false`) | session.js |
| `pendingInfo` | `{loaded: boolean, truncated: boolean}` | session.js |
| `unread` | `{[topicId]: true}`. 규칙은 맥과 같게, 메모리에만 | session.js |
| `focusPending` | `string|null`(주제 id). "확인 필요"에서 열면 APR이 `#cards` 안의 첫 카드로 옮기고 초점을 준 뒤 `clearFocus`를 부른다. LST는 이때 목록을 맨 아래로만 내린다 | session.js |
| `deliveries` | `{[messageId]: Delivery[]}`. 전송·시작·재시도 응답과 이벤트에서 모은다. 열린 주제와 최근 10개 주제만 | session.js |
| `ratings` | `{[messageId]: {value, saving, error}}`. 저장 중이거나 방금 저장한 값이 메시지보다 우선. 서버 값과 같아지면 지운다 | session.js |
| `settings` | `{[topicId/profile]: {value: AgentSettings|null, loading, saving, error(`step: 'save'|'load'` 포함), notice}}` | settings.js |
| `models` | `{[profile]: {items, current, config: {model, reasoning}|null, loading, error}}` | settings.js |
| `context` | `{[topicId/profile]: {value: Context|null, loading, compressing, error}}` | settings.js |
| `skills` | `{[profile]: {items: [{name, description}], loading, error}}` | commands.js |
| `uploads` | `{[draftKey]: Upload[]}`, `Upload = {id, name, mime, size, kind, state: 'reading'|'uploading'|'ready'|'failed', attachmentId, error}` | attach.js |
| `starts` | `{[projectId]: {state: 'sending'|'failed'|'unknown'|'expired', clientId, firstSentAt, error}}` | newtopic.js |
| `secure` | `{topicId, items: SecureItem[], busy: {[id]: true}, notices: {[id]: string}}`. **입력값은 넣지 않는다** | secure.js |
| `secureScreen` | `{id, state: 'connecting'|'waiting'|'preview'|'confirm'|'live'|'ended', origin, sending, error}|null`. 그림은 넣지 않는다 | securescreen.js |
| `voice` | `{phase, need, failure, topicId, startedAt, muted, deepNext, deep, caption, ended, settings, enabling}`. 값 이름은 `M/Voice/VoiceContracts.swift` | voice/call.js |
| `push` | `{supported, installed, permission, enabled, kinds, saving, error}` | push.js |

`draftKey`는 주제 id 또는 `new:<projectId>`. `drafts`의 열쇠도 같다. `Send`에 `attachments: Attachment[]`, `mode: 'queue'|'steer'`를 더한다. `clearPrivate`는 `initialState()`로 돌리므로 새 가지는 저절로 지워진다. 상태 밖에 가진 것(파일 원본, 그림, 타이머, 마이크)은 `session.onForget`에서 지운다.

## 4. 동작 모듈

```js
// session.js — 기존 함수 유지(openList·closeList 제거) +
request(call) → {ok, stale, value, error, events}   // 401·사용자 변경을 한곳에서 처리. 모든 동작 모듈이 이것으로 api를 부른다
onEvent(fn) → off     // 열린 주제가 아니어도 모든 이벤트를 받는다
onForget(fn) → off    // 로그아웃·사용자 변경
onTopicGone(fn) → off // 지운 주제의 id. main.js가 그 주제의 첨부를 지운다
onBeforeLogout(fn) → off   // 쿠키가 살아 있을 때. 모두 합쳐 3초까지만 기다린다
selectProject(id)     // 프로젝트를 바꾸고 첫 주제를 연다. 없으면 topicId = null. state.sheet는 건드리지 않는다
selectTopic(id, {focusPending = false} = {})  // 다른 프로젝트의 주제면 프로젝트도 바꾼다
openFromLink({topicId})                        // 알림에서 온 것. 로그인 전이면 기억했다가 연다. 이미 열린 주제여도 결과물 보기를 닫는다
clearFocus(topicId)
refreshHead() → Promise<state.head>            // 연결될 때마다(이어받기 포함), 화면이 다시 보일 때, reload 때도 session이 스스로 부른다
renameTopic(id, title), archiveTopic(id), deleteTopic(id) → Promise<{ok, error}>
interrupt(topicId), retryDelivery(deliveryId) → Promise<{ok, error}>
rate(messageId, 'good'|'neutral'|'bad'|null), markSeen(topicId), noteDeliveries(deliveries)
// 최근 10개 주제의 대화를 메모리에 두고 다시 열면 바로 보인 뒤 새로 읽는다. 열린 주제가 지워지면 첫 주제로 옮긴다.

// outbox.js — send(topicId, {text, to, attachments = [], mode = 'queue'}). 응답의 deliveries는 session.noteDeliveries로 넘긴다.

// attach.js — createAttach({api, store, session, newId})
add(draftKey, files), remove(draftKey, id), retry(draftKey, id), clear(draftKey)
ready(draftKey) → boolean, take(draftKey) → Attachment[]            // 주제: 고르는 즉시 올린다
inline(draftKey) → Promise<{name, mime, data_base64}[]>             // 새 주제: 시작할 때 함께 보낸다(합계 16MiB)
image(topicId, attachment) → Promise<ImageBitmap>                   // 보낸 사진. 최근 8장
// 아이폰의 HEIC·HEIF는 올리기 전에 JPEG로 바꾼다(Hermes가 받지 않는 확장자라 전달이 실패한다). 바꾸지 못하면 올리지 않고 이유를 보인다.
// 첨부 화면만 쓰는 것: preview(id) 축소본, onRefuse(fn) → off 붙이지 못한 이유.

// newtopic.js — createStarts({api, store, session, attach, newId}): start(projectId), retry(projectId), cancel(projectId)
//   맥 TopicStartCard와 같다. 결과를 모르면 글·첨부·받는 직원을 잠그고, 처음 보낸 요청의 사본을 같은 client_message_id로만 다시 보낸다
//   (처음 보낸 때부터 1시간까지, 지나면 expired: 닫기만). 확정된 거절은 HEJO 계약 오류 본문(`{error: {code}}`)이 있는 4xx(`ApiError.contract`가 true)뿐이며, 내용을 두고 고칠 수 있게 하고 다음 시도는 새 번호를 쓴다.
//   401을 비롯해 계약 오류 본문이 없는 4xx, 모든 5xx, 해석하지 못한 2xx, 연결 실패는 결과 모름이다. 401이면 다시 로그인한 뒤 같은 사본을 같은 번호로 보낸다(맥 TopicStart.swift의 classify와 같다).
//   409 topic_deleted면 카드를 닫고 목록을 다시 읽는다. 성공하면 selectTopic(새 주제), 초안·첨부를 비운다. 요청 사본은 상태 밖에 두고 onForget에서 지운다.

// settings.js — createSettings({api, store, session})
load(topicId, profile, {quiet}), save(topicId, profile, {model}|{reasoning}|{permission}), loadModels(profile), loadContext(topicId, profile), compress(topicId, profile) → {ok, error, value}   // commands.js가 value.compressed를 쓴다

// commands.js — createCommands({deps}) ; 순수 함수도 내보낸다
parseCommand(text) → {name, arg}|null
suggest(text, caret, {members, skills, commands: boolean}) → {kind: 'command'|'skill'|'mention', range: [start, end], items: [{id, label, detail, insert?, run?}]}|null
run(name, arg, {topicId, profile}) → Promise<void>, loadSkills(profile)

// views/menu.js — createMenu(anchor, {read: () => {text, caret, members, skills, topicId, profile, commands}, replace(range, text), run(name, arg)})
//   → {update(), handleKey(event) → boolean, close(), destroy()}. 입력창과 새 주제 카드가 함께 쓴다(새 주제는 commands: false).
//   부르는 쪽이 skills에 state.skills[profile]?.items ?? []를 넘기고 상태가 바뀌면 update()를 부른다. '/'를 처음 치면 commands.loadSkills(profile)

// views/composer.js — mountComposer(...) → {destroy, focus(), insert(range, text), setText(text), text()}
//   textarea는 한 번만 만든다. @·/ 삽입에 기존 leftover 처리를 쓰지 않는다. Return은 줄바꿈, 버튼과 ⌘Return은 보내기.
//   답하는 중: 글이 비면 정지 버튼, 글이 있으면 대기 보내기, 길게 누르면 끼워 넣기.

// secure.js — createSecure({api, store, session, timers}): submit(id, value|keys), done(id), cancel(id), picture(id) → Promise<…>
// securescreen.js — createScreen({api, store, session, random}): open(id), close(), tap(x, y), scroll(x, y, dy), text(value), key(name), approve(), done(id), onFrame(fn)

// voice/engine.js — createVoiceEngine({post, window}) → {prime(), start({greeting, history}), send(command), stop() → Promise}
//   post(message) → Promise<reply>의 모양은 M/Resources/Voice/bridge.js와 같다. prime()은 누른 순간 동기로 불려 AudioContext와 마이크 요청을 시작한다.
// voice/gate.js — checkVoice({api, head}) , openVoiceSession({api, head, sdp, history})  계약 6절 요금 관문
// voice/call.js — createVoice({api, store, session, loadEngine, window, now}): prepare(), start(), hangUp(), toggleMute(), stopSpeaking(), cancelTurn(), toggleDeepNext(), openTopic(), enable(), dismiss()

// push.js — createPush({api, store, session, ui, window}): refresh(), enable(), disable(), disableAll(), setKind(kind, on), test(), open(topicId), start()
//   start()가 워커의 메시지와 시작 때의 #topic= 을 읽어 주소에서 지우고 open()을 부른다. open()은 열린 창과 결과물 보기를 닫고 session.openFromLink를 부른다.
//   창의 canClose가 false면(새 주제를 보내는 중 등) 창을 두고 배너로 '열기'를 보인다. 주제가 있는 배너의 banner-open도 open()을 쓴다.
```

`api.js`의 함수와 인자는 `contracts.md` 1절이 정한다. 시한: 기본 20초, 올리기·새 주제 120초, 압축 120초, 통화 연결 45초.

대화 화면은 둘로 나눈다. `views/chat.js`(목록·스크롤·이전 글·빈 화면·읽던 자리)와 `views/chatrow.js`(`createRow(message, deps) → {node, pieces, update(message, context), destroy()}`). `context` = `{projects, photo, projectId, isLast, rating, deliveries, retryable}`이고 `update`는 이 값 중 하나라도 바뀌면 다시 그린다.

## 5. 관제실

- **자산** `W/office/<동작>.webp`·`.json`, 앞층은 `phone-hunt-fx.*`, 낮밤 그림은 `W/office/daylight/*.png`(맥 원본 그대로, 168KB). `scripts/webapp/build_office.py`가 맥 원본(HEIC·PNG)에서 만들고 결과를 커밋한다. 만들 때만 `cwebp`(1.6.0으로 측정)가 필요하다. Hermes 정적 경로는 `.webp`를 `image/webp`로 내보낸다(v1.0.2·1.0.4·1.0.6의 `hermes_cli/web_routers/dashboard_ui.py`에서 확인). iOS는 14부터 WebP를 읽으므로 알림 조건(16.4)보다 넓다.
- JSON: `{version: 1, size: [432, 309], tile: 16, grid: [27, 20], columns: 64, frames: [[칸, …], …]}`. 0번 컷은 540칸 전체, 이후는 **지금 화면에 보이는 칸**과 한 픽셀이라도 10 넘게 달라진 칸 번호만. 타일은 나온 차례대로 묶음 그림에 놓인다(번호 = 누적 순서). 앞층에서 투명해진 칸은 `-(칸+1)`이고 타일을 쓰지 않는다. 앞층은 차이 기준 0이다.
- 압축은 바탕 `cwebp -near_lossless 60`, 앞층 무손실. 이유는 11절.
- 재생기는 읽을 때 컷마다 "칸 → 타일" 표를 만들어 두고, 그릴 때 화면의 표와 다른 칸만 그린다. 아무 컷으로나 바로 갈 수 있다. 묶음 그림 한 변은 4096px 이하(가장 큰 것 1024×2272).
- **화질 판정**(`build_office.py --check`): 재생기와 같은 방법으로 626컷을 모두 되살려 원본과 비교한다. 평균이 아니라 **모든 컷·모든 칸의 최댓값**으로 판정한다. 칸 평균 차이 최대 4 이하, 픽셀 한 채널 차이 최대 16 이하, 앞층은 알파를 곱한 값의 차이 0. 어긋나면 컷·칸 번호를 낸다. 근거는 아래 측정값(3.21, 12)에 여유를 둔 것이고, 256색 PNG(39.2, 116)는 이 기준에서 떨어진다.
- 평소 시험(`test_webapp_office.py`)은 형식·칸 번호·크기와 `NOTICE.json`에 적은 맥 원본의 sha256을 확인한다. 원본이 바뀌었는데 묶음을 다시 만들지 않으면 실패한다.

| 측정(차이 기준 10, near_lossless 60, 앞층 무손실) | 컷 | 그림 바이트 | JSON 바이트 | 칸 평균 최대 | 픽셀 최대 |
| --- | --- | --- | --- | --- | --- |
| glasses | 16 | 218,522 | 4,747 | 2.69 | 12 |
| look | 32 | 421,214 | 8,931 | 2.80 | 12 |
| phone | 20 | 274,660 | 5,639 | 3.00 | 12 |
| phone-drop | 72 | 379,132 | 8,287 | 2.76 | 12 |
| phone-hunt | 213 | 2,030,080 | 36,625 | 3.21 | 12 |
| phone-hunt-fx | 213 | 266,388 | 12,188 | 0.00 | 0 |
| scroll-heart | 10 | 181,270 | 3,771 | 2.76 | 12 |
| scroll-music | 10 | 173,160 | 3,599 | 2.65 | 12 |
| sleep | 24 | 323,396 | 7,347 | 2.60 | 12 |
| work | 16 | 207,724 | 4,587 | 2.92 | 12 |

측정 스크립트와 컷·칸 위치가 든 결과는 `evidence/measure_office.py`, `evidence/office-2026-12-23.json`이다(2026-12-23에 두 번 재어 합계 바이트가 같았다). 같은 스크립트로 잰 256색 PNG는 39.18, 116으로 이 기준에서 떨어진다.

- 합계는 바탕 그림 4,209,158바이트, 앞층 266,388바이트, JSON 95,721바이트, 낮밤 168KB로 모두 약 4.7MB. 한도는 전체 5.5MB, 첫 화면에 필요한 그림(phone+낮밤) 500KB(측정 약 441KB). 넘으면 보고한다.
- 받는 차례: 첫 화면 뒤 phone+낮밤 → 그 뒤로는 **골라진 동작만** 그때 받는다. Hermes가 `no-store`로 내보내 앱을 다시 열 때마다 받으므로 미리 다 받지 않는다. 한 번 받은 것은 페이지가 열려 있는 동안 둔다. 아직 못 받은 동작이 골라지면 앞 동작을 이어 보이고 다 받으면 바꾼다. 받기에 실패하면 앞 동작을 유지하고 다음에 골라질 때 다시 받는다.

```js
// office/motion.js  (M/Pet/Office/OfficeMotion.swift의 옮김. 이름·상수를 그대로 쓴다)
createPlayback({random}) → {update({now, signals: {asked, awaitingReply, working}, quietSince, pointer: {x, y}|null, box, reduced}) → {motion, picture, index}}
// office/daylight.js (OfficeDaylight.swift)
daylight(dateMs, {reduced, seed}) → 상태값, redrawRate(dateMs, reduced), gridDate(dateMs, reduced)
drawBehind(ctx, state, art, frame), drawFront(ctx, state, art, frame)
// office/player.js
createOfficePlayer({canvas, base, now, date, random, seed}) → {setSignals, setPointer, setActive(boolean), destroy}
```

신호는 맥 `PetSignals`와 같다: 모든 프로젝트의 허락·질문 대기 또는 보안 입력이 있으면 `asked`. 난수와 시각은 밖에서 넣어 시험할 수 있게 한다.

## 6. 음성

- `scripts/webapp/sync_voice.py`가 `M/Resources/Voice/`의 `controller.js`, `korean.js`, `hermes/*.js`, `shim/*.js`를 `W/js/voice/`로 옮긴다. 바꾸는 것은 주석의 외부 주소·금지 낱말과 `NOTICE.txt` → `NOTICE.html`(주소 앞의 스킴 제거)뿐이다. `--check`가 어긋남을 찾는다. `bridge.js`는 옮기지 않고 `engine.js`를 새로 쓴다(여러 번 통화, 전역 변경은 통화가 끝나면 원래대로).
- `call.js`·`desk.js`·`replytext.js`는 `M/Voice/Call/*.swift`를 옮긴다. 오늘의 음성 주제는 제목 `음성대화 M월 D일`로 헤드 프로젝트에서 찾고 없으면 만든다. 화면 잠금·앱 전환(`visibilitychange` 숨김, `pagehide`)이면 끝내고 이유를 남긴다. 손을 대지 않는 통화가 자동 잠금으로 끊기지 않게 통화 동안만 화면 켜짐 유지(`navigator.wakeLock`)를 잡고 끝나면 놓는다(지원하지 않으면 그냥 넘어간다). 헤드 변경은 이벤트로 오지 않으므로 통화 중 30초마다, 그리고 헤드에게 말을 넘기기 직전에 `session.refreshHead()`를 부르고 `profile`이 달라지면 끝낸다. 통화 시작 인사는 켬, 조용하면 3분 뒤 끊기(맥 기본값).
- 통화 버튼이 보이면 `prepare()`가 엔진 모듈과 상태 조회를 미리 해 두어 누른 순간 마이크를 요청할 수 있게 한다. Hermes가 1.0.4보다 낮거나 HTTPS가 아니면 이유를 안내한다.
- "음성대화 켜기"는 맥과 같은 영향 안내를 보인 뒤 누를 때만 `PUT /head/voice {}`를 부른다.

## 7. 보안 입력

- 헤드 주제를 보는 동안 또는 헤드 전달이 진행 중이면 `GET …/secure-inputs`를 1.5초마다 읽는다(화면이 숨으면 멈춤). 값은 입력칸에만 있고 보낸 즉시 지운다. 상태·초안·오류에 넣지 않는다. 입력칸은 `autocomplete="one-time-code"` 또는 `off`.
- 결과 안내와 재전송 금지 규칙은 계약 6절 **보안 입력 카드**를 그대로 따른다. 404와 결과 불명은 미입력으로 단정하지 않는다.
- 브라우저 조작은 사용자가 "화면 열기"를 눌러야 첫 `GET …/screen`을 보낸다(먼저 연 기기가 제어권을 갖기 때문이다). `X-Hejo-Control`은 **보안 입력 카드 하나에 하나**다. "화면 열기"를 누를 때 32바이트 난수를 소문자 16진수 64자로 만들고, 그 카드의 화면 GET·POST·완료(`{action: "done"}`)가 모두 같은 값을 쓴다. 값은 카드 id별로 상태 밖의 메모리에 두고, 화면을 닫았다 다시 열어도 같은 값을 쓴다. 카드가 끝나거나 취소되거나 `onForget`일 때만 지운다. HTTP 요청마다 새로 만들지 않는다(서버는 첫 GET의 값을 주인으로 기억하고 다른 값은 409로 거절한다. `head/browser_control.py:81-88`). 서버는 15초 동안 화면 GET이 없으면 요청을 버린다. 그림은 canvas에만 그리고 닫으면 지운다. 한 번에 하나씩 순서대로 GET(단건 JSON).

## 8. 아이폰 알림

**흐름.** 서버의 `EventBus`를 알림 모듈이 구독 → 종류 판단 → 등록된 아이폰마다 암호화(RFC 8291 `aes128gcm`)·서명(VAPID ES256) → `https://*.push.apple.com`에 POST → 아이폰의 `sw.js`가 표시 → 누르면 열린 앱에 주제 id를 전하거나 앱을 연다.

**서버** `plugin/hejo_app/push/`(`__init__.py` 조립, `rules.py` 종류·문구, `crypto.py`, `sender.py`, `book.py` 저장). `build_runtime`이 `runtime.push`를 만들고, `ensure_background()`가 맨 앞에서(고객 채널 조건과 무관하게) `runtime.push.start()`를 부르며(여러 번 불러도 한 번만 시작), `shutdown()`이 저장소를 닫기 전에 `close()`한다. 전송 함수는 `runtime.push.post`(`async (url, headers, body) → (status, retry_after)`)로 바꿔 끼울 수 있다. 연결 실패와 시간 초과는 예외가 아니라 `(0, None)`이고, `retry_after`는 헤더 글자 그대로다. 구현은 `client.post(url, …)`를 쓴다. `test_hermes_boundary.py:52-67`(`test_literal_gateway_methods_are_declared_in_the_surface_file`)은 `hejo_app/` 아래 모든 파일(하위 폴더 포함)에서 `무엇.request("글자", …)`, `무엇.rpc(…, "글자")`, `무엇.call(…, "글자")` 모양의 호출을 찾아, 그 글자값이 `hermes_surface.json`에 없으면 실패한다. 그래서 `client.request("POST", url)`은 걸리고 `client.post`는 걸리지 않는다. 이 시험과 선언 파일은 고치지 않는다.

알림 묶음은 `push.create_push(store, bus, views, clock, *, post=None, sleep=asyncio.sleep) → Push` 하나로 만든다. `Push`는 `start()`, `close()`, `post`, 그리고 API가 부르는 함수를 가진다. API는 요청 때마다 `runtime.push`를 읽는다(시험 도구가 재시작을 흉내 낼 때 바꿔 끼운다). 시간이 걸린 규칙(40초 보류, 5초·30초 재시도, 90일)은 `clock`과 `sleep`을 바꿔 시험한다.

`start()`는 등록이 한 줄이라도 있을 때만 `bus.subscribe()`를 한다. 없으면 첫 등록이 생길 때 구독하고, 마지막 등록이 지워지거나 `close()`하면 구독을 푼다. 등록이 0이면 `subscriber_count`가 늘지 않으므로 구독자 수를 세는 기존 `test_events.py`를 고치지 않는다. `test_push.py`가 등록 0 → 1 → 0에서 구독 수를 확인한다.

- **등록 표**(`store.py`의 `_ensure_push()`, 스키마 번호 4 그대로):

```sql
CREATE TABLE IF NOT EXISTS push_subscriptions (
  id TEXT PRIMARY KEY,            -- 서버가 만든 무작위 값
  endpoint TEXT NOT NULL UNIQUE, p256dh TEXT NOT NULL, auth TEXT NOT NULL,
  key_id TEXT NOT NULL,           -- 등록 때 쓴 서명 공개 열쇠의 sha256 앞 16자
  kinds TEXT NOT NULL,            -- JSON 배열
  rev INTEGER NOT NULL DEFAULT 1, -- 종류를 바꿀 때마다 1씩 는다
  created_at TEXT NOT NULL, seen_at TEXT NOT NULL, last_ok_at TEXT, last_error TEXT)
```

- **누구의 등록인가.** 사용자 칸을 두지 않는다. HEJO의 API와 이벤트에는 사용자별 구분이 없어 로그인한 사용자는 모두 같은 대화와 대기를 본다. 그래서 등록은 사람이 아니라 **기기**에 속한다. 등록·해제·시험은 모두 Hermes 로그인을 거친 요청만 받는다. 페이지가 열려 있는 동안 로그아웃하거나 사용자가 바뀌면 웹앱이 등록을 지우고, 새 사용자가 직접 켜야 다시 등록된다. 앱을 닫은 사이 로그인이 만료되고 다른 사용자가 들어온 경우는 저장 금지 때문에 알 수 없어 그 기기의 등록이 남는다. 알림에 대화 내용은 없고 알림 창에서 끌 수 있다.
- **등록이 생기는 때는 하나뿐이다: 사용자가 그 아이폰에서 "알림 켜기"(꺼진 뒤에는 "다시 켜기")를 누를 때.** 앱을 여는 것, 보임 알리기, 종류 바꾸기, 서명 열쇠 교체, 서버·앱 재시작, 로그인은 등록을 만들거나 되살리지 않는다. 예외는 없다. 이 규칙이 아래의 모든 규칙보다 앞선다.
  - 줄이 없으면 꺼진 것이다. 왜 없는지(전체 끄기, 90일, 열쇠 교체, Apple의 410)는 앱이 가리지 않는다. 답은 언제나 "꺼짐"이다.
  - **늦게 도착한 켜기는 되살리지 못한다.** 서버는 `gate`라는 짧은 값을 하나 가진다(등록 표와 다른 것이다). 모양은 `<key_id>.<무작위 값>`이고 무작위 값은 DB의 meta 키 `push_gate`에 둔다. `GET /push`가 `gate`를 내주고 켜기 요청은 그 값을 실어야 한다. "모든 기기 알림 끄기"는 등록을 모두 지우는 것과 `gate`를 새로 만드는 것을 한 트랜잭션으로 한다(지울 줄이 없어도 바꾼다). 열쇠가 바뀌면 `gate`도 저절로 달라진다. `gate`가 다르면 서버는 저장하지 않고 `{id: null, kinds: null, rev: null}`을 준다. 그래서 끄기 전에 떠난 켜기 요청은 어느 기기의 것이든, 언제 도착하든 등록을 만들지 못한다.
  - 전체 끄기 뒤 남은 전송도 멈춘다. 붙잡아 둔 알림과 다시 보내기를 기다리는 알림은 **보내기 직전마다** 그 등록(`id`)이 아직 있고 그 종류가 지금도 켜져 있는지 확인하고, 아니면 버린다(시험 알림은 종류를 보지 않는다).
  - 한계: 사용자가 플러그인 DB를 예전 사본으로 되돌리면 등록도 그 시점으로 돌아간다. `plugin/README.md`에 "DB를 되돌린 뒤에는 알림을 다시 끄세요"를 적는다. HEJO의 스크립트는 DB를 되돌리지 않는다.
- **지워지는 때**: 알림 끄기, 로그아웃, 사용자 변경, 모든 기기 끄기(잃어버린 아이폰용), Apple이 404·410으로 답함, 앱이 90일 동안 열리지 않음(`seen_at`), 서명 열쇠가 바뀜, 10대를 넘으면 가장 오래 열리지 않은 것. 로그인 만료만으로는 지우지 않는다. 만료될 때마다 알림이 조용히 끊기면 안 되기 때문이다.
- **해제가 실패할 때.** 로그아웃은 `onBeforeLogout`에서 주소를 읽어 둔 뒤 **아이폰 등록 해제와 서버 등록 삭제를 동시에** 시작한다. 앞선 알림 동작을 기다리지 않고 그 작업 번호를 무효로 하며, 무효가 된 켜기가 만든 아이폰 등록은 바로 해제한다. 서버가 느리거나 실패해도 아이폰 쪽은 해제되고, 서버에 남은 줄은 다음 전송의 410으로 지워진다. 아이폰 쪽 해제가 실패하면 페이지가 열려 있는 동안 다시 시도하고 "알림을 끄지 못했어요. 설정 앱의 알림에서 HEJO를 꺼 주세요"를 보인다. 저장 금지 규칙 때문에 앱을 닫은 뒤까지 기억하지는 못한다.
- **서명 열쇠** `$HERMES_HOME/hejo_app/push_vapid.pem`(P-256, 권한 600). 처음 필요할 때 `O_CREAT|O_EXCL|O_NOFOLLOW`로 만들고, 읽을 때 일반 파일·소유자·600·링크 수 1을 확인한다.
  - 파일이 없으면 새로 만든다. 정상 열쇠를 읽거나 만든 직후 `key_id`가 그 열쇠와 다른 등록은 모두 지운다(Apple이 받지 않을 등록이다). 실행 중에는 처음 읽은 열쇠를 계속 쓴다.
  - 파일이 있는데 권한·모양이 틀리면 덮어쓰지 않고, 등록도 지우지 않고, 알림만 멈춘다. `GET /push`가 `public_key: null`을 돌려주고 앱은 "서버에서 알림을 쓸 수 없어요"를 보인다. 고치는 방법은 `plugin/README.md`에 적는다.
  - 열쇠가 바뀌면 각 아이폰의 알림은 **꺼진 상태**가 된다. 앱을 열면 꺼진 것을 알리고, 사용자가 "다시 켜기"를 한 번 누르면 새 열쇠로 등록한다. 이미 허용한 권한은 그대로라 iOS가 다시 묻지는 않을 것으로 본다(실제 아이폰에서 확인).
  - 백업에는 넣지 않는다(`backup.sh`는 비밀값 파일을 복사하지 않는다). 잃으면 위 규칙대로 새로 만들고, 각 아이폰에서 앱을 열어 "다시 켜기"를 눌러야 한다. **그때까지는 알림이 오지 않는다.** 드문 일이라 자동 복구 대신 "끈 알림은 저절로 켜지지 않는다"를 택했다.
- 주소·열쇠·본문은 로그·이벤트·응답에 넣지 않는다. `last_error`에는 `rejected`·`unreachable`·`gone` 같은 정해진 낱말만 적는다.
- 주소는 HTTPS, 표준 포트, 호스트가 `.push.apple.com`으로 끝나는 것만 받는다. 넘겨주기(redirect)는 따르지 않고 환경 변수의 프록시도 쓰지 않는다.
- 보내기: `httpx`. Hermes 기본 의존성(`httpx[socks]==0.28.1`, v1.0.2·1.0.4 `pyproject.toml`)이라 새로 설치하지 않는다. `plugin/pyproject.toml`의 `dependencies`에 `httpx==0.28.1`을 더하고, `dev` 묶음의 기존 선언은 `test_plugin_layout.py`가 확인하므로 그대로 둔다. `scripts/hermes/check-deps.sh`가 설치 전에 `httpx`와 `cryptography`를 확인한다. 보낼 때 import하고, 없으면 알림만 꺼지며(`public_key: null`) 플러그인은 정상으로 뜬다.
- 유효 시간은 허락·질문 1시간, 나머지 24시간. 급함 표시는 허락·질문 `high`, 나머지 `normal`. 429·5xx·연결 실패는 5초, 30초 뒤 두 번 더(`Retry-After`가 60초 이하면 그 값). 404·410이면 등록을 지운다. 400·403·413은 다시 보내지 않고 `rejected`로 적는다. 서명 토큰은 12시간짜리를 만들어 1시간 이상 다시 쓴다. `sub`는 개인 정보가 아닌 고정값 `mailto:hejo@example.com`(Apple이 받는지는 실제 아이폰에서 확인).
- 보내기는 답 처리와 분리된 작업에서 한다. 알림이 실패하거나 느려도 대화는 영향이 없다. 재시작 전에 못 보낸 알림은 버린다. 같은 알림 id는 한 번만.
- 앞에 보이는 앱: 앱이 보이는 동안 25초마다 `visible: true`를 알린다(`seen_at`도 갱신). 켜기가 성공한 직후, 앱을 연 직후, 화면이 다시 보인 직후, 이벤트 스트림이 다시 연결된 직후에는 25초를 기다리지 않고 바로 알린다. 서버는 새로 만든 등록을 만든 때부터 40초 동안 보이는 것으로 다룬다. 그 등록의 알림은 붙잡아 두었다가 다음 `visible: true`가 오면 버리고, `visible: false`가 오거나 40초 동안 소식이 없으면 보낸다. 그 사이 답한 허락·질문은 보내지 않는다. 그래서 갑자기 잠가도 알림을 놓치지 않는다(최대 40초 늦음).
- 본문: `{v: 1, id, kind, title, body, topic_id, badge}`. 대화 내용 없음.
- **시험 알림은 보류와 종류 설정의 유일한 예외다.** 앱이 보일 때만 누를 수 있으므로 붙잡으면 영영 오지 않는다. 그 등록에 바로 한 번 보내고(재시도 없음) 앱이 보여도 아이폰 알림으로 표시한다. 본문은 `{v: 1, id: "test:<무작위>", kind: "test", title: "HEJO · 시험 알림", body: "알림이 켜져 있어요", topic_id: null, badge}`다. `topic_id`가 `null`이면 누를 때 앱만 앞으로 가져온다.
- **`sw.js`는 푸시를 받으면 언제나 알림을 하나 표시한다.** 표시하지 않는 푸시를 받으면 iOS가 권한을 거둘 수 있다. 본문을 읽지 못해도 `HEJO · 확인할 것이 있어요`를 표시한다. 그래서 "이미 답했으니 숨기기"는 서버가 보내기 전에만 한다.
- **아이콘 숫자**는 새 알림이 도착할 때(`badge`)와 앱이 열려 있을 때만 바뀐다. 맥에서 답하면 닫혀 있는 아이폰의 숫자는 다음 알림이나 앱을 열 때까지 남는다. 숫자만 고치는 푸시는 위 규칙 때문에 보낼 수 없다.
- **문구와 규칙의 원본은 맥이다.** `test_push.py`가 `M/Settings/Logic/NotificationPolicy.swift`와 `M/Terminal/Logic/SilentReply.swift`를 읽어 네 종류의 `kind`·제목 꼬리·둘째 줄·id 앞말, 말없는 답 표시 목록과 최대 길이를 뽑아 `rules.py`와 비교한다. 뽑은 개수가 4가 아니면 실패한다(원본 모양이 바뀐 것을 통과로 보지 않는다).

**경로**(계약 6절 확장. 4절 표에는 넣지 않고 6절에 `- GET /push → …`처럼 경로마다 한 줄로 적는다. 로그인 필요, 모르는 키는 `400 invalid_request`)

| 경로 | 요청 → 응답 |
| --- | --- |
| `GET /push` | → `{public_key: str | null, gate: str | null}`. 둘 다 `null`이면 서버에서 알림을 쓸 수 없음 |
| `PUT /push/subscription` | `{gate, endpoint, p256dh, auth, kinds: [..]}` → `{id, kinds, rev}`. **켜기.** `kinds`는 1개 이상. 같은 주소가 있으면 그 줄을 바꾸며 `id`는 언제나 새로 만든다. `gate`가 지금 값과 다르면 만들지 않고 셋 다 `null` |
| 〃 | `{id, rev, kinds: [..]}` → `{id, kinds, rev}`. **종류 바꾸기.** 그 `id`의 줄에서 `rev`가 저장된 값과 같을 때만 바꾸고 `rev`를 1 늘린다. `rev`가 다르면 바꾸지 않고 저장된 값을 준다(늦게 도착한 요청이 나중에 끈 종류를 다시 켜지 못한다). 줄이 없으면 만들지 않고 셋 다 `null`. `kinds`는 빈 배열도 된다(등록은 남고 아무것도 보내지 않음) |
| `DELETE /push/subscription` | `{endpoint}` 또는 `{all: true}` → `{removed: int}`. 둘 중 하나만. `all`은 `gate`도 바꾼다 |
| `POST /push/presence` | `{endpoint, visible: bool}` → `{id, kinds, rev}`. 등록이 있으면 `seen_at`만 갱신하고 저장된 값을 준다. 없으면 셋 다 `null`이고 아무것도 만들지 않는다 |
| `POST /push/test` | `{id}` → `{sent: bool, reason: null | "unknown" | "rejected" | "unreachable"}`. 바로 한 번 보내고 결과를 기다려 답한다 |

`DELETE`와 `POST /push/presence`는 서명 열쇠나 `httpx`가 없어도 동작한다(알림을 못 보내는 상태에서도 끌 수 있어야 한다).

**웹앱.** 설치하지 않았거나(홈 화면) 지원하지 않거나 거부했으면 각각 방법을 안내한다. 앱의 상태는 아래 표를 위에서부터 보고 처음 맞는 줄만 따른다. "없음"은 서버가 200으로 `id: null`을 준 것만이다. 연결 실패·5xx·401·404는 아무것도 바꾸지 않고 다음 확인 때 다시 본다.

| 서버와 아이폰의 상태 | 앱이 하는 일 |
| --- | --- |
| `public_key: null` | "서버에서 알림을 쓸 수 없어요". 등록은 양쪽 모두 그대로 둔다 |
| 아이폰 등록 없음 | 꺼짐. "알림 켜기"를 보인다. 등록 확인은 보내지 않는다 |
| 아이폰 등록 있음, 서버에 있음 | 켜짐. 서버의 `kinds`를 보인다. `PUT`은 보내지 않는다 |
| 아이폰 등록 있음, 서버에 없음(앱을 열 때, 25초 확인, 종류 바꾸기 모두) | **다시 등록하지 않는다.** 아이폰 등록을 해제하고 꺼짐으로 바꾼 뒤 "알림이 꺼졌어요"와 "다시 켜기"를 앱 안 배너로 한 번 보인다. 배너의 "다시 켜기"(`banner-open`)는 `ui.open("notify")`로 알림 창만 열고, 등록은 창의 `notify-enable`에서만 만든다. 해제에 실패하면 다음에 열 때 같은 줄을 다시 밟는다 |

"모든 기기 알림 끄기"는 위 상태, 이 기기의 지원 여부·설치·권한과 관계없이 알림 창에 **언제나** 보인다(잃어버린 아이폰을 다른 기기에서 끄기 위해서다).

동작의 순서:
- **켜기·다시 켜기.** 알림 창을 열 때 `GET /push`로 열쇠와 `gate`를 새로 읽어 두고, 다 읽을 때까지 `notify-enable`은 누를 수 없다. 누른 순간에는 네트워크를 기다리지 않고 권한 요청 → 옛 아이폰 등록 해제 → 새 등록 → `PUT`을 잇는다. `PUT`이 실패하거나 결과를 모르거나 `id: null`이면 방금 만든 아이폰 등록을 해제하고 꺼짐으로 둔 뒤, 열쇠와 `gate`를 다시 읽고 "다시 켜기"를 보인다. 저절로 다시 시도하지 않는다. 켜면 종류는 모두 켬에서 시작하고, 켠 직후 "모든 종류의 알림을 켰어요. 필요 없는 종류는 아래에서 끄세요"와 종류 스위치를 보인다(전에 꺼 둔 종류도 다시 켜지기 때문이다).
- **알림 끄기.** 서버 결과와 관계없이 아이폰 등록을 바로 해제한다. 서버 요청이 실패하면 남은 줄은 다음 전송의 410으로 지워진다.
- **모든 기기 알림 끄기.** 이 기기의 등록을 해제하고 `{all: true}`를 보낸다. **서버가 200을 준 뒤에만** "모든 기기에서 껐어요"를 보이고 `gate`를 다시 읽는다. 실패하거나 결과를 모르면 "다른 기기의 알림을 끄지 못했어요"와 "다시 시도"를 보인다(여러 번 보내도 결과가 같다).
- **종류 바꾸기.** 지금 `id`와 `rev`로 보낸다. 앞 요청의 답을 받은 뒤 그 값에서 다음 배열을 만든다. 답의 `kinds`가 고른 것과 다르거나 결과를 모르면 저장하지 못했다고 알리고, 보임 알리기의 답으로 지금 값을 다시 보인다. 저절로 다시 보내지 않는다.
- `push.js`는 켜기·끄기·전체 끄기·종류 바꾸기를 **한 줄로 세워 하나씩** 처리한다. 로그아웃 정리만 줄을 기다리지 않는다(위 "해제가 실패할 때"). 보임 알리기는 줄을 기다리지 않지만, 켜기가 끝나기 전에는 새 주소로 보내지 않는다. 모든 답은 보낸 때의 주소와 작업 번호가 지금과 같을 때만 적용하고, 다르면 버린다.
- `PUT`을 보내는 곳은 켜기와 종류 바꾸기 두 버튼뿐이다. `pushsubscriptionchange`는 쓰지 않는다(iOS가 주소를 바꾸면 표의 마지막 줄이 된다).

알림을 누르면 `sw.js`가 열린 창에 `MessageChannel`로 주제 id를 보내고 1.5초 안에 답이 없으면 `./index.html#topic=<id>`로 연다. 앱은 읽은 뒤 주소에서 지운다. 열린 주제의 알림은 앱이 보일 때 치운다. `/알림`은 만들지 않는다(목록 13개 유지).

## 9. 계약·문서 변경 (`contract:` 커밋, 통합 담당)

- 1.1절 음성 두 경로의 사용자를 "맥 앱, 웹앱"으로, 1.13절: "4절 그대로" → "4절과 6절 확장 경로", 4번에 서비스 워커 예외(표시·누름만, 저장·가로채기 금지), 6번(본문 표시)과 7번(결제 허락)은 그대로, 새 8번 음성 통화(WebRTC만 같은 출처 예외, 요금 관문 동일, 잠금·전환 때 종료), 새 9번 보안 입력, 새 10번 알림.
- 6절에 **아이폰 알림** 절(위 8절), 보안 입력 절에 "웹앱은 버튼을 눌러야 화면을 연다" 한 줄, 요금 관문의 "앱"에 웹앱 포함. 10절에 표와 열쇠 파일.
- 경로 표 113행, 예시 파일 수, 이벤트 10종, 오류 코드는 그대로다. 그래서 맥 앱의 계약 시험도 그대로다.
- `plugin/README.md`(알림 켜기, 열쇠 파일, 문제 해결), `scripts/webapp/README.md`(그림·음성 사본 만들기)는 기능 커밋.
- `docs/ARCHITECTURE.md`는 아래 줄을 그대로 넣는다(기능 커밋).

4절(저장 칸)에 더하거나 바꾸는 줄:

| 칸 | 원본 위치 | 둘 것 | 두지 않을 것 | 쓰기 주체 | 수명 |
| --- | --- | --- | --- | --- | --- |
| 아이폰 알림 등록 (서버 개인) | 플러그인 DB의 `push_subscriptions`와 meta 키 `push_gate` | 기기마다 Apple 알림 주소, 그 기기의 공개 열쇠와 인증값, 켠 종류와 그 변경 번호(`rev`), 서명 열쇠 지문, 등록·마지막 열림·마지막 성공 시각, 정해진 오류 낱말. 전체 끄기 때마다 바뀌는 `gate` 값 하나 | 사용자 이름·이메일, 기기 이름, 대화 내용, 보낸 알림의 기록, 주소의 로그·이벤트·응답 출력 | 플러그인 `hejo_app/push/book.py`만. 등록은 사용자가 켜기를 누를 때만, 해제는 로그인한 웹앱의 요청으로 | 알림 끄기·로그아웃·사용자 변경·모든 기기 끄기, Apple의 404·410, 90일 동안 열지 않음, 서명 열쇠 교체, 10대 초과 때 삭제 |
| 알림 서명 열쇠 (서버 개인) | `$HERMES_HOME/hejo_app/push_vapid.pem` (권한 600) | 이 서버가 보낸 알림임을 증명하는 P-256 개인 열쇠 하나 | 저장소, 백업, 로그, 응답(공개 열쇠만 내보낸다) | 플러그인 `hejo_app/push/`가 처음 한 번 만든다. 덮어쓰지 않는다 | 사용자가 지울 때까지. 잃으면 새로 만들고 등록을 모두 지운다. 각 아이폰에서 사용자가 다시 켜야 한다 |
| 아이폰의 알림 등록과 `sw.js` (기기, iOS 소유) | 홈 화면 앱의 웹 데이터 | 알림 등록, 알림 표시와 누름만 하는 서비스 워커 | 대화·인증 정보, 캐시, 요청 가로채기 | iOS. 등록과 해제는 `js/push.js` | 알림 끄기·로그아웃·홈 화면 앱 삭제까지 |

3절의 "서버 쪽 코드는 따로 없다"(41행)는 "알림(`hejo_app/push/`)을 빼면 서버 쪽 코드는 따로 없다"로 바꾼다. 기존 "웹앱 화면 메모리" 줄의 "둘 것"에 `최근 10개 주제의 대화, 올리는 중인 첨부, 통화 상태`, "두지 않을 것"에 `보안 입력값과 브라우저 조작 그림(입력칸과 canvas에만)`을 더한다.

5절(설치·갱신·제거)에 더하는 줄:

| 대상 | 설치 | 갱신 | 제거 |
| --- | --- | --- | --- |
| 아이폰 알림 | 설치 검사가 `httpx`·`cryptography`를 확인한다. 표는 첫 마운트 때, 열쇠는 처음 필요할 때 플러그인이 만든다. 각 아이폰은 사용자가 앱에서 켠다 | 표와 열쇠 **보존**. 이전 버전으로 되돌려도 남고 읽지 않는다 | 플러그인을 지우면 서버가 보내지 않는다. 표와 열쇠는 `$HERMES_HOME/hejo_app/`에 **남는다**(삭제는 사용자 결정). 아이폰의 등록은 홈 화면 앱을 지우면 사라진다 |

6절에 `### 아이폰 알림 전송`(암호화한 알림이 `*.push.apple.com`으로 나감, Apple이 알 수 있는 것은 시각과 크기)을 새로 두고, `### 마이크와 음성 전송`에 아이폰 웹앱의 WebRTC를 더한다.
- `test_webapp_static.py`: `serviceWorker`는 `js/push.js`에서만, `sw.js`는 `fetch` 처리·저장소·외부 주소 금지, `index.html`의 미리 받기 목록 = 첫 화면이 쓰는 모듈 전체. 허용 확장자에 `.webp`를 더하고(`office/` 안에서만), 글자를 읽는 검사 대상(`SOURCES`)에서 `.png`와 함께 뺀다. 화면이 쓰는 `data-testid`의 집합이 `testids.json`과 같다. CSP 문자열은 그대로다.

## 10. 되돌리기

푸시 전에는 브랜치를 버리면 된다. 설치한 뒤에는 아래 조건 하나라도 확인되면 되돌린다.

| 보이는 문제 | 바로 할 일 | 되돌리는 범위 |
| --- | --- | --- |
| 로그인이 되지 않거나 로그아웃 뒤 이전 대화가 보임 | 웹앱 사용을 멈춤 | 플러그인 전체를 이전 버전으로 |
| 누르지 않은 허락·삭제가 실행됨, 같은 요청이 두 번 감 | 웹앱 사용을 멈춤. 허락은 맥에서 | 플러그인 전체 |
| 보안 입력값이 화면·기록에 남음, 결과를 모르는데 다시 보냄 | 아이폰에서 입력하지 않음 | `views/secure*`와 `secure*.js`를 화면 조립에서 뺀 수정판. 어려우면 플러그인 전체 |
| 통화를 끊었는데 마이크 표시가 남음, 관문을 통과하지 않고 연결됨 | 앱을 완전히 닫음. 맥에서 음성대화를 끔(`DELETE /head/voice`) | 통화 버튼을 뺀 수정판 또는 플러그인 전체 |
| 알림에 대화 내용이 보임, 알림이 쏟아짐, 대화가 느려짐 | 알림 창의 "모든 기기 알림 끄기" | `runtime.push.start()`를 부르지 않는 수정판 또는 플러그인 전체 |
| 맥 앱의 기존 기능이 깨짐 | 플러그인을 이전 버전으로 | 플러그인 전체 |

이전 버전으로 되돌리는 절차:
1. 할 수 있으면 먼저 앱에서 "모든 기기 알림 끄기"를 누른다. 등록이 서버에서 모두 지워진다.
2. 기존 절차(`scripts/hermes/README.md`)로 이전 커밋을 설치하고 Hermes를 다시 시작한다.
3. 남는 것: 빈 표와 열쇠 파일(이전 버전은 읽지 않는다), 아이폰의 서비스 워커. 이 워커는 요청을 가로채지 않으므로 이전 화면은 그대로 열린다. 이전 버전에는 `sw.js`가 없어 브라우저가 갱신을 확인하다 404를 받는다. 이때 워커가 저절로 지워지는지는 확인하지 않았다. 서버가 보내지 않으므로 알림은 오지 않는다.
4. 1번을 못 했어도 이전 버전은 알림을 보내지 않는다. 다만 등록이 남으므로 **새 버전을 다시 올리기 전에** Hermes를 멈추고 플러그인 DB의 `push_subscriptions`를 비운다(명령은 `plugin/README.md`에 적는다). 이전 버전에는 로그아웃 때 알림을 정리하는 코드가 없어, 비우지 않으면 그 사이 로그아웃한 아이폰에 알림이 다시 갈 수 있다. 그 뒤 각 아이폰에서 "다시 켜기"를 누른다.

## 11. 고른 방법과 버린 방법

| 결정 | 고른 것 | 버린 것과 이유 | 다시 볼 조건 |
| --- | --- | --- | --- |
| 닫힌 아이폰에 알리는 길 | 홈 화면 웹앱의 Web Push | 네이티브 앱·TestFlight·APNs 인증 키: Apple 개발자 등록이 필요해 사용자가 제외함. 다른 알림 앱 경유(메신저·이메일): 새 계정과 제3자 전달이 생기고 누르면 그 대화가 열리지 않음 | 없음(사용자 결정) |
| 알림을 받는 방식 | 서비스 워커 | 선언형 푸시(iOS 18.4+): 워커가 없어도 되지만 누르면 주소로 이동해 쓰던 글과 통화가 사라지고 지원 범위가 좁음 | 최저 iOS를 올리고 이동 없이 열 수 있을 때 |
| 암호화·서명 | `cryptography`로 RFC 8291·8292를 직접 조립하고 RFC 예제 값으로 확인 | `pywebpush`: Hermes 환경에 없고 플러그인은 패키지를 설치하지 않음. 암호 계산 자체를 직접 짜기: 하지 않음(P-256·HKDF·AES-GCM은 모두 `cryptography`의 것을 쓴다) | Hermes가 웹 푸시 도구를 기본으로 넣을 때 |
| 보내는 도구 | `httpx`(Hermes 기본 의존성) | `urllib`: 비동기가 아니라 스레드가 필요하고, Python 배포판에 따라 인증서 묶음을 따로 맞춰야 함. 새 패키지 설치: 금지 | Hermes가 `httpx`를 뺄 때(`check-deps.sh`가 알려 준다) |
| 앱을 보고 있을 때 | 붙잡아 두고 다음 신호로 결정(최대 40초 늦음) | 항상 보내기: 보고 있는 화면 위에 같은 알림이 겹침. 앱에서 받아 숨기기: 표시 없는 푸시는 권한이 취소될 수 있음. 보인다고 하면 바로 버리기: 신호 직후 잠그면 알림을 잃음 | 실제 아이폰에서 `visible: false`가 늘 도착하면 40초를 줄임 |
| 등록이 없어졌을 때 | 언제나 꺼짐. 사용자가 다시 켠다 | 열쇠가 바뀐 때만 저절로 다시 등록(v2): 전체 끄기 뒤 열쇠가 바뀌면 끈 기기가 되살아나고, 꺼 둔 종류도 모두 켜짐. 앱이 전체 끄기와 열쇠 교체를 가려내기: 가려낼 규칙이 늘고 틀리면 끈 알림이 켜짐. 서버가 기억하는 것은 늦은 켜기를 막는 `gate` 하나뿐이다 | 열쇠를 잃는 일이 실제로 잦을 때 |
| 등록의 주인 | 기기 단위 | 사용자별 등록: HEJO 이벤트에 사용자 구분이 없어 나눠도 내용이 같고, 막는 것처럼 보이기만 함 | HEJO에 사용자별 대화가 생길 때 |
| 새 경로를 적는 곳 | 계약 6절 확장 | 4절 경로 표: 맥 앱의 계약 시험이 행 수와 예시 수를 고정해 맥 앱 코드까지 바뀜 | 맥 앱도 이 경로를 쓸 때 |
| 관제실 그림 | 바뀐 칸만 묶은 WebP `near_lossless 60` | 아래 표 | 한도(5.5MB)를 넘거나 실제 아이폰에서 느릴 때 |
| 창 부품 | 직접 만든 `sheet.js` | `<dialog>`: 손가락을 따라 끄는 동작과 `#room` 유지 때문에 어차피 같은 양을 만들어야 함. 외부 화면 도구: 빌드 없는 엄격한 CSP와 맞지 않음 | – |

관제실 그림 형식(바탕 413컷, 같은 칸 추출 방법. 판정은 칸 평균 최대 4 이하):

| 형식 | 합계 | 칸 평균 최대 | 픽셀 최대 | 판정 |
| --- | --- | --- | --- | --- |
| PNG 256색(v1 계획) | 2.7MB | 39.2 | 116 | 탈락. 눈으로 봐도 커피와 연필의 색이 죽음 |
| WebP q80 / q90 | 1.5 / 2.0MB | 9.8 / 8.4 | 98 / 106 | 탈락. 선 둘레가 번짐 |
| WebP near_lossless 40 | 3.8MB | 3.33 | 14 | 통과하지만 0.4MB 차이뿐 |
| **WebP near_lossless 60** | **4.2MB** | **3.21** | **12** | 선택. 대부분은 차이 기준 10에서 온 값 |
| WebP 무손실 | 4.7MB | 3.2 | 10 | 화질 이득이 거의 없음 |
| 맥 원본 HEIC 그대로 | 14.5MB | 0 | 0 | 탈락. 컷마다 받으면 요청이 413번이고 Hermes 정적 경로의 지원을 확인하지 않음 |
| 동영상 | 미측정 | – | – | 탈락. 임의 컷으로 바로 가기와 투명 앞층이 사파리에서 까다롭고, `media-src`를 여는 CSP 변경이 필요함 |

차이가 쌓이지 않는 이유: 칸을 바꿀지는 앞 컷이 아니라 지금 화면에 보이는 칸과 비교해 정한다. 천천히 변하는 칸도 처음 그린 값에서 10을 넘는 순간 새 칸으로 바뀌므로, 버려지는 차이는 컷이 몇 장이든 채널당 10을 넘지 않는다. 위 측정은 모든 컷을 순서대로 되살려 잰 값이라 쌓인 차이가 있었다면 여기에 나타난다.
