# 웹앱 대화 화면과 왼쪽 서랍: 명세와 설계

- 버전: 2 (2026-12-26). 기준 커밋: `f3bce72f82c3b190268b277d10f8a304534155f2`(origin/main)
- 위험도: 일반. 저장 형식·인증·삭제 규칙은 바꾸지 않는다. 서버는 읽기 경로 하나만 더한다.
- 시안: 저장소 밖의 확정 그림. 구현에 필요한 값은 4절에 모두 옮겼다.

### 소유와 원본

| 자료 | 칸 | 공식 원본 | 쓰는 주체 | 수명 |
|---|---|---|---|---|
| 주제와 마지막 글의 때 | 개인 칸 | 플러그인 DB의 `topics` | 기존 서비스와 엔진. 새 경로는 읽기만 한다 | 주제와 같다. 바꾸지 않는다 |
| `recents`·`found`·`drawer` | 개인 칸(화면 메모리만) | 원본은 플러그인 DB이고 이것은 사본 | session.js, store.js, ui.js | 로그아웃하거나 다른 사용자가 로그인하거나 페이지가 닫히면 버린다. 브라우저 저장소에 두지 않는다 |
| 화면 코드와 시험 | 공용 칸 | 이 저장소 | 개발자(커밋) | 저장소와 같다 |

새 저장 위치와 두 번째 원본은 없다.

## 1. 사용자가 정한 것

| 영역 | 결정 |
|---|---|
| 관제실 그림 | 머리 왼쪽의 둥근 네모 창(84×59). 제목과 상태는 그 옆에 둔다. 2026-12-26 실제 아이폰 화면을 보고 바꿨다. 처음에는 화면 맨 위까지 이어지는 배경이었는데, 홈 화면 앱은 상태 막대 아래에서 시작해 그림의 윗부분이 잘렸다(까닭은 3절) |
| 대화 | 최대한 깔끔하고 넓게. 헤드와 1:1이면 답의 이름과 얼굴을 뺀다. 직원이 여럿이면 남긴다. 시각·평가·복사는 답 아래에 두고, 지난 답은 누르면 나온다 |
| 단추 | 통화와 ⋯는 한 알약. `확인 N`은 답할 것이 있을 때만. ☰ 단추는 없다. 편명·상태판·대화 복사·금고는 ⋯ 안에 둔다 |
| 입력창 | ＋, 모델, 사용량, 보내기만 보인다. 추론·허용·지난 글 불러오기는 ＋ 안에 둔다 |
| 오른쪽 서랍(배포 뒤 더함) | 대화 아무 데서나 왼쪽으로 밀면 지금 프로젝트의 주제 목록만 나온다. 주제가 많은 프로젝트에서 대화를 옮겨 다닐 때 프로젝트를 다시 고르지 않는다 |
| 서랍 | 대화 아무 데서나 오른쪽으로 밀거나 그림·제목을 누르면 열린다. 첫 내용은 모든 프로젝트의 최근 대화(최근 대화순), 그 아래 프로젝트 목록 |
| 서랍의 관제실 그림 | 넣지 않는다(2026-12-26, 구현된 화면을 보고 바꿈). 그림은 대화 화면의 머리에만 있다 |
| 최근 대화의 줄 수 | 처음 4줄, `더 보기`를 누르면 30줄까지(2026-12-26 질문에 답함) |
| 창 정리 | 프로젝트 창과 주제 창은 서랍 하나로 합친다 |
| 고객 채널 대화 | 답할 것이 있을 때만 최근 대화에 나온다 |
| 길게 누르기 | 이름 바꾸기·보관·삭제를 1차에 넣는다 |
| 서버 | 최근 목록 읽기 경로를 더한다(계약 변경 승인됨). 새 저장은 없다 |
| 하지 않는 것 | 맥 앱 변경, 결과물 모아보기, 예약 목록, 보관함 |

에이전트가 정하고 사용자에게 알린 것:

- 헤드가 아닌 직원이라도 혼자 있는 프로젝트의 답에는 이름과 얼굴을 뺀다. "직원이 여럿이면 남긴다"의 반대쪽이고, 제목 줄에 프로젝트 이름이 보인다. 그 한 명이 아닌 직원의 글이 섞여 있으면 그 글에는 이름과 얼굴을 보인다.

## 2. 요구와 수락 기준

시험 종류: `py` 서버, `node` 순수 모듈, `web` 크롬 화면 시험, `webkit` 사파리 엔진 시험, `손` 실제 아이폰.

| ID | 수락 기준 | 시험 |
|---|---|---|
| REQ-1 최근 목록 | | |
| AC-1.1 | 매개변수 없이 읽으면 모든 프로젝트(관제실 포함, 금융 공간 제외)의 보관하지 않은 주제가 마지막 글의 최근순으로 온다. 글이 없으면 만든 때를 쓴다 | py `test_recent_topics.py` |
| AC-1.2 | 고객 주제는 상태가 HOLDING·PAGING일 때만 온다. `project_id`나 `q`를 주면 고객 주제도 모두 온다 | py |
| AC-1.3 | `q`는 제목과 편명에서 대소문자와 한글 자모 풀림을 가리지 않고 찾는다. `%`와 `_`는 글자로 본다 | py |
| AC-1.4 | 넘치면 `truncated: true`. 틀린 `limit`·`q`와 금융 공간의 `project_id`는 400, 없는 `project_id`는 404. 어떤 요청도 DB를 바꾸지 않는다 | py |
| REQ-2 서랍 열고 닫기 | | |
| AC-2.1 | 대화에서 오른쪽으로 밀면 손가락을 따라 서랍이 나온다. 놓을 때 너비의 40%를 넘거나 0.3px/ms보다 빠르면 열리고, 아니면 돌아간다 | node `swipe.test.mjs`, web `test_webapp_drawer.py`, 손 |
| AC-2.2 | 세로 스크롤, 가로로 넘길 수 있는 표·코드, 입력칸, 글자를 고른 상태, 두 손가락, 열린 창·결과물·보안 화면에서는 열리지 않는다 | node, web |
| AC-2.3 | 그림이나 제목을 누르면 열린다. 왼쪽으로 밀기, 바깥 누르기, Esc로 닫힌다. 닫히면 연 단추로 초점이 돌아간다 | web |
| AC-2.5 | 대화에서 왼쪽으로 밀면 오른쪽에서 지금 프로젝트의 주제가 최근순으로 나온다. 고르면 열리고 닫히며, 같은 프로젝트에서 다시 열면 보던 자리다. 오른쪽으로 밀기, 바깥 누르기, Esc로 닫힌다. 왼쪽 서랍은 달라지지 않는다 | node `swipe.test.mjs`·`drawer.test.mjs`, web |
| AC-2.4 | 여닫아도 대화의 스크롤 자리, 쓰던 글, 답을 따라가는 상태가 그대로다. 키보드가 열려 있었으면 서랍이 열릴 때 닫힌다 | web |
| REQ-3 서랍 내용 | | |
| AC-3.1 | 최근 대화의 줄에 제목, `프로젝트 · 때`, 필요할 때만 `확인 필요`·`진행 중`이 보인다. 누르면 다른 프로젝트의 주제도 그 자리에서 열리고 서랍이 닫힌다 | web, node `drawer.test.mjs` |
| AC-3.2 | 프로젝트를 누르면 서랍 안에서 그 프로젝트의 주제가 최근순으로 나온다. 뒤로 가면 원래 목록과 스크롤 자리다 | web |
| AC-3.3 | 검색은 모든 프로젝트에서 찾는다. 결과 없음, 읽는 중, 실패와 `다시 읽기`를 구분해 보인다. 늦게 온 이전 검색 결과가 새 결과를 덮지 않는다 | web, node `session.test.mjs` |
| AC-3.4 | 줄을 길게 누르면 이름 바꾸기·보관·삭제가 나온다. 다른 프로젝트의 주제도 된다. 손을 뗄 때 그 주제가 열리지 않는다 | web |
| AC-3.5 | 열린 동안 줄의 순서는 그대로이고 상태 표시만 바뀐다. 보관·삭제한 줄은 바로 빠진다 | node, web |
| AC-3.9 | 최근 목록에 없던 주제에 새 글이 오면, 상태가 바뀌지 않는 예약 결과여도 목록에 나타난다. 짧은 사이의 여러 글에도 다시 읽기는 한 번이다 | node `session.test.mjs` |
| AC-3.6 | 아래에 연결 상태, `다시 연결`(끊겼을 때만), 알림, 계정(이름, 로그아웃)이 있다. 새 주제(＋)는 지금 보는 프로젝트에 만든다 | web |
| AC-3.7 | (뺌) 서랍에는 관제실 그림을 두지 않는다. 검색칸부터 시작한다 | web |
| AC-3.8 | 최근 대화는 처음에 4줄이고 `더 보기`를 누르면 받은 것(30줄까지)이 모두 나온다. 4줄 이하면 단추가 없다 | node, web |
| REQ-4 머리 | | |
| AC-4.1 | 관제실 창, 제목과 상태, 단추들이 한 줄에 가운데를 맞춰 선다. 일하는 동안에만 창에 초록 테두리가 있다. 대화는 머리 뒤로 지나가며 글자가 비치지 않는다 | web(낮·밤 그림 확인) |
| AC-4.2 | 지난 글을 볼 때, 키보드가 열렸을 때, 답할 카드가 있을 때에도 머리의 높이와 대화의 스크롤 자리가 그대로다. 폭 374px 이하나 높이 520px 이하에서만 낮아진다 | web, webkit |
| AC-4.3 | 상태 글은 연결 문제가 먼저다. 헤드 대화면 관제실 상태, 다른 프로젝트면 프로젝트 이름과 상태다 | web |
| AC-4.4 | `확인 N`은 모든 프로젝트에서 답할 주제의 수이고 0이면 없다. 하나면 바로 그 주제를, 여럿이면 목록을 연다 | web, node `store.test.mjs` |
| AC-4.5 | ⋯ 안에 편명·상태·대화 복사·금고(헤드 프로젝트만)·이름 바꾸기·보관·삭제가 있고 모두 동작한다. 통화 단추의 동작은 전과 같다 | web |
| AC-4.6 | 손으로 쓰는 동안 단추에 초점 테두리가 보이지 않는다. 자판의 Tab으로 옮겨 다닐 때와 글 쓰는 칸에는 보인다 | web |
| REQ-5 대화 | | |
| AC-5.1 | 멤버가 한 명인 프로젝트에서 그 직원의 답에는 이름과 얼굴이 보이지 않는다. 화면 낭독기에는 이름이 남는다. 멤버가 둘 이상이거나 다른 직원의 글이면 보인다 | node `chatrow.test.mjs`, web |
| AC-5.2 | 시각·평가·복사는 답 아래에 있다. 마지막 답은 늘 보이고 지난 답은 누르면 나온다. 링크·단추를 누르거나 글자를 고르는 중에는 바뀌지 않는다 | node, web |
| AC-5.3 | 표는 가로줄만 있고 말풍선 폭을 채운다. 칸이 많으면 표만 옆으로 넘어간다 | web |
| AC-5.4 | 393px 화면에서 답 말풍선의 폭이 369px 이상이다 | web |
| REQ-6 입력창 | | |
| AC-6.1 | 보이는 것은 ＋, 모델, 사용량, 보내기(또는 멈춤)다. ＋를 눌러도 키보드가 닫히지 않으며 파일 첨부·지난 글 불러오기·추론·허용이 모두 동작한다 | node `composer.test.mjs`, web |
| REQ-7 품질 | | |
| AC-7.1 | 대화 화면의 모든 단추는 44px 이상 누를 수 있고 320·375·393·430px, 가로 화면에서 겹치거나 넘치지 않는다 | web |
| AC-7.2 | 서랍을 여닫을 때 `transform`·`opacity`만 움직인다. 느린 기기 시험에서 이전의 화면 부드러움 기준을 지킨다. 움직임 줄이기 설정을 따른다 | web `test_webapp_smooth.py`, webkit |
| AC-7.3 | 기존 기능 시험이 새 화면에서도 통과한다. 화면 구조가 바뀐 부분만 고치고 기능 기대값은 낮추지 않는다 | 전체 |

## 3. 구조와 대안

- **서랍은 대화를 덮는다.** 대화를 옆으로 밀어내는 안은 뺐다. 대화의 조상에 `transform`을 걸면 `.menu`의 고정 자리와 입력창의 유리가 깨진다.
- **최근 목록은 서버가 고른다.** 앱이 프로젝트마다 주제를 읽어 모으는 안은 프로젝트 수만큼 요청이 늘고 편명순 쪽수 나눔과 맞지 않아 뺐다.
- **밀기는 `touch-action: pan-y`와 포인터 이벤트로 받는다.** 막을 수 있는 `touchmove`를 거는 안은 세로 스크롤이 매번 코드를 기다리므로 뺐다.
- **머리는 대화 위에 뜨고 높이가 바뀌지 않는다.** 얇아서 접을 필요가 없다. 지난 글을 볼 때 접던 처음 구조(`--fold`, `data-reading`)는 없앴다.
- **그림을 화면 맨 위까지 잇지 않는다.** 그러려면 `black-translucent`로 아이콘을 다시 추가해야 하고, iOS 27.3에서도 고쳐지지 않은 결함(WebKit 313800) 때문에 화면 맨 아래에 쓰지 못하는 띠가 남는다.

자료 흐름: `GET /recent-topics` → session.js(`readRecents`, `findTopics`) → store의 `recents`·`found` → drawer.js. 이벤트 `topic.updated`·`message.created`가 두 목록을 갱신한다. 주제 열기·이름·보관·삭제는 기존 session 함수를 그대로 쓴다.

기존 경로 판정:

| 대상 | 판정 |
|---|---|
| views/projects.js, css/projects.css | 제거. `marksOf`는 counts.js로 옮긴다 |
| views/topics.js의 `topics`·`running` 창 | 제거. `waiting` 창만 남긴다 |
| views/header.js, views/chathead.js의 머리 줄(`mountChatHead`) | 교체 |
| chathead.js의 `topicmenu`·`rename`·`shield` 창 | 유지. topicmenu에 편명·상태·복사·금고를 합친다 |
| 설정 칩 `options`와 그 창, 입력창 아래의 추론·허용 칩 | 제거. ＋ 메뉴에서 `reasoning`·`permission` 창을 바로 연다 |
| `/project`, `주제 고르기` | 통합. 서랍을 연다 |
| `GET /projects/{id}/topics`(맥 앱, 웹앱의 지금 프로젝트) | 유지 |

## 4. 공통 약속

갈래는 이 절만 믿고 동시에 시작한다. 바꿔야 하면 고치지 말고 이 대화에 알린다.

### 4.1 서버 경로 (S가 만들고 D가 쓴다)

계약 6절의 확장 경로다(4절 경로 표와 `docs/api-examples/` 밖, 선례 `GET /push`). 계약 글은 이 대화가 `contract:` 커밋으로 먼저 넣는다.

`GET /recent-topics?limit&project_id&q` → `{items: Topic[], truncated: bool}`

- `Topic`은 5절 그대로다(`views.topic`). 새 필드는 없다.
- `limit`은 1 이상이고 100을 넘으면 100으로 본다. 기본 30. `q`는 앞뒤 공백을 떼고 80자까지이며 비면 없는 것과 같다. 모르는 키는 기존 목록 경로와 같이 다룬다.
- 순서: `COALESCE(last_message_at, created_at)` 내림차순, 같으면 `seq` 내림차순. 보관한 주제는 언제나 뺀다.
- `project_id`가 없으면 금융 공간(`kind`가 금융)을 뺀다. 없는 프로젝트는 404 `project_not_found`, 금융 공간의 id는 400 `invalid_request`다.
- 고객 주제(`origin.kind == "customer"`)는 `project_id`도 `q`도 없을 때 상태가 HOLDING·PAGING인 것만 넣는다. 거른 다음 `limit`을 센다.
- 상태는 `status.topic_status_map(store, project_id)`를 후보 주제가 있는 프로젝트마다 한 번씩 불러 읽는다. 이 함수는 고치지 않는다. 기다림은 `views.waiting_on`으로 내보낼 줄을 한꺼번에 읽는다. `views.topic`은 내보낼 줄에만 부른다.
- 새 오류 코드·이벤트·표·색인은 없다.

### 4.2 상태와 함수 (D가 만들고 H·W·Q·C가 쓴다)

```js
// initialState에 더하는 칸
recents: { items: [], truncated: false, loaded: false, loading: false, error: null },
found: null,        // { projectId, q, items, truncated, loading, error }. 프로젝트 안 목록이나 검색 결과
drawer: false,

// api.js
recentTopics({ projectId, q, limit } = {})      // GET /recent-topics

// store.js
waitingTopicIds(state)   // string[]. 답할 주제 id. waitingCount(state).count와 길이가 같다. 허락·질문(오래된 순) 다음 카드

// session.js
readRecents()                              // 최근 목록 다시 읽기. onLive마다 스스로 부른다
findTopics({ projectId = null, q = '' })   // found를 채운다. 마지막 요청만 반영한다
clearFound()
topicOf(id)              // Topic | null. topics, recents, found, 열린 주제, 메모리의 대화 순으로 찾는다

// ui.js
openDrawer(), closeDrawer()                // ui.onChange가 drawer 변화에도 불린다. 창이나 확인이 열려 있으면 openDrawer는 아무것도 하지 않는다
```

- 이벤트 규칙: `topic.updated`는 같은 id를 새 값으로 바꾸고, 없으면 넣으며, 보관이면 뺀다. `recents`에는 `state.projects`에 있는 프로젝트의 주제만 넣고, 고객 주제는 HOLDING·PAGING일 때만 남긴다. `found`에는 `q`가 없고 프로젝트가 같을 때만 새로 넣는다. 정렬은 서버와 같다. `message.created`에는 주제 id와 글만 있고, 주제의 상태가 그대로면 `topic.updated`가 따라오지 않는다(예약 결과, 고객 채널의 글). 그래서 목록에 있는 주제면 `last_message_at`을 그 글의 `created_at`으로 올리고(더 이르면 그대로) 다시 정렬한다. `recents`에 없는 주제면 `readRecents()`를 부른다. 1초 안의 것은 한 번으로 모으고, 읽는 중이면 끝난 뒤 한 번만 더 읽는다. `found`에 없는 주제는 무시한다. 이벤트를 놓친 때는 `onLive`의 다시 읽기가 맞춘다.
- `removeTopic`은 두 목록에서도 뺀다. `openChat`과 `changeTopic`은 `topicOf`로 찾아 다른 프로젝트의 주제도 바로 연다.
- 로그아웃하거나 다른 사용자로 바뀌면 `initialState`로 모두 비워진다.

### 4.3 화면 뼈대 (이 대화가 index.html·main.js·base.css·sheet.js에 넣는다)

```html
<div id="room">
  <header id="header"><div id="office"></div><div id="headbar"></div><div id="headtools"><div id="callbutton"></div></div></header>
  <main id="card"><div id="chat"></div><div id="dock">…전과 같다…</div></main>
</div>
<div id="drawer"></div>
```

```js
const office = mountOffice(byId('office'), deps);
//   office.onStatus(fn) → off()   fn({ text, motion })을 바로 한 번, 그 뒤 바뀔 때마다 부른다
//   office.destroy()
mountHeader({ bar: byId('headbar'), tools: byId('headtools'), call: byId('callbutton') }, deps, { office });
mountDrawer(byId('drawer'), deps, { room: byId('room'), office });
```

- `mountChat(byId('chat'), deps)`는 그대로다. chat.js는 office.js처럼 `root.closest('#room')`으로 방을 찾아 `data-reading`을 단다.
- 층: `#header`는 `#room` 안에서 `position: absolute; inset: 0 0 auto; z-index: 3`이고 자체는 `pointer-events: none`이다. 누를 수 있는 자식만 켠다. `#room`의 위 여백은 없앤다.
- 서랍이 열리면 `#room`이 `inert`, 창·확인·결과물이 열리면 `#drawer`가 `inert`다(main.js).
- `#room`과 그 안의 스크롤 상자는 `touch-action: pan-y pinch-zoom`이다.
- sheet.js: 창의 인자에 `from`(요소)이 있으면 그것을 연 단추로 삼는다. 서랍 안의 누름도 기억하고 초점을 돌려준다.

CSS 변수(base.css의 `:root`):

| 이름 | 값 | 뜻 |
|---|---|---|
| `--head-h` | 68px. 폭 374px 이하나 높이 520px 이하에서는 52px | 머리의 높이. 관제실 창과 제목의 크기도 이 값을 따른다 |
| `--head` | `calc(var(--safe-top) + var(--head-h))` | 머리의 아래 끝(화면 맨 위부터) |
| `--soft` | 낮 `0 1px 2px rgb(36 50 74 / .07), 0 4px 16px rgb(36 50 74 / .06)`, 밤 `0 1px 2px rgb(0 0 0 / .2), 0 4px 16px rgb(0 0 0 / .18)` | 옅은 그림자 |

### 4.4 머리 (H)

- 관제실 창: 왼쪽 12px, 위 3px(안전영역 더함), 84×59, 반경 18px, 옅은 그림자. 그림의 폭은 창의 159.5%이고 왼쪽 -15.5%, 아래 -5%로 잘라 고양이와 노트북이 차게 한다. 일하는 동작(`work`·`glasses`)이면 배경색 1px 밖에 `--ok` 2px 테두리를 두른다.
- 제목과 상태: 창에서 14px 오른쪽의 두 줄. 제목 17px 굵게와 새 글의 점, 그 아래 상태 12.5px. 긴 제목은 한 줄로 줄이고 `확인 N`이나 알약과 겹치지 않는다.
- 알약: 창과 가운데를 맞춤, 오른쪽 14px, 높이 40px, 반경 20px, 단추 38×40, 아이콘 19px. 바탕은 낮 `#fff` 88%, 밤 `rgb(30 44 68 / .88)`. 누르는 자리는 44px.
- `확인 N`: 알약 왼쪽 옆, 높이 40px, 바탕 `#f2a900`, 글자 `#1a1400` 13px 굵게.
- 머리의 아래 끝에서 16px에 걸쳐 대화가 사라진다. 이 막은 머리가 그리며 대화에는 mask를 쓰지 않는다.
- 일하는 중(`BOARDING`이거나 관제실이 일하는 동작)이면 상태 글이 `--ok` 색이다.
- 대화 복사의 결과는 `ui.toast`로 알린다. `topicmenu`의 인자는 `{ topicId, from? }`다. 복사와 금고는 `topicId`가 열린 주제일 때만 보인다. 주제는 `session.topicOf`로 찾고 보관 여부는 `topic.archived`로 본다.

### 4.5 대화와 말풍선 (C, R)

- `.chat-body` 여백: 위 `calc(var(--head) + 13px)`, 좌우 12px. `.chat-stage::before`의 위쪽 막은 없앤다.
- `.chat-scroll`에 `scroll-padding-top: calc(var(--head) + 6px)`. chat.js의 `HOLD_PX`는 이 계산값으로 바꾼다. 보임 판정(`sight`)의 위쪽도 머리만큼 뺀다. 읽기 실패 줄과 빈 화면은 `--head` 아래에 둔다.
- C는 `row.update(message, context)`의 context에 `isSolo`(그 프로젝트의 멤버가 한 명이고 글쓴이가 그 직원)와 `isLatest`(마지막 답)를 넘긴다. R이 그것으로 그린다.
- 말풍선: 글자 15.5px, 줄 1.55, 줄 간격 14px. 답은 여백 11px 15px 12px, 테두리 없음, 반경 20/20/20/6, `--soft`. 내 글은 여백 9px 15px, 반경 20/20/6/20, 최대 82%. 시각 11.5px, 도구 폭 36px.
- 표: 폭 100%, 칸 여백 8px 6px, 첫 칸 왼쪽 0, 가로줄만, 마지막 줄은 줄 없음, 머리글은 옅은 색 0.9em, `nowrap`. 긴 글이 든 칸은 최대 폭을 두어 줄을 바꾼다.
- 고객 카드·승인 카드·아티팩트 칩의 모양은 바꾸지 않는다.

### 4.6 입력창 (I)

- 카드 여백 13px 10px 9px 18px, 반경 28px, 단추 36px(누르는 자리 44px).
- ＋(`composer-plus`)를 누르면 입력창 위에 작은 목록이 뜬다(끼워 넣기 팝업과 같은 방식, 초점은 입력칸에 남는다). 항목은 `composer-attach`, `composer-recall`, `setting-reasoning`, `setting-permission`이고 추론·허용은 지금 값을 함께 보인다. 바깥을 누르거나 Esc를 누르거나 항목을 고르면 닫힌다.
- 지난 글이 없거나 보낼 수 없는 주제에서의 규칙은 지금과 같다. 추론이나 허용이 기본값이 아니어도 칩을 따로 보이지 않는다.
- 입력칸의 안내 글은 시안대로 `Hermes에게 메시지`까지다. 뒤에 붙던 `· @직원, /commands, /skills`는 뺀다. 320px에서 잘리던 글이다.

### 4.7 서랍 (G, W, Q)

```js
// swipe.js (G)
bindSwipe({ room, panel, shade, window, opened, canOpen, isBlocked, onDrag, onEnd }) → off()
//   opened(): 'left' | 'right' | false   canOpen(side), isBlocked(): boolean
//   onDrag(progress, side)  0(닫힘)~1(열림). 끄는 동안 프레임마다 한 번
//   onEnd(open, side)       놓거나 취소됐을 때 한 번. 취소면 시작 전 상태
```

- 시작 판정: 가로로 10px 넘게, 세로의 1.5배 넘게 움직였을 때. 닫힌 상태에서 오른쪽으로 밀면 왼쪽 서랍, 왼쪽으로 밀면 오른쪽 서랍이고, 열린 상태에서는 그 서랍이 들어가는 쪽만 받는다. 0.5초 넘게 가만히 누른 뒤의 움직임은 글자 고르기로 보고 시작하지 않는다. 끌기가 시작되면 그 손가락의 누름(click)은 막는다. 음성 통화 중에도 밀어서 연다.
- 서랍: 폭 `min(328px, 100% - 52px)`, 오른쪽 반경 22px, 바탕 `--bg`, 막은 `rgb(20 28 44 / .42)`. 늘 DOM에 있고 닫히면 `inert`와 `visibility: hidden`이다. 여닫기는 0.26초 `cubic-bezier(.2,.8,.2,1)`.
- 오른쪽 서랍은 같은 판을 좌우로 뒤집어 쓴다(`state.drawer`가 `'right'`, 층의 `data-side`). 프로젝트 이름과 ＋, 주제 목록만 있다. 이미 가진 주제를 먼저 보이고 열 때마다 `GET /recent-topics?project_id=`로 다시 읽는다. 열린 프로젝트가 없으면 나오지 않는다. 검색은 왼쪽 서랍에만 있다.
- 위에서부터 검색칸과 ＋(40px), `최근 대화`, 구분선, `프로젝트`, 맨 아래 고정 줄(연결·알림·계정). 서랍 안쪽 좌우 여백은 14px이다.
- 줄: 최소 50px, 제목 15px, 둘째 줄 12px. 지금 열린 주제는 `aria-current`와 옅은 바탕. 앞의 점은 새 답이 있거나 답할 것이 있을 때.
- 때: 1분 안 `방금`, 1시간 안 `N분 전`, 오늘 `N시간 전`, 어제 `어제`, 올해 `M월 D일`, 그 밖 `YYYY. M. D.`.
- 최근 대화는 처음 4줄만 보이고 `더 보기`를 누르면 받은 30줄까지 펼친다. 서랍을 닫으면 다시 4줄이다.
- 검색은 입력이 0.25초 멈추면 보낸다. 한글 조합 중의 글자도 찾는다. 서랍이 닫히면 검색과 프로젝트 화면을 비우고 처음으로 돌아간다.
- 열 때 초점은 서랍에 두고 검색칸에는 두지 않는다(키보드가 뜨지 않게).
- 서랍이 열린 동안 오는 배너는 검색칸 아래에, 프로젝트 안이면 `뒤로` 줄 아래에 뜬다. 알림에서 주제를 열면 서랍도 닫는다.
- 길게 누르기: 0.5초, 10px 넘게 움직이면 취소. `ui.open('topicmenu', { topicId, from: 줄 })`.
- Q: counts.js가 `topicSummary`와 `marksOf`(projects.js의 것 그대로)를 내보낸다. topics.js는 `waiting` 창만 내보낸다. 창의 내용과 문구는 그대로다.

### 4.8 testid

| | 이름 |
|---|---|
| 새로 생김 | `header-open`(그림과 제목을 덮는 단추), `composer-plus`, `drawer`, `drawer-shade`, `drawer-search`, `drawer-new`, `drawer-back`, `drawer-more`, `drawer-empty`, `drawer-reload`, `drawer-stream`, `drawer-reconnect`, `drawer-notify`, `drawer-account`, `drawer-user` |
| 그대로 | `topic-title`, `stream-state`(상태 글, `data-state`), `header-waiting`, `chathead-menu`, `chathead-code`·`chathead-status`·`chathead-copy`·`chathead-shield`(⋯ 창 안), `topicmenu-*`, `rename-*`, `shield-guide`, `voice-*`, `office`, `office-canvas`, `office-setup`, `topic-item`·`project-item`(서랍), `pending-topic`, `topic-reload`, `topic-more`, `topics-empty`(waiting 창), `logout`, `setting-model`·`setting-context`·`setting-reasoning`·`setting-permission`, `composer-attach`, `composer-recall` |
| 없어짐 | `header-identity`, `header-elsewhere`, `header-running`, `topic-open`, `header-new`, `chathead-notice`, `office-tower`, `project-stream`, `project-reconnect`, `project-notify`, `project-user`, `topic-search`, `topics-new`, `setting-options` |

### 4.9 시험 도우미 (T1, T2, T3)

- T3이 `webapp_server.py`와 `webapp_cdp.py`를 맡는다. 더하기만 한다. 이미 있는 이름, 인자, 기본값, 돌려주는 값은 바꾸지 않는다.
- T1과 T2는 두 파일을 고치지 않는다. 자기 시험 파일 안의 도우미로 풀고, 두 파일에 꼭 필요한 것이 있으면 이름과 쓰임을 이 대화에 알린다. 이 대화가 T3에 전한다.
- `test_webapp_smooth.py`는 T2가 고치기만 하고 돌리지 않는다. 세 갈래가 끝난 뒤 이 대화가 혼자 돌린다.

## 5. 갈래

작업 폴더는 하나를 함께 쓰고 담당 파일은 겹치지 않는다. 경로 앞의 `W/`는 `plugin/dashboard/webapp/`, `N/`은 `plugin/tests/webapp/`이다.

| ID | 맡은 일 | 담당 파일 |
|---|---|---|
| S | 최근 목록 경로 | `plugin/hejo_app/api.py`, `plugin/hejo_app/service.py`, `plugin/tests/test_recent_topics.py`(새), `plugin/tests/test_contract_examples.py`(정규식과 11→12) |
| D | 상태와 통신 | `W/js/contract.js`, `api.js`, `store.js`, `session.js`, `ui.js`, `N/api·store·session·ui.test.mjs` |
| H | 머리·관제실·⋯ | `W/js/views/header.js`, `office.js`, `chathead.js`, `voice.js`, `W/js/office/player.js`, `W/css/header·office·chathead·voice.css`, `N/office-player.test.mjs` |
| C | 대화 스크롤 | `W/js/views/chat.js`, `W/css/chat.css`, `N/chat.test.mjs` |
| R | 말풍선과 표 | `W/js/views/chatrow.js`, `W/css/chatrow.css`, `W/css/markdown.css`, `N/chatrow.test.mjs` |
| I | 입력창 | `W/js/views/composer.js`, `W/js/views/settings.js`, `W/css/composer.css`, `W/css/settings.css`, `N/composer.test.mjs`, `N/settings.test.mjs` |
| G | 밀기 | `W/js/swipe.js`(새), `N/swipe.test.mjs`(새) |
| W | 서랍 | `W/js/views/drawer.js`(새), `W/css/drawer.css`(새), `N/drawer.test.mjs`(새) |
| Q | 옛 창 정리 | `W/js/counts.js`, `W/js/views/projects.js`(삭제), `W/css/projects.css`(삭제), `W/js/views/topics.js`, `W/css/topics.css`, `N/counts.test.mjs` |
| T1 | 큰 화면 시험 고치기 | `plugin/tests/test_webapp_light.py` |
| T2 | 나머지 화면 시험 고치기 | `plugin/tests/test_webapp_browser.py`, `test_webapp_smooth.py`, `scripts/webapp/webkit_check.swift` |
| T3 | 새 화면 시험 | `plugin/tests/test_webapp_drawer.py`(새), `plugin/tests/webapp_server.py`, `plugin/tests/webapp_cdp.py` |

이 대화만 고치는 공유 파일: `W/index.html`, `W/js/main.js`, `W/js/commands.js`, `W/js/views/sheet.js`, `W/js/views/notify.js`, `W/css/base.css`, `W/css/sheet.css`, `W/css/notify.css`, `N/commands.test.mjs`, `N/testids.json`, `plugin/tests/test_webapp_static.py`, `docs/api-contract.md`, `docs/ARCHITECTURE.md`, `CHANGELOG.md`, `docs/changes/webapp-drawer/`.

순서:

1. 이 대화가 계약 글을 고쳐 `contract:` 커밋을 만든다.
2. S·D·H·C·R·I·G·W·Q 아홉 갈래가 동시에 시작한다. 그동안 이 대화가 공유 파일을 고친다.
3. 아홉 갈래가 모두 끝나면 이 대화가 합쳐 화면을 띄워 보고, `node` 시험과 정적 시험을 통과시킨다.
4. T1·T2·T3이 동시에 시작한다. 화면이 있어야 시험을 돌릴 수 있으므로 실제 선행은 아홉 갈래 전부다. 상태 블록에는 선행을 하나만 적을 수 있어 `W`로 적었다. 이 동안 제품의 결함이 나오면 해당 갈래가 고친다.
5. 이 대화가 전체를 점검하고 커밋한다.

가장 긴 선행 사슬: 계약 → 제품 갈래 하나 → 통합 → 시험 갈래 하나 → 전체 점검.

갈래 지시에 넣을 것: 이 문서의 4절과 담당 AC, 담당 파일, `담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다`, 커밋·푸시 금지, 실제 `~/.hermes`·키체인·9119 포트 금지, 웹앱의 금지 이름(인라인 스타일, `innerHTML`, 브라우저 저장소, `console`), 끝날 때 바꾼 파일·돌린 시험과 결과·남은 문제 보고. 담당 밖의 문제는 고치지 않고 보고한다.

## 6. 전체 점검

1. `node --test plugin/tests/webapp/*.test.mjs`
2. 서버 시험: `test_recent_topics.py`, `test_contract_examples.py`, `test_ac4_projects_topics.py`, `test_webapp_static.py`, 그다음 플러그인 전체
3. 화면 시험: `test_webapp_drawer.py`, `test_webapp_light.py`, `test_webapp_browser.py`, `test_webapp_office.py`. `test_webapp_smooth.py`는 다른 시험이 끝난 뒤 이 대화가 혼자 돌린다
4. `bash scripts/webapp/check-webkit.sh`. 모니터가 켜져 있고 잠겨 있지 않아야 한다. 못 돌리면 미실행으로 적는다
5. 낮·밤, 서랍, ＋ 목록, 여러 직원, 긴 표, 320px, 가로 화면을 그림으로 뽑아 시안과 맞춰 본다
6. `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`
7. 플러그인 전체 시험은 공용 시험 실행 도구로 돌리고, 화면 시험은 이 컴퓨터에서 돌린다

맥 앱 코드와 `docs/api-examples/`는 바꾸지 않으므로 앱 전체 시험은 돌리지 않는다. 바뀐 것이 있으면 그때 돌린다.

## 7. 남은 위험

| 위험 | 대응 |
|---|---|
| 실제 아이폰에서만 알 수 있는 것: 밀기의 손맛, 사파리 탭의 뒤로 가기 | 배포 뒤 사용자가 확인할 목록으로 보고한다. 값은 한곳에 모아 바로 고칠 수 있게 한다 |
| 아직 main에 없는 `hejo/head-sms`가 웹앱 파일과 화면 시험 17개를 고쳤다 | 먼저 들어간 쪽을 나중에 합치는 쪽이 받는다. 시작과 커밋 직전에 origin/main을 다시 확인한다 |
| `test_webapp_light.py`가 커서 T1이 가장 오래 걸릴 수 있다 | 도우미(`open_sheet`, `pick_project`, `open_topic`, `live`)를 먼저 고쳐 나머지 참조를 줄인다 |
| 되돌리기 | 저장 형식이 그대로라 커밋을 되돌리면 이전 화면으로 돌아간다 |
