# 갈래 공통 확정 사항

`handoff.md` 3판의 약속 가운데 구현 전에 더 좁혀 정한 것이다. 둘이 다르면 이 문서를 따른다. 기능과 수락 기준은 바뀌지 않는다. 계약 원본은 `docs/api-contract.md`(1.9.1절 **문자 다루기**, 5절 `SmsCard`, 6절 **헤드 문자**, 9.7절 9번, 10절)다.

## 1. 도우미 소켓

- `chats` 요청은 `{limit, unread_only, query?, chat_id?}`다.
  - `query`: 이름(연락처 이름·대화 이름) 부분 일치 또는 번호·메일 일치. 번호는 지역 `KR`로 정규화해 비교한다(`010-0000-0000`과 `+821000000000`은 같다). 모든 대화에서 찾은 뒤 `limit`으로 자른다.
  - `chat_id`: 그 대화 하나만 준다. 없으면 `not_found`.
  - 순서는 `last_at` 내림차순.
- `find_contact {name}`: 이름 부분 일치 또는 번호·메일 전체 일치. 없으면 빈 목록. 최대 20건.
- `history`: 결과는 오래된 것부터. `before`는 문자 `id`(정수)이고 그 문자보다 앞선 것만 준다. 없는 대화는 `not_found`.
- `search`: 결과는 최근 것부터.
- `after`: `rowid` 오름차순. 반응과 내가 보낸 것도 준다(거르기는 플러그인이 한다).
- `at`·`last_at`은 `2026-01-02T03:04:05Z` 모양의 UTC 문자열이다. `chat_id`·`id`·`rowid`·`next_rowid`는 정수, `generation`은 문자열이다.
- `sender`는 보낸 사람의 연락처 이름, 없으면 번호다. 내가 보낸 것은 빈 문자열이다.
- `text`는 첨부 자리 문자(U+FFFC)를 뺀 글이다. 사진만 있으면 빈 문자열이고 `attachments`가 1 이상이다.
- `id`는 요청의 값을 그대로 돌려준다. 요청 한 줄은 64KB까지 받는다.

## 2. 파이썬 경계

- `SmsP`의 실제 서명은 `plugin/hejo_app/head/types.py`에 있다. 인자는 모두 이름으로 넘긴다.
- `HeadOps.__init__`에 `sms: Callable[[], SmsP | None] = lambda: None`을 `settings` 바로 뒤에 더한다(`settings`와 같은 모양).
- 거절의 책임
  - 도구(P4): 턴 조건, 인자 모양과 범위(`limit` 1~50, `text` 길이, `to` 모양, `chat_id`와 `to` 중 하나), 문자 알림 턴의 `to`, `remind_at` 해석(기존 `remind`와 같은 함수로 UTC `format_ts` 모양으로 바꾼다. 지난 시각은 거절). `text`는 앞뒤 공백을 뺀 뒤 비어 있으면 거절한다.
  - 창구(desk): 꺼짐(`SMS_OFF`), 도우미 오류(`HELP`), 그 알림에 든 대화가 아님.
- 문자 알림 턴의 판정: `AnsweringTurn.wake_id`가 `HEAD_SMS_WAKE_PREFIX`로 시작한다. 이때 `origin_key`는 `wake_id`다. 이름표가 `wake_`인 깨우기 턴에서는 `sms_*`를 모두 거절한다.
- `sms_remind`는 사용자 글에 답하는 턴(`_settings_turn`과 같은 판정, `wake_id=None`) 또는 문자 알림 턴에서만 된다. `sms_chats`·`sms_read`·`sms_search`는 `index`처럼 보통 턴 어디서나 되고, 개인 대화를 참고한 턴의 제한은 기존 읽기 action과 같게 둔다.
- P5: `ctx.service.head_sms`(없을 수 있다. 없으면 `Refused(HELP["unavailable"])`, 읽기는 꺼짐). 켜기의 `parse`에서 `await desk.check(alerts=…)`를 부른다. 새 값이 켬일 때만 `card`가 참이다. 되돌리기(`undo`)는 켠 것을 끄는 쪽만 된다: 새 값이 켬일 때만 참. 끔을 되돌려 카드 없이 켜지 않는다.

## 3. 카드(P2)

- `Cards.add`의 `target`은 `{"chat_id": int}` 또는 `{"to": str}`에 `name`·`handle`·`is_group`을 더한 dict다. 표의 `target` 열에는 앞의 하나만 `json.dumps(…, sort_keys=True)`로 적는다.
- 같은 (`topic_id`, `origin_key`, `target`, `text`)의 카드가 있고 `stale`이 아니면 그 카드를 돌려준다(이미 보냈거나 취소한 것 포함). 없으면 새로 만들고, 같은 `delivery_id`·같은 `target`의 `waiting`은 `stale`로 바꾼다.
- `answer`는 `{"card": SmsCard, "topic_id": str}`를 준다. 주제 보기는 desk가 붙인다.
- `add`·`views_of`의 카드는 계약 5절 `SmsCard` 모양이다. `note`가 없으면 키를 뺀다.
- 보내기 직전 확인(만료, 헤드, 켬)과 `sending` 적기는 한 트랜잭션이다. 도우미 호출은 트랜잭션 밖이다. 결과를 적을 때 상태가 아직 `sending`인 행만 바꾼다.
- 실패 이유(`note`)는 `sms.HELP`의 문장을 쓴다. `maybe_sent`면 `unconfirmed`다. 예상하지 못한 예외도 `unconfirmed`다(보냈는지 모르기 때문이다).

## 4. 새 문자(P3)

- `text(wake_id)`는 엔진이 이벤트 루프에서 부르므로 도우미를 부르지 않는다. `tick`이 `post`를 부르기 전에 만든 글을 메모리에 두고 그것을 준다. 메모리에 없으면(서버가 다시 시작됨) `None`이고, 엔진이 그 전달을 실패로 닫아 다음 시도가 문자를 다시 읽는다. `query`도 메모리의 이름만 쓰고 없으면 `""`다.
- `chats_of(wake_id)`는 `batch`에 적은 대화 id로 답한다.
- 읽은 위치는 하나다. `cursor` 뒤의 문자를 매 틱 다시 읽는다(도우미가 더 있다고 하면 이어 읽는다). 거른 뒤 남은 것이 없으면 `cursor`를 끝으로 옮긴다. 남은 것이 있으면 가장 늦은 것이 60초 지났거나 가장 이른 것이 5분 지났을 때 묶는다. 묶음은 `rowid` 순서이고 20건이나 4000자를 넘으면 실은 마지막 문자까지만 넘긴다. `cursor`는 그 턴이 `done`일 때 옮긴다.
- '이미 답한 대화'는 그 문자보다 뒤에 내가 보낸 문자(반응 제외)가 같은 대화에 있는 것이다.
- 광고는 글 앞머리의 `(광고)`·`[광고]`(공백·전각 괄호 허용)와 `[Web발신]` 뒤에 이어지는 같은 표시로 본다. 인증번호는 "인증번호·인증 번호·인증코드·확인코드·verification code·OTP" 같은 말과 4~8자리 숫자가 함께 있는 것으로 본다. 말만 있거나 숫자만 있으면 거르지 않는다.
- 켜기 전 문자는 켤 때 `cursor`를 `latest`로 두는 것으로 거른다. `generation`이 바뀌면 `latest`에서 다시 시작하고 보내는 중인 묶음은 버린다.
- `ready`·`quiet`·`post`·`mask`는 생성자로 받는다. `mask`는 글을 만들 때 쓰지 않는다(인증번호를 가리지 않는다는 결정). 로그용으로도 본문을 쓰지 않으므로 이 인자는 **빼도 된다. 빼는 것으로 정한다**: `Watch(store, link, clock, *, ready, quiet, post)`.
- `tick`은 60초마다 막히는 스레드에서 불린다. 꺼져 있으면 도우미를 부르지 않는다. `settle`은 이벤트 루프에서도 불리므로 DB만 본다.
- 문자 사용만 켜고 알림은 끈 상태에서도 사용자가 부탁한 다시 알림은 돈다. 이때 새 문자는 읽지 않는다.
- 전달 상태는 `SELECT state FROM deliveries WHERE head_wake = ? ORDER BY seq DESC LIMIT 1`로 읽는다(`head/memory_store.py`의 `wake_settle`과 같다).

## 5. 시험 자료

- 번호는 `010-0000-0000`, `+821000000000`~`+821000000009`, 메일은 `user@example.com`만 쓴다. 저장소에 개인 경로를 적지 않는다.
- 파이썬 시험: `cd plugin && .venv/bin/python -m pytest -q -p no:cacheprovider <파일>`.
- 실제 `~/Library/Messages`, 실제 `~/.hermes`, 실제 `launchctl`, 키체인을 건드리지 않는다.
