# 웹앱 고객 카드·버튼과 고객 채널 오류 수정 — 설계 인계 (2판)

## 0. 기준
- 저장소 기준: 원격 main `b0df62b5816832d665fdf6ab5c9fd40b6d19c36a`(0.8.14). 저장소 파일의 줄 번호는 모두 이 커밋 기준이다.
- 저장소 밖 기준: 2026-12-24에 읽은 설치본. 설치된 Hermes는 v1.0.6. 착수할 때 대상 파일의 SHA-256을 기록하고, 적용 직전에 다시 대조한다. 달라졌으면 적용을 멈추고 다시 맞춘다.
- 운영 모드: 병렬개발. 이 대화의 점검은 **자체 점검**이다. 상태: 계획. 제품 코드 변경과 시험 실행 없음.
- 표기: `W` = `plugin/dashboard/webapp`, `P` = `$HERMES_HOME/profiles/<고객 채널 담당 프로필>`. 프로필 이름은 개인 칸이라 저장소 문서에 적지 않는다.

## 1. 공식 문서와 원본
`docs/api-contract.md` 1.13절, 5절 CustomerCard(772행), 6절 메시지 전송 멱등(1073행). 맥 원본: `apps/macos/HejoApp/Sources/HejoApp/Terminal/`의 `Logic/CustomerCardLayout.swift`, `Views/CustomerCardViews.swift`, `Views/InstagramReplyPreview.swift`, `Model/TerminalModel.swift` 3434–3462행.

### 현황과 원인

| 문제 | 근거 |
| --- | --- |
| 웹앱이 카드를 말풍선으로 그림 | `W/js/views/chatrow.js` 106–107행이 `card.markdown`을 글로 쓴다 |
| 웹앱에 버튼이 없음 | 같은 파일 244행이 버튼 대신 맥 안내 문구를 낸다 |
| "카드를 만들 수 없다" | `P/plugins/instagram-dm/__init__.py`의 `_REVISED_DRAFT_SHOW`(3180–3184행)가 없는 도구 `conduit_show`를 부르라고 하고, `_revised_draft_board_directive`(3198행)가 그 호출을 막는다. 그 도구를 주던 플러그인 폴더는 이미 없다. `P/logs/errors.log`에 차단 문구 53건 |
| 카드 자체는 정상 | `P/plugins/instagram-dm/watch.py`의 `_retry_draft`(918–945행)가 따로 올린다. 그 기록은 시작 55, 게시 50, 대상 아님 4, 기존 카드에 묶임 1, 시간 초과·오류 0 |
| 승인 뒤 무응답 경고 | `__init__.py` 3179행 `_SILENT_CUSTOMER_REPLY`가 `[SILENT]`를 시키고, Hermes `gateway/run_turn_persistence.py` 135–143행이 이를 경고로 바꾼다. `P/logs/gateway.log`에 거부 30건 |
| 카드에 `&lt;`가 보임 | `watch.py` `_escape`(562행)로 바꾼 글을 `_notice_card`(752–770행)가 풀지 않고 `reply`로 넘긴다. 전송은 원문을 쓴다 |
| 톡톡 자동 답안 실패 | `P/scripts/naver-talk/bridge.py` 357–380행이 `naver-talk-none` 도구 묶음을 자기 프로세스에만 만든다. 새 Hermes에서는 모델 호출이 게이트웨이에서 일어나 그 이름을 거절한다. `P/logs/errors.log`에 거절 23건 |

로그는 건수만 셌고 고객 글은 읽거나 옮기지 않았다.

## 2. 요구와 수락 기준

**REQ-0001 웹앱 카드 모양**
- AC-01: `Message.card`가 있는 글은 말풍선 대신 맥과 같은 카드(제목, 배지, 작은 글씨 줄, 구분선, 본문, 색 띠)로 보인다.
- AC-02: 추정 줄 수가 10을 넘으면 높이 190px로 접히고 `더 보기`/`접기`로 바뀐다. 추정은 맥과 같이 28자를 한 줄로 센다.
- AC-03: 인스타그램 주제에서 답장 글을 뽑을 수 있는 카드에만 `DM 미리보기`가 보이고, 시트에서 답장을 복사할 수 있다.
- AC-04: 그릴 수 없는 카드는 `card.markdown` 글로 보이고 버튼은 없다. 카드가 없는 글의 모양은 지금과 같다.

**REQ-0002 웹앱 카드 버튼**
- AC-01: 주제의 마지막 글이 `next`가 있는 카드일 때만 버튼이 보이고, 실제로 눌린다. 누르면 버튼 글자 그대로 그 주제에 한 번 보낸다. 다른 프로젝트의 카드를 `확인 필요`에서 연 경우도 같다.
- AC-02: 같은 카드의 같은 버튼은 서버에 한 번만 저장된다. 연속 누름, 전송 중, 실패로 남은 글, 전송됐지만 새 글이 아직 안 온 사이, 연결 끊김, 보관된 주제에서 막힌다. **응답을 못 받아 실패로 남은 글을 지우고 같은 버튼을 다시 눌러도** 서버 글은 하나다.
- AC-03: 응답을 못 받아 실패로 남은 글을 **지운 뒤** 다른 버튼을 누르면 새 번호의 새 글로 간다. 사용자가 뜻을 바꾼 것이며 맥도 같다. 전송 중이거나 실패한 글이 남은 동안, 그리고 새 글이 오기 전에는 다른 버튼도 막힌다.
- AC-04: 새 글이 오면 이전 카드의 버튼이 사라진다. `승인·거절은 맥 앱에서 해 주세요` 문구는 없어진다.

**REQ-0003 카드를 만들 수 없다는 오류** (저장소 밖)
- AC-01: 등록 결과, 고객 대화 안내, 차단 문구, 스킬과 기억 파일 어디에도 없는 도구를 부르거나 카드를 직접 올리라는 말이 없다. 마지막으로 등록한 초안의 승인 대기 카드가 정확히 한 장 올라가고, 승인하면 한 번 전송된다. 게시 전에 고객의 새 글이 오거나 초안을 다시 등록하면 옛 초안의 카드는 0장이고 전송도 0회다(지금과 같은 정상 동작).
- AC-02: 승인·거절·확인 뒤 안내가 4절에 적은 문장과 글자까지 같다. 직원의 답은 `처리 결과는 고객 카드에서 확인해 주세요.` 한 줄이다. 전송이 실패해도 결과가 `ok`일 수 있으므로(`watch.py` 2725행) 성공을 말하지 않는다.
- AC-03: 결과 카드의 `markdown` 속 답장 글은 원문과 같고, 여러 통은 대기 카드처럼 빈 줄로 잇는다. 카드 본문 조각은 공용 라이브러리의 기존 규칙대로 줄바꿈만 공백이 되고 `&lt;` 같은 기호가 보이지 않는다. 고객에게 보내는 글은 바뀌지 않는다.

**REQ-0004 네이버톡톡 자동 답안** (저장소 밖)
- AC-01: 조건을 모두 통과한 새 문의는 승인 없이 정확히 한 번 전송된다. 하루 한도 초과, 직접 응대 뒤 대기, 보류 고객, 수신 10분 초과, 첨부, 민감한 문의, 근거 없는 답, `mode: shadow` 중 하나라도 해당하면 전송 0회이고 사람 확인으로 넘어간다. `mode: off`이거나 꺼져 있으면 전송 0회이고 문의는 대기 상태 그대로다(`bridge.py` 589–592행).
- AC-02: 모델 호출에 도구가 없었음을 증명하지 못하면 전송 0회이고 사람 확인으로 넘어간다. 증명 조건은 다음을 모두 만족하는 것이고, 하나라도 읽을 수 없으면 실패다.
  1. 종료 코드 0, 표준 출력에 `talk_draft` 줄이 정확히 1개.
  2. 시도마다 시작 기록과 끝 기록이 `(api_request_id, retry_count)`로 하나씩 짝이 맞고, 요청마다 `retry_count`가 0부터 빠짐없이 이어진다. 감사 훅은 실패해도 모델 호출을 막지 않으므로 빠진 기록을 여기서 잡는다.
  3. 모든 시작 기록의 `tool_count`가 정수 0이고, 요청 본문이 실제로 있으며 `tools` 키가 없다.
  4. 모든 끝 기록의 도구 호출이 0이고, 마지막 기록이 `outcome=success`, `streaming=false`다.
- AC-03: 답 없이 종결한 질문은 새 답안에서 뺀다.
  - 시간순으로 읽다가 `resolved` 행을 만나면, 마지막 답(보낸 답장 또는 직접 답장) 뒤에 쌓인 `resolved`·`superseded` 질문을 그 행까지 뺀다. 뒤에 직접 답장이 와도 되살리지 않는다.
  - `unknown`·`failed`는 이미 전송됐을 수 있으므로 남긴다. 직접 답장으로 취소된 `cancelled`, 종결 앞의 답과 그 질문, 종결 뒤의 새 질문도 남긴다.
  - 모델에 주는 문맥, 첨부 판정, 민감 문의 판정이 모두 이 결과를 쓴다.
  - 답안을 만드는 동안 이 고객의 `resolved` 행이 늘었으면 그 답은 자동으로 보내지 않고 사람 확인으로 넘긴다. 종결은 보류를 풀지만 `revision`을 올리지 않기 때문이다(`bridge.py` 1285–1297행).

## 3. 반드시 유지할 계약
- API·DB·카드 자료 형식은 그대로다. 고객 채널 라이브러리가 남기는 기록 이름 `conduit_show`(HEJO `constants.py`의 `CUSTOMER_TOOL_NAME`)도 유지한다. 지우는 것은 그 도구를 부르라는 안내뿐이다.
- 고치는 플러그인은 `instagram-dm` 하나다. `AGENTS.md`가 금지한 `conduit_push`는 이 컴퓨터에 이미 없고, 다시 설치하거나 건드리지 않는다. Hermes 본체와 공용 `team-kit`도 고치지 않는다.
- 톡톡 정책값(`enabled`·`mode`·하루 한도·대기 시간)과 Hermes 설정 파일은 고치지 않는다.
- 웹앱 정적 검사: style 속성·외부 주소·저장소 API 이름 금지(주석 포함), modulepreload 목록 일치, testid 목록 양방향 일치.

## 4. 책임과 흐름

`customercard.js`(순수 판정) → `views/card.js`(DOM) → `views/chatrow.js`(줄에 끼움) → `outbox.js`(전송). 버튼의 보임·켜짐 판정은 `customercard.js`의 함수 하나이고, 그릴 때와 누르는 순간 같은 함수를 쓴다.

```js
// W/js/customercard.js — DOM·store를 모른다
layoutOf(card)            // → {title, next, sections:[{isRow, items}]} | null(그릴 수 없음)
                          //   items: {kind:'text', role, text, tone|null} | {kind:'badge', text, tone|null} | {kind:'divider'}
                          //   카드가 둘 이상이면 사이에 divider 하나뿐인 구획. 맥 CustomerCardLayout.swift와 같은 구조
summaryOf(card)           // → string  화면 읽기·pieces용 한 줄
needsFolding(card)        // → boolean  가로 구획은 최댓값, 세로는 합
instagramReplyText(card)  // → string | null
buttonState(state, topic, message) // → {visible, enabled, labels}
sendIdOf(message, label)  // → `card-${message.id}-${labels에서의 자리}`  항상 같은 값, 64자 이하
// W/js/views/card.js — ui·outbox를 모른다
createCard({onPress(label), onReply(text)})
                          // → {body, actions, update({card, buttons, isInstagram})}
                          //   body: 카드(message-text 안), actions: 버튼 줄(message-text 밖)
export const sheets       // {cardreply: {title:'인스타그램 DM 미리보기', kind:'sheet', mount}}  arg: {text}
// W/js/outbox.js
send(topicId, {text, to, attachments, mode, id})  // id가 없으면 지금처럼 newId()
// W/js/contract.js State
sentSeq: Object<string, number>  // 주제 → 내가 보낸 마지막 글의 seq. outbox.js만 쓴다. 초깃값 {}
```

- **줄(ROWS)이 하는 일**: 누르면 `outbox.send(topicId, {text: label, to: [], mode: 'queue', id: sendIdOf(message, label)})`. 받는 직원은 맥처럼 서버가 정하므로 `to`를 비운다. 답장 미리보기는 `ui.open('cardreply', {text})`로 연다. `isInstagram`은 찾은 주제의 `origin.kind === 'customer' && origin.source === 'instagram'`이다(맥 `ChatView.swift` 894행과 같다).
- **다시 그리기**: `chat.js`가 마지막 카드의 `buttonState`와 `isInstagram`을 계산하고, 그 값이 바뀌면 글 목록이 그대로여도 줄을 다시 맞춘다. 지금의 `rowsChanged`(101–102행)에는 `sends`·`sentSeq`·`stream`·`topics`·`chat.loading`이 없다. `sends`와 `sentSeq`는 `stateChanged`(86행)에도 더한다.
- **보임**: `chat.items.at(-1)`이 이 카드이고 그릴 수 있으며 `next`가 있다.
- **켜짐**: 이 주제의 `sends`가 없음, `(sentSeq[topicId] ?? 0) <= 카드 seq`, `stream === 'live'`, 대화를 읽는 중이 아님, 주제를 알고 보관되지 않음. 주제는 `topics.items`에서 찾고 없으면 `session.currentTopic()`(session.js 963행)을 쓴다. `확인 필요`로 연 주제가 이 경우다. 주제를 읽지 못하면 버튼은 꺼진 채이고 다음 연결이나 새로 읽기에서 풀린다(안전을 위한 의도된 동작).
- **중복 방지 두 겹**: (1) 카드와 버튼으로 정해지는 전송 번호를 `client_message_id`로 쓴다. 서버가 24시간 안의 같은 번호에 처음 응답을 돌려주므로 지우고 다시 눌러도 글이 하나다. (2) `sentSeq`가 전송 성공과 새 글 도착 사이에 다른 버튼이 눌리는 것을 막는다. 보낸 항목 제거와 `sentSeq` 기록은 같은 `store.update`에서 한다.
- **보내기 방식은 항상 `queue`**(의도한 차이): 답이 없을 때는 맥과 같다. 서버가 방식이 없는 요청을 `queue`로 본다(`service.py` 1084–1086행). 답이 진행 중일 때 맥은 사용자의 기본 방식을 따라 끼워 넣기가 될 수 있지만, 승인은 새 차례로 가야 고객 채널의 승인 처리가 실행되고 웹앱에는 그 설정이 없다.
- 배열·객체·문자열 여부를 모두 확인한다. type이 composed가 아니면 버리고, 모르는 role은 본문, 모르는 tone은 색 없음. 버튼 글자는 비었거나 겹치는 것만 빼고 원문을 쓴다. 글자 수는 `[...text].length`.
- testid: `card-next`, `card-fold`, `card-reply`, `card-reply-text`, `card-reply-copy`. 색은 기존 변수 `--ticket`·`--stamp`·`--error`와 경고색 하나. 버튼 줄은 좁은 화면에서 줄바꿈한다. 버튼과 접기의 누르는 자리는 기존 `tap` 클래스로 44px 이상이다. 접기 버튼은 `aria-expanded`, 카드는 `role=group`과 이름을 갖는다.

### 저장소 밖 변경

| 파일 | 바꾸는 것 | 소유·쓰는 주체·수명 |
| --- | --- | --- |
| `P/plugins/instagram-dm/__init__.py` | 2385·2389–2391행의 `inturn`·`board` 제거, 3179–3184행 두 안내 교체, `_revised_draft_board_directive` 삭제, 3307행의 안내 삭제. 가드는 인스타그램·톡톡 고객 대화에서 `conduit_show`를 **인자와 관계없이 모두** 막는다. 한 건이면 block, `tool_call` 묶음이면 그 항목만 뺀 modify, 고객 대화가 아니면 None | 개인 칸, 사용자 소유 코드. 승인 뒤 이 대화만 쓴다. git이 없어 백업이 유일한 되돌리기 수단 |
| `P/plugins/instagram-dm/watch.py` | `_post_draft`(1104–1120행)의 기존 카드 묶기 분기 제거, `_notice_card`에서 인용 줄을 `\n`으로만 나누고 인용 묶음 사이 빈 줄을 보존하며, `reply`로 넘기는 값만 `html.unescape`로 한 번 풀기 | 같음 |
| `P/skills/social-media/instagram-dm-owner-directed-replies/`, `P/memories/MEMORY.md` | `SKILL.md` 14·33·40·42행과 `references/approval-decide-quirks.md`의 '카드를 새로/다시 올린다' 문장을 '초안을 다시 등록하면 카드는 프로그램이 올린다'로, `[SILENT]` 안내를 아래 문장으로 교체. 기억 파일은 없는 도구를 말하는 문장 하나만 삭제 | 개인 칸. 원본은 이 파일. 담당 직원의 자동 복습도 쓴다 |
| `P/scripts/naver-talk/bridge.py` | `generate`·`model_child`(325–380행)를 새 명령과 감사 판정으로 교체, `tick`의 문맥에 AC-03 기준 적용 | 개인 칸, 사용자 소유 코드. 승인 뒤 이 대화만 쓴다 |
| `P/plugins/instagram-dm/naver_talk.py` | `register`(288행)에 답안 명령과 전용 작업 등록 | 같음 |

**새 안내 문장(글자까지 고정)**
- `_SILENT_CUSTOMER_REPLY`: `결과는 고객 카드에 남습니다. 답은 정확히 "처리 결과는 고객 카드에서 확인해 주세요." 한 줄로 끝내세요. [SILENT]나 NO_REPLY는 쓰지 마세요.`
- 초안 등록 뒤 안내: `초안이 등록됐습니다. 승인 대기 카드는 이 답이 끝난 뒤 프로그램이 올립니다. 그 전에 고객의 새 글이 오면 올리지 않습니다. 카드를 직접 만들지 말고 짧게 답하세요. 초안 전문이나 수신자는 답에 반복하지 마세요.`
- 차단 문구: `고객 카드는 직접 올리지 않습니다. 초안을 등록했다면 이 답이 끝난 뒤 프로그램이 올립니다. 등록하지 않았거나 다시 보여야 하면 초안 등록 도구를 한 번만 쓰세요. 지금은 짧게 답하고 끝내세요.`

**톡톡 답안 명령의 약속**
- 이름 `naver-talk-draft`, 전용 작업 이름 `naver_talk_draft`. 표준 입력으로 완성된 질문 전문을 받는다. 표준 출력에는 `{"type":"talk_draft","text":…,"audits":[{"phase","api_request_id","retry_count","tool_count","has_body","has_tools_key","tool_calls","outcome","streaming"}]}` 한 줄만 낸다. 실패하면 종료 코드 1이다. 감사에는 고객 글을 넣지 않는다.
- 모델은 공개 플러그인 API `ctx.llm.complete`로 부른다. 이 함수에는 도구 인자가 없고 도구를 실행하는 코드도 없다. 대화 기록을 만들지 않는다. 플러그인이 직접 등록한 작업 이름은 설정 변경 없이 쓸 수 있다(Hermes `agent/plugin_llm.py` 184–224행).
- 감사 훅 `pre_auxiliary_call`·`post_auxiliary_call`은 이 명령의 처리 함수 안에서만 걸고, `aux_task`가 이 작업인 것만 모은다. `register`에서 걸면 게이트웨이의 다른 호출까지 듣게 된다.
- 시간 제한: 시도마다 200초를 작업 기본값과 호출 인자 양쪽에 적는다(적지 않으면 60초에 끊긴다). 전체는 지금처럼 브리지의 240초(`bridge.py` 51행)가 끊고 사람 확인으로 넘긴다. 추론 강도는 `high`로 적는다.
- `bridge.py`의 `generate`는 지금과 같은 환경으로 `model-child`를 띄우고 AC-02를 판정한다. `model_child`는 이 명령을 실행하기만 한다.
- 사용량 기록은 보조 호출도 듣지만 토큰 수만 남긴다(`team-kit`의 `usage_ledger.py` 206–207행, 글을 넣지 않는 기록).
- 실행 중 상태(`P/state/`)와 데이터베이스는 고치지 않는다. 옛 상태에 `inturn`이 남아 있어도 무시된다.

### 검토한 대안

| 문제 | 버린 안과 이유 |
| --- | --- |
| 카드 오류 | 없어진 도구를 되살림: 규칙이 금지하고, 카드는 이미 다른 길로 올라간다. 가드까지 모두 삭제: 오래된 대화를 이어 쓰는 모델이 옛 호출을 반복할 때 바른 안내를 줄 수 없다 |
| 무응답 경고 | Hermes의 `allow_silence`를 켬: 일반 대화의 무응답까지 숨고, HEJO 엔진과 계약도 바꿔야 한다 |
| 톡톡 | `-t no_mcp`: 조건에 따라 검색 도구가 더해질 수 있고 0개를 증명할 수 없다. 빈 도구 묶음 등록: 공개 API로는 가짜 도구가 필요하고 증명 문제도 같다 |
| 웹앱 중복 방지 | `sentSeq`만 사용: 응답을 잃은 글을 지운 뒤를 막지 못한다. 전송 번호만 사용: 성공 직후 다른 버튼이 눌린다 |

## 5. 기존 경로 판정
- 교체: 웹앱의 카드 → 글 표시. 그릴 수 없는 카드의 대체 표시로만 남긴다.
- 제거: 맥 안내 문구, 카드 도구 호출 안내와 딸린 분기, 톡톡의 도구 묶음 이름 우회와 함수 바꿔치기.
- 유지: `_retry_draft` 게시 경로, 톡톡의 정책·승인·보류 판정.

## 6. 위험도와 증거 수준 (공통 5절 번호)

| 요구 | 위험도 | 적용 전 필요한 수준 | 적용 뒤 필요한 수준 |
| --- | --- | --- | --- |
| REQ-0001·0002 | 일반(중복 승인이 핵심) | 2 | 4: 배포 뒤 사용자의 아이폰에서 카드 확인과 버튼 1회 |
| REQ-0003 | 고위험(고객 응대 경로, git 없음) | 2 | 3: 다음 실제 등록·승인 뒤 카드 1장, 두 오류 건수 증가 0 |
| REQ-0004 | 고위험(승인 없는 고객 전송) | 2 + 다른 모델의 검증 통과 | 3: 지어낸 문의로 실제 모델 1회. 4: 첫 실제 문의의 자동 전송 1회 |

- **완료 판정의 상한**: 이 대화의 점검은 자체 점검이다. 고위험인 REQ-0003·0004는 구현에 참여하지 않은 다른 모델의 최종 검증 증거가 없으면 최대 **부분 완료**로 보고한다. 계획 검증은 이를 대신하지 않는다. 적용 뒤 수준의 증거가 없을 때도 부분 완료다.
- **다른 모델의 검증**: 사용자가 승인했다. 구현에 참여하지 않은 다른 회사 모델의 읽기 전용 세션에 원본과 수정본의 차이, 시험, 로그를 주고 REQ-0003·0004를 함께 검토받는다. 톡톡은 통과 전에 적용하지 않는다. REQ-0003은 사용자 결정에 따라 검증을 기다리지 않고 적용할 수 있으나 통과 전에는 부분 완료다.
- **되돌리기**: 적용 직전 바꿀 파일만 `$HERMES_HOME/backups/customer-cards-<시각>/`에 권한 700으로 복사하고 SHA-256을 적는다. 정상 동작을 사용자가 확인할 때까지 두고, 삭제는 사용자 확인 뒤에 한다. 되돌릴 때는 그 파일을 복원하고 플러그인이면 게이트웨이, 톡톡이면 브리지를 다시 시작한다.
- **되돌리는 조건**: 게이트웨이가 정상으로 뜨지 않음, AC-01의 정상 0장이 아닌데 승인 대기 카드가 안 올라오거나 두 장 올라옴, 의도하지 않은 고객 전송 1건, 도구 없음 증명 실패가 연속으로 남. 톡톡은 브리지를 먼저 멈춘 뒤 복원한다.

## 7. 변경 성격
의미 변경이다. 카드가 없는 글, 톡톡의 정책 판정과 승인 전송은 동작 보존 대상이며 기존 시험으로 비교한다.

## 8. 수락 시험

모든 시험의 상태: 명세 완료, 코드 작성 전, 실행 전, 독립 검토 전. `(신규)`가 없으면 이미 있는 시험이다.

| AC | 시험 | 기대값 출처 |
| --- | --- | --- |
| 0001-01 | `customercard.test.mjs`(신규) 예시 카드의 제목·배지·블록. `card.test.mjs`(신규) DOM 순서와 `role=group`·이름. 브라우저 `test_card_scene_*`(신규) | 계약 5절, 예시 `messages-list-card.json`, 맥 `CustomerCardLayout.swift` |
| 0001-02 | `customercard.test.mjs` 10줄과 11줄, 28자와 29자 경계. `card.test.mjs` `aria-expanded` 전환. 브라우저에서 접힌 높이 | 맥 상수 |
| 0001-03 | `customercard.test.mjs`에 맥 `InstagramReplyPreviewTests.swift` 사례 이식. `card.test.mjs`에서 톡톡 주제에는 버튼 없음, 누르는 순간 복사 | 맥 시험 |
| 0001-04 | `customercard.test.mjs` 깨진 모양 표(배열·객체·숫자·모르는 type). `chatrow.test.mjs` markdown 대체와 버튼 없음. 기존 `chatrow`·`chat` 시험 전부 | 계약 5절 |
| 0002-01 | 브라우저 `test_card_button_sends_label_once`(신규): 4개 버튼 각각을 누르고 서버 DB의 사용자 글 1건과 글자 확인. `test_card_button_from_another_project`(신규): `plugin/tests/test_webapp_light.py` 1546–1566행 장면에 이어 `확인 필요`에서 열고 눌러 서버 글 1건 확인. 주제가 목록 첫 쪽에 없는 경우를 포함 | 계약 6절, 예시 `messages-send-customer-button.json` |
| 0002-02 | `customercard.test.mjs` `buttonState` 조건별 표. `outbox.test.mjs` 제거와 `sentSeq`가 한 번의 갱신인지, 응답 유실 → 지우기 → 같은 버튼이 같은 번호인지. 브라우저 `test_card_button_lost_reply_is_saved_once`(신규): 카드가 보인 뒤 `server.stall_streams()`로 이벤트만 멈추고 `drop_sends = 1`로 저장 뒤 응답을 끊는다. 실패한 글이 있는 동안 모든 버튼이 꺼짐 → 지우면 켜짐 → 같은 버튼을 누름 → POST 2번, 같은 번호, 서버 사용자 글 1건. 무응답 판정 35초 안에 끝낸다. 연결까지 끊는 `lose_answer`·`go_offline`은 버튼이 사라져 쓰지 않는다. `test_card_buttons_wait_for_the_new_message`(신규): `stall_streams()`만 걸고 전송에 성공하면 모든 버튼이 꺼진 채 유지 | 계약 1073행 |
| 0002-03 | `outbox.test.mjs` 지운 뒤 다른 버튼은 다른 번호. `customercard.test.mjs` 전송 중·실패가 남은 동안·새 글이 오기 전에는 모든 버튼이 꺼짐 | 맥 `sendCardButton` |
| 0002-04 | `chat.test.mjs` 새 글이 오면 버튼 사라짐. 글 목록은 그대로인데 `stream` 끊김→live, 읽는 중→끝, 주제 보관→해제, 글이 먼저 오고 주제가 나중에 옴, `sends`, `sentSeq`가 각각 바뀌면 버튼 상태도 바뀜. 저장소 검색으로 맥 안내 문구 0건 | 계약 5절 |
| 0003-01 | `P/plugins/instagram-dm/tests/test_conduit_customer.py`: 등록 결과·문맥·차단 문구가 4절 문장과 같고 호출 지시가 없음(신규). **임시 Hermes의 실제 도구 실행기를 거쳐** 세 모양을 시험: `tool_call{calls:[conduit_show]}`, `tool_call{calls:[instagram_dm_draft, conduit_show]}`, 직접 `conduit_show`. 둘째는 등록 1회와 카드 1장, 나머지는 이미 등록된 초안의 카드 1장(신규). 아무것도 안 함·이미 게시됨도 1장이고 승인 시 전송 1회. 게시 전 새 문의면 0장·전송 0회(신규). 한 턴에 두 번 등록하면 1장(기존 T1010). 옛 `inturn` 상태에서 재시도 2번에 1장(신규). 스킬·기억 파일은 검색으로 0건 | 이 문서 AC, 기존 시험의 전송 1회 규칙 |
| 0003-02 | 같은 파일과 `test_legacy_platform_status.py`: 승인·거절·확인·톡톡 승인 네 문맥이 4절 문장과 글자까지 같음. 전송 실패인데 `ok`인 경우도 같음 | 4절 문장 |
| 0003-03 | `<3`, `A&B`, `&lt;`, `?a=1&copy=2`, 여러 줄, 두 통짜리 답장을 결과·실패·자동·직접·대기 카드에 넣어 `markdown`은 원문과 같고 본문 조각은 줄바꿈만 공백(신규). `customer`로 넘긴 글이 두 번 풀리지 않음. 원문 `&amp;`를 지키는 `P/plugins/instagram-dm/tests/test_conduit_customer.py` 394–407행 시험 유지 | 원문 자체 |
| 0004-01 | `test_talk_draft_end_to_end`(신규): **실제 `generate`와 자식 프로세스**에 가짜 답안 명령을 물려 문의 1건 → 가짜 전송 함수 정확히 1회, 본문 일치, `auto=1`. 막힘은 같은 경로에서 AC의 조건마다 하나씩 어겨 전송 0회·`owner`(`off`는 전송 0회·`queued`). 기존 `test_daily_limit`, `test_no_auto_send_in_off_or_shadow`, `test_attachment_before_latest_text_still_requires_owner`, `test_missing_evidence_and_bad_numbers_hold`, `test_auto_reply_resumes_after_direct_window`, `test_stale_send_limits`, `test_ready_state_recovers_to_owner`, `test_new_inquiry_after_resolve_obeys_send_hold` 유지 | 정책 파일과 기존 시험 |
| 0004-02 | `test_talk_draft_fails_closed`(신규): 정상 기록에서 한 가지씩만 바꿈 — 종료 코드 1, 결과 줄 0개, 2개, 감사 0건, 끝 기록 하나 빠짐, 중간 순번 빠짐, 둘째 시도만 도구 1개, `tools` 키, 본문 없음(잘림), 도구 호출 1, 마지막이 실패, 시간 초과. 각각 전송 0회·`owner`. 모델 글 안의 줄바꿈과 가짜 `talk_draft` 줄이 감사를 바꾸지 못함. **실제 명령의 감사가 사실인지는 단계 B가 가짜 모델 서버의 수신 기록과 대조한다** | 이 문서 AC, 서버가 받은 요청 |
| 0004-03 | `test_closed_questions_leave_history`(신규): 질문 → 종결 → 새 질문이면 답안 함수가 받은 문맥에 옛 질문 없음. 답장 → 질문(`superseded`) → 질문 → 종결 → 새 질문에서 앞의 답장과 그 질문은 남고 종결된 둘만 빠짐. 종결 → 직접 답장 → 새 질문에서도 빠짐. `unknown`·`failed`·`cancelled`는 남음. 종결 뒤 질문 2개는 모두 남음. 종결된 첨부와 종결된 예약 문의가 새 질문을 막지 않음. 답안 함수 안에서 `resolve`가 불리면 전송 0회·`owner` | 이 문서 AC |

**의도한 변경으로 고치거나 지우는 기존 시험** (이 목록 밖의 실패는 회귀로 본다)

| 파일 | 삭제 | 개정 |
| --- | --- | --- |
| `P/plugins/instagram-dm/tests/test_conduit_customer.py` | `_turn_card`와 카드 묶기 전용 T0201·T0202·T0212·T0213·T0215 | `inturn_draft`(895행), T0203·T0204, T0205·T0206·T0208, T0208 묶음(1088행), T0207, T0209, T0214, `[SILENT]`를 기대하는 470·498·501·519행, 버튼 없는 보드를 통과시키는 709행 |
| `P/plugins/instagram-dm/tests/test_legacy_platform_status.py` | — | 35–37행, L7(271·274행) |
| `P/plugins/instagram-dm/tests/test_naver_talk.py`, `test_talk_thread.py` | — | 가짜 `ctx`에 새 등록 함수 추가 |
| `P/scripts/naver-talk/tests/` | — | 옛 감사 줄을 쓰는 `test_model_process.py`의 `test_success_keeps_tool_audit_and_json_parsing`·`test_model_child_audit`, `test_bridge.py`의 `test_draft_pipeline_review`, `test_conduit_customer.py` 500행 |
| `plugin/tests/test_webapp_light.py`, `testids.json` | — | `SCENES`에 카드 장면(긴 본문과 답장이 있는 보드)과 답장 시트 장면, `NOT_BUTTONS`에 `card-reply-text`, 새 testid 5개 |

시간 초과 뒤 자식 정리 시험과 `test_model_child_skips_pending_source_update_tail`은 그대로 통과해야 한다. 없는 `conduit_push`를 불러오는 시험은 수정 전에도 실패하므로 기준 결과에 그렇게 적는다.

- **거짓 통과 막기**: 0002-02, 0003-01, 0004-01·02·03은 해당 판정을 임시로 뺀 사본에서 시험이 실패하는지 한 번씩 확인하고 결과를 기록한다.
- **저장소 전체**: 플러그인 전체 시험, `test_webapp_static.py`, `test_webapp_light.py`, `check-examples.py`, `check-private.sh`와 `--self-test`.

### 저장소 밖 시험의 실행 환경

| 단계 | 언제 | Hermes | 모델 | 네트워크와 자료 |
| --- | --- | --- | --- | --- |
| A. 단위·통합 | 구현 중 | 공식 저장소의 v1.0.6을 임시 폴더에 새로 받아 만든 가상 환경. 라이브러리로 불러 쓰고 `hermes` 명령은 실행하지 않음 | 가짜 함수 | 준비 단계의 내려받기만 허용. 시험은 외부 연결과 실제 `$HERMES_HOME` 쓰기를 막은 샌드박스에서 실행. 수정 전 결과를 먼저 기록 |
| B. 답안 명령 실행 | 적용 전 | 같은 임시 Hermes, 임시 `HOME`·`HERMES_HOME`. 답안 명령만 실행 | `scripts/hermes/fake_model_server.py`와 같은 방식의 루프백 가짜 서버(임의 포트, 받은 요청의 모양과 수를 기록) | 외부 연결 차단. 지어낸 매장 안내와 문의 |
| C. 실제 모델 1회 | 다른 모델의 검증 통과, 바뀐 내용 확인과 적용 승인, 백업·파일 적용 **뒤**, 브리지 재시작 **전** | 호스트에 설치된 Hermes. 서비스와 같은 환경 변수에서 `generate([지어낸 문의], 지어낸 안내)`를 한 번 부름. 운영과 같은 자식 실행과 감사 판정을 그대로 거친다 | 사용자가 쓰는 실제 모델 | 외부로 나가는 글은 지어낸 매장 안내·문의와 답안 규칙뿐. `Bridge` 객체를 만들지 않아 네이버 전송 경로가 없음. 실제 안내를 읽는 기존 `smoke` 명령은 쓰지 않음 |

- **B의 배치**: 임시 `HOME` 아래 `.hermes/profiles/<지어낸 이름>`에 `plugins/instagram-dm`과 `scripts/naver-talk`, `.hermes/plugin-store/team-kit`을 같은 상대 구조로 둔다. `installs/<이름>/facts.json`은 임시 가상 환경을 가리키게 하고, 지어낸 `config.yaml`에 가짜 모델 주소, `plugins.enabled`의 `instagram-dm`, `security.allow_lazy_installs: false`를 넣는다. 명부·금고·정책도 지어낸다.
- **B의 합격 조건**: `generate`가 실제 `model-child`와 실제 명령을 실행한다. (1) 정상 1회, (2) 첫 요청에 500을 주고 둘째에 답함, (3) 도구 호출을 돌려줌, (4) 답이 늦어 시간 초과(시험에서는 부모의 제한을 줄인다). 서버가 받은 요청 수와 감사의 시작 기록 수가 같고, 받은 모든 본문에 `tools`가 없고, 결과 줄이 1개이며, 임시 홈의 대화 기록이 0개다. (3)과 (4)는 거절된다.
- **C의 합격 조건**: AC-02의 증명 조건을 모두 만족하고 답안 JSON이 읽힌다. 시작 시각 뒤 `source`가 `tool`·`cli`인 새 대화 기록이 0건인지 건수만 확인하고, 있으면 다른 작업의 것인지 먼저 가린다. C가 실패하면 톡톡 파일을 복원하고 그 부분을 멈춘다. 다시 실행하려면 사용자에게 다시 묻는다.
- **프로젝트 규칙의 예외 범위**: `AGENTS.md`는 `check-compat.sh` 말고는 Hermes 실행을, 소스 읽기 말고는 `~/.hermes` 접근을 막는다. 이 작업의 예외는 다음뿐이다. (가) A·B의 임시 Hermes 실행과 C의 1회. (나) 4절 표의 파일 읽기·임시 복사·승인 뒤 적용, 백업 폴더 쓰기, 로그와 대화 기록의 건수 세기, 게이트웨이와 브리지 재시작. 승인 근거는 11절이다. 그 밖의 접근과 호스트 `hermes` 명령은 하지 않는다.
- 임시 사본에는 `P/plugins/instagram-dm/`, `P/scripts/naver-talk/`, `plugin-store/team-kit/`의 코드와 시험, 고칠 스킬·기억 문장만 같은 상대 구조로 복사한다. `state`·`logs`·`.env`·계정·정책·데이터베이스는 복사하지 않고 지어낸 값으로 채운다. 시험 준비 코드가 찾는 정책 파일은 지금 없으므로 `fixed-policy:instagram-dm.rules` 여닫는 표시를 넣어 지어내고, 그 문구만 보는 시험은 결과를 따로 적는다.
- 임시 사본은 작업이 끝나면 지운다. 그 전에 차이와 로그를 6절의 백업 폴더 안에 권한 700으로 두고 백업과 같은 때에 지운다.

## 9. 작업 범위와 갈래

**병렬 갈래: 있음.** 저장소 안 3갈래와 저장소 밖 2갈래다. CARD, SEND, 저장소 밖 2갈래가 동시에 시작한다. 가장 긴 선행 사슬은 CARD → ROWS다. `chatrow.js`가 `card.js`를 불러오므로 ROWS는 CARD 없이 시험할 수 없다. 카드 판정과 화면을 두 갈래로 더 나누지 않은 이유도 같다.

| 갈래 | 담당 파일 | 선행 | 난이도 | 맡는 AC | 완료 조건 |
| --- | --- | --- | --- | --- | --- |
| CARD | `W/js/customercard.js`, `W/js/views/card.js`, `W/css/card.css`, `plugin/tests/webapp/customercard.test.mjs`, `plugin/tests/webapp/card.test.mjs` | 없음 | 보통 | 0001-01~04, 0002-02·03의 판정 | 자기 시험 전부 통과 |
| SEND | `W/js/outbox.js`, `W/js/contract.js`, `plugin/tests/webapp/outbox.test.mjs` | 없음 | 보통 | 0002-02·03의 전송 | 자기 시험 전부 통과 |
| ROWS | `W/js/views/chat.js`, `W/js/views/chatrow.js`, `W/css/chatrow.css`, `plugin/tests/webapp/chat.test.mjs`, `plugin/tests/webapp/chatrow.test.mjs` | CARD | 어려움 | 0001-04, 0002-01·04 | 자기 시험 전부 통과(전송은 가짜 outbox) |

통합은 이 대화가 맡는다: `index.html`(스타일·modulepreload·아이콘), `main.js`(시트 등록), `testids.json`, 브라우저 시험(`SCENES`·`NOT_BUTTONS` 포함), `CHANGELOG.md`, `docs/ARCHITECTURE.md` 157행(웹앱 화면 메모리에 "주제별로 마지막에 보낸 글의 순번" 추가). 계약 1.13절과 5절의 규칙은 바뀌지 않으므로 고치지 않는다.

저장소 밖 작업은 저장소 경로가 아니어서 branches에 적을 수 없다. 임시 사본에서 두 하위 에이전트가 동시에 한다. 완료 조건은 각각 0003과 0004의 시험 통과다. 하나는 `__init__.py`·`watch.py`·스킬·기억과 그 시험, 다른 하나는 `bridge.py`·`naver_talk.py`와 그 시험이다. 파일이 겹치지 않고, 둘 다 실제 `$HERMES_HOME`에 쓰지 않는다.

**금지**: 진행 중인 `hejo/approval-report-fix` 작업의 파일(`store.js`·`session.js`·`counts.js`·`push.js`·`secure.js`, `views/`의 `approvals`·`artifact`·`projects`·`topics`), VERSION, Hermes 본체. `test_webapp_light.py`는 그 작업과 겹치므로 이 대화만 고친다. 그 작업이 먼저 main에 들어가면 통합 전에 새 main 위에서 다시 맞춘다.

**적용 순서(저장소 밖)**
1. 카드 오류·무응답: A 통과 → 바뀐 내용을 보여 주고 사용자 승인 → 해시 대조·백업 → 플러그인·스킬·기억을 함께 적용 → 게이트웨이 한 번 재시작 → 건수 확인. 재시작 직전에 `watch.py`의 승인·거절·확인·재시도 프로세스가 0개인지 프로세스 목록으로 확인한다. 게이트웨이는 모든 직원이 함께 쓰므로, 일하는 직원이 없는 때를 사용자가 승인 질문에서 고른다. 승인을 기다리는 카드는 남아 있어도 된다.
2. 톡톡: A·B 통과 → 다른 모델의 검증 통과 → 바뀐 내용과 판정을 보여 주고 사용자 승인 → 해시 대조·백업 → 파일 적용 → C → 브리지 재시작 → 상태 확인.

톡톡 파일을 적용한 뒤 브리지를 재시작하기 전에 문의가 와도 **전송은 일어나지 않는다**. 실행 중인 옛 브리지는 옛 감사 줄을 찾지 못해 사람 확인으로 넘긴다(`bridge.py` 346–353행). 다만 그 문의는 새 명령을 거쳐 평소처럼 실제 모델에 전달될 수 있다. 그래서 대기 문의가 0건일 때 적용하고 바로 C와 재시작을 잇는다.

## 10. 가정·미확정 (착수를 막지 않음)
- 서비스 환경에서 실제 모델 로그인이 되는지는 C에서만 알 수 있다. 안 되면 톡톡만 멈춘다.
- 네이버에서 들어오는 수신은 실제 새 문의로만 확인된다.
- 이전 실패로 보류된 고객은 계속 사람 확인으로 간다. 의도된 안전 동작이고 보류를 일괄로 풀지 않는다.
- 이미 시작된 고객 대화에는 옛 기억 문장이 남을 수 있다. 이때는 가드의 새 문구가 바로잡는다. REQ-0003 AC-01의 "어디에도 없다"는 현재 파일과 새 안내 기준이다.
- 연결이 돌아온 직후 대화를 다시 읽는 짧은 동안에는 옛 카드의 버튼이 켜져 있을 수 있다. 이때 다른 기기에서 이미 승인한 카드를 눌러도 고객에게 두 번 가지 않는다. 고객 채널이 카드 뒤 첫 사장 메시지만 받기 때문이다(`watch.py` 2458행, 톡톡은 `test_sent_repeat_approval_is_not_a_second_send`). 글은 하나 더 남는다.
- 담당 직원의 자동 복습이 스킬 문구를 되돌릴 수 있어 적용 뒤 며칠간 확인한다.

## 11. 사용자 확인
모두 질문 도구나 사용자의 글로 직접 받은 결정이다.
- 2026-12-24: 담당 직원 폴더의 스킬·설정·오류 기록 읽기를 허락했다(고객 글과 키는 제외).
- 2026-12-24: 카드 안내와 무응답 경고를 둘 다 고친다. 백업한 뒤 고치고, 적용과 게이트웨이 재시작 직전에 바뀐 내용을 보여 준다. 게이트웨이는 끝에 한 번 재시작한다.
- 2026-12-24: 톡톡은 승인 없는 자동 전송까지 되살린다. 웹앱 버튼은 실제로 동작해야 한다.
- 2026-12-25: 임시 폴더에 새로 받은 Hermes와 가짜 모델로 시험한다. 바뀐 내용을 보고 승인한 뒤, 켜기 직전에 지어낸 문의로 실제 모델을 한 번 부른다. 고객 글은 쓰지 않고 네이버로 보내지 않는다.
- 2026-12-25: 톡톡 자동 전송은 이 작업에 참여하지 않은 다른 회사 모델의 검증을 통과한 뒤 켠다. 웹앱과 카드 오류 수정은 그 검증을 기다리지 않는다.
