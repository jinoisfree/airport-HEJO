# [설계 인계: head-delegation / 헤드 저장소와 위임 보고]

## 0. 기준

- base_commit: `24b90cd` (브랜치 `hejo/v1`). 계획 초안은 `b94f1e7`에서 썼다. 그 뒤 들어온 커밋은 관제실 펫 동작(`Pet/Office/OfficeMotion.swift`, 그림 20컷, 펫 시험 2개)과 다른 작업의 문서뿐이라 이 계획의 담당 파일·계약·시험과 겹치지 않는다(`git diff --name-only b94f1e7 24b90cd`로 확인).
- 문서 버전: v3(계획 검증 1회차 R1~R5, 2회차 R1a·R1b 반영, 처분은 [`plan-review.md`](plan-review.md)) · 작성일 2026-12-17 · 승인 상태: 사용자 범위 승인(시작 화면), 계획 검증 3회차 APPROVED(2026-12-17) · 구현 결과는 12절(자체 점검, 부분 완료)
- 진행 방식: 병렬개발(계약12). 이 대화가 계획, 공유 기반, 통합, 자체 점검, 커밋을 맡는다. 갈래 7개는 하위 에이전트가 맡는다.
- 결정 요약: [`brainstorm.md`](brainstorm.md)
- 화면 시안: 없음. 새 화면을 만들지 않고 기존 채팅 화면의 띠·카드 부품에 줄을 더한다(2절 REQ-HDG-05).

## 1. 공식 문서

- 계약 원본 `docs/api-contract.md`와 `docs/api-examples/`. 이번에 V7.7이 된다(4.3절이 변경 목록).
- 구조 원본 `docs/ARCHITECTURE.md`(7절 헤드), 프로젝트 규칙 `AGENTS.md`.
- 앞선 헤드 설계: `docs/changes/head-agent-memory/handoff.md`(V7.5), `docs/changes/head-control-room/handoff.md`(V7.6).

## 2. 요구와 수락 기준

표기: [정] 정상, [실] 실패, [경] 경계. 시험은 8절.

**REQ-HDG-01 헤드 저장소.** 헤드만 쓰는 파일 보관소다. 암호화하지 않는다(사용자 결정).
- AC-01 [정] 받는 직원에 헤드가 들어 있는 사용자 글에 첨부가 있으면, 그 첨부의 사본이 저장소에 들어간다(첨부 하나에 한 번만). 그 글의 헤드 전달 맥락에 `[HEJO 헤드 저장소]` 줄과 각 파일의 `file_id`·이름·크기가 붙는다.
- AC-02 [정] 헤드 도구 `file_save {path, name?}`가 헤드가 만든 파일을 저장소에 넣고 `file_id`를 돌려준다. `files {}`는 최근 것부터 목록을, `file_delete {file_id}`는 삭제를 한다. 삭제하면 목록과 디스크에서 모두 빠진다.
- AC-03 [실] `file_save`는 다음을 거절하고 아무것도 남기지 않는다: 없는 경로, 일반 파일이 아닌 것, 빈 파일, `HEAD_FILE_MAX_BYTES` 초과, 플러그인 개인 폴더(`$HERMES_HOME/hejo_app/`) 안의 경로, 저장소 한도(`HEAD_FILES_MAX_COUNT`·`HEAD_FILES_MAX_TOTAL_BYTES`) 초과.
- AC-04 [경] 저장소가 가득 차 자동 등록을 못 하면 글 전송은 그대로 성공하고, 헤드 전달 맥락에 "저장소가 가득 차 이번 첨부는 들어가지 못했다"는 줄이 붙는다.
- AC-05 [정] 저장소 파일은 `$HERMES_HOME/hejo_app/head_files/<file_id>`(폴더 700, 파일 600)에 있다. 도구 결과·API 응답·이벤트·로그·다른 직원의 전달 맥락 어디에도 이 경로가 나오지 않는다. 헤드가 아닌 프로필이 `files`·`file_save`·`file_delete`를 부르면 기존 신원 대조로 거절되고 저장소는 바뀌지 않는다.
- AC-07 [정] 다른 직원에게 가는 것은 헤드가 그 넘기기에서 고른 파일의 사본뿐이다. 고르지 않은 파일의 이름·목록·내용은 어느 직원의 전달(글, 맥락, 첨부)에도 들어가지 않는다. 같은 Mac 계정에서 폴더를 직접 여는 것까지 막는 일은 범위 밖이다(사용자 합의).
- AC-06 [경] 행 없는 파일(쓰다 만 것)은 플러그인 시작 때 지운다. 파일 없는 행은 목록에 나오지 않고 넘기기에서 거절된다.

**REQ-HDG-02 지시문과 파일을 넘기기.** 기존 `connect`를 넓힌다.
- AC-01 [정] `connect`에 `instruction`을 주면 대상 주제에 생기는 글의 본문이 그 지시문이고 `route.authored`가 `"head"`다. 그 전달의 브리핑에 "헤드가 사용자 요청을 대신 전달한 글"이라는 줄과 사용자 원문 인용이 붙는다. `instruction`이 없으면 지금처럼 사용자 원문 그대로이고 `route`에 `authored` 키가 없다.
- AC-02 [정] `file_ids`를 주면 그 저장소 파일의 사본이 대상 주제의 첨부로 만들어져 넘긴 글의 첨부가 된다. 대상 직원에게는 기존 첨부와 같은 방식으로 전달된다.
- AC-03 [실] 다음은 거절이고 주제·글·전달·첨부·위임 기록이 하나도 생기지 않는다: 없는 `file_id`, 디스크에 파일이 없는 `file_id`, 이미지 10개 또는 전체 20개 초과, 빈 지시문, `HEAD_INSTRUCTION_MAX_CHARS` 초과, 그리고 기존 거절 사유 전부(헤드 자신, 관리 끈 직원, 구성원 아님, 보관된 주제, 관제실 대상).
- AC-04 [경] 같은 턴 안에서 **모든 인자가 같은** 넘기기를 다시 부르면 처음 결과를 돌려주고 아무것도 더 만들지 않는다. 같음은 4.5절의 `digest`로 판정한다. 직원, 주제(새 주제면 프로젝트와 제목), 지시문, 파일, 브리핑 기억, 메모 가운데 하나라도 다르면 다른 넘기기이고 새로 만든다. 사본을 만들다 실패하면 이미 쓴 첨부 파일을 지운다.
- AC-05 [정] 넘길 때마다 위임 기록 한 건이 글과 같은 트랜잭션으로 생긴다.

**REQ-HDG-03 자동 보고.**
- AC-01 [정] 넘긴 글에 대한 대상 직원의 전달이 `done` 또는 `failed`로 끝나면, 헤드가 넘기던 원래 주제의 헤드 세션에 보고 전달 한 건이 생긴다. 그 턴의 글은 `[HEJO 위임 결과]`로 시작하고 직원, 주제, 끝난 상태, 직원 답(최대 `HEAD_RELAY_MAX_CHARS`, 비밀 값 가림)을 담는다. 헤드의 답은 원래 주제에 보통 직원 답으로 쌓인다. 새 사용자 글은 생기지 않는다.
- AC-02 [정] 위임 한 건에 끝난 보고는 한 번이다. 같은 완료가 두 번 처리돼도 보고 전달은 하나만 생긴다. 플러그인이 중간에 꺼졌을 때의 복구는 4.6절 표를 따른다: 어느 지점에서 꺼져도 보고가 사라지지 않고, 끝난 보고가 둘이 되지 않으며, 원래 사용자 글이 다시 실행되지 않는다.
- AC-03 [실] 보고를 만들지 않고 위임을 `skipped`로 닫는 경우: 헤드가 바뀌었거나 해제됨, 원래 주제가 없거나 보관됨, 대상 직원의 관리가 꺼짐(범위 밖 글이 헤드에게 가지 않게).
- AC-04 [경] 보고 턴 안에서 헤드가 다시 `connect`하면 차수가 1 늘고, `HEAD_DELEGATE_MAX_ROUNDS`를 넘으면 거절된다(사용자 없이 직원끼리 끝없이 주고받지 않게).
- AC-05 [경] 보고 전달의 다시 시도(`POST /deliveries/{id}/retry`)는 그 전달이 **위임의 지금 보고 전달이고, 위임이 `reporting`이며, 그 전달이 `failed`일 때만** 받는다. 받으면 원래 사용자 글이 아니라 같은 보고 글로 다시 간다. 그 밖의 경우(이미 새 보고 전달로 바뀐 옛 실패 전달, `reported`·`skipped`인 위임, 같은 전달을 동시에 두 번 다시 시도한 것 가운데 늦은 쪽)는 `409 delivery_not_retryable`이고 전달이 생기지 않는다. 일반 전달의 다시 시도는 지금과 같다. 보고 전달인데 보고 글을 만들 수 없으면(위임 기록 없음, 헤드 기능 꺼짐) 그 전달을 `failed`로 닫고 원래 사용자 글로 대신 보내지 않는다.
- AC-06 [정] 헤드 쪽 고장(보고 만들기 실패)은 대상 직원 전달의 완료 처리를 막지 않는다.

**REQ-HDG-04 응답 모양(서버).**
- AC-01 [정] 헤드의 직원 답 가운데, 그 답의 전달 중에 넘긴 위임이 있거나 그 답이 위임의 보고이면 `Message.delegations`가 붙는다: `[{id, role: "sent"|"report", profile, project_id, topic_id, flight_code, title}]`. 없으면 키를 생략한다.
- AC-02 [정] 넘긴 글의 전달에서 생긴 대기(허락·질문)는 `Pending.origin: {topic_id, project_id, message_id}`를 갖는다. `GET /pending`과 `approval.requested`·`question.requested`에서 같다. 넘긴 글이 아니거나 원래 주제가 없으면 키를 생략한다.
- AC-03 [경] 새 필드는 모두 선택 필드다. 이벤트 종류·경로·오류 코드는 늘지 않는다. 스키마 번호(`SCHEMA_VERSION`)는 그대로다.

**REQ-HDG-05 앱 화면.**
- AC-01 [정] `delegations`가 있는 답 아래에 위임마다 한 줄을 보인다. `sent`는 "넘긴 작업 · <직원>의 <편명> <제목>", `report`는 "자세히 보기 · <직원>의 <편명> <제목>". 누르면 그 프로젝트의 그 주제로 간다(접근성 id `chat.delegation.link`).
- AC-02 [정] `origin.topic_id`가 지금 보는 주제인 대기 카드도 그 주제에 보인다. 카드 위에 "<직원> · <편명>에서 요청"과 [그 대화 보기]가 있고, 여기서 답하면 기존 응답 경로(`POST /pending/{id}/respond`)로 간다. 답하면 두 주제 모두에서 카드가 사라진다.
- AC-03 [정] `route.authored == "head"`인 글의 띠 문구는 "↘ TWR · 관제탑이 대신 쓴 지시"다. 그 밖의 연결 글은 지금 문구 그대로다.
- AC-04 [실] 이동할 주제를 읽지 못하면 안내를 띄우고 지금 선택을 그대로 둔다.
- AC-05 [경] 다른 프로젝트 직원의 이름을 모르면 프로필 이름을 그대로 보인다. 새 필드가 없는 옛 서버 응답도 그대로 읽힌다.

## 3. 반드시 유지할 기존 계약

- `connect`를 `instruction`·`file_ids` 없이 부르면 V7.6과 같다(원문 그대로, `route` 세 키, 브리핑, 거절 사유).
- 일반 전송·주제 시작·첨부 올리기·재시도·중단·대기 응답의 경로와 응답. 첨부는 여전히 주제에 묶인다.
- 이벤트 10종과 `events.sse`. 경로 표 74행. `author_kind`는 `user`·`agent` 둘뿐이다(앱의 엄격한 디코딩을 깨지 않으려고 새 종류를 만들지 않는다).
- 헤드 기억(정리 예약, 주입, 범위 규칙), 관제실 규칙(작업 폴더 없음, 수정 거절, 목록 제외). 저장소는 작업 폴더가 아니다.
- Hermes 경계: 새 Hermes 표면을 쓰지 않는다(`hermes_surface.json` 불변).
- 다른 직원 도구의 권한 판정은 건드리지 않는다. 넘긴 글에 "소유자" 표시를 덧붙이지 않는다.

## 4. 책임 소유와 흐름

### 4.1 자료와 칸

| 자료 | 칸 | 원본 | 쓰기 주체 | 수명 |
| --- | --- | --- | --- | --- |
| 저장소 파일 `head_files/<id>` | 개인(플러그인 폴더) | 그 파일 | `head/files.py` | 헤드가 지울 때까지 |
| 표 `head_files` | 개인(플러그인 DB) | 그 행 | `head/memory_store.py` | 파일과 같다 |
| 표 `head_delegations`(상태 `sent`→`reporting`→`reported`, 또는 `skipped`. 열 `report_attempts`, `stopped_by_user`) | 개인(플러그인 DB) | 넘긴 글 | `head/memory_store.py` | 원래·대상 주제가 지워지면 함께(CASCADE) |
| 열 `deliveries.head_relay` | 개인(플러그인 DB) | 위임 기록 id | 통합 코드(`HeadDesk.report`) | 전달과 같다 |
| 넘긴 파일 사본 | 개인(대상 주제 첨부) | 저장소 파일 | `attachments.py` | 기존 7일 |

### 4.2 흐름

```
사용자 글(+첨부) → service: 헤드가 받는 글이면 files.register_upload
헤드 턴 → 도구 connect{instruction, file_ids} → Connector(검증·차수·중복)
        → HeadDesk._send: 대상 주제에 사본 첨부 + 글 + 전달 + head_delegations 한 건(한 트랜잭션)
대상 직원 전달 끝(done/failed) → engine → Head.finished(delivery_id) → Relay.completed
        → HeadDesk.report: 원래 사용자 글·헤드 세션에 전달 한 건(head_relay=위임 id)
보고 턴 → engine이 글을 Relay.text(위임 id)로 바꿔 보냄 → 헤드 답(원래 주제)
응답 → views: Message.delegations(Relay.links), Pending.origin
```

- 책임 모듈은 하나씩이다. 저장소 디스크는 `head/files.py`, 표는 `head/memory_store.py`, 넘기기 검증은 `head/connect.py`, 보고 판정과 글은 `head/relay.py`, 도구 분기는 `head/tool.py`, 응답 모양은 `views.py`, 조립과 전송은 `head/__init__.py`.
- 의존 방향(ARCHITECTURE 7.1 유지): `tool` → `connect`·`files`·`relay` → `scope`·`screen` → `memory_store` → `store`.

### 4.3 계약 변경(V7.7, 이 대화가 `contract:` 커밋으로 먼저 만든다)

| 위치 | 전 | 후 |
| --- | --- | --- |
| 1.9.1 헤드 도구 | 동작 6개 | `files`·`file_save`·`file_delete` 추가, `connect`에 `instruction?`·`file_ids?` |
| 1.9.1 연결 | 같은 사용자 글·같은 대상 재연결은 처음 결과 | 같은 턴 안에서 같은 대상·같은 지시문일 때 처음 결과 |
| 3절 상수 | — | 4.4절 상수 |
| 5절 `Message` | `route` 세 키 | `route.authored?`, `delegations?` |
| 5절 `Pending` | — | `origin?` |
| 6절 전달 다시 시도 | `failed`면 받는다 | 보고 전달은 2절 03.AC-05의 조건에서만 받고 아니면 `409 delivery_not_retryable`(기존 코드) |
| 6절 헤드 | — | **헤드 저장소**, **위임과 자동 보고** 문단 |
| 9.7절 | 브리핑 | 대신 쓴 글의 브리핑 줄, 저장소 줄, 보고 턴의 글 |
| 10절 | — | `head_files`, `head_delegations`, `deliveries.head_relay` |
| 14절 예시 | http 268, event 12 | `plugin/messages-list-delegation.json`, `plugin/pending-list-origin.json`, `plugin/event-approval-requested-origin.json` 추가(270, 13) |

### 4.4 상수(`constants.py`)

| 이름 | 값 | 근거 |
| --- | --- | --- |
| `HEAD_FILES_DIR` | `head_files` | — |
| `HEAD_FILES_MARKER` | `[HEJO 헤드 저장소]` | 기존 표식 형식 |
| `HEAD_FILE_MAX_BYTES` | `ATTACHMENT_MAX_BYTES` | 사본이 첨부 한도를 넘지 않게 |
| `HEAD_FILES_MAX_COUNT` | 500 | [제안] 사용자가 바꿀 수 있다 |
| `HEAD_FILES_MAX_TOTAL_BYTES` | 2 GiB | [제안] 최대 크기 파일 128개 분량 |
| `HEAD_FILES_LIST_MAX` | 100 | 도구 결과 길이 |
| `HEAD_INSTRUCTION_MAX_CHARS` | 4000 | [제안] 브리핑 한도의 두 배(메일 전문 정도) |
| `HEAD_ORIGIN_QUOTE_MAX_CHARS` | 1000 | [제안] 브리핑에 넣는 사용자 원문 인용 |
| `HEAD_RELAY_MARKER` | `[HEJO 위임 결과]` | 기존 표식 형식 |
| `HEAD_RELAY_MAX_CHARS` | 6000 | `HEAD_READ_MAX_CHARS`와 같다 |
| `HEAD_DELEGATE_MAX_ROUNDS` | 3 | [제안] 사용자 글 하나에서 자동으로 이어지는 넘기기 횟수 |
| `HEAD_RELAY_MAX_ATTEMPTS` | 3 | `HEAD_JOB_MAX_ATTEMPTS`와 같다. 재시작으로 끊긴 보고를 자동으로 다시 만드는 횟수 |

### 4.5 갈래 사이 약속(`head/types.py`, 이 대화가 먼저 넣는다)

```python
@dataclass(frozen=True)
class HeadFile:      # id, name, mime, size, kind("image"|"file"), source("upload"|"head"),
                     # origin_topic_id, origin_message_id, attachment_id, created_at
@dataclass(frozen=True)
class Delegation:    # id, head_profile, origin_topic_id, origin_message_id, origin_delivery_id, origin_session_id,
                     # target_profile, target_topic_id, target_message_id, target_delivery_id, created_topic(bool),
                     # digest, round, state("sent"|"reporting"|"reported"|"skipped"), report_delivery_id, report_attempts,
                     # stopped_by_user(bool), created_at, reported_at
@dataclass(frozen=True)
class AnsweringTurn: # delivery_id, session_id, message: ConvMessage, relay_id: str | None
@dataclass(frozen=True)
class ReplyInfo:     # state("done"|"failed"), text, error_code
@dataclass(frozen=True)
class DelegationLink:# id, role("sent"|"report"), profile, project_id, topic_id
@dataclass(frozen=True)
class RelayRequest:  # delegation: Delegation, replace: str | None

# ConnectRequest에 더하는 필드: authored: bool, files: tuple[HeadFile, ...], origin_delivery_id, origin_session_id, round, digest
# ConnectResult에 더하는 필드: delegation_id

class MemoryStoreP:  # 추가
    def file_add(self, *, name, mime, size, kind, source, origin_topic_id=None, origin_message_id=None, attachment_id=None) -> HeadFile
    def file_get(self, file_id) -> HeadFile | None
    def file_by_attachment(self, attachment_id) -> HeadFile | None
    def files(self, limit: int) -> list[HeadFile]            # 최근 것부터
    def files_of_message(self, message_id) -> list[HeadFile]
    def file_ids(self) -> set[str]
    def file_delete(self, file_id) -> bool
    def file_totals(self) -> tuple[int, int]                 # (개수, 바이트 합)
    def answering_turn(self, topic_session_id) -> AnsweringTurn | None
    def delegation_add(self, **fields) -> Delegation         # 부르는 쪽 트랜잭션 안에서
    def delegation(self, delegation_id) -> Delegation | None
    def delegation_by_target(self, target_delivery_id) -> Delegation | None
    def delegation_by_report(self, report_delivery_id) -> Delegation | None
    def delegation_same(self, origin_delivery_id, digest) -> Delegation | None
    def delegations_linked(self, delivery_id) -> list[tuple[str, Delegation]]  # ("sent"|"report", 위임)
    def delegations_open(self) -> list[Delegation]           # state가 sent 또는 reporting인 것
    def delegation_claim(self, delegation_id, report_delivery_id) -> bool   # sent→reporting. sent가 아니면 거짓. 부르는 쪽 트랜잭션 안
    def delegation_swap(self, delegation_id, expected_report_delivery_id, new_report_delivery_id, *, auto: bool) -> bool
        # reporting이고 지금 보고 전달이 expected이며 그 전달이 failed일 때만 새 전달로 바꾸고 참(비교 후 교체, 한 UPDATE).
        # auto면 report_attempts +1, 아니면(사용자 다시 시도) stopped_by_user를 0으로. 부르는 쪽 트랜잭션 안
    def delegation_stop(self, report_delivery_id, stopped: bool = True) -> bool  # 그 전달이 지금 보고 전달인 reporting 위임의 stopped_by_user
    def delegation_reported(self, delegation_id) -> bool     # reporting→reported
    def delegation_skip(self, delegation_id) -> bool         # sent·reporting→skipped
    def delivery_state(self, delivery_id) -> tuple[str, str | None] | None  # (state, error_code)
    def reply_of(self, delivery_id) -> ReplyInfo | None      # 끝나지 않았으면 None

class FileStoreP:    # head/files.py `HeadFiles(mem, root: Path, private_root: Path)`
    def register_upload(self, topic_id, message_id, attachments: list[dict]) -> tuple[list[HeadFile], list[str]]  # (들어간 것, 못 들어간 이름)
    def save(self, path: str, name: str | None) -> HeadFile     # 거절은 Refused
    def list(self) -> list[HeadFile]
    def delete(self, file_id: str) -> bool
    def path(self, file_id: str) -> Path                        # 없으면 Refused. 통합 코드만 쓴다
    def note(self, message_id: str) -> str                      # 헤드 전달 맥락에 붙일 줄("" 가능)
    def sweep(self) -> int

class RelayP:        # head/relay.py `Relay(mem, scope, post, mask)`; post: Callable[[RelayRequest], str | None]
                     # post는 통합 코드(`HeadDesk.report`)다. 전달 삽입과 claim/swap을 한 트랜잭션으로 하고, 못 가져갔으면 None
                     # RelayRequest: delegation, replace: str | None(바꿀 옛 보고 전달 id. None이면 처음 만들기)
    def completed(self, delivery_id: str) -> None            # 대상 전달이면 보고를 만들고, 보고 전달이 done이면 reported로 닫는다
    def catch_up(self) -> int                                # 4.6절. 저장된 상태만 보고 판단한다(인자 없음, 여러 번 불러도 같다)
    def stopped(self, delivery_id: str, stopped: bool = True) -> None  # 사용자가 그 전달을 중단하려 함(False면 중단 실패로 되돌림)
    def text(self, delegation_id: str) -> str | None
    def links(self, delivery_id: str) -> list[DelegationLink]

class ConnectorP:    # connect(..., instruction: str | None = None, file_ids: tuple[str, ...] = ())
```

- **`digest`(중복 판정).** `sha256`(UTF-8)으로 다음 JSON을 키 순서 고정·공백 없이 직렬화해 만든다: `{"profile", "topic_id"(기존 주제 id 또는 null), "project_id"(새 주제일 때만, 아니면 null), "title"(새 주제일 때만 앞뒤 공백을 뗀 값, 아니면 null), "instruction"(앞뒤 공백을 뗀 값, 없으면 ""), "file_ids"(중복을 없애고 정렬), "memory_ids"(중복을 없애고 정렬), "note"(앞뒤 공백을 뗀 값)}`. 만드는 곳은 `connect.py` 한 곳이다. `delegation_same`은 같은 원래 전달(`origin_delivery_id`)과 같은 `digest`인 위임만 찾는다. 그래서 같은 직원에게 프로젝트·제목·파일이 다른 넘기기는 서로 충돌하지 않는다.
- `routed`(JSON 조회)는 `delegation_same`으로 **교체**하고 지운다. `answering`은 `answering_turn`으로 **교체**하고 부르는 곳을 옮긴 뒤 지운다.
- `register_upload`의 `attachments` 항목은 `{id, name, mime, size, kind, path}`다.
- 도구 결과의 파일 행은 `{file_id, name, mime, size, source, created_at}`이고 경로가 없다.
- `Views`는 `head_links: Callable[[str], list[DelegationLink]] | None` 속성을 갖는다(조립 코드가 `Relay.links`를 넣는다).
- 앱: `TerminalModel.openTopic(id: String) async`(이 대화가 넣는다. `openRouteOrigin`과 `HeadMemoryPanel.openTopic`이 이것을 부르게 통합), `Message.delegations: [DelegationLink]?`, `MessageRoute.authored: String?`, `Pending`의 `origin: PendingOrigin?`, `PendingBoard.items(forTopic:)`는 `origin.topicID`가 같은 항목도 돌려준다.

### 4.6 보고의 상태와 중단 복구

위임 상태: `sent`(보고 전달 없음) → `reporting`(보고 전달이 있고 아직 `done`이 아님) → `reported`(보고 전달이 `done`). 보고하지 않기로 하면 `skipped`.

- **보고 전달은 언제나 한 트랜잭션으로 만든다.** `HeadDesk.report`가 전달 행 삽입과 위임 전환을 한 트랜잭션으로 한다. 처음 만들기는 `delegation_claim`(sent→reporting), 바꿔 만들기는 `delegation_swap`(지금 보고 전달이 기대한 그 전달이고 `failed`일 때만)이다. 전환이 거짓이면 트랜잭션을 되돌려 전달이 생기지 않는다. 그래서 위임 하나에 "지금 보고 전달"은 언제나 하나이고, 옛 보고 전달은 다시 지금 것이 될 수 없다.
- **`reported`는 보고가 실제로 끝났을 때만 된다.** 지금 보고 전달이 `done`으로 끝나면 `Relay.completed`가 `reported`로 닫는다. 실패하면 `reporting`에 머물고 원래 주제에 실패한 답(다시 시도 버튼)이 남는다.
- **사용자 중단은 미리 적어 둔다.** 중단 요청 경로(`service`의 중단)가 Hermes에 중단을 보내기 **전에** `Relay.stopped`로 `stopped_by_user=1`을 적는다. 그래서 `failed(interrupted)`인 보고 전달을 보면, 저장된 값만으로 "사용자가 멈춘 것"과 "재시작으로 끊긴 것"이 갈린다. 표시를 적은 뒤 답이 `done`으로 끝나면 `reported`가 되고 표시는 쓰이지 않는다. 적는 자리는 `engine.interrupt`가 대상을 `_interrupting`에 넣는 바로 그 자리(Hermes 호출 전)다. Hermes 중단 호출이 실패해 전달이 계속 돌면 표시를 다시 0으로 돌린다(돌리기 전에 꺼지면 그 보고는 자동 복구되지 않고 사용자의 다시 시도로 남는다. 보고가 사라지지는 않는다).
- **복구는 저장된 상태만 본다.** `Relay.catch_up()`은 인자가 없고 `engine.recover()` 뒤에 부른다. 메모리에만 있는 값(이번 복구가 닫은 전달 목록 등)에 기대지 않으므로, `recover`와 `catch_up` 사이에서 또 꺼져도 다음 시작의 `catch_up`이 같은 판단을 한다. 판단 규칙:
  1. `sent`이고 대상 전달이 끝났음 → 처음 만들기.
  2. `reporting`이고 지금 보고 전달이 `done` → `reported`로 닫기.
  3. `reporting`이고 지금 보고 전달이 `failed`, 오류 코드 `interrupted`, `stopped_by_user=0`, `report_attempts < HEAD_RELAY_MAX_ATTEMPTS` → 바꿔 만들기(`auto`, 시도 +1).
  4. 그 밖은 그대로 둔다.
  각 규칙 앞에 2절 03.AC-03의 건너뛰기 조건을 먼저 본다(해당하면 `skipped`).

| 꺼진 지점 | 다시 시작해 `recover`가 끝난 뒤 상태 | `catch_up` 규칙 | 기대 결과 |
| --- | --- | --- | --- |
| ① 대상 전달이 끝났고 보고를 만들기 전 | 위임 `sent`, 대상 전달 `done`/`failed` | 1 | 보고 전달 1건, 보고 글로 실행 |
| ①′ 대상 전달이 도는 중 | 위임 `sent`, 대상 전달 `failed(interrupted)` | 1 | 헤드가 "중단됨"을 보고 |
| ② 보고 전달을 만든 뒤 실행 전(`queued`) | 위임 `reporting`, 보고 전달 `failed(interrupted)`, 표시 0 | 3 | 새 보고 전달 1건(옛 것은 실패로 남음) |
| ③ 보고 전달이 도는 중(`running`) | ②와 같다(끊긴 답은 `cancelled`) | 3 | 끊긴 답 1건 + 새 보고 전달 1건. 끝난 보고는 많아야 1건 |
| ④ 보고가 `done`으로 끝난 뒤 `reported`를 적기 전 | 위임 `reporting`, 보고 전달 `done` | 2 | 보고 1건 그대로, 새 전달 없음 |
| ⑤ `recover`가 보고 전달을 `failed(interrupted)`로 닫은 직후, `catch_up` 전에 또 꺼짐 | 다음 시작: `recover`가 할 일 없음. 위임 `reporting`, 보고 전달 `failed(interrupted)`, 표시 0 | 3 | ②와 같다. 새 보고 전달 1건이 끝까지 가서 끝난 보고 정확히 1건 |
| ⑥ `catch_up`이 바꿔 만드는 트랜잭션 도중 꺼짐 | 트랜잭션이 통째로 없던 일. ⑤와 같은 상태 | 3 | ⑤와 같다 |
| ⑦ 사용자가 보고를 중단한 뒤(또는 중단을 요청하고 꺼진 뒤) | 위임 `reporting`, 보고 전달 `failed(interrupted)`, 표시 1 | 4 | 자동으로 만들지 않는다. 사용자가 다시 시도하면 03.AC-05대로 |
| ⑧ 시도 횟수 초과, 또는 Hermes 오류로 실패 | 위임 `reporting`, 보고 전달 `failed` | 4 | 자동으로 만들지 않는다. 사용자가 다시 시도 |

- **다시 시도와 자동 복구가 겹쳐도 하나만 된다.** 둘 다 `delegation_swap`의 비교 후 교체를 지나므로, 같은 옛 전달에서 새 전달은 하나만 나온다. 늦은 쪽은 사용자 다시 시도면 409, 자동 복구면 아무 일도 하지 않는다.
- 어느 경우에도 보고 전달의 글은 `Relay.text`로만 만든다. 새 전달은 모두 `head_relay`를 갖는다.

### 4.7 대안과 기각

- 보고를 새 종류의 글(`author_kind: "relay"`)로 원래 주제에 넣는 안 → 기각. 앱의 `AuthorKind`가 엄격한 열거형이라 옛 앱이 그 주제의 글 목록을 통째로 읽지 못한다.
- 보고를 예약·개발 알림처럼 평범한 사용자 글로 넣는 안 → 기각. 사용자가 쓰지 않은 글이 사용자 글로 남고 헤드 기억에도 사용자 말로 정리된다.
- 주기 감시(몇 초마다 끝난 전달 찾기) → 기각. 완료 접점이 이미 있고 놓친 것은 시작 때 한 번 훑으면 된다.
- 첨부를 복사하지 않고 다른 주제의 첨부를 가리키게 하는 안 → 기각. "첨부는 주제에 묶인다"는 계약과 7일 정리가 깨진다.
- 저장소 목록을 앱 화면으로도 보이는 안 → 이번에는 하지 않는다. 사용자 결정은 "헤드가 관리"이고 화면 소비자가 없다.
- 본문 안 링크(`hejo://…`)를 헤드가 직접 쓰게 하는 안 → 기각. 모델이 형식을 틀릴 수 있다. 서버가 아는 위임 기록으로 화면이 줄을 붙인다.

## 5. 기존 경로 판정

| 경로 | 판정 | 권위 경로·종료 조건 |
| --- | --- | --- |
| `connect` 원문 그대로 넘기기 | 유지 | `instruction`이 없을 때의 동작 |
| `MemoryStore.routed`(JSON 조회 중복 방지) | 교체 → `delegation_same` | 같은 작업에서 `routed`와 그 프로토콜 선언·시험을 지운다 |
| `MemoryStore.answering` | 교체 → `answering_turn` | 같은 작업에서 지운다 |
| `Head.completed(topic_id)`(기억 정리 예약) | 유지 | 옆에 `Head.finished(delivery_id)`를 더한다(책임이 다르다) |
| `HeadDesk._send` | 유지 + 확장 | 여전히 유일한 연결 전송 경로 |
| 재시도(`retry_delivery`) | 유지 + 보고 전달 분기 | 일반 전달은 지금 그대로. `head_relay`가 있는 전달은 `HeadDesk.report(replace=그 전달)`로만 새 전달을 만들고, 못 만들면 `409 delivery_not_retryable`(2절 03.AC-05) |
| 중단(`service`의 중단 경로) | 유지 + 앞에 `Relay.stopped` 호출 | — |
| `openRouteOrigin`, `HeadMemoryPanel.openTopic`의 이동 분기 | 통합 → `TerminalModel.openTopic(id:)` | 두 곳의 중복 분기를 지운다 |
| `PendingBoard.items(forTopic:)` | 유지 + 조건 추가 | — |
| V7.6에서 넘긴 글(위임 기록 없음) | 유지 | 보고·줄이 없다. 띠는 그대로 보인다 |

## 6. 위험도와 증거

- **위험도: 고위험.** 근거(공통 4절):
  - 권한: 헤드가 쓴 지시가 다른 직원의 사용자 차례 글로 들어간다. 다른 주제의 허락을 관제실에서 답한다.
  - 개인정보: 사용자가 올린 파일을 영구 보관하고 다른 주제로 복사한다.
  - 저장 구조: 표 둘과 열 하나가 더해진다.
  - 동시성: 완료 처리에서 다른 세션의 전달을 만든다.
- **결과 처리.** 병렬개발은 자체 점검뿐이라 결과는 최대 '부분 완료'다. 커밋 뒤 사용자에게 독립 검증을 먼저 받을지 묻는다.
- **필요한 증거 수준: 2(대역 통합).** 플러그인은 FakeHermes와 임시 `HERMES_HOME`, 앱은 MockHejoServer와 TerminalHarness. 수준 3은 AGENTS.md가 호스트 Hermes 실행을 막아 만들 수 없다. 설치 뒤 사용자 확인(10절)으로 남긴다.
- **위험 통제.**
  - 넘긴 글은 화면(띠)과 직원(브리핑) 모두에게 헤드가 쓴 글로 표시한다.
  - 자동으로 이어지는 넘기기는 `HEAD_DELEGATE_MAX_ROUNDS`로 끊는다.
  - 허락은 여전히 사용자만 답한다. 헤드 도구에 허락 응답 동작을 넣지 않는다.
  - 헤드 쪽 예외는 일반 전달을 막지 않는다(기존 `Head` 접점 규칙).
- **롤백 조건.** 일반 전송·재시도·대기 응답 회귀, 끝난 보고가 두 번 이상 생김, 보고 턴이 사용자 원문을 다시 실행함, 저장소 경로가 응답에 나옴, 금융·관제실 시험 실패.
- **롤백 절차.** 옛 코드는 `head_relay`를 모른다. 옛 코드의 재시도는 `failed` 전달을 원래 사용자 글로 다시 실행하고, 옛 코드의 시작 복구는 `queued`·`running`을 `failed`로 닫아 재시도할 수 있게 만든다. 그래서 `done`이 아닌 보고 전달이 하나라도 남은 채 옛 코드를 켜면 안 된다. 순서는 다음과 같다(1~3·6은 사용자가 이 Mac에서 한다. 에이전트는 호스트 Hermes와 실제 DB를 만지지 않는다).
  1. Hermes(플러그인)를 멈춘다.
  2. `$HERMES_HOME/hejo_app/hejo.db`를 복사해 둔다.
  3. [`rollback.sql`](rollback.sql)을 그 DB에 실행한다. 하는 일: `head_relay`가 있는 전달 가운데 `done`이 아닌 것(`queued`·`running`·`failed`)을 모두 `done`으로 닫고, 그 전달의 끝나지 않은 답 글(`streaming`)을 `cancelled`로 닫고, 열린 위임(`sent`·`reporting`)을 `skipped`로 닫는다. 옛 재시도는 `failed`가 아닌 전달을 `409 delivery_not_retryable`로 거절하므로, 이 뒤에는 어떤 보고 전달도 다시 실행되지 않는다. `head_relay`가 없는 전달과 글은 건드리지 않는다.
  4. `git revert <앱 커밋> <플러그인 커밋> <계약 커밋>`
  5. 더해진 표·열은 옛 코드가 읽지 않아 무해하다. `head_files/` 폴더는 사용자 파일이므로 자동으로 지우지 않는다.
  6. 옛 플러그인을 설치하고 Hermes를 켠 뒤, 일반 주제에서 글 하나를 보내 답이 오는지 본다.
- **롤백 증거.** T-DG-16(8절)이 세 가지 상태의 보고 전달과 일반 전달을 만든 DB에 `rollback.sql`을 실행한 뒤 확인한다: 보고 전달 가운데 `failed`·`queued`·`running`이 0건, 그 전달의 재시도는 409이고 턴이 시작되지 않음, 일반 전달·글의 행은 실행 전과 같음. 옛 코드를 직접 돌리는 시험은 이 저장소에서 만들 수 없으므로, 옛 재시도의 조건(`state == 'failed'`, 기준 커밋의 `service.py` `retry_delivery`)과 옛 복구의 조건(`state IN ('queued','running')`, `engine.py` `recover`)이 성립하지 않음을 확인하는 것으로 대신한다.

## 7. 변경 성격

- 의미 변경(기능 추가). 비교 기준은 2절 AC.
- 동작 보존 부분: `instruction`·`file_ids` 없는 `connect`, 이동 분기 통합. 비교 방법은 기존 시험(`test_acceptance_head.py`의 t08, `ControlRoomFlowTests`, `HeadMemoryModelTests`)이 기대값을 바꾸지 않고 통과하는 것이다. 다만 `routed`를 부르던 시험은 `delegation_same`으로 옮긴다.

## 8. 수락 시험

기대값 출처는 2절 AC와 계약 V7.7이다. 상태는 모두 '명세'(코드 미작성)이고 통합 때 이 대화가 작성·실행한다. 갈래의 단위 시험은 9절.

| AC | 시험 ID·위치 | 자동/수동 |
| --- | --- | --- |
| 01.AC-01·04 | T-DG-01 `plugin/tests/head/test_acceptance_delegation.py::test_upload_to_head_lands_in_store_and_is_announced` | 자동 |
| 01.AC-02·03·06 | T-DG-02 `…::test_head_saves_lists_deletes_and_refusals_leave_nothing` | 자동 |
| 01.AC-05 | T-DG-03a `…::test_store_path_never_leaves_the_plugin`: 도구 결과, 모든 HTTP 응답, SSE 이벤트, 모든 직원의 `TurnRequest`(글·맥락·첨부 경로), 잡아 둔 로그(`caplog`) 전체에서 저장소 폴더 경로 문자열이 0건. 저장소 폴더 권한 700, 파일 권한 600 | 자동 |
| 01.AC-05 | T-DG-03b `…::test_non_head_cannot_list_save_or_delete`: 헤드가 아닌 직원의 세션과 HEJO 주제가 아닌 세션에서 `files`·`file_save`·`file_delete`를 부르면 셋 다 거절(`ok: false`). 결과에 파일 이름·id가 없고, 저장소의 행 수와 디스크 파일이 그대로 | 자동 |
| 01.AC-07 | T-DG-03c `…::test_only_selected_files_reach_the_target`: 저장소에 A·B·C를 두고 A만 골라 넘긴다. 대상 주제의 첨부는 A 하나이고 바이트가 원본과 같다. 대상 직원과 제3의 직원의 `TurnRequest`(글·맥락·첨부)에 B·C의 이름·id·내용 표식 문자열이 0건. `[HEJO 헤드 저장소]` 줄은 헤드의 전달에만 있다 | 자동 |
| 02.AC-01·02·05 | T-DG-04 `…::test_connect_with_instruction_and_files_creates_marked_message_with_copies` | 자동 |
| 02.AC-03 | T-DG-05a `…::test_connect_refusals_create_nothing` | 자동 |
| 02.AC-04 | T-DG-05b `…::test_same_call_returns_first_and_any_difference_creates_new`: 같은 턴에서 (가) 완전히 같은 재호출 → 처음 결과, 글·첨부·위임 그대로 (나) 지시문은 같고 파일만 다름 → 새 글과 새 첨부 (다) 새 주제로 같은 직원에게 제목만 다름 → 주제 둘 (라) 프로젝트만 다름 → 각 프로젝트에 주제 하나씩, 결과의 `topic_id`가 서로 다름 (마) 파일 순서만 다르고 지시문 앞뒤 공백만 다름 → 처음 결과. `connect.py` 단위 시험(`test_connect.py`)은 `digest`의 정규화 표를 그대로 검사한다 | 자동 |
| 3절 보존 | T-DG-06 기존 `test_acceptance_head.py` t08 묶음 | 자동 |
| 03.AC-01·06 | T-DG-07 `…::test_reply_done_and_failed_each_report_once_to_the_origin_topic` | 자동 |
| 03.AC-02 | T-DG-08 `…::test_report_recovery_at_each_interruption_point`: 4.6절 표의 ①~⑧을 각각 재현한다(같은 임시 `HERMES_HOME`으로 런타임을 다시 만든다. ②는 보고 전달을 `queued`로 둔 채, ③은 헤드 턴을 `Wait`로 세운 채 끈다. ⑤는 `engine.recover()`만 돌린 뒤 `catch_up` 없이 런타임을 버리고 새로 시작한다. ⑥은 바꿔 만드는 트랜잭션 안에서 예외를 일으킨 뒤 새로 시작한다). 지점마다 확인: 표의 기대 결과, 헤드가 받은 모든 턴의 글이 `[HEJO 위임 결과]`로 시작(원래 사용자 글과 같은 글의 턴은 처음 한 번뿐), `done`인 보고 전달이 위임마다 1건 이하, ⑤에서는 끝난 보고가 정확히 1건이고 `report_attempts`가 한도 안, 다시 시작을 한 번 더 해도 전달이 늘지 않음 | 자동 |
| 03.AC-02 | T-DG-08b `…::test_duplicate_completion_creates_one_report`: 같은 대상 전달에 `Relay.completed`를 두 번(동시 포함) 불러도 보고 전달 1건 | 자동 |
| 03.AC-03 | T-DG-09 `…::test_no_report_when_head_changed_topic_archived_or_agent_unmanaged` | 자동 |
| 03.AC-04·05 | T-DG-10 `…::test_round_cap_and_retry_of_report_keeps_report_text`(보고 글을 만들 수 없는 보고 전달은 `failed`로 닫히고 헤드에게 원래 글이 가지 않음 포함) | 자동 |
| 03.AC-05 | T-DG-10b `…::test_report_retry_only_for_the_current_failed_report`: (가) 자동 복구로 바뀐 뒤 옛 실패 전달을 다시 시도 → 409, 전달 수 그대로, 헤드 턴 추가 없음 (나) 위임이 `reported`가 된 뒤 옛 실패 전달을 다시 시도 → 409 (다) 지금 보고 전달이 실패한 상태에서 같은 전달을 동시에 두 번 다시 시도 → 하나만 201, 하나는 409, 새 전달 1건 (라) 지금 보고 전달이 도는 중일 때 옛 실패 전달 다시 시도 → 409 (마) 일반 전달의 다시 시도는 기존 재시도 시험(`plugin/tests/test_stage6_extra.py`)이 기대값을 바꾸지 않고 통과 | 자동 |
| 6절 롤백 | T-DG-16 `…::test_rollback_sql_leaves_no_report_delivery_retryable`(6절 롤백 증거) | 자동 |
| 04.AC-01·02 | T-DG-11 `…::test_message_delegations_and_pending_origin_shapes` + `test_contract_examples.py`(새 예시 3개) + HejoCore `ContractExampleTests` | 자동 |
| 04.AC-03 | T-DG-12 `test_t13_2_schema_version_is_unchanged`, `check-examples.py`(이벤트 10종·경로 74행) | 자동 |
| 05.AC-01·04 | T-DG-13 `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/HeadDelegationChatTests.swift`(줄 문구, 누르면 선택이 바뀜, 실패하면 안내와 선택 유지) | 자동 |
| 05.AC-02 | T-DG-14 같은 파일(원래 주제에 카드가 보임, 답하면 요청 1건, 두 주제에서 사라짐) | 자동 |
| 05.AC-03·05 | T-DG-15 같은 파일 + HejoCore `HeadDelegationModelTests.swift`(옛 응답 디코딩) | 자동 |
| 전체 | M-01 설치 뒤 사용자 확인(10절) | 수동 |

## 9. 작업 범위와 갈래

**순서**
1. 계약 커밋(이 대화): `docs/api-contract.md`, `docs/api-examples/`. `check-private.sh`·`check-examples.py` 통과.
2. 공유 기반(이 대화): `constants.py`, `store.py`(표·열), `head/types.py`, HejoCore 모델(`Resources.swift`, `PendingBoard.swift`), 앱 `TerminalModel.swift`·`TerminalAction.swift`·`HeadMemoryPanel.swift`(이동 통합).
3. 갈래 7개 동시 진행(하위 에이전트).
4. 통합(이 대화): `head/__init__.py`, `service.py`, `engine.py`, `attachments.py`, `runtime.py`(시작 순서 `recover` → `catch_up`), 수락 시험, `test_contract_examples.py`, `docs/changes/head-delegation/rollback.sql`, `ARCHITECTURE.md`·`AGENTS.md`.
5. 전체 점검과 커밋(이 대화).

**병렬 갈래: 있음.** 일곱 갈래가 모두 동시에 시작한다. 선행 사슬 길이는 0이다(기반은 이 대화가 먼저 넣는다).

| 갈래 | 담당 파일 | 난이도 | 완료 조건 |
| --- | --- | --- | --- |
| HSTORE | `plugin/hejo_app/head/memory_store.py`, `plugin/tests/head/test_memory_store.py` | 보통 | 4.5절 `MemoryStoreP` 추가 메서드 구현, `routed`·`answering` 삭제, 단위 시험 통과 |
| HFILES | `plugin/hejo_app/head/files.py`, `plugin/tests/head/test_files.py` | 보통 | `FileStoreP` 구현, REQ-01의 거절·한도·권한·정리 단위 시험 통과(가짜 `MemoryStoreP`) |
| HCONN | `plugin/hejo_app/head/connect.py`, `plugin/tests/head/test_connect.py` | 보통 | `instruction`·`file_ids`·차수·`digest`(4.5절 정규화) 중복 방지, REQ-02·03.AC-04 단위 시험 통과 |
| HTOOL | `plugin/hejo_app/head/tool.py`, `plugin/hejo_app/head/recall.py`, `plugin/tests/head/test_tool.py`, `plugin/tests/head/test_recall.py` | 보통 | 도구 스키마·분기(`files`·`file_save`·`file_delete`·`connect` 새 필드), 헤드 안내문 갱신, 단위 시험 통과 |
| HRELAY | `plugin/hejo_app/head/relay.py`, `plugin/tests/head/test_relay.py` | 어려움 | `RelayP` 구현, REQ-03의 판정·글·한 번만과 4.6절 표의 모든 행 단위 시험 통과 |
| VIEWS | `plugin/hejo_app/views.py`, `plugin/tests/test_head_delegation_views.py` | 단순 | `route.authored`, `delegations`, `Pending.origin` 직렬화, 단위 시험 통과 |
| APPCHAT | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DelegationLinks.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/HeadDelegationChatTests.swift`, `apps/macos/HejoCore/Tests/HejoCoreTests/HeadDelegationModelTests.swift` | 보통 | REQ-05 화면과 시험 통과 |

- 갈래끼리 담당 파일이 겹치지 않는다. 서로의 구현이 아니라 4.5절 약속에만 기댄다(단위 시험은 가짜 구현을 쓴다).
- 동시 빌드: Swift 갈래는 `--scratch-path`를 따로 쓴다. 파이썬 갈래는 자기 시험 파일만 돌린다(전체 시험은 통합 때).
- **금지 범위(전 갈래).** 담당 밖 파일, 계약·예시, `design-drafts/`, `docs/changes/hejo-v1/`, 실제 `~/.hermes`, 호스트 `hermes` 실행, `git commit`·`git push`.

## 10. 가정·미확정

- [제안] 4.4절의 한도 값. 사용자가 다른 값을 원하면 상수만 바꾼다. 착수를 막지 않는다.
- [미확인] 다른 직원의 메일 도구(저장소 밖)가 HEJO 첨부를 "대화에 올라온 파일"로 받아주는지, 헤드가 넘긴 글을 "소유자 대화"로 보는지. 이 저장소에서 확인할 수 없다. 설치 뒤 사용자 확인 M-01: 관제실에 파일을 올리고 헤드에게 그 직원으로 메일 발송을 넘기게 한 뒤, 관제실에 허락 카드가 뜨는지, 보고와 '자세히 보기' 줄이 오는지, 첨부가 붙는지 본다. 첨부가 거절되면 그 도구의 허용 경로 설정을 고쳐야 하며 이 작업 범위 밖이다.
- [가정] 보고 턴 동안 원래 주제가 다시 '작업 중'으로 보이고 끝나면 이륙 표시가 한 번 더 난다. 기존 상태 규칙 그대로이며 따로 막지 않는다.

## 11. 사용자 확인

- 범위·결정: 브레인스토밍 대화에서 확인(2026-12-17). 진행 방식·모델은 시작 화면에서 선택.
- 계약 변경(4.3절)은 이 계획의 승인으로 승인받는다(AGENTS.md 계약 변경 절차 2번).

## [인계 전 점검]

- 현재 코드·계약이 base_commit과 같은가: 같다(HEAD `24b90cd`). 추적되지 않은 파일은 이 작업 문서 폴더와 다른 작업의 문서 하나(`docs/changes/16a6d465-…/plan-6.md`, 이 작업이 건드리지 않는다)뿐이다.
- G1 요구(2절, 브레인스토밍 결정) / G2 현황·설계(4·5절, 근거는 brainstorm 실측과 조사) / G3 시험(8절 대응표, 사전 검토는 시작 화면의 계획 검증 선택을 따른다) / G4 위험·인계(6·9절).

## 12. 구현 결과와 자체 점검 (2026-12-17)

**판정: 완료(조건부).** 독립 검증 2회차 판정이다([`verdict.md`](verdict.md)). 조건은 설치 뒤 사용자 확인 M-01과 저장소 한도 값 확인을 남은 일로 두는 것이다. 아래 12.2는 구현 대화의 자체 점검 기록이다.

### 12.1 커밋 (브랜치 `hejo/v1`)

| 커밋 | 내용 |
| --- | --- |
| `ad0c2a7` | contract: V7.7(계약 본문, 예시 3개) |
| `e5878db` | contract: 예시의 글 순서와 문구 두 곳 바로잡기(아래 12.3) |
| `ab5a746` | feat(plugin): 공유 기반, 갈래 HSTORE·HFILES·HCONN·HTOOL·HRELAY·VIEWS, 통합, 수락 시험 |
| `986c750` | feat(app): HejoCore 모델, 이동 통합, 갈래 APPCHAT |
| `d881886`, `5640329` | contract·feat(plugin): 헤드 안내문 판 번호(12.3절) |

같은 작업 폴더에서 다른 작업(관제실 칸 펫 동작)이 함께 커밋되고 있었다. 위 커밋은 모두 경로를 지정해 만들었고 다른 작업의 파일을 담지 않는다. 처음 만든 계약 커밋에는 다른 작업이 올려 둔 파일 4개가 딸려 들어가, 푸시 전에 계약 파일만으로 다시 만들었다(`ad0c2a7`). 다른 작업의 파일은 그 작업이 올려 둔 상태 그대로 돌려놓았고 그 작업이 자기 커밋(`d68db2c`)으로 넣었다.

### 12.2 자체 점검(같은 대화의 점검이며 독립 검증이 아니다. 증거 수준 2)

| 검사 | 결과 |
| --- | --- |
| `uv run --directory plugin --with pytest python -m pytest -q -rs tests` | 2765 통과, 2 건너뜀(실제 Hermes 스킬 조회, 기존과 같다) |
| `swift test --package-path apps/macos/HejoCore` | 272 통과 |
| `swift test --package-path apps/macos/HejoApp` | 1503 통과(알려진 문제 2건, 기존과 같다). 첫 실행에서 `StudioConsentWireTests.pythonPeer`가 한 번 실패했고 단독 실행과 전체 재실행에서 통과했다(개발실 하위 프로세스 시험, 이 작업이 건드리지 않은 곳) |
| `python3 -I scripts/check-examples.py` | 통과(332개) |
| `bash scripts/check-private.sh`, `--self-test` | 통과 |
| 수락 시험 `plugin/tests/head/test_acceptance_delegation.py` | 17개 통과. 8절의 T-DG-01~11·16을 모두 담는다(T-DG-12는 기존 `test_t13_2_schema_version_is_unchanged`와 `check-examples.py`, T-DG-13~15는 앱 `HeadDelegationChatTests`·HejoCore `HeadDelegationModelTests`) |
| 거짓 통과 확인 | 세 곳을 일부러 망가뜨려 수락 시험이 실패하는지 본 뒤 되돌렸다: 보고 턴의 글을 원래 글로(4개 실패), 위임 전환 실패를 무시(1개 실패), 사용자 중단 표시를 적지 않음(1개 실패) |

### 12.3 계획과 다르게 한 것

- **첨부를 저장소에 넣는 때.** 전송 직후가 아니라 그 글의 헤드 전달이 시작될 때 넣는다. 한도 때문에 못 들어간 이름을 따로 기억해 둘 필요가 없고 `service`의 전송 경로를 건드리지 않는다. 계약 문구를 맞췄다(`e5878db`).
- **보고 복구(`catch_up`)를 부르는 때.** 플러그인을 만드는 시점에는 이벤트 루프가 없어 전달을 시작할 수 없다. 그래서 `engine.recover()`는 만드는 시점에 그대로 돌고(헤드 접점을 부르지 않는다), `catch_up`은 이벤트 루프가 생긴 뒤 `Runtime.head_catch_up()`이 한 번 부른다(`ensure_background`). 순서(`recover` → `catch_up`)와 "저장된 상태만 본다"는 그대로다. 계약 문구를 맞췄다(`e5878db`).
- **`MemoryStoreP.attachments_of` 추가.** 헤드가 받은 글의 첨부 행을 읽는 메서드다(4.5절에 없던 것). `head/__init__.py`가 DB에 직접 닿지 않게 하려고 `memory_store`에 두었다.
- **`RelayRequest.auto`, `FileStoreP.get`.** 사용자의 다시 시도와 자동 복구를 가르는 값과, 행과 디스크를 함께 확인하는 조회다(4.5절의 `delegation_swap(auto=)`·`path`를 쓰기 위한 것).
- **건너뛰기 조건을 보는 자리.** 규칙 1·3 앞에서만 본다. 보고가 이미 `done`인 위임(규칙 2)은 건너뛰지 않고 `reported`로 닫는다(끝난 보고의 '자세히 보기' 줄이 사라지지 않게).
- **담당 파일 밖 변경 둘.** `plugin/hejo_app/ids.py`(새 id 접두 `hfile_`·`dlg_`), `plugin/tests/test_usage_tokens.py`(`deliveries`에 더해진 열 집합의 기대값에 `head_relay` 추가).
- **헤드 안내문 판 번호(사용자 결정, 2026-12-17 구현 뒤).** 처음에는 이미 안내를 받은 헤드 세션이 새 안내를 받지 못하는 한계로 두었다. 사용자가 고치기로 정해, 안내문 판 번호 `HEAD_GUIDE_GEN`(값 2)과 `meta`의 `head_guide_gen`을 두고 시작할 때 다르면 모든 세션의 주입 표시를 지우게 했다(`MemoryStoreP.guide_gen`·`reset_guides`, `Head._refresh_guides`). 계약 9.7절 6번과 3절 상수 표, 10절 `meta` 키에 반영했다. 시험은 `test_changed_guide_generation_reattaches_the_guide_to_running_head_sessions`.
- **같은 첨부를 다른 글에 다시 쓰면** 저장소에는 한 번만 들어가고, 두 번째 글의 저장소 줄에는 그 파일이 나오지 않는다(헤드는 `files`로 본다).

### 12.5 독립 검증 1회차와 처분 (2026-12-17)

다른 모델의 독립 최종 검증에서 차단 1건(헤드가 쓴 지시문이 채팅 관리 해석기를 지나 사용자 없이 설정을 바꿀 수 있음)과 권고가 나왔다. 지적별 처분, 사용자 승인 기록, 처분 뒤 자체 확인은 [`verdict.md`](verdict.md)가 원본이다. 수정분은 2회차 재검증에서 '완료(조건부)' 판정을 받았다. 독립 검증 뒤의 커밋: `ea32f31`(contract), `dc64fa5`(plugin), `035590e`(app), `6ddc7c8`(docs), 그리고 2회차 권고 N-1·N-3 수정 커밋(이 문서와 함께 커밋).

### 12.4 남은 일

1. 다른 모델의 독립 최종 검증(고위험).
2. 설치 뒤 사용자 확인 M-01(10절): 다른 직원의 메일 도구가 HEJO 첨부를 받는지, 관제실에 허락 카드가 뜨는지, 보고와 '자세히 보기' 줄이 오는지.
3. 저장소 한도 값(4.4절의 [제안])에 대한 사용자 확인.

