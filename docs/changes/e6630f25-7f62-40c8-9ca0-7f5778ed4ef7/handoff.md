# 헤드 음성대화: 계획과 인계

상태: 2판(계획 검증 1회차 BLOCKED 반영, 처분은 `plan-review.md`) · 작성일 2026-12-22 · 진행 방식: 병렬개발

`[확인]`은 코드나 실행으로 직접 본 것, `[제안]`은 이 계획이 정한 것, `[미확정]`은 구현 중 확인할 것이다. `H/`는 `apps/macos/HejoApp/Sources/HejoApp/`, `HT/`는 `apps/macos/HejoApp/Tests/HejoAppTests/`, `P/`는 `plugin/hejo_app/`의 줄임이다.

## 0. 기준

- base_commit: `0cf482ecc885b4b0641c41f4148b94d774f41317`(원격 `main`과 같은 커밋 `[확인]`). 시작할 때 main이 앞서 있으면 9.1절 공유 파일과 겹치는지 보고 기준을 갱신한다.
- 작업 브랜치 `[제안]`: `hejo/voice-call`, 별도 worktree. `VERSION`은 올리지 않는다.
- 확정 시안: 같은 폴더 `design.html`(내용은 모두 예시). 마이크 시험 코드: `webview-mic-spike.swift.txt`.
- 사용자 결정(2026-12-22): 음성대화는 헤드하고만 한다. 평소에는 빠르고 가벼운 모델, 고급 모델은 요청할 때만 쓴다. 기존 화면 구조를 유지한다. 통화 버튼은 '내 답 필요' 왼쪽이다. 기능은 Hermes의 음성 기능을 그대로 쓴다.
- 승인 상태: 사용자가 시작 화면에서 이 작업의 진행을 승인했다. 3절 "계약 변경" 목록은 1판 보고 본문에서 알렸다. 2판에서 바뀐 것(다른 Hermes 음성에 미치는 영향, 끄기와 되돌리기)은 2판 보고에 적고, 실제 설정 변경은 사용자가 앱에서 영향 안내를 보고 '음성대화 켜기'를 눌러야만 일어난다.

## 1. 공식 문서

`docs/ARCHITECTURE.md` 3·4·7절, `docs/api-contract.md` 1.1·1.5·1.7·5·6·9·10·14절, `AGENTS.md`. Hermes 쪽 근거는 v1.0.6 소스(최소 버전 v1.0.2에도 음성 경로 두 개와 `voice_turn`이 있다 `[확인]`).

## 2. 요구와 수락 기준

### REQ-V01 통화
- AC-01 '헤드 통화'를 누르면 통화가 연결되고, 말하면 헤드의 답이 음성으로 나온다. 말한 글과 답은 관제실의 그날 음성대화 주제에 남는다.
- AC-02 헤드가 말하는 도중 끼어들면 소리가 멈추고 새 말을 듣는다. 음소거 중에는 소리가 전달되지 않는다.
- AC-03 "끊어 줘"처럼 한국어로 말하거나 끊기를 누르면 끝난다. 통화 중에는 마이크 사용 표시가 켜져 있고, 끝나면 꺼진다.
- AC-04 터미널을 닫아도 통화가 이어진다(설정으로 끌 수 있다). 화면 잠금·잠자기·앱 종료·서버 전환·헤드 변경 때는 끊는다.
- AC-05 연결이 끊기면 이유와 '다시 연결'이 보인다. 3분(설정) 동안 아무도 말하지 않고 헤드도 일하지 않으면 저절로 끊는다.

### REQ-V02 빠른 답과 고급 답
- AC-01 평소 요청은 가벼운 모델로 추론 없이 답한다. 가벼운 모델을 정하지 않았으면 헤드의 원래 모델이 추론 없이 답하고, 설정에 그 사실을 안내한다.
- AC-02 "고급 모델로 해줘"라고 말하거나 '고급'을 누른 뒤의 요청 **한 번**만 헤드의 원래 모델·추론으로 답한다. 그 답에 '고급'이 표시되고 다음 요청은 빠른 답으로 돌아온다.
- AC-03 고급 답을 기다리는 동안 진행 상황을 말해 주고, 취소할 수 있다.

### REQ-V03 안전
- AC-01 허락·질문·보안 입력은 말로 처리되지 않는다. "화면에서 확인해 주세요"라고 안내만 하고 기존 카드로만 처리한다.
- AC-02 ChatGPT 계정 외의 유료 경로로 통화하지 않는다. 4.5절의 세 관문 중 하나라도 어긋나면 연결하지 않는다. 한도가 차면(429) 안내하고 끝내며 다시 시도하지 않는다.
- AC-03 음성 원본은 HEJO 어디에도 저장하지 않는다. 웹 보기에는 쿠키·서버 주소·토큰·프로필 이름을 넘기지 않는다.
- AC-04 헤드가 아닌 직원의 주제나 일반 프로젝트에 `voice` 필드를 보내면 400이고 아무것도 저장되지 않는다.

### REQ-V04 화면
- AC-01 버튼·통화 줄·첫 사용 안내·끊김·종료 기록·펫 말풍선·메뉴 막대·설정이 시안과 같다(6절의 뺀 것 제외). 라이트·다크, 최소 창 너비에서 겹치거나 잘리지 않는다. 좁으면 주제 이름이 먼저 줄어든다.
- AC-02 통화 중 음성대화 주제의 이륙·완료 알림·안 읽음·펫 답장 말풍선은 뜨지 않는다. 허락·질문·실패 알림과 다른 주제의 알림은 그대로다.
- AC-03 헤드 미지정, 이 기능이 없는 Hermes(404), ChatGPT 로그인 없음, 마이크 거부가 각각 다른 안내로 보인다.

### REQ-V05 설정
- AC-01 설정 > 관제실 > 음성대화에서 가벼운 모델·목소리·말투(서버), 먼저 인사하기·터미널 닫아도 이어가기·자동 끊기(이 Mac)를 바꿀 수 있고 다음 통화부터 적용된다.
- AC-02 켜기 전에 이 설정이 헤드 프로필의 다른 Hermes 음성 기능에도 적용된다는 것과 지금의 계정 방식이 무엇으로 바뀌는지 보인다. 켜기를 누르기 전에는 헤드 프로필에 아무것도 쓰지 않는다.
- AC-03 '음성대화 끄기'를 누르면 HEJO가 쓴 값만 켜기 전 값으로 돌아간다. 그 사이 사용자가 직접 고친 값은 건드리지 않는다.

## 3. 유지할 계약과 바꿀 계약

유지: 기존 전송·끼워 넣기·중단·승인 경로, Hermes 본체 무수정, `hermes_surface.json`의 필수 항목, 개인 칸 규칙, 화면 구조.

계약 변경(승인 대상):
1. HejoCore가 Hermes 표준 경로 두 개를 새로 부른다: `GET /api/audio/voice-live/status`, `POST /api/audio/voice-live/session`. Hermes 장부에서 결정이 `undecided`인 경로라 **선택 표면**으로 적는다 `[확인]`. 없으면 음성대화만 안내로 막히고 다른 기능은 그대로다. 두 요청 모두 `profile=<헤드 프로필>` 쿼리가 **필수**다. 빠지면 Hermes가 시작 프로필의 설정을 읽는다 `[확인: audio.py 184~196]`.
2. `prompt.submit`에 공개 계약의 선택 필드 `voice_turn: true`를 싣는다(fast만) `[확인: gateway-contract.openrpc.json]`.
3. `POST /topics/{topic_id}/messages`에 선택 필드 `voice: {route: "fast"|"deep", context?: str(최대 6000자)}`. 관제실 주제이고 받는 직원이 헤드 한 명일 때만 받는다. 아니면 `400 invalid_request`(`details.field: "voice"`).
4. `Message.voice?: {route}`. 사용자 글과 그 답에 붙고, 음성이 아니면 키가 없다. `context`는 내보내지 않는다.
5. 새 경로 `GET`·`PUT`·`DELETE /head/voice`(4.3절). DB `meta`에 되돌리기용 키 `head_voice_prior` 하나를 쓴다.
6. DB: 스키마 번호를 올리지 않고 `messages.voice TEXT`(JSON) 열 하나를 더한다. 글·주제를 지우면 함께 지워진다.
7. 앱이 마이크 권한을 요청하고, 통화 중 음성이 OpenAI로 직접 전송된다(ARCHITECTURE 3·4·6절에 적는다).

## 4. 책임과 흐름

```
마이크 ─ 숨은 웹 보기(Hermes 통화 코드) ══ WebRTC ══ GPT-Live(ChatGPT 계정)
            │ 위임된 요청 / 답 글·상태
        VoiceCallModel(앱) ── HejoCore ── Hermes 세션 요청(SDP만)
            │ messages {voice}
        플러그인 hejo_app ── prompt.submit ── 헤드의 Hermes 세션
            └ message.delta/completed ─→ 앱 ─→ 웹 보기가 문장 단위로 읽는다
```

### 4.1 통화 엔진
- Hermes 데스크톱의 통화 코드를 옮겨 쓴다. 18개 파일 중 14개는 타입만 떼면 그대로 쓸 수 있고, 4개(`voice-live-commentary`, `live-voice-captions`, `live-voice-finished-note`, `live-voice-asked-card`)는 생성자 문법만 손으로 바꾼다 `[확인: 변환 시험]`. React 훅 하나(`use-voice-live-conversation.ts`)만 프레임워크 없는 `controller.js`로 옮긴다.
- 원본은 공식 저장소의 v1.0.6 태그를 임시 폴더에 새로 받아 쓴다. `Resources/Voice/hermes/NOTICE.txt`에 MIT 고지·원본 태그·커밋·바꾼 점을 적는다. 앱 안에는 번들러나 npm 의존을 두지 않는다.
- **웹 보기 배치** `[확인: 실행 시험]`. 창이 없거나 화면 밖이거나 다른 창에 가려지면 마이크 열기가 끝나지 않는다. 화면 안에 보이면 투명도와 관계없이 열린다. 마이크가 열린 뒤 가려지면 통화는 이어지지만 타이머가 약 40%로 느려진다. 이 결과는 WebKit의 비공개 가짜 장치 설정으로 얻었다. 비공개 호출은 시험 코드에만 두고 제품 코드에는 넣지 않는다(T-05가 제품 소스에 `_setMock`이 없는지 본다). 실제 마이크 권한에서도 같은지는 8절 실물 확인 1번과 4번에서 정해진다. 이에 따라 1×1 전용 패널을 화면 안 최상위 층에, 모든 Space와 전체 화면 위에, 클릭 통과로 두고 `inactiveSchedulingPolicy = .none`을 쓴다. 패널이 보이는 상태를 확인한 뒤 마이크를 열고, 5초 안에 열리지 않으면 실패로 끝낸다. `AudioContext`는 `resume()`해야 한다.
- 스킴은 `hejo-voice://`이고 앱 리소스의 정해진 파일만 읽는다. CSP는 `default-src 'none'; script-src hejo-voice:`, 다른 주소 이동은 거절, 저장소는 비영속이다.
- 대안: 네이티브 WebRTC 라이브러리와 Swift 재작성. 외부 바이너리가 생기고 말 끊기·정정 로직 수천 줄을 다시 만들어야 하며 "Hermes 기능 그대로"에서 멀어져 기각했다.

### 4.2 턴
- `fast`: `prompt.submit`에 `voice_turn: true`만 더한다. Hermes 자체의 음성대화가 쓰는 정식 조합이다. Hermes가 `auxiliary.voice_chat` 모델, 추론 없음, 말하기 안내를 적용한다 `[확인: session_surface.py 129~167]`.
- `deep`: `voice_turn`을 싣지 않는다. 헤드의 원래 모델과 추론이 그대로 쓰인다.
- 두 경우 모두 `voice_guide.py`가 짧은 말하기 안내와 `context`(최근 통화 글)를 맥락 블록 앞에 붙인다. `surface: "voice-live"`와 `voice_context`는 쓰지 않는다. Hermes의 GPT-Live 위임은 원래 모델을 유지하는 방식이라 `voice_turn`과 함께 보내면 Hermes 클라이언트가 쓰지 않는 조합이 되기 때문이다.
- 음성 전달에는 서식 안내와 문서 안내를 붙이지 않고, 붙였다는 표시도 남기지 않는다. 헤드 기억 블록은 그대로 붙인다.
- 새 요청이 진행 중인 답을 대신하면 기존 `/interrupt` 뒤에 보내고, 덧붙이는 말이면 기존 `mode: "steer"`로 보낸다.
- `LIVE_PERSONA`는 모든 질문을 Hermes에 넘기라고 지시한다. GPT 음성이 혼자 하는 말은 인사·되묻기·진행 안내뿐이며, 이 말은 주제에 저장되지 않는다. 체감 속도는 가벼운 모델이 정한다.

### 4.3 `GET·PUT·DELETE /head/voice`
- `GET` 응답 `{profile, ready: bool, auth: str, model: {provider, id}|null, voice: str, instructions: str, restorable: bool}`. `auth`는 헤드 프로필의 지금 `voice.gpt_live.auth` 값(없으면 `"auto"`)이고, `ready`는 그 값이 `subscription`일 때만 참이다. 헤드 미지정은 `409 head_not_assigned`.
- `PUT` 본문 `{model?: {provider, id}|null, voice?, instructions?}`. 본문이 `{}`여도 `voice.gpt_live.auth: subscription`을 함께 쓴다('음성대화 켜기'). `HermesAdmin.update_config`로 아래 다섯 값만 바꾼다: `voice.gpt_live.{auth,voice,instructions}`, `auxiliary.voice_chat.{provider,model}`. 목소리는 `sol arbor breeze cove ember juniper maple spruce vale` 중 하나 또는 `""`(기본), 말투는 500자까지다. 틀리면 400이고 저장값은 그대로다.
- **영향 범위** `[확인]`. `auxiliary.voice_chat`은 그 프로필의 모든 Hermes 음성 턴(CLI 음성 입력, 데스크톱·TUI 음성대화, 메신저 음성 메모)에 적용되고, `voice.gpt_live`는 그 프로필로 여는 Hermes 데스크톱 통화에도 적용된다. 글로 나누는 대화와 다른 프로필에는 영향이 없다. 켜기 안내에 이 내용을 적고, `auth`가 `api_key`나 `nous`면 "지금은 ○○ 방식이에요. 켜면 ChatGPT 계정으로 바뀌어요"를 더 보인다.
- **되돌리기.** 어떤 값을 처음 바꿀 때 그 프로필의 이전 값(없었으면 없음)과 HEJO가 쓴 값을 `head_voice_prior`에 먼저 저장하고, 저장에 실패하면 설정을 쓰지 않는다. `DELETE`는 지금 값이 HEJO가 쓴 값과 같은 항목만 이전 값으로 돌린다. 없던 값은 Hermes가 기본값으로 읽는 빈 값으로 돌린다(`update_config`는 키를 지우지 못한다). 되돌리기가 끝나야 기록을 지우며, 실패하면 남겨 다시 할 수 있게 한다. 기록에는 인증 정보가 없다.
- 헤드를 다른 직원으로 바꿔도 예전 헤드의 기록은 남고, `DELETE`는 기록이 있는 프로필을 모두 되돌린다. 새 헤드는 `ready`가 거짓이라 켜기부터 다시 한다.

### 4.4 음성대화 주제
- 새 서버 경로를 만들지 않는다. 앱이 관제실에 `음성대화 12월 22일` 제목의 주제를 기존 경로로 만들고, 마지막 주제 id와 날짜를 UserDefaults에 둔다. 서버를 가르는 키는 `/health`의 `db_epoch`(임의 값)이며 주소나 계정을 담지 않는다. 같은 날이고 보관·삭제되지 않았으면 이어 쓴다. 날마다 새 주제라 맥락이 길어져 가벼운 모델을 못 쓰는 일을 줄인다.
- '통화 종료 · 3분 12초'와 '다시 통화'는 앱 메모리에만 두고 그 주제의 맨 아래에 보인다. 앱을 다시 켜면 사라진다.

### 4.5 요금 관문
Hermes는 `auth`가 비어 있거나 `auto`면 ChatGPT 계정 → OpenAI 키 → Nous 크레딧 순으로 넘어간다 `[확인: live_auth.py 70~75]`. `subscription`이면 후보가 하나라 넘어가지 않는다. 세 관문은 모두 Swift 쪽 `VoiceSessionGate`(HejoCore) 한 곳에 있고, 웹 보기는 통과한 답만 받는다.
1. **시작 전:** `GET /head/voice`의 `ready`가 참이고 `profile`이 지금 헤드와 같다.
2. **세션 직전마다(다시 연결 포함):** `status?profile=<헤드>`의 `engines["gpt-live"]`에서 `auth == "subscription"`이고 `available`이 참이다. 맨 위 값은 다른 엔진의 것일 수 있어 쓰지 않는다.
3. **세션 답:** `protocol == "frameless_bidi"`이고 `auth_fallback`과 `release_id`가 없다. 이 `protocol`은 ChatGPT 계정 경로에서만 나온다 `[확인: live.py _chatgpt_call]`. 그래서 처음부터 API 키로 열린 세션(두 표시가 모두 없다)도 걸러진다. 하나라도 어긋나면 SDP를 웹 보기에 넘기지 않고 '요금 보호로 통화를 막았어요'로 끝낸다.

값이 없거나 모르는 모양이면 통과가 아니라 차단이다. 오류 문구에 `(429:`가 있으면 한도 초과로 안내하고, Hermes 원문의 'API 키를 추가하라'는 문구는 보이지 않는다. 남는 위험: 2번과 3번 사이에 누가 설정을 바꾸면 유료 세션이 만들어졌다가 연결되지 않은 채 남을 수 있다. 음성은 오가지 않지만 제공자의 최소 요금까지 없다고 보장하지는 못한다.

### 4.6 자료 소유

| 자료 | 칸·원본 | 두지 않을 것 | 쓰기 주체 | 수명 |
| --- | --- | --- | --- | --- |
| `messages.voice` | 개인, 플러그인 DB | 음성, 계정 정보 | `service.py`(사용자 글), `engine.py`(답) | 글·주제와 함께 삭제 |
| `head_voice_prior` | 개인, 플러그인 DB `meta` | 키·토큰 | `head/voice_settings.py` | 끄기로 되돌릴 때까지 |
| 헤드 프로필 음성 값 다섯 개 | 개인, Hermes 소유 | 그 밖의 설정 | 켜기·저장·끄기 때 `HermesAdmin.update_config` | 사용자가 바꾸거나 끌 때까지 |
| 마지막 음성 주제 id·날짜, 이 Mac의 통화 설정 | 개인, UserDefaults `hejo.voice.*` | 주소, 계정, 대화 글 | `VoicePreferences` | 앱 설정을 지울 때까지 |
| 자막, 통화 종료 기록, 통화 상태 | 개인, 앱 메모리 | 디스크 | `VoiceCallModel` | 앱 종료까지 |
| 마이크·헤드 목소리 | 웹 보기 메모리와 OpenAI 전송 | HEJO의 파일·DB·로그 | 통화 엔진 | 통화 동안 |
| 옮겨 온 Hermes 통화 코드 | 공용, 저장소 | 개인 자료 | 개발자(커밋) | 저장소와 같음, MIT 고지 동봉 |

## 5. 기존 경로 판정

| 경로 | 판정 |
| --- | --- |
| 헤드에게 글 보내기, 이벤트, 승인 카드 | 유지. 음성도 같은 길을 쓴다 |
| 채팅 안의 서식·문서 안내 | 유지. 음성 전달에서만 붙이지 않는다 |
| 이륙·완료 알림·안 읽음·펫 답장 | 유지. `VoiceQuietRules` 한 곳이 통화 중 음성 주제만 뺀다 |
| 교체·제거하는 경로 | 없음 |

## 6. 위험도와 범위

위험도 **높음**: 마이크 권한, 음성의 외부 전송, 개인 DB 열 추가, 헤드 프로필 설정 쓰기가 있다.

필요한 증거(공통 5절 번호): 플러그인·앱 로직은 2(대역 통합), 웹 보기 연결과 Hermes 제출은 3(실제 WebKit, 임시 Hermes 실행), 실제 통화·마이크·요금 경로는 4(실물). **판정 상한:** 4번 증거와, 구현에 참여하지 않은 **다른 모델**의 최종 검증 증거가 이어지기 전까지 이 작업은 최대 '부분 완료'다. 같은 모델 하위 에이전트의 검토는 자체 점검으로만 센다.

롤백:
1. 헤드 프로필: 앱의 '음성대화 끄기'(`DELETE /head/voice`)를 **이전 버전으로 내리기 전에** 한다. 이미 내렸다면 `hermes config`나 설정 파일에서 4.3절 다섯 값을 직접 고친다. 되돌리지 않으면 그 프로필의 다른 Hermes 음성 기능이 HEJO가 정한 모델과 ChatGPT 계정을 계속 쓴다.
2. 앱·플러그인: 이전 버전을 설치한다. `messages.voice` 열과 `meta` 키는 옛 코드가 읽지 않는다.
3. 음성만 급히 막기: '음성대화 끄기' 하나로 통화가 시작되지 않는다.

시안에서 뺀 것 `[제안]`: '이번 주 정리에서 이어진 대화' 문구(헤드 기억이 이미 이어 준다), 목소리 미리 듣기(들으려면 매번 실제 통화를 열어야 한다). 이번 범위 밖: 웹앱 통화, 헤드 외 직원, 통화 녹음, 여러 통화 동시 진행.

## 7. 변경 성격

의미 변경(새 기능). `voice`가 없는 전달은 `prompt.submit` 값과 맥락 블록이 전과 글자까지 같아야 한다(T-01에서 비교).

## 8. 수락 시험(상태: 모두 명세)

| 시험 | 갈래 | 확인할 것 |
| --- | --- | --- |
| T-01 `test_voice_turn.py` | SEND | fast는 `voice_turn: true`, deep은 없음, 둘 다 말하기 안내와 `context`. 음성 없는 전달의 제출 값·맥락 블록 무변화. 400 조건과 저장 없음, 멱등 재전송, 답의 `voice`, `context` 비노출, 열 추가 두 번 실행, 주제 삭제 때 함께 삭제 |
| T-02 `test_voice_settings.py` | VSET | 다섯 값만 바뀌고 다른 설정·주석 보존. 이전 값 저장이 실패하면 설정 무변화. 끄기: 원래 `api_key`·`auto`·값 없음·주석 있는 설정으로 복귀, 사용자가 그 뒤 고친 값 보존, 헤드가 바뀐 뒤 모두 복귀, 중간 실패 뒤 재시도. 헤드 미지정, 잘못된 값 |
| T-03 `korean.test.mjs` | KO | 종료·상태 질문·고급 요청의 맞는 말과 틀린 말("그 회의 끊어 줘", "고급 식당 찾아줘"는 해당 없음) |
| T-04 `controller.test.mjs` | CTRL | 가짜 전송으로 위임→답 읽기, 끼어들면 소리 멈춤, **음소거 중 마이크 트랙 꺼짐**과 해제, 말로 끊기, 정정, 취소, 고급 1회 뒤 복귀, 진행 안내, 허락·질문·보안 입력은 안내만 하고 답을 보내지 않음, 앱으로 보내는 메시지 종류가 9.2절 목록뿐 |
| T-05 `HT/Voice/Engine` | ENG | 가짜 마이크로 실제 웹 보기 연결. **비영속 저장소**, **CSP로 외부 요청·외부 스크립트 차단**, 스킴 밖 파일·다른 주소 이동 거절, 마이크 5초 제한, 끝난 뒤 마이크 트랙·패널 해제, 제품 소스에 비공개 호출 없음. 화면이 없으면 건너뛰고 건너뛴 수를 보고한다 |
| T-06 `HT/Voice/Call` | CALL | 상태 전이, 주제 재사용·날짜 바뀜, 이벤트→답 글, 자동 끊기(일하는 중에는 끊지 않음). 끊는 조건 다섯 가지를 따로: **잠금·잠자기·앱 종료·서버 전환·헤드 변경**. **터미널 닫기: 이어가기 켬은 유지, 끔은 끊기**. 요금 관문이 막으면 엔진에 답이 가지 않음, 한도 초과 안내 뒤 자동 재시도 없음. **웹 보기로 가는 모든 메시지에 서버 주소·쿠키·토큰·프로필 이름이 없음**(표식 값을 심어 검사). 억제 규칙의 켬·끔 |
| T-07a `HT/Voice/Views` | BAR | 상태별 글자·버튼, 설정 필요 다섯 가지의 서로 다른 안내, 켜기 안내의 영향 범위와 계정 방식 변경, 켜기 전 쓰기 없음, 최소 창 너비, 라이트·다크 |
| T-07b `HT/Pet/PetCallNoticeTests` | PET | 통화 말풍선과 버튼, 허락이 통화보다 앞섬, 다른 주제 알림 유지 |
| T-07c `HT/Settings/VoiceSettingsTests` | SET | 값 바꾸기, 켜기·끄기, 이 Mac 설정 저장, 저장값에 주소·계정 없음 |
| T-08 HejoCore `VoiceClientTests`, 계약 예시 | 이 대화 | 상태·세션 요청에 **항상 `profile=<헤드>`**, 빈 프로필은 요청 전에 거절. `VoiceSessionGate`: `auth`가 `auto`·`api_key`·`nous`·없음이면 세션 요청 자체가 없음, 답에 `auth_fallback`·`release_id`가 있거나 `protocol`이 없으면 차단, 429 → 한도 초과, 404 → 지원 안 함, 503 → 로그인 필요. SDP 끝 CRLF 보존. `check-examples.py` |
| T-09 `check-compat.sh` | 이 대화 | 임시 Hermes와 가짜 모델로 fast 턴이 `auxiliary.voice_chat` 모델에 가고 deep과 일반 턴은 원래 모델에 감. 설정을 바꾼 뒤 재시작 없이 적용되는지. 상태 경로가 `profile`별로 다른 `auth`를 돌려줌 |
| T-10 전체 | 이 대화 | 플러그인 전체, `scripts/test-app.sh`, HejoCore, `scripts/test-voice.sh`, `check-private.sh` |

수락 기준 대응표(M은 아래 실물 확인 번호):

| 수락 기준 | 시험 | 실물 |
| --- | --- | --- |
| V01.AC-01 통화·답·저장 | T-01, T-04, T-05, T-06 | M1 |
| V01.AC-02 끼어들기·음소거 | T-04, T-05 | M3 |
| V01.AC-03 끊기·마이크 표시 | T-03, T-04, T-05 | M1 |
| V01.AC-04 이어가기·끊는 조건 | T-06 | M4 |
| V01.AC-05 끊김·다시 연결·자동 끊기 | T-06, T-07a | 없음 |
| V02.AC-01 빠른 답 | T-01, T-07c, T-09 | M2 |
| V02.AC-02 고급 1회 | T-01, T-03, T-04, T-09 | M2 |
| V02.AC-03 진행 안내·취소 | T-03, T-04 | 없음 |
| V03.AC-01 허락은 화면에서만 | T-04, T-07b | 없음 |
| V03.AC-02 요금 관문 | T-02, T-06, T-08, T-09 | M5 |
| V03.AC-03 저장·전달 금지 | T-01, T-05, T-06 | 없음 |
| V03.AC-04 헤드만 | T-01 | 없음 |
| V04.AC-01 화면 | T-07a, T-07b, T-07c | M1 |
| V04.AC-02 억제 | T-06, T-07b | 없음 |
| V04.AC-03 안내 구분 | T-07a, T-08 | 없음 |
| V05.AC-01 설정 | T-02, T-07c, T-09 | M2 |
| V05.AC-02 켜기 전 안내 | T-02, T-07a, T-07c | M1 |
| V05.AC-03 끄기 | T-02, T-07c | 없음 |

사용자 실물 확인(계정·마이크가 필요해 자동으로 확인할 수 없다):
1. 첫 사용: 음성대화 켜기 → 마이크 허용 → 연결.
2. 가벼운 모델 후보 2~3개로 같은 질문을 해 보고 고르기. 목표는 말이 끝난 뒤 첫 답소리까지 3초 안쪽이다.
3. 스피커로 들을 때 헤드 목소리에 스스로 끊기지 않는지, 끼어들기가 되는지.
4. 다른 Space, 전체 화면 앱, 터미널 닫은 상태에서 이어지는지.
5. 통화 뒤 OpenAI API 사용 요금이 생기지 않았는지.

## 9. 작업 분할

병렬 갈래: 있음(9개, 선행 갈래 없음).

### 9.1 이 대화가 먼저 하는 일(순서대로 커밋)
1. `contract:` 커밋: `docs/api-contract.md`, `docs/api-examples/`만. `check-private.sh`·`check-examples.py` 통과.
2. 뼈대 커밋: Hermes 통화 코드(`H/Resources/Voice/hermes`·`shim`), HejoCore 모델·클라이언트·`VoiceSessionGate`와 시험, `H/Voice/VoiceContracts.swift`, `Package.swift`, `scripts/test-voice.sh`. 갈래가 소유한 폴더에는 파일을 만들지 않는다. 갈래끼리는 아래 프로토콜과 값 타입만 알고, 시험에서는 각자 가짜 구현을 쓴다.

갈래가 도는 동안: `TerminalModel`(이벤트를 통화로 넘기기, 억제), `TerminalRootView`(버튼 자리), `ChatView`(통화 줄·종료 기록·음성/고급 표시), `AppDelegate`, `SystemServices`(메뉴 막대), `build-app.sh`(마이크 문구), 문서. 앱은 hardened runtime 없이 서명하므로 별도 권한 파일은 필요 없다 `[확인: sign-app.sh]`.

### 9.2 갈래 사이 고정 약속

JS(`receive`는 앱→웹 보기, `post`는 웹 보기→앱이며 응답을 기다린다):
- `controller.js`는 `createController({transport, bridge, korean, clock})`로 만들고 `korean`을 주입받는다. 목소리와 말투는 서버가 세션에 넣으므로 JS로 넘기지 않는다.
- `receive`: `start{greeting, history}` · `mute{on}` · `stopSpeaking` · `cancelTurn` · `deepNext{on}` · `turn{id, state: queued|running|done|failed|cancelled, text, activity?}`(`text`는 누적 전체) · `attention{open}` · `end`
- `post`: `session{sdp, history}`→`{ok, transport, protocol}` 또는 `{ok:false, code}`(앱이 요금 관문을 통과시킨 답만 온다. 프로필·주소·오류 원문은 싣지 않는다) · `delegate{prompt, context, route, action: new|replace|append}`→`{turnId}` 또는 `{error}` · `cancel{turnId}` · `phase{name, deep}` · `muted{on}` · `caption{role, text, final}` · `ended{reason: user|voice|error, code?}`
- `korean.js`: `isStop(text)`, `isStatusQuestion(text)`, `wantsDeep(text)`, `stripDeepRequest(text)`, `greeting(hour)`, `progressLine(kind, deep)`, `attentionLine()`, `speakable(markdown)`

Swift(`VoiceContracts.swift`):
- `VoicePhase`: `idle`, `needsSetup(VoiceSetupNeed)`, `connecting`, `listening`, `thinking(deep:)`, `speaking(deep:)`, `asking`, `failed(VoiceFailure)`
- `VoiceSetupNeed`: `headMissing`, `unsupported`, `signIn`, `enable`, `microphoneDenied`
- `protocol VoiceEngine`(`onMessage`, `start`, `send`, `stop`), `protocol VoiceCallServer: Sendable`(설정 조회·켜기, `openSession(head:sdp:history:)`, 주제 확보, 전송, 중단). `openSession`은 HejoCore의 `VoiceSessionGate`만 거친다, `VoicePreferences`(UserDefaults), `VoiceEndedRecord`
- `@MainActor protocol VoiceCalling: AnyObject, Observable`(`VoiceContracts.swift`). 구현은 CALL의 `VoiceCallModel`이고 BAR·PET·SET은 이 프로토콜만 쓴다. 읽기 `phase`, `topicID`, `startedAt`, `muted`, `deepNext`, `caption`, `lastEnded`. 동작 `start()`, `hangUp()`, `toggleMute()`, `stopSpeaking()`, `cancelTurn()`, `toggleDeepNext()`, `openTopic()`, `enable()`, `handle(_ event: HejoEvent)`, `quiets(_ event: HejoEvent) -> Bool`

### 9.3 갈래

| ID | 할 일 | 담당 파일 | 난이도 |
| --- | --- | --- | --- |
| SEND | 음성 전달 받기·저장·제출 | `P/voice_guide.py`·`service.py`·`engine.py`·`runner.py`·`adapter.py`·`views.py`·`store.py`, `plugin/tests/test_voice_turn.py`·`fake_gateway.py` | 어려움 |
| VSET | 음성 설정 경로 | `P/head/voice_settings.py`·`api.py`, `plugin/tests/test_voice_settings.py` | 보통 |
| KO | 한국어 판정과 말 다듬기 | `H/Resources/Voice/korean.js`, `scripts/voice/tests/korean.test.mjs` | 보통 |
| CTRL | 통화 제어기 이식 | `H/Resources/Voice/controller.js`·`bridge.js`·`call.html`, `scripts/voice/tests/controller.test.mjs` | 어려움 |
| ENG | 웹 보기·스킴·패널·마이크 권한 | `H/Voice/Engine`, `HT/Voice/Engine` | 어려움 |
| CALL | 통화 상태·주제·이벤트·자동 끊기·억제 | `H/Voice/Call`, `HT/Voice/Call` | 어려움 |
| BAR | 위쪽 버튼, 통화 줄, 첫 사용·끊김·종료 기록 | `H/Voice/Views`, `HT/Voice/Views` | 보통 |
| PET | 펫 통화 말풍선 | `H/Pet/Logic/PetBubbleNotice.swift`·`PetSignals.swift`, `H/Pet/Views/PetBubbleViews.swift`, `H/Pet/Window/PetController.swift`, `HT/Pet/PetCallNoticeTests.swift` | 보통 |
| SET | 설정 묶음 | `H/Settings/Views/VoiceSettingsView.swift`·`ControlRoomTabView.swift`, `H/Settings/Model/VoiceSettingsModel.swift`·`SettingsContext.swift`, `H/Settings/Services/SettingsServerAPI.swift`, `H/Settings/Logic/SettingsAnchor.swift`·`SettingsSearch.swift`, `H/App/SettingsAdapters.swift`, `HT/Settings/VoiceSettingsTests.swift` | 보통 |

- 동시 시작: 뼈대 커밋 뒤 9개 모두. 가장 긴 선행 사슬은 뼈대 → 갈래 → 통합의 3단계다.
- 앱 갈래(ENG·CALL·BAR·PET·SET)는 서로의 쓰다 만 파일로 컴파일이 막히지 않게 각자 별도 worktree에서 일하고, 이 대화가 커밋을 모은다. 갈래에서는 자기 시험만 `--filter`로 돌리고, 전체 시험은 통합 뒤 이 대화가 돌린다.
- 각 지시에 "담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다"를 넣는다. 약속이 부족하면 바꾸지 말고 멈추고 알린다.
- 금지: `design-drafts/`, `VERSION`, `docs/changes/`의 다른 폴더, 실제 `~/.hermes`·키체인, 실제 음성 연결, 원격 쓰기.

### 9.4 다른 작업과의 겹침
미구현 계획 셋이 같은 base에서 시작한다. 채팅 정리(`ed1f67d2…`)는 `ChatView`·`TerminalModel`·`TerminalRootView`·`Settings/`를, 펫 클릭(`80a6101e…`)은 `PetController`를, 아티팩트(`3fb27c36…`)는 `engine`·`service`·`views`·`store`·`PetBubbleNotice`를 고친다. 음성 쪽 접점은 짧은 호출만 두고, 먼저 main에 들어간 쪽 위에 나중 쪽이 맞춘 뒤 전체 시험을 다시 돌린다.

## 10. 가정과 미확정

- `[미확정]` Hermes가 `auxiliary.voice_chat`과 `voice.gpt_live` 변경을 재시작 없이 읽는지. T-09에서 확인하고, 아니면 설정에 안내를 넣는다.
- `[미확정]` 실제 마이크 권한(TCC)에서 웹 보기 배치 결과가 가짜 장치와 같은지. M1·M4로 확인한다.
- `[미확정]` 실제 ChatGPT 로그인이 헤드 프로필에서 쓰이는지와 요금제의 음성 허용·한도. 코드상 기본 계정의 로그인을 빌려 쓰지만 실제 상태는 첫 통화에서만 알 수 있다.
- `[미확정]` 화면 가려짐이 긴 통화에 주는 영향. 자동 시험에서는 이어지는 것까지만 봤다.
- 착수를 막는 미확정 사항은 없다.

## 11. 사용자 확인

방향·버튼 위치·모델 방식·Hermes 기능 사용은 확인받았다. 3절 계약 변경과 6절 범위는 0절 승인 상태를 따른다. 헤드 프로필을 바꾸는 일은 사용자가 앱에서 켜기를 누를 때 다시 확인받는다.
