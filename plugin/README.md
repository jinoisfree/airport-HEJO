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
    api.py                    공개 라우터(경로 표 26행). 오류는 {"error": {code, message, details?}} 한 모양
    service.py                업무 규칙(프로젝트·주제·메시지·대기·설정·모델·컨텍스트·고용·요약)
    engine.py                 전달 실행기: 직원마다 (주제, 직원) 세션에서 한 턴, 두 직원은 동시에, 이벤트 방출
    store.py                  SQLite 저장소(스키마 버전 표, db_epoch, 이행)
    pages.py  events.py       페이지·커서·바이트 상한 / 이벤트 id·보관·재생·SSE
    routing.py status.py      받는 직원·편명 / 주제·직원·프로젝트 상태 판정
    context_attach.py         다른 직원 발화를 맥락으로 붙이기(상수 CONTEXT_ATTACH_MAX_CHARS)
    settings.py hire.py       (주제, 직원) 설정 / 역할 템플릿(templates.json)과 고용
    runner.py                 HermesRunner·HermesAdmin 인터페이스(계약 2절)와 타입
    gateway_frames.py         Hermes 프레임 ↔ TurnEvent 변환(순수 함수)
    adapter.py                실제 Hermes 어댑터(유일한 Hermes import, 함수 안 지연 import) — [미확인 U3]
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
- 예시의 `cur_example_*` 커서는 자리표시자라 시험이 같은 목록의 실제 만료 커서로 바꿔 보낸다.

## 설계 선택

- **Hermes 경계**: 나머지 코드는 `HermesRunner`·`HermesAdmin`(runner.py)만 쓴다. 동기 메서드는 `asyncio.to_thread`로 부른다(어댑터가 자기 서버를
  루프백으로 부르는 경우 이벤트 루프가 막히지 않게). 시험은 `tests/fake_hermes.py`의 `FakeHermes`가 `docs/api-examples/hermes/`의 프레임을
  어댑터와 같은 변환(`gateway_frames.FrameTranslator`)으로 흘린다.
- **세션 고정**: (주제, 직원)의 Hermes 세션은 `topic_sessions.hermes_session_id`(저장한 `stored_session_id`)와 `session.resume`으로 이어 간다.
  `idempotency_key`(= `topic_sessions.id`)는 생성 요청 중복 방지용이고 영구 고정의 근거가 아니다(계약 1.5절).
- **받는 직원**: `to`가 멘션의 유일한 출처 → 마지막으로 답을 끝낸 현재 멤버 → 담당 → `no_recipient`. 끝난 순서는 초 단위 `completed_at` 대신 정수 `completed_ord`로 가린다.
- **이벤트**: `message.delta`도 `<epoch>-<seq>` 번호를 쓰지만 보관·재생하지 않는다. 방출은 이벤트 루프 스레드 하나에서 한다.

## [미확인] 이 폴더가 실제 Hermes에서 보장하지 않는 것 (3단계 실측 목록)

실제 Hermes에서 돌려 본 적이 없다. 3단계(실제 설치)에서 아래를 실측하고 어긋나면 계약 변경 절차로 고친다.

1. **U3 어댑터 연결 방식**: `tui_gateway.server.dispatch(요청, 전송기)`를 Hermes 프로세스 안에서 직접 부르는 방식이 맞는지(대안: `/api/ws` 내부 클라이언트).
   `client.capabilities {server_requests:true}` 선행, `session.create {profile, idempotency_key, title}` 수용, `session.resume`(저장 id → 런타임 id), `prompt.submit`
   응답과 프레임 도착 스레드, `approval.respond`·`request.answer`·`config.set`(+`confirm_expensive_model`)·`session.interrupt`의 응답 모양, 긴 핸들러의 응답이 전송기로만 오는지.
2. **허락·질문 프레임**: 허락의 `request_id`와 서버 요청 RPC `id`의 대응, `request.cancel.payload.id`가 가리키는 값, 질문 `request.answer`의 `id`(RPC id) 사용.
3. **표준 REST 루프백**: `hermes_cli.web_server._SESSION_TOKEN`·`app.state.bound_port`로 `127.0.0.1`에 부르는 방식이 루프백 모드에서 통하는지, 게이트 모드(`auth_required`)에서는 어떻게 인증할지.
   `POST /api/profiles`의 같은 이름 오류를 `400` + 'exist' 문구로 판정하는 가정(`HermesProfileExists`).
4. **마운트**: `plugins.enabled`에 `hejo_app` 추가만으로 `dashboard/plugin_api.py`의 `router`가 `/api/plugins/hejo_app/…`에 올라가는지,
   `plugin.yaml`·빈 `register`가 에이전트 플러그인 로더에서 문제없는지, `entry`(`dist/index.js`) 빈 파일이 필요한지, `plugins.isolation: host`에서는 SSE가 안 되는 것(계약 1.3절).
5. **DB 위치**: 요청 범위 `?profile=`가 `HERMES_HOME`을 바꿔도 DB가 시작 프로필 홈(`get_process_hermes_home()`)에 남는지, 그 폴더의 쓰기 권한.
6. **컨텍스트 한도**: `/api/model/info`의 `effective_context_length`(0이면 모름)가 현재 모델 한도로 쓸 만한지. 모델별 능력 정보는 확정하지 못해 현재 모델에만 붙인다.
7. **U1**: `Accept edits`·`Plan`은 저장하되 Hermes로 보내지 않고 `applied:false`. Hermes에 대응 개념이 생겼는지는 확인하지 못했다.
8. **SSE 경로**: 프록시·압축이 `text/event-stream`을 버퍼링하지 않는지, `retry:`·keepalive 간격이 클라이언트와 맞는지.
