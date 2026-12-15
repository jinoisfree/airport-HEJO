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
  plugin.yaml, __init__.py    register(ctx): 공용 서식 스킬과 도구 hejo_studio·hejo_devroom·hejo_finance 등록(provides_tools)
  dashboard/
    manifest.json             name=hejo_app, api=plugin_api.py (화면 탭 없음)
    plugin_api.py             로더가 단독 모듈로 읽는 파일. 플러그인 루트를 sys.path에 넣고 hejo_app.api의 router를 내놓는다
  hejo_app/                   파이썬 패키지
    api.py                    공개 라우터(경로 표 43행). 오류는 {"error": {code, message, details?}} 한 모양
    service.py                업무 규칙(프로젝트·주제·메시지·대기·설정·모델·컨텍스트·고용·요약)
    engine.py                 전달 실행기: 직원마다 (주제, 직원) 세션에서 한 턴, 두 직원은 동시에, 이벤트 방출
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
    skills/format/SKILL.md    공용 서식 스킬(`hejo_app:format`). 루트 `__init__.py`의 `register(ctx)`가 `ctx.register_skill`로 등록
    runtime.py                실행 환경 조립, 프로세스 안에서 하나
    constants.py              계약 3절 상수 표(이름·값이 계약)
  tests/                      pytest (가짜 Hermes `fake_hermes.py`, 가짜 공유 게이트웨이 `fake_gateway.py`, 계약 예시 시험 `test_contract_examples.py`)
  pyproject.toml, uv.lock     fastapi·starlette·websockets는 Hermes v1.0.2 핀(0.133.1·1.9.0·15.0.1)에 맞춘다
```

## 시험

저장소 최상위에서:

```
uv run --directory plugin --with pytest python -m pytest -q -rs tests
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
- 주기 작업은 이벤트 루프 안에서 도는 asyncio 작업이다. 실제 어댑터 경로에서는 `get_runtime()`을 이벤트 루프 안에서 처음 부르는 순간(= 첫 요청) 시작하며 바로 한 번 돌고
  그 뒤 주기로 돈다. 읽기는 스레드(`asyncio.to_thread`)에서, 플러그인 DB 쓰기·이벤트 방출은 루프 스레드에서 `await` 없이 한다. 한 주기·한 프로젝트·한 주제의 실패는 가둔다.
- 사장의 글·버튼은 기존 `POST /topics/{id}/messages` 그대로다. 묶인 (주제, 직원) 세션은 어댑터가 그 프로필의 게이트웨이 연결에서 `session.resume {session_id: <뿌리 id>}`로 이어 쓴다.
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

## 기준 Hermes와 업데이트 전 검사

- 기준은 Hermes 공식 정식 릴리스 `v1.0.2` 이상이다. 이 플러그인은 수정본 기능에 기대지 않는다.
- Hermes를 올리기 전에 `bash scripts/hermes/check-compat.sh --hermes-ref <정식 태그> --report <저장소 밖 파일>`을 돌린다. 정적 검사(선언 파일 대
  후보의 `plugin_api.json`·OpenRPC·메서드 장부)와 실제 시험(임시 홈·가짜 모델·비밀번호 로그인 게이트웨이에서 HEJO 시나리오, 옛 경로 세션 연속성,
  `hermes plugins validate`)을 하고 항목마다 PASS/FAIL을 적는다. 절차는 `scripts/hermes/README.md`.
- 실행 중에는 `GET /health`의 `hermes {status, version, missing}`이 호환 확인 결과다. `incompatible`이면 세션 경로가 `hermes_unavailable`로 즉시 실패한다.
- 직원 프로필의 세션은 그 프로필을 서비스하는 공유 게이트웨이가 있어야 한다(기본 멀티플렉서 `gateway.multiplex_profiles`). 플러그인은 게이트웨이를
  시작하지 않는다(`attach`에 `--start`를 주지 않는다).
