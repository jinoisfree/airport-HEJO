# 능동형 헤드 1차 — 작업 분해

기준: [spec.md](spec.md), [design.md](design.md) · base_commit `7d72374a6432d3acfc5b0a53f96a25522f0c278e` · 상태 칸: 실행 전

공식 갈래 목록은 plan 상태 블록의 `branches`다. 이 문서는 그것을 설명한다.

함수 시그니처의 공식 원본은 `plugin/hejo_app/head/types.py`의 `MemoryStoreP`(문서 주석 포함)다. 아래 표와 다르면 `types.py`가 이긴다. 통합 담당이 이미 고정한 공유 파일: `constants.py`(`HEAD_WAKE_*`·`HEAD_QUIET_*`·`HEAD_HOLD_*`, `HEAD_GUIDE_GEN = 4`, `HEAD_MEMORY_GEN`은 1 그대로), `head/types.py`(`KIND_RECORD`, `REMINDABLE_KINDS`, `REMIND_*`, `SETTLE_*`, `Reminder`, `ProactiveSettings`, `AnsweringTurn.wake_id`), `store.py`(표 `head_reminders`, 열 `deliveries.head_wake`).

## 0. 통합 담당(이 대화)이 먼저 하는 일 — TASK-B6DB-00

갈래를 시작하기 전에 공유 파일을 고정한다. 갈래는 이 위에서 동시에 돈다.

1. `contract:` 커밋: `docs/api-contract.md`와 `docs/api-examples/plugin/`의 새 예시 6개만(design 3절). `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py` 통과. 이 시점부터 두 계약 시험(`plugin/tests/test_contract_examples.py`, `ContractExampleTests.swift`)의 고정값 검사는 갈래가 끝날 때까지 실패한다(경로 86행과 새 예시를 받을 라우트·모델이 아직 없다). 예정된 실패이며 갈래의 완료 조건에 넣지 않는다.
2. 기반 커밋 전 작업 트리 변경(갈래와 함께 커밋):
   - `plugin/hejo_app/constants.py`: design 3.6절 상수, `HEAD_GUIDE_GEN = 4`, `HEAD_MEMORY_GEN = 2`, 메타 키 이름.
   - `plugin/hejo_app/head/types.py`: `KIND_RECORD`와 `KINDS`, `AnsweringTurn.wake_id`, `Reminder`·`ProactiveSettings`·`WakeBatch` 데이터클래스, `MemoryStoreP`에 아래 함수 시그니처.
   - `plugin/hejo_app/store.py`: 표 `head_reminders`, 열 `deliveries.head_wake`.
   - `plugin/hejo_app/hermes_surface.json`: `plugin_context.members`에 `register_hook`.
   - `plugin/__init__.py`: `ctx.register_hook("pre_tool_call", …)`로 `runtime.tool_guard(ctx.profile_name, session_id, tool_name)`를 부르고 그 결과를 그대로 돌려주는 등록. 성공하면 `runtime.mark_guard(ctx.profile_name)`를 부른다. 훅을 지원하지 않거나 등록이 실패하면 건너뛰고 기존 기능을 유지한다(준비 상태가 되지 않으므로 깨우기가 보류된다). 이 등록과 그 시험 `plugin/tests/test_tool_guard_hook.py`(T-B6DB-13)는 WAKE 갈래가 `tool_guard`·`mark_guard`를 만든 뒤 통합 때 넣는다.
3. 계약 시험 갱신은 기다리지 않고 앞당긴다: `ContractExampleTests.swift`는 APPCORE가 끝나는 대로(모델이 생기면) 새 예시 케이스·파일 수·경로 86으로 고치고 HejoCore 전체 시험을 돌린다. `test_contract_examples.py`는 API가 끝나는 대로(라우트가 생기면) 경로 86·예시 수·새 예시 사전 준비로 고친다.
4. 모든 갈래가 끝난 뒤: `plugin/__init__.py`의 훅 등록, `plugin/tests/test_hermes_boundary.py`가 새 표면 목록과 맞는지 확인, `docs/ARCHITECTURE.md`(개인 칸 표에 알림 상태·설정, 3절 표면에 훅), 전체 검사(3절 명령 전부), 커밋.

검사 시점 구분: 갈래는 자기 시험 파일과 자기 영역의 빌드만 통과시킨다. 저장소 전체 시험과 두 계약 시험은 통합 담당이 위 3·4번에서 돌린다.

### 갈래 사이 고정 인터페이스 (types.py에 적는 것)

`MemoryStoreP`에 더하는 함수(이름과 뜻을 고정한다. 구현은 STORE 갈래):

| 함수 | 뜻 |
|---|---|
| `reminder_set(memory_id, due_at, requested) -> None` | 날짜를 정하거나 바꾼다. 상태는 `pending`, 시도 0. **같은 트랜잭션에서 그 기억 항목의 `user_confirmed`를 1로 올린다**(정리 담당이 만든 항목 포함). 종류가 `decision`·`open_item`·`user_fact`·`record`가 아니거나 항목이 없으면 `ValueError`. 부르는 쪽 트랜잭션 안에서도 쓸 수 있다 |
| `reminder_clear(memory_id) -> bool` | 행을 지운다. `user_confirmed`는 되돌리지 않는다 |
| `reminder_of(memory_id) -> Reminder \| None` | 한 항목의 알림 상태 |
| `reminders_due(now, requested_only, after, limit) -> list[Reminder]` | `pending`·날짜 지남·현재 항목을 (부탁한 것 먼저, 날짜, 항목 id) 순으로 `limit`건. `after`는 앞 쪽 마지막 행의 정렬 키(`None`이면 처음부터)다. 범위 거르기는 부르는 쪽(`Reminders`)이 `Scope`로 하며, 필요한 수를 채우거나 빈 쪽이 올 때까지 다음 쪽을 읽는다 |
| `wake_claim(wake_id, memory_ids, counted, day) -> None` | 고른 행을 `sending`으로, `counted`면 `head_wake_day`를 +1. 부르는 쪽 트랜잭션 안에서 |
| `wake_items(wake_id) -> list[Reminder]` | 그 깨우기의 `sending` 행과 기억 항목 |
| `wakes_sending() -> list[str]` | `sending` 행이 있는 깨우기 id들 |
| `wake_settle(wake_id, now, max_attempts, retry_at) -> str` | 그 깨우기의 전달(`deliveries.head_wake`)을 읽어 정산한다. `done` → 행을 `sent`로, `queued`·`running` → 그대로, 그 밖의 끝 상태·전달 없음 → `pending`으로 되돌리고 시도 +1(한도면 `failed`). `state = 'sending' AND wake_id = ?`인 행만 바꾸므로 여러 번 불러도 결과와 시도 횟수가 같다. 한 트랜잭션. 돌려주는 값은 `sent`·`live`·`retry`·`none`(바꿀 행 없음) |
| `wake_retry_at() -> str \| None`, `set_wake_retry_at(ts \| None)` | 실패 뒤 다시 시도할 수 있는 시각. `wake_settle`이 행을 실제로 실패로 바꿨을 때만(`retry`) `now + HEAD_WAKE_RETRY_MINUTES`를 적고, 성공으로 바꿨을 때만(`sent`) 지운다(같은 트랜잭션). `live`·`none`이면 건드리지 않는다. 재시작으로 끊겨 `failed`가 된 전달도 같은 실패 정산이다 |
| `wake_turn(profile, hermes_session_id) -> bool` | 그 프로필·세션에 `head_wake`가 있는 `running` 전달이 있는가(도구 관문과 진입점 거절이 쓴다) |
| `wake_active() -> bool` | `head_wake`가 있는 `queued`·`running` 전달이 있는가 |
| `wake_day(day) -> int` | 그 날짜의 센 수 |
| `wake_topic_id() -> str \| None`, `set_wake_topic_id(topic_id)` | 전용 주제 id |
| `proactive_settings() -> ProactiveSettings`, `save_proactive_settings(revision, **changes) -> ProactiveSettings` | 설정 읽기·쓰기. 판이 다르면 `errors.revision_conflict` |
| `answering_turn(...)` | 반환값에 `wake_id`를 채운다 |
| `remind_dates(memory_ids) -> dict[str, str]` | 여러 항목의 대기 중인 날짜를 한 번에(목록 응답용). 대기가 아닌 항목은 빠진다 |

`MemoryItem`에는 필드를 더하지 않는다. `memory_store.py`가 이 데이터클래스의 필드를 `head_memory`의 열 목록으로 그대로 쓰기 때문이다(`_ITEM_FIELDS`, `memory_store.py:64`). 응답의 `remind_at`은 API 갈래가 `remind_dates`·`reminder_of`로 붙인다.

작업 트리에 다른 작업의 변경(펫 관련 파일)이 있을 수 있다. 이 작업의 갈래 담당 파일과 겹치지 않으며, 통합 담당은 이 작업의 파일만 커밋한다.

`Head`(head/__init__.py)에 더하는 접점(WAKE 갈래 구현, 다른 갈래는 이 이름으로 부른다): `wake_text(wake_id) -> str | None`, `finished`가 깨우기 전달도 처리, `proactive`(설정 창구: `get() -> dict`, `put(body) -> dict`).

`runtime.py`에 더하는 접점(WAKE 갈래 구현): `mark_guard(profile) -> None`과 `guard_ready(profile) -> bool`(훅 등록이 성공한 프로필, 프로세스 메모리), `wake_enter(profile, session_id)`·`wake_exit(profile, session_id)`(엔진이 깨우기 턴 앞뒤에서 부르는 깨우기 세션 표시), `tool_guard(profile, session_id, tool_name) -> dict | None`. `tool_guard`는 깨우기 세션 표시(없으면 DB의 `wake_turn`)에 해당하는 세션에서 `hejo_head`가 아닌 도구면 `{"action": "block", "message": …}`, 아니면 `None`. 표시 확인은 DB를 읽지 않으며, 어떤 경우에도 예외를 밖으로 내지 않는다. `Reminders.hold_reason() -> str | None`(`guard_unavailable`·`retry_wait`·`None`)은 설정 응답의 `hold`가 쓴다(API 갈래의 `ProactiveApi`는 이 값을 주는 호출 가능 객체를 생성자로 받고, 연결은 통합 담당이 한다). `dispatch_studio`·`dispatch_finance`·`dispatch_devroom`·`dispatch_device`·`dispatch_vault_request`는 `wake_turn`이 참이면 각자의 기존 거절 값으로 답한다.

## 1. 갈래

| 갈래 | TASK | 담당 파일 | 선행 | 난이도 | REQ/AC | 시험 | 완료 조건 |
|---|---|---|---|---|---|---|---|
| STORE | TASK-B6DB-01 | `plugin/hejo_app/head/memory_store.py`, `plugin/tests/head/test_memory_store.py`, `plugin/tests/head/test_reminder_store.py` | 없음 | 보통 | REQ-02 AC-05~10, REQ-04 AC-13~16의 저장 함수 | T-02 | 위 표의 함수가 모두 동작하고 두 시험 파일 통과(정산을 세 번 불러도 같은 결과, 날짜를 정하면 `user_confirmed`, 쪽 나눠 읽기) |
| SUMM | TASK-B6DB-02 | `plugin/hejo_app/head/summarizer.py`, `plugin/hejo_app/head/consolidate.py`, `plugin/tests/head/test_summarizer.py`, `plugin/tests/head/test_consolidate.py` | 없음 | 단순 | REQ-01 AC-01·02·04 | T-01 | `add_record` 연산과 `record` 보관 예외, 시험 통과 |
| GUIDE | TASK-B6DB-03 | `plugin/hejo_app/head/recall.py`, `plugin/tests/head/test_recall.py` | 없음 | 단순 | REQ-01 AC-03, REQ-03 AC-01 | T-01 | 종류 이름 `기록`, 안내문 네 가지, 시험 통과 |
| TOOL | TASK-B6DB-04 | `plugin/hejo_app/head/tool.py`, `plugin/tests/head/test_tool.py` | STORE | 보통 | REQ-01 AC-05, REQ-02 AC-01·02·04·08·09, REQ-05 AC-01·04 | T-03 | `note` 확장, `remind`(자동 기억 포함, 요약 종류 거절), 깨우기 턴 거절, 시험 통과 |
| WAKE | TASK-B6DB-05 | `plugin/hejo_app/head/remind.py`(새 파일), `plugin/hejo_app/head/__init__.py`, `plugin/hejo_app/head/worker.py`, `plugin/hejo_app/engine.py`, `plugin/hejo_app/runtime.py`, `plugin/tests/head/test_remind.py`, `plugin/tests/head/test_acceptance_proactive.py` | STORE | 어려움 | REQ-04 전부, REQ-05 AC-02~06, REQ-03 AC-02 | T-04, T-05 | 틱(시작 조건: 관문 준비·다시 시도 간격, 정산 먼저)·쪽 나눠 고르기·글 한도·전달·멱등 정산·턴 직전 자동 허락 끄기 적용 확인(안 되면 턴 시작 0건)·허락 거절·다섯 진입점 거절·`tool_guard`와 준비 상태·`hold_reason`, 보통 턴 대조 시험 포함 통과 |
| API | TASK-B6DB-06 | `plugin/hejo_app/api.py`, `plugin/hejo_app/head/api_ops.py`, `plugin/hejo_app/head/proactive_api.py`(새 파일), `plugin/hejo_app/service.py`, `plugin/tests/head/test_api_ops.py`, `plugin/tests/head/test_proactive_api.py` | STORE | 보통 | REQ-02 AC-03·04·08·09, REQ-06 전부, REQ-04 AC-06의 다시 시도 거절 | T-06 | 두 경로(응답의 `hold` 포함), PATCH `remind_at`, `memory_json`의 `remind_at`, 깨우기 전달 다시 시도 409, 시험 통과 |
| APPCORE | TASK-B6DB-07 | `apps/macos/HejoCore/Sources/HejoCore/Models/HeadModels.swift`, `apps/macos/HejoCore/Sources/HejoCore/Network/HeadClient.swift`, `apps/macos/HejoCore/Tests/HejoCoreTests/HeadProactiveModelTests.swift` | 없음 | 단순 | REQ-07 AC-06의 모델 | T-10 일부 | 모델·클라이언트 함수, HejoCore 빌드와 새 시험 파일 통과. `ContractExampleTests`의 고정값 실패는 예정된 것이며 통합 담당이 고친다 |
| APPMEM | TASK-B6DB-08 | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HeadMemory`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/HeadMemoryModelTests.swift` | APPCORE | 보통 | REQ-07 AC-01·02 | T-08 | 종류·날짜 표시와 편집, 시험 통과 |
| APPSET | TASK-B6DB-09 | `apps/macos/HejoApp/Sources/HejoApp/Settings/Services/SettingsServerAPI.swift`, `apps/macos/HejoApp/Sources/HejoApp/App/SettingsAdapters.swift`, `apps/macos/HejoApp/Sources/HejoApp/Settings/Model/ControlRoomSettingsModel.swift`, `apps/macos/HejoApp/Sources/HejoApp/Settings/Views/ControlRoomTabView.swift`, `apps/macos/HejoApp/Sources/HejoApp/Settings/Views/ProactiveSettingsView.swift`(새 파일), `apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/SettingsAnchor.swift`, `apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/SettingsSearch.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings/SettingsTestSupport.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings/ProactiveSettingsTests.swift`(새 파일), `apps/macos/HejoApp/Tests/HejoAppTests/Settings/SettingsSearchTests.swift` | APPCORE | 보통 | REQ-07 AC-03~05 | T-09 | 설정 카드·저장·충돌 처리·검색, 시험 통과 |

- 동시에 시작하는 묶음: STORE, SUMM, GUIDE, APPCORE(4갈래). 그다음 TOOL, WAKE, API, APPMEM, APPSET(5갈래).
- 가장 긴 선행 사슬: STORE → WAKE(2단).
- 묶은 까닭: 깨우기의 틱·전달 만들기·엔진 분기·완료 처리·허락 거절은 한 흐름이라 따로 시험할 수 없어 WAKE 한 갈래로 둔다. 헤드 DB 접근은 `memory_store.py` 하나만 한다는 규칙 때문에 저장 함수는 STORE 한 갈래다.

## 2. 금지 범위 (모든 갈래)

- 담당 파일 밖을 고치지 않는다. 공유 파일(`constants.py`, `head/types.py`, `store.py`, `hermes_surface.json`, `plugin/__init__.py`, `plugin/tests/test_tool_guard_hook.py`, 계약 문서와 예시, 두 계약 시험 파일, `docs/ARCHITECTURE.md`)은 통합 담당만 고친다. 더 필요한 상수·타입이 있으면 고치지 말고 보고한다.
- 계약 문서·예시, 수락 기준, `design-drafts/`, Hermes 본체, `~/.hermes`를 건드리지 않는다. 호스트의 `hermes` 명령을 실행하지 않는다.
- 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다.
- 커밋하지 않는다(통합 담당이 한다).

## 3. 검사 명령

- 플러그인: `uv run --directory plugin --with pytest python -m pytest -q -rs tests`
- 앱: `swift test --package-path apps/macos/HejoCore`, `swift test --package-path apps/macos/HejoApp`
- 계약·개인정보: `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`
