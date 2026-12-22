# 계획 검증 기록

작업: 헤드로 지정된 직원의 `hejo_head` 툴셋이 꺼진 채 남는 문제 수정
기준 커밋: `d74df47cd0f6fda55f69ec0e4cea66a129027e3c` (브랜치 `hejo/webapp`)

## 1회차

- 계획 해시: `c7f81c28c73edc6cc2ff909466c904ea23bc5042c46732b71b2bc4b89eb3484b`
- 판정: BLOCKED
- 처분 요약: R1~R4 모두 수용. 반박·보류 없음.

### R1 (차단) 지정과 끄기의 동시 진행 — 수용

- 지적: 헤드 판정과 실제 쓰기 사이에 지정이 바뀔 수 있다. 지정 과정에서 새 프로필 툴셋을 켰지만 지정이 저장되기 전에도 끄기가 통과한다.
- 확인: [확인] `HeadDesk.put`은 `_assignment_lock` 안에서 `_assign`(툴셋 쓰기 → `scope.assign`)을 돈다(`plugin/hejo_app/head/__init__.py:307-313, 339-359`). `Service.put_agent_toolset`은 이 잠금 밖에서 `set_toolset`을 부른다(`plugin/hejo_app/service.py:1630-1636`). 첫 계획은 판정만 더하고 잠금을 명시하지 않았다.
- 보완:
  - `hejo_head` 툴셋 쓰기의 책임 주체를 `HeadDesk`로 정한다. `Service.put_agent_toolset`은 `name == HEAD_TOOLSET`이고 `head_desk`가 있으면 판정과 쓰기를 `HeadDesk.put_tool(profile, enabled, write)`에 맡긴다.
  - `put_tool`은 `_assignment_lock`을 잡은 뒤 지금 헤드를 읽고, `enabled`가 false이고 대상이 지금 헤드면 `head_tool_required`를 던진다. 아니면 같은 잠금 안에서 `write`를 실행한다.
  - 지정 해제·교체 때의 내부 끄기(`_assign`)와 실패 복구(`_revert`)는 `admin.set_toolset`을 직접 부르는 지금 경로를 유지한다. `put_tool`을 거치지 않으므로 거절되지 않는다.
  - `_assignment_lock`은 다시 들어갈 수 없다. 잠금을 잡은 경로(`put`, 시작 맞추기, GET 맞추기)에서는 `put_tool`과 맞추기 진입점을 부르지 않는다.
  - 회귀 시험 AC8(순서 제어)을 더한다.

### R2 (차단) 채팅 거절 안내의 위치 — 수용

- 지적: `ApiError` 처리기가 오류 문구를 버리고 일반 문구를 돌려준다. 이미 꺼진 경우는 동일값 분기에서 먼저 끝난다.
- 확인: [확인] `plugin/hejo_app/natural_control.py`의 `except ApiError`는 `error.code`만 넣은 고정 문구를 돌려준다. `change.before == change.after`면 "이미 요청한 값입니다"로 끝난다. 적용은 "설정 확인 <번호>" 뒤 `_apply`에서 일어난다.
- 보완:
  - 거절은 두 단계에서 표시한다. (1) 요청 단계: `_prepare`가 돌려준 변경이 지금 헤드의 `hejo_head` 끄기면 동일값 분기보다 먼저, 확인번호를 내지 않고 거절 문구로 답한다. (2) 확인 단계: 확인번호 제출 뒤 `_apply`에서 `head_tool_required`가 나면 같은 거절 문구로 답한다.
  - `except ApiError`에서 `error.code == "head_tool_required"`일 때만 `error.message`를 돌려준다. 그 밖의 오류 문구는 지금 그대로 둔다.
  - 요청 단계 판정은 `HeadDesk`의 읽기 판정 하나를 쓴다(안내용). 권위 있는 판정은 확인 단계의 `put_tool`(잠금 안)이다.
  - AC6을 실제 대화 입력부터 확인번호 제출까지로 다시 쓴다.

### R3 (차단) 기존 경로 판정과 위험도·복구 근거 — 수용

- 지적: `get()`은 PUT 응답과 상태 안내에서도 불려, 거기에 자동 복구를 넣으면 승인된 두 진입점 밖에서도 설정을 쓴다. 소유자·쓰기 주체·수명, 위험도, 롤백을 명시해야 한다.
- 확인: [확인] `get()` 호출자는 `put` 응답(`__init__.py:313`), `status_text`(`:619`), `GET /head` 경로다. 시작 작업은 `runtime.py:90`의 `sync_secure_input` 하나다.
- 보완:
  - 호출별 쓰기 여부를 정한다.

    | 호출 | 쓰기 |
    | --- | --- |
    | 서버 시작 작업 | 맞춘다(승인된 진입점) |
    | `GET /head` 경로 | 맞춘다(승인된 진입점) |
    | `PUT /head` 응답의 `get()` | 맞추지 않는다(지정 전환이 이미 쓴다) |
    | 채팅 `헤드 상태`의 `get()` | 맞추지 않는다 |

    `get()` 자체는 바꾸지 않는다. `GET /head` 경로만 새 진입점 `HeadDesk.read()`(맞춘 뒤 `get()`)를 부른다.
  - 기존 경로 판정.

    | 경로 | 판정 | 근거 |
    | --- | --- | --- |
    | `_assign`의 지정 전환 때 켜기·끄기 | 유지 | 지정 전환의 권위 경로 |
    | `_revert` | 유지 | 지정 저장 실패의 복구 |
    | `sync_secure_input`(시작 때 보안 입력 툴셋만 맞춤) | 통합 | 시작 진입점 하나(`sync_head_toolsets`)로 바꾸고 옛 이름은 같은 변경에서 지운다. 호출자 `runtime.py:90`과 `plugin/tests/head/test_secure_input_guidance.py:166`을 함께 고친다 |
    | `secure_input_tool.follow_head` | 유지 | 보안 입력 툴셋의 소유 경로 |
    | `Service.put_agent_toolset`의 직접 쓰기 | 교체(`hejo_head`만) | `hejo_head`는 `HeadDesk.put_tool`로 넘긴다. 다른 툴셋은 유지 |
    | `_tool()`의 `ready`/`unsupported` 판정 | 유지 | `Head.tool` 값은 범위 밖 |

  - 실패 격리: 시작 진입점은 잠금 안에서 `hejo_head` 맞추기와 보안 입력 맞추기를 각각 따로 감싼다. 한쪽 실패가 다른 쪽을 건너뛰게 하지 않는다. 맞추기는 예외를 밖으로 내지 않는다.
  - 소유 칸·원본·쓰기 주체·수명.

    | 자료 | 칸 | 원본·소유 | HEJO의 쓰기 주체 | 수명 |
    | --- | --- | --- | --- | --- |
    | 헤드 지정(프로필, 판 번호) | 개인 칸(플러그인 DB) | 플러그인 DB가 원본 | `HeadDesk._assign` → `scope.assign`만 | 다음 지정·해제까지 |
    | 프로필의 툴셋 켬·끔 | 개인 칸(Hermes 프로필 설정) | Hermes 소유 | `HermesAdmin.set_toolset`(공개 `profiles.configure`)만. `hejo_head`는 `HeadDesk`(지정 전환, 복구, 맞추기, `put_tool`)만 부른다 | Hermes 설정이 바뀔 때까지 |

    `hejo_head` 켬 상태는 헤드 지정에서 다시 만들 수 있는 사본이다. 둘이 다르면 지정이 이긴다.
  - 위험도: **고위험**. 근거는 공통 4절의 동시성(지정과 끄기의 직렬화)이다. 저장 구조 변경, 데이터 삭제, 권한 경로 변경은 없다. 계획 검증(이 검토)을 사전 독립 검토로 쓴다.
  - 증거 수준: 필요 수준 2(대역 통합, `fake_hermes`). 수준 3은 이 저장소 규칙상 호스트 Hermes 실행이 금지라 구현 단계에서 얻지 않는다. 실환경 확인은 설치 뒤 사용자가 헤드에서 `tool_describe(names=["hejo_head"])`가 설명을 돌려주는지 보는 것으로 계획한다(미실행으로 보고한다).
  - 롤백: 코드 커밋을 되돌린 뒤 계약 커밋을 되돌린다(역순). DB 스키마와 저장 자료는 바뀌지 않아 이관이 없다. 롤백 전에 다시 켜진 헤드의 `hejo_head` 설정은 그대로 둔다. 기존 계약이 이미 "헤드로 지정하면 켠다"로 정한 상태와 같고 지정을 해제하면 기존 경로가 끄기 때문이다.

### R4 (차단) AC1~4의 관측 조건 — 수용

- 지적: 시작 복구는 GET 전에 실제 대역 상태로 확인하고, 조회 복구는 시작 작업이 끝난 뒤 다시 끈 상태에서 검증해야 한다. 이미 켜진 경우의 재쓰기 없음, 지정 프로필과 default가 다른 경우, 복구 실패 시 보안 입력 동기화 유지를 포함하고, AC3의 호출 없음은 `hejo_head` 쓰기로 한정한다.
- 확인: [확인] `_tool()`의 `ready`는 default 목록 등록만 본다(`__init__.py:265-270`). `fake_hermes`는 프로필별 `profile_toolsets`와 `set_toolset` 기록을 따로 볼 수 있다(`plugin/tests/fake_hermes.py:574-587`).
- 보완: AC1~AC4를 아래처럼 다시 쓴다. 모든 시험에서 헤드 프로필은 `default`가 아닌 프로필이고, 판정은 응답의 `tool` 값이 아니라 `fake_hermes`의 그 프로필 상태와 `set_toolset` 기록으로 한다.
  - AC1(시작): 헤드의 `hejo_head`를 대역에서 직접 끈 뒤 시작 작업을 끝까지 기다린다. `GET /head`를 부르기 전에 그 프로필의 `hejo_head`가 켜져 있고 `(헤드, hejo_head, True)` 쓰기 기록이 정확히 하나다.
  - AC2(조회): 시작 작업이 끝난 뒤 대역에서 다시 직접 끄고 기록을 비운다. `GET /head` 한 번 뒤 켜져 있고 쓰기 기록이 정확히 하나다.
  - AC2b(재쓰기 없음): 이미 켜져 있으면 시작 작업과 `GET /head` 모두 `hejo_head` 쓰기 기록이 0개다.
  - AC2c(다른 호출): 꺼진 상태에서 채팅 `헤드 상태`와 `PUT /head`(같은 프로필 재지정)의 응답 읽기는 `hejo_head` 쓰기 기록을 만들지 않는다.
  - AC3: 헤드 미지정이거나, 그 프로필 목록에 `hejo_head`가 없거나, 툴셋 표면이 없으면 `hejo_head` 쓰기 기록이 0개이고 `GET /head`는 200이다. 다른 툴셋의 쓰기는 제한하지 않는다.
  - AC4: `hejo_head` 켜기가 실패하면 `GET /head`는 200이고 지정은 그대로다. 시작 작업에서는 같은 실행 안에 보안 입력 툴셋 맞추기가 수행된다(헤드의 `hejo_secure_input` 켜기 기록이 있다).

## 2회차

- 계획 해시: `5ffbe1ad69c8a2b3e1a0e3bcc7a757166981bf10c4d6ee5e9453683f5c5f6a7c`
- 판정: APPROVED
- 처분 요약: 권고 R5 수용. 계획(범위, 갈래, 수락 기준)은 유지한다.

### R5 (권고) AC6(b)의 준비 상태 — 수용

- 지적: AC6(b)는 헤드 지정 전부터 대상 프로필의 `hejo_head`가 켜진 상태로 준비하고, 확인번호가 유효한 동안 제출하도록 명시해야 동일값 처리나 변경 감지로 일찍 끝나지 않고 잠금 안 거절 경로를 검증한다.
- 확인: [확인] 꺼진 상태에서 끄기를 요청하면 동일값 분기로 끝나고, 확인 단계는 `_prepare`를 다시 돌려 변경이 달라졌거나 시한이 지나면 `_apply`에 닿지 않는다(`plugin/hejo_app/natural_control.py`의 확인 처리).
- 처분: 수락 기준의 뜻은 그대로이고 시험 준비 조건을 구체화한 것이라 계획을 바꾸지 않는다. 갈래 P의 구현 지시에 다음을 그대로 넣는다.
  - 준비: 대상 프로필은 헤드가 아니고, 헤드 지정 전에 그 프로필의 `hejo_head`를 대역에서 켜 둔다.
  - 순서: 끄기 요청으로 확인번호를 받는다 → 그 프로필을 헤드로 지정한다(지정 뒤에도 켜진 상태라 변경 내용이 같다) → 시한 안에 `설정 확인 <번호>`를 보낸다.
  - 기대: 답이 거절 문구이고, `hejo_head`는 켜진 그대로이며, 끄기 쓰기 기록이 없다.
