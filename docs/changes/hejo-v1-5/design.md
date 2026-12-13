# hejo-v1-5 설계: 공개 표면만 쓰는 Hermes 연결부와 업데이트 전 검사

요구는 [spec.md](spec.md). 근거는 공식 Hermes `v1.0.2`(커밋 `750c82d8c6`) 소스와 문서다. 조사는 같은 계열 `main` `0f229601e3`(`v1.0.2`보다 1582 커밋 앞, 뒤처진 커밋 0)를 읽어 했고, 핵심 파일이 `v1.0.2`에 있음을 따로 확인했다.

## 1. 소유 칸과 경계

칸 배치는 [ARCHITECTURE](../../ARCHITECTURE.md) 4절 그대로다. 새 저장 위치는 없다. 바뀌는 것은 플러그인 칸 안의 **Hermes 연결부**(`plugin/hejo_app/`의 어댑터 모듈)와 운영 스크립트 칸(`scripts/hermes/`)뿐이다.

- **경계 원칙**(ARCHITECTURE 3절에 한 줄로 올린다): 플러그인은 Hermes를 두 종류의 표면으로만 만난다.
  - Hermes 공개 플러그인 API(`hermes_cli/data/plugin_api.json`에 있는 import 이름)
  - 문서화된 CLI·프로토콜(`hermes gateway attach --json`, `/api/ws`의 `hermes-gateway-v1`)
- **선언 파일**: 기대는 표면 목록의 원본은 `plugin/hejo_app/hermes_surface.json` 하나다. 소비자는 세 곳이다.
  1. 경계 시험: 실제 import가 목록 안에 있는지.
  2. 실행 중 호환 확인: `runtime.describe`의 기능·메서드와 대조.
  3. 업데이트 전 검사기: 후보 Hermes의 공개 API·OpenRPC·장부와 대조.
- **선언 파일 모양(제안, 구현이 확정)**: `{hermes_min, imports:[{module, name?}], gateway:{protocol, required_capabilities:[], methods:[{name, required:bool, sample_params}]}, cli:[...]}`. `required: false`는 장부가 `undecided`인 선택 경로다.

## 2. 지금 → 바뀐 뒤 (표면 대응)

| 기능 | 지금(비공개) | 바뀐 뒤(공개) | 근거 |
| --- | --- | --- | --- |
| 연결 | `tui_gateway.server.dispatch` 직접 호출 + `_Sink` | 프로필별 `hermes gateway attach --json`(argv는 `hermes_cli.chat_launch.hermes_command`) → WebSocket `/api/ws`, `hermes-gateway-v1` | `developer-guide/programmatic-integration.md`, `user-guide/features/plugins.md` "A plugin with its own chat client" |
| 시작 확인 | 없음 | `client.hello{capabilities:{server_requests:true}}` → `runtime.describe` | `canonical_hello.py`, `canonical.py:407-427` |
| 세션 생성 | `session.create{profile, idempotency_key, title, cwd}` | `session.create{source:"gui" 등 describe가 허용한 것, request_id, cwd, client:{name:"hejo"}}`. `title`은 같은 제목 세션을 되돌려주므로 보내지 않는다 | `canonical_sessions.py:22-60`, `session_controls.py:564-603` |
| 이어 쓰기 | `session.resume{session_id, profile}` | 같음(재접속은 `session.events.since` 먼저) | `canonical_sessions.py:63-79,354-380` |
| 턴 | `prompt.submit` → `streaming` | `prompt.submit{session_id, text, attachments}` → 접수 영수증(`queued/started/...`). 글은 이벤트로 | `contracts/prompt_voice.py:59-81` |
| 도구 진행 | `_sessions[sid]["tool_progress_mode"]="all"` 직접 수정 | `config.set{key:"verbose", session_id, value:"all"}` | `session_busy_controls.py:72-87`, Node 클라이언트 `toolProgress` |
| 허락 | 서버 요청 `approval` → `approval.respond{request_id}` | 이벤트 `approval.request` → `approval.respond{session_id, execution_generation, prompt_id, choice}` | `session_pending_controls.py:39` |
| 질문 | 서버 요청 `clarify` → `request.answer` | 이벤트 `clarify.request` → `clarify.respond{…, prompt_id, answer}`(문항별). 여러 문항 한 번에는 `clarify_batch` 선택 | `canonical.py:445-458`, `session_clarify_batch.py` |
| 설정 | `config.set` model·reasoning·yolo | 모델은 `session.mutate`(model), 추론·허용은 `config.set{scope:"session"}` | `session_busy_controls.py:31-49,137-166` |
| 중단 | `session.interrupt{session_id}` | `session.interrupt{session_id, execution_generation}` | `canonical_sessions.py:317-325` |
| 끼워 넣기 | 두 번째 `prompt.submit` | `session.steer{session_id, text, execution_generation}` → `queued/redirected/rejected` | `session_busy_controls.py:193-244` |
| 작업 폴더 이동 | `session.cwd.set`(공유 게이트웨이에서 거절) | `session.mutate{operation:"workspace", payload:{cwd}, expected_generation, …}` | `session_mutations.py`, `runtime.py:378-379` |
| 압축 | `session.compress`(거절) | `session.mutate{operation:"compress"}` 뒤 `session.info`의 `usage` | `session_mutation_compress.py`, `_mutation_publish.py:55-57` |
| 첨부 | `image.attach_bytes`/`file.attach` 뒤 다음 submit에 실림 | 같은 두 메서드로 올리고 돌려받은 경로를 `prompt.submit.attachments`에 싣는다 | `session_images.py:9-38` |
| 턴 토큰 | `session.resume.info.usage.total`, `message.complete.usage` | 같음(로컬 세션) | `session_usage.py:226-233` |
| 고객 세션 읽기 | `hermes_state.SessionDB(read_only)` + `get_compression_lineage/chain` | `persistence_assembly.open_persistence_reader(<프로필>)`, `store.sessions.list_sessions(SessionQuery…)`, `store.lineage.lineage/chain`, `store.messages.read_transcript(..).as_wire_row()` | `plugins/index.md` "hermes_state deprecated" 표 |
| 직원 목록·고용·모델 | `hermes_cli.web_server.app` ASGI 직접 호출 | 게이트웨이 RPC `profiles.list`(authority)·`profiles.create`(keep-host-wide)·`model.options`(authority), 또는 공개 모듈 | `serve_handler_ledger.json` |
| 직원 설정 읽기·쓰기 | REST `/api/config`·`/api/model/*` | 공개 모듈 `hermes_cli.config`(+ `hermes_constants.set_hermes_home_override`로 프로필 지정) 또는 `config.get` RPC. 모델 확인(비싼 모델)은 공개 경로로 같은 계약을 낼 수 있는지 구현이 확인 | `hermes_cli/config.py`, `hermes_constants.py:32-54` |
| 툴셋·스킬 | REST | 공개 모듈(`tools.registry`·`tools.skills_tool` 읽기 + `hermes_cli.config` 쓰기) 우선. 안 되면 장부 `undecided` RPC를 선택 항목으로 | REQ-HV15-04 AC-02 |
| 프로젝트 등록 | `hermes_cli.projects_db` | `projects.create` RPC(선택 항목, 실패는 지금처럼 경고만) | 장부 `undecided` |
| 앱 접속 | 루프백 HTML 토큰 또는 게이트 로그인 | 게이트 로그인만 | 사용자 결정 |

## 3. 연결 설계

- **연결 풀**: 프로필마다 WebSocket 하나를 필요할 때 연다(직원·고객 채널 프로필). attach는 그 프로필의 `HERMES_HOME`으로 실행한다. 한 게이트웨이(기본 멀티플렉서)가 모든 프로필을 서비스한다.
- **티켓**: 30초 1회용이다. 연결과 재연결마다 새로 받는다. 티켓·URL은 로그에 남기지 않는다.
- **재연결**: 끊기면 새 티켓을 받고 세션마다 `session.events.since{last_sequence, replay_epoch}`를 보낸 뒤 `session.resume`을 보낸다. `snapshot_required`면 스냅숏으로 다시 짓는다. 상한 횟수를 넘으면 진행 중 턴을 실패로 끝낸다.
- **동시성**: 플러그인의 이벤트 루프 안에서 소켓 하나당 읽기 작업 하나를 둔다. 응답은 요청 id로, 이벤트는 `session_id`로 나눠 준다(지금 `_Sink`와 같은 책임).
- **클라이언트 라이브러리**: `hermes_cli/gateway_client.py`는 공개 목록 밖이라 쓰지 않는다. HEJO가 작은 클라이언트를 직접 가진다. WebSocket 라이브러리는 Hermes 환경에 이미 있는 것을 쓰되, 의존성으로 선언할지는 구현이 `plugin/pyproject.toml`·`uv.lock`으로 확인한다.
- **[가정] 소유권**: attach 티켓 주체가 HEJO 세션의 소유자가 된다. 옛 경로로 만든 세션을 이어 쓸 수 있는지는 AC-05 시험으로 확인한다. 고객 세션은 메시징 출처라 소유 주체 거절 대상이 아니다(`session_authority.py:287-292`). 실제 Instagram·네이버 전달 경로는 team-kit 몫이며 이번 범위 밖이다.

## 4. 호환 확인과 표시

- 플러그인 시작 때와 각 프로필의 첫 연결 때 다음을 확인한다.
  - `runtime.describe`의 `capabilities`·`session_create.sources/parameters`
  - 선언 파일 필수 항목
  - 공개 import 가능 여부
- 결과는 `GET /health`의 `hermes`에 둔다. 필수가 빠지면 세션 경로는 `HermesUnavailable`(사유 `hermes_incompatible`)로 즉시 실패한다. 고객 채널은 주기를 건너뛰되 사유가 `hermes.missing`에 보인다.
- 앱은 설정 창 연결 상태 줄에 `incompatible`과 빠진 항목을 보인다. 확정 시안은 고치지 않는다(기존 연결 상태 자리의 글만).

## 5. 업데이트 전 호환 검사기

`scripts/hermes/check-compat.sh --hermes-ref <태그> [--hermes-src <폴더>] [--static-only] [--report <파일>]`

1. 후보 받기: 태그를 `mktemp -d` 폴더에 얕게 복제한다(`--hermes-src`면 그 폴더). 모든 임시 폴더는 `trap`으로 지운다.
2. 정적 검사(`check_compat.py`, 표준 라이브러리만):
   - `imports` ⊂ 후보 `plugin_api.json`, 그리고 정의가 실제로 있는지
   - `methods`의 `sample_params`가 후보 OpenRPC 스키마를 통과하는지
   - 필수 메서드의 장부 결정이 `authority`·`keep-host-wide`인지
   - 필수 기능 이름이 후보 소스에 있는지
3. 실제 시험(정적 통과 뒤):
   - 준비: 후보를 임시 가상환경에 설치하고, `HOME`·`HERMES_HOME`을 임시 폴더로 둔다. 모델은 가짜 서버(표준 라이브러리, OpenAI 호환, 각본대로 글·도구 호출·허락이 필요한 명령·clarify를 낸다)를 custom 제공자로 쓴다. 게이트 모드 비밀번호도 시험용으로 만든다.
   - 기동: 후보 게이트웨이와 대시보드를 임의 루프백 포트로 띄우고, `hejo_app` 사본을 설치·활성화한다.
   - 시나리오(HEJO REST로 실행): 주제 시작 → 스트리밍 → 도구 활동 → 허락 → 질문 → 끼워 넣기 → 중단 → 모델·추론 바꾸기 → 작업 폴더 이동 → 압축 → 첨부 → 고객 세션 읽기(공개 저장 API로 만든 가짜 메시징 세션) → 관리 기능 → `/health` `hermes.status == ok`.
   - 끝으로 `hermes plugins validate`를 돌린다.
4. 보고서: 항목별 통과·실패와 이유만 적는다. 비밀·토큰·실제 경로는 쓰지 않는다. 실패 하나면 종료 1이다.

[가정] 후보 Hermes를 띄우면 업데이트 확인·모델 목록·원격 측정 등 외부 호출이 있을 수 있다. 구현은 끌 수 있는 설정·환경 변수를 찾아 끄고, 끌 수 없는 호출은 보고서에 적는다.

## 6. 대안

| 대안 | 내용 | 판정 |
| --- | --- | --- |
| A. 공식 게이트웨이 클라이언트 + 공개 모듈 (채택) | 위 설계 | Hermes가 호환을 약속하는 표면만 쓴다. Desktop·TUI와 같은 길이라 세션 소유권·영속 접수·재연결이 공식 동작이다 |
| B. 지금 경로 유지 + 버전별 땜질 + 검사기 | 내부 호출을 두고 업데이트마다 맞춘다 | 기각. 내부는 보장 밖이고 옛 `server.dispatch`는 장부상 미결이다. 단독 백엔드의 턴은 게이트웨이 소유 세션에서 거절·넘김된다(`session_lifecycle.py` `_canonical_ledger_refusal`). 업데이트마다 같은 일을 반복한다 |
| C. OpenAI 호환 API 서버 | `/v1/chat/completions`로 턴 실행 | 기각. 허락·질문·도구 이벤트·세션 설정이 없다 |
| D. Hermes 공식 Python 클라이언트(`hermes_cli/gateway_client.py`) 사용 | 직접 구현 대신 가져다 쓴다 | 기각. 공개 목록 밖(비공개)이라 같은 문제가 된다. 공개되면 그때 바꾼다 |

## 7. 기존 경로 판정

| 경로 | 판정 | 처리 |
| --- | --- | --- |
| `adapter.py`의 `dispatch`·`_Sink`·`_ensure_tool_progress`·`asgi_call`·`_rest` | 교체 | 새 연결부로 바꾸고 같은 변경에서 삭제 |
| `HermesCustomerSessions`(`hermes_state`) | 교체 | 공개 저장 인터페이스로 바꾸고 삭제 |
| `gateway_frames.py`(옛 프레임 번역) | 교체 | `hermes-gateway-v1` 프레임 번역으로 다시 씀. 순수 함수 시험 유지 |
| `runner.py`의 세 인터페이스 | 유지 | 엔진·서비스는 바뀌지 않는다. `compress`·`set_cwd`의 의미도 유지 |
| 앱 루프백 토큰 경로 | 제거 | 사용자 결정 |
| `scripts/hermes/fake_hermes_server.py`의 루프백 시나리오, 옛 steer 실측 | 교체·제거 | 새 경로 기준으로 고치거나 지운다 |
| 기존 `check-examples.py`·`check-private.sh` | 유지 | 계약 변경 뒤 통과 |

공존 경로는 없다(사용자 결정: 교체). 그래서 이 변경을 담은 HEJO는 Hermes `v1.0.2` 이상에서만 동작한다. 호스트 배포는 호스트 Hermes 업데이트 작업과 함께 한다.

## 8. 위험·되돌리기

- 위험도 **고위험**: 인증·권한(티켓, 세션 소유권), 동시성(소켓·재연결), 데이터 무결성(세션 연속성, 고객 기록 가져오기), 공개 계약 변경.
- 되돌리기: 코드는 이 작업 커밋을 되돌리면 된다. 플러그인 DB 스키마는 바꾸지 않는다(`hermes` 상태 필드는 계산값). 호스트에는 이번 작업에서 배포하지 않는다. 배포·되돌리기는 호스트 업데이트 작업의 몫이며 절차는 `scripts/hermes/README.md`에 둔다.
- 실패 조건:
  - 옛 세션을 이어 쓸 수 없음(AC-05). 멈추고 사용자에게 결정을 올린다.
  - 비싼 모델 확인 계약을 공개 경로로 낼 수 없음. 멈추고 대안을 보고한다.
  - 검사기의 실제 시험이 외부 호출을 막을 수 없음. 보고서에 적고 사용자에게 알린다.
