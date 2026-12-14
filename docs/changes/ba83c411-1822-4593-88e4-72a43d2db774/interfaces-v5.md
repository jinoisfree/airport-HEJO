# 2차 갈래 고정 인터페이스 v5

[작업 순서 v5](tasks.md)의 "고정 인터페이스"를 갈래가 그대로 구현할 수 있게 풀어 쓴 것이다. 계약 원본은 [API 계약](../../api-contract.md)의 "개발 작업" 문단과 예제 네 개다. 여기와 계약이 다르면 계약이 맞다. 이름과 인자를 바꿔야 하면 구현을 멈추고 보고한다.

## 공통 규칙

- 대상은 논리 키 tool, skill, public만 쓴다. 실제 저장소 이름·소유자·주소는 코드와 시험, 로그, 응답에 쓰지 않는다. 시험은 가상 이름을 쓴다.
- 인증 정보(로컬 자격, 토큰, 쿠키)를 DB·로그·응답·모델 입력·게스트에 넣지 않는다.
- 불명·실패 시 자동 재전송하지 않는다. 실패는 닫힌 쪽으로 처리한다.
- 시험은 임시 HOME·HERMES_HOME·PASEO_HOME에서만 돈다. 실제 Paseo 데몬(기본 포트), 실제 키체인, 실제 원격에 접속하지 않는다.

## 플러그인 (Python)

### studio/evidence.py · GREG

```python
@dataclass(frozen=True)
class Target:            # 소유자 관리 정책의 한 항목
    key: str             # "tool" | "skill" | "public"
    repository: str      # 정책 파일에서만 읽는 식별자. 로그·응답 금지
    visibility: str      # "private" | "public"
    branch: str          # 기본 "main"
    paths: tuple[str, ...]   # 허용 하위 경로(저장소 기준 상대, 빈 튜플이면 전체)
    checkout: str        # 서버가 관리하는 로컬 작업 사본 절대 경로

def load_targets(root: Path | None = None) -> dict[str, Target]
```

정책 파일은 기존 서버 게시 관리 영역(`evidence.py`의 관리 루트) 아래 `Targets/targets.json`이며 관리자 소유·그룹/기타 쓰기 불가일 때만 읽는다. 없거나 형식이 틀리거나 권한이 느슨하면 빈 dict를 돌려준다(호출 쪽이 차단). 기존 `_REPOSITORIES` 실명 매핑은 이 조회로 바꾸고 실명을 코드에서 지운다.

### studio/conflicts.py · GCONF

```python
def inspect(checkout: str, branch: str, base: str | None, paths: Sequence[str], *,
            remote: str = "origin", others: Sequence[str] = ()) -> list[str]
```

읽기 전용 git 명령만 쓴다. 반환은 충돌 사유 코드 목록(없으면 빈 목록)이다. 코드: `not_a_repository`, `wrong_branch`, `base_moved`(기준 커밋이 현재 브랜치의 조상이 아님), `uncommitted_changes`(배정 경로 밖 변경 포함, 다른 작업의 미커밋 변경은 건드리지 않고 보고만), `outside_paths`(기준 이후 변경 파일이 허용 경로 밖), `shared_checkout`(others에 같은 작업 폴더가 있음), `remote_moved`(로컬이 아는 원격 브랜치가 기준의 후손이 아니게 바뀜), `remote_unknown`(원격 추적 정보 없음. 빈 원격의 최초 커밋은 원격 브랜치 없음과 로컬 최초 커밋을 모두 확인하면 사유 없음). 네트워크 호출(fetch, ls-remote)은 하지 않는다. 파일을 고치거나 되돌리지 않는다.

### studio/paseo/ · D

```python
class PaseoUnavailable(Exception): ...

SESSION_POLICY: dict        # PRE01에서 확정한 세션 조건. policy.py에 둔다
def policy_hash() -> str

class PaseoConnector:
    def __init__(self, home: Path | None = None, endpoint: str | None = None, *, timeout: float = 15.0)
    def catalog(self) -> list[dict]
        # [{"id","label","reasoning":[{"id","label"}],"default_reasoning","context_max"}] — 데몬의 실제 목록 그대로
    def ensure_session(self, request_id: str, *, cwd: str, title: str, model: str | None,
                       reasoning: str | None, guest_tool: dict) -> dict      # {"session": str, "created": bool}
    def send(self, session: str, text: str, *, message_id: str,
             model: str | None = None, reasoning: str | None = None) -> None
    def interrupt(self, session: str) -> None                # 진행 중인 턴만 중단
    def compact(self, session: str, *, message_id: str) -> None   # 유휴일 때만 "/compact" 한 번
    def snapshot(self, session: str) -> dict
        # {"exists": bool, "status": str, "model": str|None, "reasoning": str|None,
        #  "usage": {"used": int, "max": int} | None, "compacting": bool}
    def timeline(self, session: str, limit: int = 200) -> list[dict]
        # [{"seq": int, "kind": str, "actor": "user"|"parent"|"child", "summary": str,
        #   "call_id": str|None, "status": str|None}] — 하위 에이전트 항목 포함
    def caller_of(self, session: str, tool_use_id: str) -> dict | None
        # {"actor": "parent"|"child", "subagent": str|None}. 못 찾으면 None
    def workflow(self, session: str) -> dict | None           # role-workflow 상태. 플러그인이 없으면 None
```

- 표준 라이브러리만 쓴 WebSocket 클라이언트로 데몬에 붙는다. 로컬 자격은 연결할 때 `<home>/local-credential`에서 읽어 hello에만 쓰고 보관하지 않는다.
- `ensure_session`은 생성 요청에 첫 요청을 넣지 않는다(내부 이름 짓기 에이전트 방지). 중복 방지 키는 request_id다. 제공자 옵션·미승인 거절·게스트 MCP 하나만 넣는 구성은 `SESSION_POLICY`를 그대로 쓴다. 결과를 확인하지 못하면 `PaseoUnavailable`을 내고 새로 만들지 않는다.
- usage는 스냅샷의 컨텍스트 사용·최대 토큰 쌍이 둘 다 있고 0 < max, 0 ≤ used ≤ max일 때만 돌려준다. 그 밖에는 None.
- `guest_tool`은 `{"command": str, "args": [str], "env": {str: str}}`로 통합 담당이 넘긴다. D는 이것을 MCP 서버 "guest"로만 등록한다.
- 푸시 실행은 이 버전의 연결부에 없다. 실제 원격 쓰기 경로는 통합 담당이 `studio/development`의 주입점으로 연결한다(아래).
- 참고 구현: PRE01 임시 폴더(경로는 `/tmp/pre01.path` 파일)의 `asar/client.mjs`, `asar/broker.mjs`, `h/guest_mcp.py`와 추출된 `asar/node_modules/@getpaseo/{client,protocol}` 소스에서 실제 메시지 형식을 확인한다. 임시 폴더는 읽기만 한다.

### studio/development/ 와 studio/consent.py · G

```python
@dataclass(frozen=True)
class Caller:
    server_id: str            # 서버가 확인한 앱 신원 범위
    profiles: frozenset[str]  # 이 호출자가 개발 담당으로 배정받은 프로필

class JobService:
    def __init__(self, db_path: Path, *, connector, targets: Callable[[], dict], inspect: Callable[..., list[str]],
                 consent: Callable[[str, str, dict], bool], pusher: Callable[[dict], dict],
                 guest_tool: Callable[[dict], dict], clock: Callable[[], float] = time.time)
    def command(self, caller: Caller, body: dict) -> dict      # POST /studio/jobs 의 응답 본문
    def push(self, caller: Caller, body: dict) -> dict         # POST /studio/jobs/push 의 응답 본문

# policy.py — 유일한 판정자
def authorize(caller: Caller, job: dict | None, command: str, body: dict, targets: dict) -> None   # 거절은 guard.require 상태 코드
```

- 저장은 플러그인 DB의 `studio_jobs` 표 하나(자체 `CREATE TABLE IF NOT EXISTS`, `(server_id, request_id)` 유일). 대화 원문과 실제 저장소 주소는 저장하지 않는다.
- 상태 코드는 `guard.require`를 쓴다. 미배정·범위 밖 403, 없음 404, 충돌 409, 입력 422, 연결 불가 503.
- `consent(profile, "push", body)`는 기존 일회 동의 소비 함수다. `consent.py`의 `fingerprint`에 operation `"push"`를 추가한다. 지문 본문 필드는 `job_id, request_id, approval_id, target, remote, branch, commit, base, checks_sha256, revision`(정확히 이 집합)이고 profile은 개발 담당이다. 앱의 `StudioPushConsent`와 같은 값이어야 한다.
- `push()`는 한 잠금(DB `BEGIN IMMEDIATE`) 안에서 정책·충돌 재검사 → approval_id 미소비·미만료·대상 일치 확인 → 지문 소비 → 소비 표식 기록을 끝낸 뒤 `pusher`를 정확히 한 번 호출한다. `pusher`가 예외를 내거나 결과가 불명이면 작업을 unknown으로 두고 재실행하지 않는다. `pusher` 반환은 `{"state": "pushed"|"unknown", "commit": str}`.
- `recheck`는 `pusher`를 부르지 않는다. `inspect`와 로컬이 아는 원격 추적 정보로 pushed/not_pushed/unknown을 정한다.
- 필수 시험 이름: `test_same_request_concurrent`, `test_approval_consumed_once`, `test_lost_response_no_reexecution`([수락 시험](acceptance.md)).

## 앱 (Swift)

- HejoCore `Network/Studio.swift`: `StudioDevJob`, `StudioDevModel`, `StudioDevUsage`, `StudioDevStatus`, `StudioDevPush`, `StudioDevPrepared`, `StudioDevPushResult`와 `PluginClient`의 `createStudioJob`, `studioJobs`, `studioJobStatus`, `sendStudioJobMessage`, `controlStudioJob`, `prepareStudioJobPush`, `recheckStudioJobPush`, `confirmStudioJobPush`. 이미 들어 있다.
- `Studio/Shared/DevelopmentContracts.swift`: `StudioSessionClient`, `StudioJobControl`, `PushReviewClient`, `StudioPushConsent`, `ServerStudioSessionClient`. 이미 들어 있다.
- E는 `StudioSessionClient`만 주입받아 화면 모델을 만든다. 최상위 뷰 이름은 `StudioWorkspace`이고 초기화 인자는 `(model: AgentSettingsModel, client: any StudioSessionClient, push: any PushReviewClient, content: () -> Content)`이다. `content`는 왼쪽 에이전트 관리 본문이다. 통합 담당이 탭과 조립한다. 금융의 `FinanceWorkspace`와 같은 방식으로 `TopicSplit`, `TopicSelection`, `SharedComposer(bindings:)`를 쓴다.
- F는 `PushReviewClient`의 실제 구현 `ServerPushReviewClient`와 검토 화면 `StudioPushReviewView(job:client:onDone:)`를 `Studio/Publishing`에 둔다. E는 상단 Push 버튼에서 이 뷰를 시트로 띄운다(타입 이름만 의존).
- `StudioConsentChange`에 operation `push`를 추가할 때 지문 JSON은 서버 `consent.fingerprint`와 바이트 단위로 같아야 한다(키 정렬, 공백 없는 구분자, UTF-8).

## 게스트와 헬퍼 · KIMG, KVM

- manifest: `{"purpose": "development-v2", "kernel": {...}, "root": {...}, "executor": {...}, "observer": {...}}`, 각 구성요소 `{"source", "version", "sha256"}`. 이 다섯 키 외에는 거절한다.
- 제어 채널은 포트 4050 유지. 요청은 한 줄 JSON이다: `configure`(배정 ID → 허용 파일 목록, 한 번만), `write`, `read`, `list`, `run`(실행기가 고정한 시험 명령만, 인자는 배정 경로 안의 시험 파일), `export`, `revoke`, `status`. 거절 코드는 PRE01 실행기와 같다: `unknown_assignment`, `revoked`, `path_not_assigned`, `observer_lost`, `bad_request`.
- 관측기는 별도 계정·별도 채널로 0.1초마다 파일 해시, 실행 계정 프로세스, 인터페이스, 루트 읽기 전용 여부, 게스트 개발 세션 수를 보고한다. 호스트 확인 응답이 1.5초 넘게 끊기면 실행기가 쓰기·실행·반출을 모두 거절한다.
- PRE01 검토에서 나온 약점을 제품 실행기에서 닫는다: cgroup 진입 실패 시 실행 거절, 제어 계정 권한 잠금, 배정 경로 중복·겹침 거절, 식별자 형식은 `[A-Za-z0-9_-]{1,64}`.
- 헬퍼의 도구 중계 모드: `HejoStudioHelper tool-bridge <job-id>`가 표준 입출력으로 MCP를 말하고 도구 `guest` 하나만 노출한다. 작업 소켓은 앱 개인 영역의 작업별 경로이며 기존 `StudioPeerPin`으로 같은 서명의 상대만 받는다. 호출자 판별에 쓸 세션 ID(환경 변수 `PASEO_AGENT_ID`)와 도구 호출 ID(`_meta["claudecode/toolUseId"]`)를 요청에 실어 보낸다. 소켓이 없거나 상대가 다르면 도구 호출은 실패로 닫힌다.
- 참고 구현: PRE01 임시 폴더의 `vm/` (`build.py`, `guest/`, `vmrun.swift`, `watcher.py`, `PROTOCOL.md`). 읽기만 한다.
