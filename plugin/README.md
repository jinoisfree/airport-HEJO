# hejo_app (Hermes 플러그인)

HEJO. 터미널 앱이 부르는 Hermes 대시보드 플러그인이다. 프로젝트(직원 1~다수) → 주제 → 채팅, 허락·질문 대기, 입력창 설정,
고용, 이벤트(SSE)를 `/api/plugins/hejo_app/…` 아래에 노출한다. 계약 원본은 저장소의 `docs/api-contract.md` 하나이고
`docs/api-examples/`는 그 일부다. 이 폴더는 그 계약의 구현(갈래 B)이다.

- 플러그인 id는 `hejo_app`이다(기존 `hejo`·`conduit_push`와 겹치지 않는다).
- Hermes 본체와 이 호스트의 기존 플러그인은 수정하지 않는다. Hermes는 문서화된 공개 표면(공개 플러그인 API, `hermes gateway attach --json`과 `/api/ws`
  `hermes-gateway-v1`)으로만 만난다. 목록 원본은 `hejo_app/hermes_surface.json`이고 기준 Hermes는 공식 `v1.0.2` 이상이다(계약 1.7절).
- 개인 데이터는 이 폴더에 없다. 대화 원본은 `$HERMES_HOME/hejo_app/hejo.db`(SQLite, 플러그인 소유, 시작 프로필 기준 고정)에만 생긴다.

## 폴더 구성

```
plugin/                       ← 설치 때 이 폴더 전체를 $HERMES_HOME/plugins/hejo_app/ 로 복사(또는 링크)한다
  plugin.yaml, __init__.py    register(ctx): 공용 서식 스킬과 도구 hejo_studio·hejo_devroom·hejo_finance·hejo_head 등록(provides_tools)
  dashboard/
    manifest.json             name=hejo_app, api=plugin_api.py (화면 탭 없음)
    webapp/                   아이폰용 웹앱(정적 파일, 빌드 없음). Hermes가 로그인 없이 내보내므로 설치별 값을 넣지 않는다(아래 절)
    plugin_api.py             로더가 단독 모듈로 읽는 파일. 플러그인 루트를 sys.path에 넣고 hejo_app.api의 router를 내놓는다
  hejo_app/                   파이썬 패키지
    api.py                    공개 라우터(경로 표 43행). 오류는 {"error": {code, message, details?}} 한 모양
    service.py                업무 규칙(프로젝트·주제·메시지·대기·설정·모델·컨텍스트·고용·요약)
    engine.py                 전달 실행기: 직원마다 (주제, 직원) 세션에서 한 턴, 두 직원은 동시에, 이벤트 방출
    joined_turns.py           Hermes가 한 차례로 묶은 알림과 질문의 접수번호를 임자 하나로 맞추기(연결 계층이 이벤트를 나눠 주기 전)
    follow_up.py auto_turns.py 답이 끝난 뒤 Hermes가 스스로 이어 간 차례: 침묵 판정·마지막 글 / 듣기와 놓친 답 찾기
    artifacts/                아티팩트: 답의 울타리 해석, 파일 사본, 저장·판·묶음·요청 상태(`repo.py`만 DB에 닿는다), 경로
    voice_guide.py            헤드 음성 전달의 요청 검사와 맥락 블록
    machines.py               '작업을 맡길 컴퓨터' 상태 읽기
    skill_catalog.py skill_catalog_build.py 스킬 전체 목록의 조회·검색 / 받기와 만들기(`$HERMES_HOME/hejo_app/skill_catalog.db`, 지워도 다시 만든다)
    skill_words.py            말하듯 쓴 검색어 풀이(낱말표 `skill_words_ko.json`, 표 `skill_words`)
    approval_text.py agent_grants.py 연결 도구 승인 문구 알아보기 / 직원 단위 허용(표 `agent_grants`)
    push/                     아이폰 알림(표 `push_subscriptions`, `meta` 키 `push_gate`, 서명 열쇠 `push_vapid.pem`. 아래 절)
    store.py                  SQLite 저장소(스키마 버전 표, db_epoch, 이행)
    pages.py  events.py       페이지·커서·바이트 상한 / 이벤트 id·보관·재생·SSE
    routing.py status.py      받는 직원·편명 / 주제·직원·프로젝트 상태 판정
    context_attach.py         다른 직원 발화를 맥락으로 붙이기(상수 CONTEXT_ATTACH_MAX_CHARS)
    settings.py hire.py       (주제, 직원) 설정 / 역할 템플릿(templates.json)과 고용
    runner.py                 HermesRunner·HermesAdmin·CustomerSessionReader 인터페이스(계약 2절)와 타입
    hermes_surface.json       기대는 Hermes 공개 표면 선언(경계 시험·실행 중 호환 확인·업데이트 전 검사기가 읽는다)
    hermes_gateway.py         공유 게이트웨이 연결 계층: 프로필별 attach 티켓 → /api/ws, describe 확인, 재연결, 호환 결과(/health hermes)
    adapter.py                HermesRunner 구현(세션·턴·허락·질문·설정·첨부, 함수 안 지연 import)
    hermes_admin.py           HermesAdmin 구현(고용·직원 설정·스킬은 공개 모듈, 툴셋·기본 모델·프로젝트 등록은 선택 표면 RPC)
    customer_reader.py        CustomerSessionReader 구현(공개 저장 인터페이스 persistence_assembly, 읽기 전용)
    gateway_frames.py         hermes-gateway-v1 이벤트 ↔ TurnEvent 변환(순수 함수)
    customer_channel.py       고객 채널(10단계): 연결 프로필의 Hermes 고객 세션 발견 → 주제, 카드·글 가져오기, 5초 주기 작업
    format_guide.py           직원 답 서식 안내(10단계 추가 7): 첫 전달 안내 문구·`format_guide` 설정·표시 열
    finance.py finance_*.py   개인 가계부(계약 17절). `finance.command`가 화면(`POST /finance`)과 도구가 함께 쓰는 단일 장부 경로
    finance_lead.py           금융 총괄 지정(chat_state·chat_assign), 툴셋 hejo_finance 켜기·끄기
    finance_space.py          내장 금융 공간(`projects.kind = 'finance'` 한 행): 자동 생성, 구성원·담당이 지정을 따라감
    finance_tool.py           금융 총괄 도구 hejo_finance(신원 확인 → `finance.command`, 제외 명령 거절)
    finance_changes.py        도구로 한 장부 변경의 기록과 되돌리기(금융 DB 키 `finance_changes`)
    finance_guide.py          금융 주제 전달의 역할 안내와 화면 맥락(`finance_context`)
    hire_template.py          고용 템플릿(새 직원의 복제 원본 프로필, `meta` 키 `hire_template`) 읽기·쓰기와 복제 원본 결정
    head/                     헤드 에이전트와 헤드 기억(아래 절). 모듈별 책임과 의존 방향은 docs/ARCHITECTURE.md 7절
      types.py                모듈이 함께 쓰는 자료 모양과 인터페이스
      memory_store.py         기억·출처·연결·이력·정리 위치·작업 표(DB에 닿는 유일한 헤드 모듈)
      scope.py                헤드 지정, 직원별 관리 켬/끔, 범위 판정(유일한 자리)
      screen.py summarizer.py 가림·지시문 거르기·길이 한도 / 정리 물음·답 검증·저장 연산
      worker.py               정리 작업기(대기열·합치기·재시도·보호 장치·정리 전용 세션·다시 만들기·지난 대화 읽기)
      claude_memory.py        Claude Code 기억 폴더 읽기·후보 탐색·검색·메모리 캐시
      claude_api.py           클로드 기억 연결 설정과 읽기 전용 목록·상세 API
      search.py recall.py     글자 검색 / 헤드 전달의 안내·목차·관련 기억 블록
      tool.py connect.py      도구 hejo_head(신원 대조·동작 분기) / 연결과 브리핑
      consolidate.py          정리 시간(규칙·모델 단계, 원문 대조, 이력·되돌리기, 미리 보기)
      api_ops.py natural.py   `/head…` 입력 검증·멱등·응답 / 채팅 자연어 문구 해석
    skills/format/SKILL.md    공용 서식 스킬(`hejo_app:format`). 루트 `__init__.py`의 `register(ctx)`가 `ctx.register_skill`로 등록
    runtime.py                실행 환경 조립, 프로세스 안에서 하나
    tool_relay.py             직원 도구(게이트웨이 프로세스)가 본체(웹앱 프로세스)에 묻는 통로 하나. 올린 도구의 표는 `runtime.RELAYED_TOOLS`
    constants.py              계약 3절 상수 표(이름·값이 계약)
  tests/                      pytest (가짜 Hermes `fake_hermes.py`, 가짜 공유 게이트웨이 `fake_gateway.py`, 계약 예시 시험 `test_contract_examples.py`)
  pyproject.toml, uv.lock     fastapi·starlette·websockets는 Hermes v1.0.2 핀(0.133.1·1.9.0·15.0.1)에 맞춘다
```

## 시험

저장소 최상위에서:

```
bash scripts/test-plugin.sh
```

전체 시험을 파일 단위로 나눠 동시에 돌리고, 빠진 시험이 있으면 실패로 끝낸다. 어디서 도는지와 다른 인자는 스크립트 첫머리에 있다.
일부만 돌릴 때는 파일을 지정한다.

```
uv run --directory plugin --with pytest python -m pytest -q -rs tests/test_contract_examples.py
```

- 모든 시험은 임시 `HOME`·`HERMES_HOME`에서만 돈다. 실제 홈의 `.hermes`를 열거나(`open`·`os.stat`·`os.listdir`·`sqlite3.connect` 등)
  쓰면 `tests/home_guard.py`가 즉시 실패시킨다(방어 자체도 시험한다). 실제 Hermes를 import·설치·실행하지 않는다. 세션 어댑터 시험은 `127.0.0.1` 임의 포트의
  가짜 공유 게이트웨이(`tests/fake_gateway.py`, Hermes v1.0.2 OpenRPC의 닫힌 파라미터 키로 요청을 검사)에 실제 WebSocket으로 붙는다.
- 실제 Hermes(공식 `v1.0.2` 복제본, 임시 홈, 가짜 모델)로 도는 시험은 `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.2`가 맡는다.
- `test_contract_examples.py`는 `docs/api-examples/plugin/`의 HTTP 예시를 공개 라우터에 실제로 보내 상태 코드·응답 키 집합·값 종류를
  대조하고, 라우터가 등록한 (메서드, 경로) 집합을 계약 경로 표와 양방향으로 맞춘다. 예시 수가 달라지면 실패한다.
- 고객 채널(10단계) 로직은 읽기 인터페이스 뒤의 가짜 구현(`tests/fake_customers.py`)으로, 실제 읽기 구현은 공개 저장 인터페이스 대역
  (`tests/test_customer_reader.py`)으로 시험한다. 실제 Hermes 저장소로 만든 고객 세션 읽기는 업데이트 전 검사기의 시나리오가 확인한다.
- 예시의 `cur_example_*` 커서는 자리표시자라 시험이 같은 목록의 실제 만료 커서로 바꿔 보낸다.

## 웹앱 (아이폰 채팅)

- 주소는 `<Hermes 주소>/dashboard-plugins/hejo_app/webapp/index.html`이다. 사파리에서 열고 '홈 화면에 추가'로 설치한다. 0.8.13 이하에서 추가한 아이콘은 화면 아래가 비므로 지우고 다시 추가한다.
- 맥 앱의 라이트 모드(작은 창)와 같은 화면과 기능이다: 관제실 그림, 프로젝트와 주제, 새 주제, 첨부, 모델·추론·권한, 답 평가, `/commands`·`/skills`, 허락·질문·보안 입력, 고객 카드와 버튼, 헤드 통화, 결과물 보기, 아이폰 알림. 맥 앱과 같은 API와 Hermes 로그인을 쓴다(계약 1.13절).
- 결제 허락과 금고는 맥 앱에서만 한다. 결과물 고치기와 웹페이지 실행도 없다. 도구를 직원 단위로 계속 허용하기와 헤드가 맡긴 일을 기다리는 표시도 맥 앱에만 있다.
- 통화는 Hermes v1.0.4 이상과 HTTPS 주소가 필요하다. 화면을 잠그거나 다른 앱으로 넘어가면 끝난다.
- 브라우저 표준 ES 모듈과 CSS만 쓴다. `js/main.js`가 `api.js`(통신)·`xhr.js`·`events.js`(SSE)·`store.js`와 `session.js`(상태·동기화)·`outbox.js`(전송·재시도)와 기능별 동작 모듈(`attach`·`newtopic`·`settings`·`commands`·`secure`·`securescreen`·`voice/`·`push`), `views/`(화면)를 조립하고, `artifacts.js`가 답에서 결과물을 찾는다. 자료 모양은 `js/contract.js`에 있다.
- 대화·인증 정보를 브라우저에 저장하지 않고, 본문은 DOM 노드와 글자로만 그린다(`tests/test_webapp_static.py`가 검사).
- 시험: `node --test plugin/tests/webapp/*.test.mjs`(단위), `HEJO_TEST_BROWSER=<시험용 Chromium> … pytest tests/test_webapp_browser.py tests/test_webapp_light.py tests/test_webapp_drawer.py tests/test_webapp_days.py tests/test_webapp_photo.py tests/test_webapp_newbutton.py`(실제 라우터 + 가짜 Hermes), `tests/test_webapp_smooth.py`(끊김 측정, 혼자 돌린다), `scripts/webapp/`(WebKit 확인).
- 브라우저를 띄우는 시험은 `tests/chromium_process.py`의 `running`으로만 띄운다. 시험이 강제로 끝나도 브라우저가 함께 끝난다. 직접 띄우면 `tests/test_chromium_process.py`가 실패한다.

### 아이폰 알림

- iOS 16.4 이상에서 **홈 화면에 추가한 앱**으로 열고, 이름 칸(직원 이름 · 연결됨) → 알림 → '알림 켜기'를 누른다. 허락 대기, 질문, 답 완료, 실패를 알리며 대화 내용은 넣지 않는다. 고객 채널의 카드만 고객 이름과 글 앞부분을 함께 넣는다(아래 고객 채널 절). 소리와 진동은 아이폰 설정을 따른다.
- 꺼진 알림은 저절로 켜지지 않는다. 그 아이폰에서 '다시 켜기'를 눌러야 한다. 아이폰을 잃어버렸으면 다른 기기의 웹앱에서 '모든 기기 알림 끄기'를 누른다.
- 서명 열쇠는 `$HERMES_HOME/hejo_app/push_vapid.pem`(권한 600)이고 처음 필요할 때 만들어진다. 백업에 들어가지 않는다. 지우면 새로 만들어지고 모든 아이폰에서 다시 켜야 한다.
- '서버에서 알림을 쓸 수 없어요'가 보이면 `scripts/hermes/check-deps.sh`로 `httpx`와 `cryptography`를 확인하고, 열쇠 파일이 일반 파일이고 소유자가 Hermes를 돌리는 사용자이며 권한이 600인지 본다. 파일은 저절로 덮어쓰지 않는다. 내용이 깨졌으면 파일을 다른 곳으로 옮기고 Hermes를 다시 시작한 뒤 아이폰에서 다시 켠다.
- 플러그인 DB를 예전 사본으로 되돌리면 등록도 그때로 돌아간다. 되돌린 뒤 '모든 기기 알림 끄기'를 누르고 필요한 기기만 다시 켠다.
- 알림이 없던 이전 버전으로 되돌렸다가 다시 올릴 때는, 올리기 전에 Hermes를 멈추고 남은 등록을 비운다. 이전 버전은 로그아웃할 때 등록을 정리하지 않기 때문이다.

  ```bash
  sqlite3 "$HERMES_HOME/hejo_app/hejo.db" "DELETE FROM push_subscriptions;"
  ```

## 설계 선택

- **Hermes 경계**: 나머지 코드는 `HermesRunner`·`HermesAdmin`·`CustomerSessionReader`(runner.py)만 쓴다. 동기 메서드는 `asyncio.to_thread`로
  부르고, 연결 계층은 자기 스레드의 이벤트 루프에서 돈다. 시험은 `tests/fake_hermes.py`의 `FakeHermes`가 `docs/api-examples/hermes/ws-push-*.json`의
  프레임을 어댑터와 같은 변환(`gateway_frames.FrameTranslator`)으로 흘린다.
- **라우트 경로 변수**: `profile`이라는 이름을 쓰지 않는다(`{agent_profile}`). Hermes가 플러그인 라우트마다 붙이는 범위 의존성이 같은 이름의 값을
  프로필 범위로 읽기 때문이다(v1.0.2 실행 확인). URL 모양은 계약 그대로다.
- **세션 고정**: (주제, 직원)의 Hermes 세션은 `topic_sessions.hermes_session_id`(공유 게이트웨이의 `session_id`)와 `session.resume`으로 이어 간다.
  `request_id`(= `topic_sessions.id`)는 생성 요청 중복 방지용이고 영구 고정의 근거가 아니다(계약 1.5절). 옛 경로로 만든 세션도 같은 id로 이어 쓴다.
- **받는 직원**: `to`가 멘션의 유일한 출처 → 마지막으로 답을 끝낸 현재 멤버 → 담당 → `no_recipient`. 끝난 순서는 초 단위 `completed_at` 대신 정수 `completed_ord`로 가린다.
- **이벤트**: `message.delta`도 `<epoch>-<seq>` 번호를 쓰지만 보관·재생하지 않는다. 방출은 이벤트 루프 스레드 하나에서 한다.

## 고객 채널(10단계) 동작 요약

- 프로젝트에 `customer_channel = {profile, sources}`를 연결하면(`PUT /projects/{id}/customer-channel`) 플러그인이 **그 프로필의 Hermes 세션 저장소를 읽기 전용으로**
  (`PersistenceCustomerSessions`, 공개 `persistence_assembly.open_persistence_reader`) 5초마다 읽어 고객 세션마다 주제 하나를 만들고(뿌리 세션·source·cwd 실경로가 작업 폴더와 같음),
  고객 채널이 턴 밖에서 붙인 카드·글(`display_metadata.customer_delivery_id`가 있는 assistant 행)을 직원 메시지로 가져온다(`messages.hermes_message_uid`로 중복 방지).
  **연결 시점 기준(보완 1)**: 서버가 연결할 때 정한 `connected_at`(`projects.customer_connected_at`) 이후(`timestamp ≥ connected_at`)의 고객 행이 하나 이상 있는 세션만 주제가 되고, 그 시각 이후의 행만 가져온다.
  같은 프로필의 재PUT은 값을 옮기지 않고, 프로필 변경·끊은 뒤 재연결은 새로 정한다. 열은 시작할 때마다 열 유무로 보고 더한다(`Store._ensure_customer_connected_at`).
- 주기 작업은 이벤트 루프 안에서 도는 asyncio 작업이다. 실제 어댑터 경로에서는 HEJO 웹 서비스가 켜질 때(그 밖의 프로세스에서는 첫 플러그인 요청 때) 시작하며 바로 한 번 돌고
  그 뒤 주기로 돈다. 읽기는 스레드(`asyncio.to_thread`)에서, 플러그인 DB 쓰기·이벤트 방출은 루프 스레드에서 `await` 없이 한다. 한 주기·한 프로젝트·한 주제의 실패는 가둔다.
- 사장의 글·버튼은 기존 `POST /topics/{id}/messages` 그대로다. 묶인 (주제, 직원) 세션은 어댑터가 그 프로필의 게이트웨이 연결에서 `session.resume {session_id: <뿌리 id>}`로 이어 쓴다.
- **고객 세션은 세션 id의 앞부분(`<출처>_`)으로 찾는다.** HEJO에서 답하면 Hermes가 그 세션의 `source`를 `desktop`으로 바꾸기 때문이다. 조회에 `desktop`을 더하고, 계보를 읽기 전에 id로 거른다.
- **고객 카드 대기는 '마지막으로 가져온 메시지'로 판정한다**(`status.py`, 계약 8절). 사장이 글을 보낸 뒤 결과 카드가 오지 않으면 `CUSTOMER_RESULT_GRACE_SECONDS`(60초) 뒤에 '내 답 필요'로 돌아오고, 카드가 온 지 `CUSTOMER_WAIT_RETURN_DAYS`(7일)가 지나면 돌아오지 않는다. 시간이 지나 바뀐 상태는 이 주기 작업이 알린다.
- 카드 단추와 똑같은 글은 앞에 다른 직원의 발화를 붙이지 않고 그대로 보낸다(`engine.py`, 계약 9.3절). 고객 채널의 도구가 단추 글자와 똑같은 글만 선택으로 받기 때문이다.
- **아이폰 알림**(`push/rules.py`, 계약 6절): `next`에 `승인`이 있으면 허락 대기, `의견`이 있으면 질문, 첫 표지가 `장애`면 실패, `소식`이면 답 완료 종류로 보낸다. 나머지 카드는 알리지 않는다. 승인·의견 카드는 보내기 직전에 아직 마지막 메시지인지 다시 본다.
- 로그에는 고객 이름·제목·글을 쓰지 않는다(세션 id 앞 8자·행 id·개수·사유 코드만).

## 서식 안내와 공용 서식 스킬(10단계 추가 7) 동작 요약

- `register(ctx)`(루트 `__init__.py`)가 `ctx.register_skill("format", …/hejo_app/skills/format/SKILL.md, description=…)`을 부른다. 부르는 이름은 `hejo_app:format`.
  `~/.hermes/skills`로 복사하지 않는다. 등록 실패는 경고 로그만 남기고 시작을 막지 않는다. **Hermes가 이 스킬을 보려면 직원 프로필 홈마다 `plugins/hejo_app`이 있고
  그 프로필 `config.yaml`의 `plugins.enabled`에 `hejo_app`이 있어야 한다**(임시 홈 실측, `tests/test_stage10_format.py`: 켜지 않으면 `skill_view`가 못 찾는다).
- (주제, 직원) 세션의 첫 전달에 `context_block` 맨 앞에 8줄 이내 서식 안내를 붙인다(고객 채널 주제 포함). `topic_sessions.format_guide_sent_at`(NULL=미전송, 스키마 3 안 열 추가,
  `Store._ensure_format_guide_sent_at`)에 Hermes가 턴을 받은 뒤(첫 이벤트) 시각을 적고, `POST …/compress`가 `compressed: true`면 지운다. Hermes가 턴 도중 자동으로 압축하는 것은 알 수 없다.
- 서버 설정 `format_guide`(기본 true)는 `meta`의 `format_guide`("1"·"0")이고 `GET·PUT /settings`가 읽고 쓴다(PUT은 부분 저장, 불리언이 아니면 400 `invalid_value`).
- 실제 Hermes 라이브러리로 스킬 조회를 보려면 `HEJO_HERMES_AGENT_DIR`(Hermes 소스 루트)를 주고 `uv run --directory plugin --with pytest --with ruamel.yaml --with pyyaml ...`로 돌린다(없으면 건너뜀).

## 금융 총괄 대화 동작 요약

- 금융 창의 대화는 일반 채팅 경로 그대로다. 주제는 내장 금융 공간(`projects.kind = 'finance'`, 이름 "금융", id는 `meta`의 `finance_project_id`)에
  생긴다. 이 행은 `POST /finance`의 chat_state·chat_assign이 처음 불릴 때 하나만 만들고, `GET /projects` 목록에 나오지 않으며 수정·삭제·구성원·
  담당·고객 채널 경로는 400이다. 금융 전용 채팅 구현과 금융 전용 API 키 경로는 없다.
- 금융 총괄 지정의 원본은 금융 DB의 키 `finance_chat`(`profile`·`revision`, 옛 대화 기록 값은 그대로 둔다)이다. 지정하면 그 직원이 금융 공간의
  유일한 구성원이자 담당이 되고 툴셋 `hejo_finance`가 켜진다. 바꾸거나 해제하면 이전 직원에게서 끈다. chat_state의 `tool`은 Hermes의 툴셋 목록에
  `hejo_finance`가 보이면(플러그인 도구가 등록되고 툴셋을 켜고 끌 수 있으면) `ready`다.
- 도구 `hejo_finance`(루트 `register(ctx)`가 `register_tool`로 등록)는 호출 프로필이 지금의 금융 총괄이고 핸들러의 `session_id`가 금융 공간 주제의
  그 직원 세션일 때만 `finance.command`로 넘긴다. 기기 키·파일 가져오기·가상 수신·`chat_*`는 거절한다. 도구로 장부가 실제로 바뀌면 같은 금융 DB
  트랜잭션에서 변경 기록 한 건(`finance_changes`, 판 번호 계산에서 제외)을 남긴다. 최근 20건만 되돌릴 수 있고 기록은 200건까지 둔다.
- 금융 주제의 (주제, 직원) 세션 첫 전달에는 금융 역할 안내(`topic_sessions.finance_guide_sent_at`)가, 화면 맥락(`finance_context`, `messages.finance_context`)이
  있는 글의 전달에는 `[금융 화면]` 한 줄이 맥락 블록 앞에 붙는다. 둘 다 저장 메시지·이벤트에는 나타나지 않는다.

## 헤드 에이전트와 헤드 기억

- 헤드는 사용자의 주 대화 상대다. 서버마다 프로필 하나를 헤드로 지정하면 직원·프로젝트·주제를 고르지 않고 헤드와 이야기할 수 있다.
  헤드는 직접 답하거나, 도구 `hejo_head`의 연결로 맞는 직원의 주제에 사용자 글을 넘기고 브리핑을 붙인다.
- 직원 답이 끝나면 플러그인의 기억 작업기가 그 주제의 새 대화를 정리해 헤드 기억(주제 요약·프로젝트 요약·결정·남은 일·사용자 사실·모순 표시)을
  갱신한다. 비밀 값은 가리고 지시문 같은 줄은 버린다. 금융 대화에서 나온 항목에는 금융 표시가 붙는다.
- 헤드에게 가는 전달에만 헤드 안내·기억 목차·관련 기억이 맥락 블록 앞에 붙는다(저장 메시지·이벤트에는 없다). 다른 직원의 전달은 그대로다.
- 관제실 설정에서 서버 컴퓨터의 Claude Code 기억 폴더를 선택해 켜면 헤드가 질문에 관련된 항목을 참고한다. 헤드 기억 패널의 클로드 보기에서 내용을 확인할 수 있다. 과거 대화 전체는 검색하지 않는다.
- 직원은 헤드가 연결할 때 선택한 기억만 받는다. 전달을 재시도하면 최신 파일을 다시 확인하며 꺼지거나 사라진 항목은 뺀다. 구버전으로 복구할 때는 연동과 새 위임을 중지하고 미전달·재시도 대기 중인 클로드 참조가 모두 처리된 뒤 전환한다.
- 기억의 원본은 대화 메시지다. 헤드 기억은 플러그인 DB의 사본이라 언제든 다시 만들 수 있다. 관리를 끈 직원의 대화는 기억에 들어가지 않는다.

켜는 순서:

1. 헤드 지정: `PUT /api/plugins/hejo_app/head {profile, revision}` 또는 채팅에서 "default를 헤드로 지정해줘". 그 프로필에 툴셋 `hejo_head`가 켜진다.
2. 독립 운영할 직원의 헤드 관리 끄기: `PUT /head/scope/<직원> {managed: false}` 또는 "mira 헤드 관리 꺼줘". 새 직원은 기본이 켬이다.
   이미 헤드의 Hermes 세션에 들어간 내용은 회수할 수 없으니 지난 대화를 읽기 전에 끈다.
3. 지난 대화 읽기: `POST /head/memory/rebuild {scope: "all", request_id}` 또는 "헤드 기억 다시 만들어줘". 한 번에 정해진 주제 수만큼 읽고 이어 간다.

채팅 문구는 기존 자연어 제어처럼 확인 뒤 실행된다. 아래 경로는 모두 `/api/plugins/hejo_app` 아래다(계약 6절).

- 상태: `GET /head`(지정, 툴셋 상태, 항목 수·대기·실패 작업 수·마지막 정리 시각·일시 정지 사유)
- 조회: `GET /head/memory`(종류·주제·검색어·페이지), `GET /head/memory/{memory_id}`(출처·연결·이력)
- 수정: `PATCH /head/memory/{memory_id}`. 고친 항목은 사용자 확인 표시가 붙고 자동 정리가 본문을 바꾸지 않는다
- 삭제: `DELETE /head/memory/{memory_id}`. 지운 항목은 다시 만들어지지 않는다
- 다시 만들기: `POST /head/memory/rebuild {scope: "all"|"topic"|"outdated", topic_id?, request_id}`. 사용자 확인 항목은 남긴다
- 정리 시간: `POST /head/memory/consolidations {dry_run?}`. 자동으로는 하루 간격, 조용한 시간에 돈다. `dry_run: true`는 보고만 한다
- 되돌리기: `POST /head/memory/consolidations/{run_id}/revert`. 최근 몇 번의 정리 시간 실행만 되돌릴 수 있다

끄기: 헤드를 해제한다(`PUT /head {profile: "", revision}` 또는 "헤드 해제해줘"). 주입·자동 정리·정리 시간이 모두 멈추고 기억은 남는다.

## 권장 프로필 구성

| 역할 | 프로필 | 정하는 곳 | 지정하지 않으면 |
| --- | --- | --- | --- |
| 헤드 | Hermes 기본 프로필(`default`). 가장 좋은 모델을 둔다 | `PUT /head`의 `profile` | 헤드 기능이 꺼져 있다 |
| 고용 템플릿 | 새 직원이 복제할 깨끗한 프로필 | `PUT /hire-template {profile}` | 기억·성격·담당 전용 도구를 비운 전용 프로필 `hejo-hire`를 복제한다. 준비하지 못하면 고용이 실패하고 새 직원을 만들지 않는다 |
| 정리 담당 | 기억 정리 턴만 도는 프로필. Hermes에서 빠른 모델, 도구 끔, 턴 뒤 자동 검토 끔(`auxiliary.background_review.enabled: false`), 기본 기억 끔으로 둔다 | `PUT /head`의 `memory_profile` | 전용 프로필 `hejo-memory`를 만들어 쓴다. 준비하지 못하거나 답하지 못하면 헤드 프로필에 묻는다 |

- 고용 템플릿과 정리 담당 프로필은 직원 목록·구성원 추가·받는 직원·헤드 관리 범위에 나오지 않는다. 프로젝트 구성원이나 다른 역할(헤드·금융 총괄·개발팀장)인 프로필은 지정할 수 없다.
- 지정한 프로필이 Hermes에서 사라지면 고용은 `hire_template_missing`으로 거절되고, 정리는 일시 정지된다(`GET /head`에 사유). 다른 프로필로 대신 돌리지 않는다.
- 이 프로필들의 내용(성격·기억·설정)은 사용자가 Hermes에서 관리한다. 플러그인은 프로필 이름만 저장한다.

## 사용량

- 정리는 구독 모델의 턴을 쓴다. 연달아 끝난 답은 한 작업으로 합친다.
- 보호 장치: 한 시간에 시작하는 정리 턴 수에 상한이 있다. 실패가 이어지면 다음 시도 간격이 늘어난다. 요율 제한으로 보이는 실패는 작업 전체를 잠시 멈춘다.
- 값(대기 시간, 시간당 상한, 재시도 간격, 낡음·보관 기준, 정리 시간 간격, 보존 기간)은 `hejo_app/constants.py`의 `HEAD_*` 한 곳에 있다(계약 3절).

## 설치 뒤 확인

설치 전에 `scripts/hermes/backup.sh`로 백업한다. 설치 뒤 실제 Hermes에서 아래를 확인한다.

1. 기본 프로필을 헤드로 지정한다.
2. 독립 운영할 직원의 헤드 관리를 끈다.
3. 다시 만들기를 실행한 뒤 헤드에게 프로젝트별 기억을 물어 요약·결정·목차가 맞는지 본다.
4. 헤드에게 연결을 시켜 대상 주제에 글과 답이 생기는지 본다.
5. 관리를 끈 직원의 내용을 헤드가 모르는지 본다.

되돌리기: 먼저 헤드를 해제하면 기능 전체가 멈춘다. 그래도 문제가 있으면 `scripts/hermes/README.md`의 업데이트 절차 6번대로 이전 커밋을 다시 설치한다.
스키마 번호를 올리지 않았으므로 이전 플러그인도 같은 DB를 그대로 연다(더한 표와 열은 남지만 쓰이지 않는다).

## 기준 Hermes와 업데이트 전 검사

- 기준은 Hermes 공식 정식 릴리스 `v1.0.2` 이상이다. 이 플러그인은 수정본 기능에 기대지 않는다.
- Hermes를 올리기 전에 `bash scripts/hermes/check-compat.sh --hermes-ref <정식 태그> --report <저장소 밖 파일>`을 돌린다. 정적 검사(선언 파일 대
  후보의 `plugin_api.json`·OpenRPC·메서드 장부)와 실제 시험(임시 홈·가짜 모델·비밀번호 로그인 게이트웨이에서 HEJO 시나리오, 옛 경로 세션 연속성,
  `hermes plugins validate`)을 하고 항목마다 PASS/FAIL을 적는다. 절차는 `scripts/hermes/README.md`.
- 실행 중에는 `GET /health`의 `hermes {status, version, missing}`이 호환 확인 결과다. `incompatible`이면 세션 경로가 `hermes_unavailable`로 즉시 실패한다.
- 직원 프로필의 세션은 그 프로필을 서비스하는 공유 게이트웨이가 있어야 한다(기본 멀티플렉서 `gateway.multiplex_profiles`). 플러그인은 게이트웨이를
  시작하지 않는다(`attach`에 `--start`를 주지 않는다).
