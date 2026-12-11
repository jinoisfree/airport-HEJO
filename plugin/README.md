# hejo_app (Hermes 플러그인)

HEJO. 터미널 앱이 부르는 Hermes 대시보드 플러그인이다. 프로젝트(직원 1~다수) → 주제 → 채팅, 허락·질문 대기, 입력창 설정,
고용, 이벤트(SSE)를 `/api/plugins/hejo_app/…` 아래에 노출한다. 계약 원본은 저장소의 `docs/api-contract.md` 하나이고
`docs/api-examples/`는 그 일부다. 이 폴더는 그 계약의 구현(갈래 B)이다.

- 플러그인 id는 `hejo_app`이다(기존 `hejo`·`conduit_push`와 겹치지 않는다).
- Hermes 본체와 이 호스트의 기존 플러그인은 수정하지 않는다. Hermes 웹 API는 소비만 한다.
- 개인 데이터는 이 폴더에 없다. 대화 원본은 `$HERMES_HOME/hejo_app/hejo.db`(SQLite, 플러그인 소유, 시작 프로필 기준 고정)에만 생긴다.

## 폴더 구성

```
plugin/                       ← 설치 때 이 폴더 전체를 $HERMES_HOME/plugins/hejo_app/ 로 복사(또는 링크)한다
  plugin.yaml, __init__.py    에이전트 쪽에 등록할 것이 없는 API 전용 플러그인(빈 register)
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
    runner.py                 HermesRunner·HermesAdmin 인터페이스(계약 2절)와 타입
    gateway_frames.py         Hermes 프레임 ↔ TurnEvent 변환(순수 함수)
    adapter.py                실제 Hermes 어댑터(유일한 Hermes import, 함수 안 지연 import) — 3단계 실측 확인(U3)
    customer_channel.py       고객 채널(10단계): 연결 프로필의 Hermes 고객 세션 발견 → 주제, 카드·글 가져오기, 5초 주기 작업
    format_guide.py           직원 답 서식 안내(10단계 추가 7): 첫 전달 안내 문구·`format_guide` 설정·표시 열
    skills/format/SKILL.md    공용 서식 스킬(`hejo_app:format`). 루트 `__init__.py`의 `register(ctx)`가 `ctx.register_skill`로 등록
    runtime.py                실행 환경 조립, 프로세스 안에서 하나
    constants.py              계약 3절 상수 표(이름·값이 계약)
  tests/                      pytest (가짜 Hermes `fake_hermes.py`, 계약 예시 시험 `test_contract_examples.py`)
  pyproject.toml, uv.lock     fastapi·starlette는 Hermes v0.21.5 web 묶음 핀(0.133.1·1.3.1)에 맞춘다
```

## 시험

저장소 최상위에서:

```
uv run --directory plugin --with pytest python -m pytest -q tests
```

- 모든 시험은 임시 `HOME`·`HERMES_HOME`에서만 돈다. 실제 홈의 `.hermes`를 열거나(`open`·`os.stat`·`os.listdir`·`sqlite3.connect` 등)
  쓰면 `tests/home_guard.py`가 즉시 실패시킨다(방어 자체도 시험한다). 실제 Hermes를 import·설치·실행하지 않고 실제 포트를 열지 않는다(ASGI 클라이언트).
- `test_contract_examples.py`는 `docs/api-examples/plugin/`의 HTTP 예시를 공개 라우터에 실제로 보내 상태 코드·응답 키 집합·값 종류를
  대조하고, 라우터가 등록한 (메서드, 경로) 집합을 계약 경로 표와 양방향으로 맞춘다. 예시 수가 달라지면 실패한다.
- 고객 채널(10단계) 로직은 읽기 인터페이스 뒤의 가짜 구현(`tests/fake_customers.py`)으로 시험해 기본 시험이 덮는다. 실제 `hermes_state.SessionDB`와
  team-kit `conduit_chat`을 쓰는 시험(`test_stage10_real_library.py`)은 라이브러리 위치를 환경 변수로 받을 때만 돈다(없으면 건너뜀):
  `HEJO_HERMES_AGENT_DIR`(Hermes 소스 루트), `HEJO_TEAMKIT_LIB`(team-kit `lib` 폴더). Hermes가 의존하는 패키지(`ruamel.yaml`)가 필요하면
  `uv run --directory plugin --with pytest --with ruamel.yaml ...`처럼 준다. 읽기 허용 폴더는 읽기만 되고 `.pyc`도 쓰지 않는다(`home_guard.allow_read_only`).
- 예시의 `cur_example_*` 커서는 자리표시자라 시험이 같은 목록의 실제 만료 커서로 바꿔 보낸다.

## 설계 선택

- **Hermes 경계**: 나머지 코드는 `HermesRunner`·`HermesAdmin`(runner.py)만 쓴다. 동기 메서드는 `asyncio.to_thread`로 부른다(어댑터가 자기 서버를
  루프백으로 부르는 경우 이벤트 루프가 막히지 않게). 시험은 `tests/fake_hermes.py`의 `FakeHermes`가 `docs/api-examples/hermes/`의 프레임을
  어댑터와 같은 변환(`gateway_frames.FrameTranslator`)으로 흘린다.
- **세션 고정**: (주제, 직원)의 Hermes 세션은 `topic_sessions.hermes_session_id`(저장한 `stored_session_id`)와 `session.resume`으로 이어 간다.
  `idempotency_key`(= `topic_sessions.id`)는 생성 요청 중복 방지용이고 영구 고정의 근거가 아니다(계약 1.5절).
- **받는 직원**: `to`가 멘션의 유일한 출처 → 마지막으로 답을 끝낸 현재 멤버 → 담당 → `no_recipient`. 끝난 순서는 초 단위 `completed_at` 대신 정수 `completed_ord`로 가린다.
- **이벤트**: `message.delta`도 `<epoch>-<seq>` 번호를 쓰지만 보관·재생하지 않는다. 방출은 이벤트 루프 스레드 하나에서 한다.

## 고객 채널(10단계) 동작 요약

- 프로젝트에 `customer_channel = {profile, sources}`를 연결하면(`PUT /projects/{id}/customer-channel`) 플러그인이 **그 프로필의 Hermes `state.db`를 읽기 전용으로**
  (`HermesCustomerSessions`, `hermes_state.SessionDB(read_only=True)`) 5초마다 읽어 고객 세션마다 주제 하나를 만들고(뿌리 세션·source·cwd 실경로가 작업 폴더와 같음),
  고객 채널이 턴 밖에서 붙인 카드·글(`display_metadata.customer_delivery_id`가 있는 assistant 행)을 직원 메시지로 가져온다(`messages.hermes_message_uid`로 중복 방지).
  **연결 시점 기준(보완 1)**: 서버가 연결할 때 정한 `connected_at`(`projects.customer_connected_at`) 이후(`timestamp ≥ connected_at`)의 고객 행이 하나 이상 있는 세션만 주제가 되고, 그 시각 이후의 행만 가져온다.
  같은 프로필의 재PUT은 값을 옮기지 않고, 프로필 변경·끊은 뒤 재연결은 새로 정한다. 열은 시작할 때마다 열 유무로 보고 더한다(`Store._ensure_customer_connected_at`).
- 주기 작업은 이벤트 루프 안에서 도는 asyncio 작업이다. 실제 어댑터 경로에서는 `get_runtime()`을 이벤트 루프 안에서 처음 부르는 순간(= 첫 요청) 시작하며 바로 한 번 돌고
  그 뒤 주기로 돈다. 읽기는 스레드(`asyncio.to_thread`)에서, 플러그인 DB 쓰기·이벤트 방출은 루프 스레드에서 `await` 없이 한다. 한 주기·한 프로젝트·한 주제의 실패는 가둔다.
- 사장의 글·버튼은 기존 `POST /topics/{id}/messages` 그대로다. 묶인 (주제, 직원) 세션은 어댑터가 `session.resume {session_id: <뿌리 id>, profile}`로 이어 쓴다.
- 로그에는 고객 이름·제목·글을 쓰지 않는다(세션 id 앞 8자·행 id·개수·사유 코드만).

## 서식 안내와 공용 서식 스킬(10단계 추가 7) 동작 요약

- `register(ctx)`(루트 `__init__.py`)가 `ctx.register_skill("format", …/hejo_app/skills/format/SKILL.md, description=…)`을 부른다. 부르는 이름은 `hejo_app:format`.
  `~/.hermes/skills`로 복사하지 않는다. 등록 실패는 경고 로그만 남기고 시작을 막지 않는다. **Hermes가 이 스킬을 보려면 직원 프로필 홈마다 `plugins/hejo_app`이 있고
  그 프로필 `config.yaml`의 `plugins.enabled`에 `hejo_app`이 있어야 한다**(임시 홈 실측, `tests/test_stage10_format.py`: 켜지 않으면 `skill_view`가 못 찾는다).
- (주제, 직원) 세션의 첫 전달에 `context_block` 맨 앞에 8줄 이내 서식 안내를 붙인다(고객 채널 주제 포함). `topic_sessions.format_guide_sent_at`(NULL=미전송, 스키마 3 안 열 추가,
  `Store._ensure_format_guide_sent_at`)에 Hermes가 턴을 받은 뒤(첫 이벤트) 시각을 적고, `POST …/compress`가 `compressed: true`면 지운다. Hermes가 턴 도중 자동으로 압축하는 것은 알 수 없다.
- 서버 설정 `format_guide`(기본 true)는 `meta`의 `format_guide`("1"·"0")이고 `GET·PUT /settings`가 읽고 쓴다(PUT은 부분 저장, 불리언이 아니면 400 `invalid_value`).
- 실제 Hermes 라이브러리로 스킬 조회를 보려면 `HEJO_HERMES_AGENT_DIR`(Hermes 소스 루트)를 주고 `uv run --directory plugin --with pytest --with ruamel.yaml --with pyyaml ...`로 돌린다(없으면 건너뜀).

## 3단계 실측 결과 (실제 Hermes v0.21.5 웹앱, 루프백 모드, 2026-12-11)

| 가정 | 결과 |
| --- | --- |
| 1 U3 어댑터 연결 방식(`tui_gateway.server.dispatch` 직접 호출) | 확인: 프로필 지정 세션 생성·턴·완료·`config.set`(설정 적용)·컨텍스트 보고가 동작 |
| 2 허락·질문 프레임 | 확인: 허락 요청→`deny`→Hermes가 명령 거부, 질문 요청→응답→직원 재개, 같은 요청 재응답 `409` |
| 3 표준 REST 루프백(프로필 고용) | 확인(루프백). 게이트 모드의 REST 인증은 [미검증] |
| 4 마운트 | 확인: `plugins.enabled`에 `hejo_app`만 넣으면 `/api/plugins/hejo_app/…`에 마운트(`GET /health` 200) |
| 5 DB 위치 | 확인: `$HERMES_HOME/hejo_app/hejo.db` |
| 6 컨텍스트 한도 | 확인: `source: hermes_usage`, 사용 토큰·한도가 돌아온다 |
| 7 U1 | 변함없음: `Accept edits`·`Plan`은 저장만 하고 `applied:false` |
| 8 SSE | 확인: `retry:`·`id:`·`event:`·`data:`가 오고 `since` 재생은 `message.delta` 없이 그 뒤 이벤트만, 다른 `epoch`는 `410`. 이 호스트의 기본 모델 제공자는 증분을 내지 않아 `message.delta`가 0개 |
| U5 명시적 `null` 뒤 이미 적용된 세션이 기본으로 돌아가는지 | [미확인]: 플러그인은 비운 값을 다시 지정하지 않을 뿐이다 |
