# 설정에 '작업을 맡길 컴퓨터' 상태 표시

- 상태: 구현·자체 점검 완료(2026-12-23). 앱 전체 시험에는 기존 실패 1건이 있다(7절). 푸시 승인과 배포 뒤 AC-11 확인이 남았다.
- 작성일: 2026-12-22
- 기준: 원격 `main` `0cf482ecc885b4b0641c41f4148b94d774f41317`. 새 브랜치 `hejo/machine-status`와 별도 worktree에서 한다. 다른 작업의 병합을 기다리지 않는다(9절).
- 위험도: 일반. 읽기 전용 조회 하나와 카드 하나이며 저장 형식·권한·인증을 바꾸지 않는다. 같은 요청이 겹칠 때 실행을 나눠 쓰는 부분(동시성)이 있지만 일반으로 둔다. 저장하는 값이 없고, 틀려도 카드만 비며, 경로와 카드를 지우면 되돌아간다. AC-06이 이 동작을 시험한다.

## 1. 목적과 범위

Hermes에 등록한 SSH 컴퓨터(`hermes machines`)가 지금 연결되는지, 직원이 쓸 수 있는지를 HEJO 설정에서 본다.

- 한다: 이름, 연결 여부, 사용 허용 여부를 읽기 전용으로 표시한다.
- 하지 않는다: 켜고 끄기, 추가·삭제, 확인 버튼, 주기 조회, 저장, 직원별 설정, 설정 검색 등록, 채팅의 실행 위치 표시, 웹앱 표시.

사용자 결정(2026-12-22): 상태만 넣는다. 등록과 켜고 끄기는 터미널에서 한다.

## 2. 승인이 필요한 것

1. 통신 계약에 `GET /machines`를 추가한다.
2. 플러그인이 `hermes machines list --json`, `hermes machines test --json`을 실행한다. `[확인]` 이 명령은 Hermes `v1.0.5`부터 있고 공식 문서 폴더에서는 설명을 찾지 못했다. "문서화된 공개 표면만 쓴다"는 원칙의 **선택 기능 예외**로 AGENTS.md 작업 규칙, ARCHITECTURE 3절, 계약 1.1절에 같은 뜻으로 적는다. 명령이 없거나 출력이 바뀌면 이 카드만 안내로 바뀌고 나머지 기능은 그대로다.

## 3. 현황 근거

- `[확인]` HEJO가 붙는 9119는 `hermes dashboard`다. Hermes의 `/api/gateway-connections`는 `webapp` 화면에서만 열린다(`hermes_cli/web_server_surface.py`의 `POLICIES`). 그래서 앱이 직접 읽지 못한다.
- `[확인]` `gateway-connections.json`에는 토큰이 들어갈 수 있다. 파일을 직접 읽는 방법은 쓰지 않는다.
- `[확인]` 플러그인은 이미 `hermes_command`로 Hermes CLI를 실행한다(`plugin/hejo_app/hermes_gateway.py`의 `attach_with_cli`).
- `[확인]` `list --json` = `{primary, machines:[{id,label,kind,target,primary,agent_exec}]}`. `test --json` = `{results:[{id,label,target,ok,error_kind?,error?,…}]}`이고 **하나라도 실패하면 종료 코드가 1이지만 JSON은 그대로 나온다**. 한 대를 확인하는 데 최대 20초가 걸릴 수 있다.
- `[확인]` 앱 요청 제한은 15초다(`HTTPCore.requestTimeout`).

## 4. 계약

`GET /machines` → 200

```json
{"supported": true, "items": [{"name": "macbook", "allowed": true, "reachable": true}]}
```

- `items`는 `kind`가 `ssh`인 것만, `name`은 `label`이다. 순서는 Hermes 목록 순서다.
- `list`와 `test`의 결과는 `id`로 맞춘다. `label`은 겹칠 수 있어 맞추는 데 쓰지 않는다. `id`는 응답에 넣지 않는다.
- `allowed` = `agent_exec`.
- `reachable`: `test` 결과의 `ok`. 결과를 제때 받지 못했거나 그 항목이 결과에 없으면 `null`.
- `supported: false`, `items: []`: 명령이 없거나, `list`가 시간을 넘겼거나, `list` 출력이 JSON이 아니거나, JSON이지만 `machines` 배열이 없다(등록부가 잠기면 Hermes는 종료 코드 1과 `{"ok": false, "error": …}`를 낸다). 오류 응답이 아니다.
- 사용자 이름, 주소, 키 경로, 호스트명, 오류 본문은 응답과 로그에 넣지 않는다. 사용자가 지은 컴퓨터 이름(`name`)은 응답에만 넣고 로그에는 남기지 않는다.
- 등록부는 Hermes가 소유하는 개인 칸이다. HEJO는 명령으로 읽기만 하고 파일을 열거나 고치거나 복사해 두지 않는다.
- 플러그인 DB를 열 수 없으면 다른 경로와 같이 503 `db_unavailable`이다. 핸들러가 실행 환경에서 홈 위치를 얻기 때문이다(8.1절).
- 전체 시간은 12초 안이다. `list`를 먼저 실행하고, SSH 항목이 있을 때만 남은 시간으로 `test`를 실행한다.
- 동시에 여러 번 부르면 명령은 한 번만 돌고 같은 결과를 나눠 받는다. 끝난 결과는 보관하지 않는다.
- 인증은 다른 플러그인 경로와 같다. 경로 표에는 성공 예시 `plugin/machines-ok.json`과 오류 예시 `plugin/machines-db-unavailable.json`(503, 다른 경로와 같은 모양)을 새로 만들어 적는다. 401은 Hermes가 플러그인 앞에서 막아 예시 재생 시험이 만들 수 없으므로 쓰지 않는다. 성공 예시에는 `reachable`이 `true`인 항목과 `null`인 항목을 함께 넣는다.

## 5. 책임과 흐름

앱 설정 화면 → `PluginClient` → `GET /machines` → `machines.py` → Hermes CLI.

| 자리 | 할 일 | 판정 |
| --- | --- | --- |
| `plugin/hejo_app/machines.py` (새 파일) | CLI 실행, 시간 제한, 응답 모양 만들기 | 신규 |
| `plugin/hejo_app/api.py` | 경로 추가. CLI는 `asyncio.to_thread`로 실행 | 유지 |
| `plugin/hejo_app/hermes_surface.json`, `scripts/hermes/check_compat.py` | 두 명령을 `required: false`로 선언하고 정적 검사에 선택 항목으로 추가 | 유지 |
| `HejoCore` | 응답 모델과 `PluginClient` 조회 함수 | 신규 |
| `SettingsServerAPI`, `App/SettingsAdapters.swift` | `machines()` 추가. 프로토콜 확장에 기본 구현을 둬 기존 시험 대역 다섯 곳을 고치지 않는다 | 유지 |
| `ConnectionSettingsModel`, `ConnectionTabView` | '연결 상태' 카드 바로 아래에 카드 추가 | 유지 |

대체되는 기존 경로는 없다. `hejo_device`(내 Mac 접근)는 목적이 달라 그대로 둔다.

기각한 대안: `/health`에 합치기(자주 불리고 SSH 확인이 느리다), 앱이 Hermes API를 직접 호출(이 화면에서 열리지 않는다), 등록 파일 직접 읽기(비밀 값 위험).

## 6. 화면

카드 제목은 `작업을 맡길 컴퓨터`다. 서버 및 계정 화면을 열 때와 사용 중 서버를 바꿨을 때만 조회한다.

| 상황 | 표시 |
| --- | --- |
| 조회 중 | 확인 중 |
| 연결됨 / 허용 | `macbook` · 연결됨 · 사용 허용 |
| `reachable: false` | 연결 안 됨 |
| `reachable: null` | 응답 없음 |
| `allowed: false` | 사용 안 함 |
| 항목 없음 | 등록한 컴퓨터가 없어요. 서버 터미널에서 `hermes machines add`로 등록해요. |
| `supported: false` | 이 서버의 Hermes에서는 확인할 수 없어요. |
| 요청 실패, 옛 플러그인의 404 | 상태를 확인하지 못했어요. |

연결 여부는 색만으로 나타내지 않고 글자로도 보인다.

## 7. 요구와 수락 기준

| ID | 조건 | 시험 |
| --- | --- | --- |
| REQ-MB-01.AC-01 (정상) | 허용된 SSH 컴퓨터가 응답하면 카드에 이름·연결됨·사용 허용이 나온다 | 플러그인 단위 + 앱 모델 시험 |
| AC-02 (실패) | `test`가 종료 코드 1과 `ok:false`를 주면 200과 `reachable:false`다 | 플러그인 단위 |
| AC-03 (경계) | `test`가 시간을 넘기면 12초 안에 200과 `reachable:null`이다 | 플러그인 단위(가짜 시간·가짜 명령) |
| AC-04 (경계) | 명령이 없거나, `list`가 시간을 넘기거나, 출력이 JSON이 아니거나, 종료 코드 1과 `{"ok": false, "error": …}`를 내면 200과 `supported:false`다 | 플러그인 단위 |
| AC-05 (보안) | 가짜 출력에 넣은 사용자 이름·주소·키 경로·호스트명·오류 본문이 응답과 로그에 없고, 컴퓨터 이름이 로그에 없다 | 플러그인 단위 |
| AC-06 | 동시에 두 번 불러도 명령은 한 벌만 돈다 | 플러그인 단위 |
| AC-07 | SSH가 아닌 항목(`local`·`remote`·`cloud`)은 나오지 않고, SSH 항목이 없으면 `test`를 부르지 않는다 | 플러그인 단위 |
| AC-08 | 이 조회가 느리거나 실패해도 같은 화면의 서버·연결 상태·로그인은 그대로 쓸 수 있다 | 앱 모델 시험 |
| AC-09 (경계) | 조회 중 서버를 바꾸면 이전 서버의 결과를 버린다 | 앱 모델 시험 |
| AC-10 | 6절의 상황별 글자가 맞다 | 앱 시험 |
| AC-12 (제약) | 화면을 열 때와 사용 중 서버를 바꿨을 때만 `machines()`를 한 번 부른다. `refreshStatus()`(새로 고침)와 시간 경과로는 부르지 않는다 | 앱 모델 시험(호출 횟수) |
| AC-13 (경계) | `label`이 같은 두 대도 `id`로 구분해 각자의 결과가 붙는다 | 플러그인 단위 |
| AC-14 (경계) | 시간을 넘기면 실행한 명령과 그 자식 프로세스가 남지 않는다 | 플러그인 단위(자식을 만드는 임시 시험 명령) |
| AC-11 (수동) | 실제 서버에서 `macbook`이 연결됨으로 나오고, 맥북을 잠재우면 응답 없음(또는 연결 안 됨)으로 나온다 | 설치 뒤 사용자 확인 |

시험 상태: AC-01~10, 12~14는 자동 시험을 통과했다. AC-12의 '시간 경과로는 부르지 않는다'는 시험 없이 코드(타이머·반복 조회 없음)로 확인했다. AC-11은 `[미실행]`이다. 플러그인 전체(5592 통과, 건너뜀 66), HejoCore(407), 호환 검사기 자체 시험은 통과했다.

앱 전체 시험은 **통과하지 못했다**. 2,184개 중 `MessageFollowScrollTests`의 `req02_ac02_scrollingBackToBottomResumesFollowing` 1개가 2회 모두 실패했다. 변경이 없는 `0cf482ec`에서도 2회 모두 같은 줄에서 실패하고, 그 묶음만 돌리면 3회 모두 통과한다. 이번 변경 전부터 있던 문제라 이 작업에서는 고치지 않았다. 원인은 확인하지 못했다.

검사 명령: `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`, 플러그인 시험(`plugin/`에서 기존 방식), `bash scripts/test-app.sh`, HejoCore 시험. 시험은 가짜 명령만 쓰고 실제 `hermes`, `~/.hermes`, SSH에 닿지 않는다.

## 8. 구현 순서(병렬개발)

이 대화가 공유 파일로 계약과 갈래 사이의 형식을 먼저 고정하고, 세 갈래를 동시에 진행한 뒤, 이 대화가 통합·전체 검사·커밋을 한다.

### 8.1 먼저 고정하는 것(이 대화만 고친다)

| 파일 | 내용 |
| --- | --- |
| `docs/api-contract.md` | 4절 계약, 1.1절에 선택 기능 예외 |
| `docs/ARCHITECTURE.md` | 3절에 선택 기능 예외, 칸 목록에 `컴퓨터 등록부 (개인, Hermes 소유)` 행(HEJO는 명령으로 읽기만, 저장·로그 없음) |
| `AGENTS.md` | 작업 규칙 첫 항목에 선택 기능 예외 한 줄, 구조 요약에 등록부가 Hermes 소유 개인 칸이라는 한 줄 |
| `docs/api-examples/plugin/machines-ok.json`, `machines-db-unavailable.json` | 예시 2개 |
| `plugin/hejo_app/hermes_surface.json` | `cli`에 두 줄: `name`은 `machines list --json`, `machines test --json`, `argv`는 기존 줄과 같은 방식, `required: false` |
| `apps/macos/HejoCore/Sources/HejoCore/Models/Machines.swift`, `Network/MachineClient.swift` | 아래 Swift 형식 |
| `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift` | 예시 2개를 시험 표에 추가. 기대 수: HTTP 350→352, 폴더 373→375, 경로 97→98 |
| `plugin/tests/test_contract_examples.py` | 기대 수: HTTP 358→360, 경로 97→98. `machines-db-unavailable.json`을 `replay()`의 막힌 홈 이름 목록(`health-db-unavailable.json` 등이 있는 곳)에 추가. `machines-ok.json`은 아래 `machines._run_cli`를 가짜로 바꿔 재생 |
| `CHANGELOG.md` | `[Unreleased]` 한 줄 |

Swift 형식:

```swift
public struct MachineStatus: Codable, Sendable, Equatable { public let name: String; public let allowed: Bool; public let reachable: Bool? }
public struct MachineList: Codable, Sendable, Equatable { public let supported: Bool; public let items: [MachineStatus] }
extension PluginClient { public func machines() async throws -> MachineList }
```

`reachable`이 `nil`이어도 재인코드하면 `null`로 남아야 한다(예시 재생 시험이 전체 일치를 본다).

Python 형식(P와 공유 시험이 함께 지킨다):

```python
# plugin/hejo_app/machines.py
def read(hermes_home: Path) -> dict: ...            # 4절 응답. 동기 함수
def _run_cli(args: list[str], hermes_home: Path, timeout: float) -> str: ...
    # args 예: ["machines", "list", "--json"]. 종료 코드와 상관없이 stdout을 돌려준다.
    # 시간 초과는 subprocess.TimeoutExpired, 실행 불가는 OSError 또는 ImportError.
def _monotonic() -> float: ...                       # 12초 계산용 시계

# plugin/hejo_app/api.py
@router.get("/machines")
async def get_machines():
    home = _svc().store.path.parent.parent            # DB는 <홈>/hejo_app/hejo.db
    return _ok(await asyncio.to_thread(machines.read, home))
```

- **홈 위치**: 핸들러는 반드시 `_svc()`를 먼저 부르고 그 `store.path`에서 홈을 얻는다. DB 자리가 막힌 홈에서는 `_svc()`가 `StoreError`를 내고 `HejoRoute`가 503 `db_unavailable`로 바꾼다. 그래서 기존 503 재생 방식이 그대로 통한다. `process_hermes_home()`을 따로 부르지 않는다.
- **주입 자리**: 가짜 명령은 `hejo_app.machines._run_cli` 하나만 바꿔 넣는다. `read()`는 이 함수를 호출할 때마다 모듈에서 찾아 쓴다(기본 인자로 묶지 않는다). 공유 시험의 예시 재생과 P의 시험이 같은 이름을 쓴다. 시계는 `_monotonic`을 바꾼다.
- **예시 재생용 가짜 출력**: `list`는 SSH 두 대를, `test`는 첫 번째 대의 결과만 돌려준다. 그러면 두 번째는 `reachable: null`이 되어 예시와 같아진다.
- **동시 호출**: 홈마다 진행 중인 실행 하나를 스레드 잠금과 `concurrent.futures.Future`로 나눠 쓴다. 이벤트 루프에 묶인 객체는 쓰지 않는다(시험마다 루프가 다르다). 끝나면 성공·실패와 상관없이 비운다.
- **시간 초과 정리**: `_run_cli`는 명령을 새 세션(`start_new_session=True`)으로 띄우고 표준 입력을 막는다. 시간이 넘으면 그 프로세스 그룹 전체를 끝내고 회수한 뒤 `TimeoutExpired`를 낸다. `hermes`만 끝내면 안에서 띄운 `ssh`가 남기 때문이다.

### 8.2 갈래

| 갈래 | 담당 파일 | 할 일 | 완료 조건 |
| --- | --- | --- | --- |
| P 플러그인 | `plugin/hejo_app/machines.py`(신규), `plugin/hejo_app/api.py`, `plugin/tests/test_machines_api.py`(신규) | 시험을 먼저 쓰고 CLI 실행·시간 제한·동시 호출 공유·경로를 만든다. 핸들러를 `HejoRoute.sensitive`에 넣는다 | AC-02~07, AC-13, AC-14, `test_machines_api.py`와 `test_hermes_boundary.py` 통과 |
| A 앱 | `apps/macos/HejoApp/Sources/HejoApp/Settings/Services/SettingsServerAPI.swift`, `Settings/Model/ConnectionSettingsModel.swift`, `Settings/Views/ConnectionTabView.swift`, `App/SettingsAdapters.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings/MachineStatusTests.swift`(신규) | 프로토콜 확장 기본 구현, 독립된 조회 상태, 카드 | AC-01, 08~10, 12, 새 시험 통과 |
| K 호환 검사 | `scripts/hermes/check_compat.py`, `scripts/hermes/test-check-compat.sh` | 두 명령을 선택 항목으로 정적 검사. 없으면 "없음(선택)"으로 적고 전체 결과는 통과로 둔다 | `test-check-compat.sh` 통과(명령이 있는 후보와 없는 후보 모두) |

- 세 갈래는 서로 기다리지 않는다. 8.1만 끝나면 동시에 시작한다.
- HejoCore는 8.1에서 끝나 갈래로 두지 않는다. 앱의 모델과 화면은 같은 Swift 패키지라 빌드 폴더와 메모리가 겹쳐 한 갈래로 묶는다.
- Swift 빌드·시험은 A만 돌리고, A가 끝나기 전에는 이 대화도 Swift를 빌드하지 않는다(서버 메모리 16GB).
- 각 갈래 지시에 "담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다"를 넣는다. 갈래는 커밋하지 않는다. 공유 파일을 고쳐야 하면 멈추고 보고한다.
- `machines()`는 `refreshStatus()`와 따로 실행하고 `busy`·`message`를 같이 쓰지 않는다. 느린 SSH 확인이 새로 고침 버튼과 응답 시간 측정을 막지 않게 하기 위해서다.

### 8.3 순서

1. 원격 `main` 기준 새 worktree에 `hejo/machine-status`를 만들고 이 문서를 옮긴다.
2. 8.1을 고친다. `api-contract.md`와 `api-examples/`만 `contract:` 커밋으로 따로 남기고, 나머지 공유 파일은 통합 커밋에 넣는다. `check-examples.py`, `check-private.sh`, HejoCore 시험을 통과시킨다. 플러그인 예시 재생 시험은 P가 끝나야 통과한다.
3. P·A·K를 동시에 진행한다.
4. 통합: 담당 파일 밖 변경이 없는지 보고, 변경 전체를 직접 읽고, 7절 검사를 모두 돌린 뒤 커밋한다. `VERSION`은 올리지 않는다.
5. 푸시 승인을 기다린다. AC-11은 배포 뒤 사용자가 확인한다.

## 9. 다른 작업과의 겹침, 미확정

- `[확인]` `hejo/chat-declutter-motion`은 `SettingsAnchor`·`SettingsSearch`를 고쳤고 아직 원격 `main`에 없다. 설정 검색 등록을 이번 범위에서 빼서 이 두 파일을 고치지 않는다. 그래서 기다리지 않고 시작할 수 있다. 검색 등록은 필요하면 병합 뒤 한 줄로 더한다.
- `[확인]` `api-contract.md`와 `ARCHITECTURE.md`는 `hejo/artifact-menu`, `hejo/head-devroom`, `hejo/webapp-ios`도 고쳤고, `api.py`는 `hejo/artifact-menu`도 고쳤다. 새 줄만 더하고 기존 줄은 바꾸지 않아 충돌을 작게 한다. 나중에 합치는 쪽이 양쪽 내용을 모두 남기고 검사를 다시 돌린다.
- `[확인]` `AGENTS.md`는 `hejo/webapp-ios`도 한 줄을 더했다. 다른 줄에 추가해 충돌을 작게 한다.
- `[확인]` `hermes machines test`는 여러 대를 차례로 확인하고 결과를 끝에 한 번만 출력한다. 한 대의 연결 대기가 15초(실행 제한 20초)라서, 12초 한도에서는 잠든 컴퓨터가 대개 `false`가 아닌 `null`(응답 없음)이 된다. 한 대가 느리면 나머지도 모두 `null`이 된다. 지금 등록된 SSH 컴퓨터는 한 대라 이대로 두고, 여러 대를 쓰게 되면 대마다 따로 확인하는 방식을 다시 검토한다.
- `[확인]` 로그인이 필요한 서버로 바꾸면 카드에 "상태를 확인하지 못했어요."가 나오고, 로그인한 뒤에는 화면을 다시 열어야 갱신된다. 조회 시점을 두 가지로 제한한 결과다.
- `[미확정]` 맥북이 깨어 있을 때 `test`가 실제로 몇 초 걸리는지 재지 않았다. 12초를 자주 넘으면 AC-11에서 드러난다.
