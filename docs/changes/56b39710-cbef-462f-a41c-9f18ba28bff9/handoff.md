# 보안 입력 카드 간접 호출 수정 — 계획 기준

2026-12-20 · 진행 방식: 병렬개발 · 기준 커밋 `origin/release/0.8.0` `aea3062` · 작업 갈래 `hejo/secure-bridge-56b3`

## 1. 문제·목표·위험도

- 문제: 헤드가 `hejo_secure_input`을 Hermes의 대행 도구 `tool_call`로 부르면 카드가 뜨지 않고 `failed`로 끝난다. 로그 순서는 `event` 뒤 3초 후 `ipc_endpoint`다(사용자 보고, 실제 로그는 `[미확인]`).
- 목표: 간접 호출에서도 탭 확인 직후의 보안 입력 한 건이 카드에 연결된다. 다른 도구가 끼면 지금처럼 거부한다.
- 위험도: **고위험**(공통 4절 보안·인증·권한). 탭 확인 근거를 유지하는 조건이 바뀐다.
- 실패 영향: 조건을 잘못 넓히면 다른 도구가 끼어든 뒤에도 카드가 발급되어 사용자가 넣은 인증번호·비밀번호가 의도하지 않은 문서에 입력될 수 있다. 조건이 여전히 좁으면 지금처럼 카드가 뜨지 않는다(안전한 쪽 실패).
- 범위 밖: 금고 인증번호 입력 실패(원인 `[미확인]`), `release/0.8.0` 병합, 서버 재설치, 계약 변경.

## 2. 원인 근거 `[확인: 소스 읽기]`와 남은 가정

HEJO(`aea3062`):
- `plugin/hejo_app/head/secure_input_relay.py:137-146` `tool.generating`의 이름이 `hejo_secure_input`이 아니면 `_binding`을 지운다.
- 같은 파일 `:177-183` 보안 입력의 `tool.start`는 `_binding`이 없으면 거부되고 턴이 무효가 된다.
- 같은 파일 `:218-224` 무효인 턴의 `tool.start`는 `failed("event")`다. 연결 창구가 열리지 않아 도구 쪽 `secure_input_ipc.py` `request`가 3초 뒤 `ipc_endpoint`로 끝난다.

Hermes(이 기기의 소스 사본 `bfc3c81caa`, AGENTS.md가 허용한 읽기 범위):
- `agent/chat_completion_helpers.py:2750-2752` → `agent/stream_delivery.py:501-504` → `tui_gateway/agent_callbacks.py:165` 작성 중 이벤트는 모델이 스트림에 쓴 함수 이름을 그대로 `tool.generating {name}`으로 낸다. 대행 호출이면 `tool_call`이다.
- `agent/tool_executor.py:396-428, 456-462` `_unwrap_tool_search_call`이 `tool_call`을 벗겨 실제 도구 이름과 인자로 바꾼다. `:1055` `tool_start_callback`은 벗긴 이름으로 불리고 `tui_gateway/agent_callbacks.py:159`가 `tool.start`로 낸다.
- `tools/deferral.py:449-461` 플러그인 도구는 대행 호출 대상이다.

`[가정]` 서버에 설치된 Hermes도 같은 순서를 낸다. 설치된 판은 `~/.hermes` 접근 금지로 `[미확인]`이다. 틀리면 수정이 장애를 고치지 못한다. 확인 방법은 4절의 격리 관측과 재설치 뒤 사용자 확인이다.

## 3. 자료 소유와 경로

- 공용 칸: 플러그인 코드, 시험, 검사 도구, 이 문서. 개인 값은 넣지 않는다.
- 개인 칸: 헤드 세션과 탭 확인 근거. 근거(`SecureInputTurn._binding`, 프레임·문서 식별자 한 쌍)는 웹 UI 프로세스 메모리에만 있고 디스크·DB·로그·응답에 쓰지 않는다.
- 원본과 쓰기 주체: `SecureInputTurn._complete`만 쓴다. 정확한 탐침 `browser_exec`의 성공 완료에서만 만든다.
- 수명: 전달 한 건 안에서 다음 보안 입력 한 건까지.
- 폐기 조건(유지): `dispatch`가 소비, 다른 도구의 `tool.start`, 허용 목록 밖 이벤트, 도구 실행 중의 작성 중 이벤트, 순번·세션·세대·접수 불일치, 재생·중복, 종료·단절·무효화.
- 폐기 조건(변경): "작성 중 이벤트의 이름이 `hejo_secure_input`이 아님" → "`hejo_secure_input`도 `tool_call`도 아님". 바뀌는 것은 이 하나다.
- 기존 중계 경로(`adapter.py`의 `observe`→`dispatch`→`runtime.py`의 `serve`)를 그대로 쓴다. 새 경로나 우회 경로를 만들지 않는다. `tool.start`의 이름·호출 번호·인자 검증과 서버의 탭·문서 대조(`browser_cdp.focus_snapshot`)는 건드리지 않는다.
- 계약: `docs/api-contract.md` 6절 보안 입력 카드는 `tool.start` 검증과 "다른 도구의 개입 시 근거를 쓰지 않는다"를 정한다. 작성 중 이벤트 규칙은 없다. 계약 변경 없이 진행하며, 어긋나면 AGENTS.md의 계약 변경 절차로 멈춘다.

## 4. 고정 규칙과 선행 게이트

고정 규칙:
1. `secure_input_relay.py`에 상수 `BRIDGE = "tool_call"`.
2. `_accept`에서 `tool.generating`의 이름이 `TOOLSET` 또는 `BRIDGE`이고 `_running`이 없으면 `_binding`·`_probe`를 유지한다.
3. 그 밖의 판정은 바꾸지 않는다.

선행 게이트(갈래 PROBE): 격리된 실제 Hermes에서 대행 호출의 이벤트 순서를 관측한다.
- 환경: `scripts/hermes/check-compat.sh` 방식만 쓴다(공식 저장소 새 복제본, 임시 `HOME`·`HERMES_HOME`, 가짜 모델 서버, 임의 루프백 포트, `trap` 정리). 대상 판은 `scripts/hermes/README.md`가 현재 지원 판으로 적은 태그이고 보고에 태그를 적는다.
- 절차: 가짜 모델이 `tool_call`로 시험용 플러그인 도구 하나를 스트리밍 호출하게 하고 게이트웨이 프레임을 기록한다.
- 통과 기준: 같은 호출에서 `tool.generating {name: "tool_call"}`이 먼저 오고, 이어서 `tool.start`의 `name`이 실제 도구 이름이고 `args`가 벗긴 인자다.
- 불일치 처리: `tool.start`의 이름이 `tool_call`이거나, 작성 중 이벤트가 없거나 다른 이름이거나, 사이에 다른 실행이 끼면 가설 불일치다. RELAY·TESTS를 시작하지 않고 기존 검증을 그대로 둔 채 관측한 순서와 함께 보고한다. 격리 환경에서 대행 호출 자체를 만들 수 없을 때도 같다.

## 5. 수락 기준과 시험

관측 대상은 카드 연결 함수(`secure_input_listener`)의 호출 횟수·인자와 `hejo_secure_input failed: event` 기록이다.

|AC|조건|시험|
|---|---|---|
|AC-01|탐침 → `tool_call` 작성 중 → 보안 입력 시작: 연결 1회, 인자·근거 일치|새 T1(`test_secure_input_relay.py`)|
|AC-02|탐침 → `tool_call` 작성 중 → 다른 도구 실행 → 보안 입력 시작: 연결 0회|새 T2|
|AC-03|탐침 → 다른 이름 작성 중 → 보안 입력 시작: 연결 0회|새 T3|
|AC-04|도구 실행 중의 `tool_call` 작성 중: 연결 0회|새 T4|
|AC-05|직접 호출(`hejo_secure_input` 작성 중)은 지금처럼 연결 1회|새 T5, 기존 시험 전부 무수정 통과|
|AC-06|간접 호출 성공 뒤 새 탐침 없이 두 번째 간접 호출: 연결 추가 0회(일회성 소비). T6은 먼저 첫 간접 호출의 연결이 정확히 1회이고 그 호출이 `entered` 결과로 정상 완료됐음을 단언한 뒤, 두 번째 간접 호출(`tool_call` 작성 중 → 보안 입력 시작) 뒤에도 연결 횟수가 1회 그대로임을 단언한다. 첫 연결이 없으면 T6은 실패한다|새 T6, 기존 `test_only_confirmed_result_and_new_probe_allow_next_call`|
|AC-07|간접 경로의 작성 중 이벤트가 재생 표시·세대 불일치·순번 중복이면 연결 0회|새 T7(매개변수 3종), 기존 `test_ambiguous_turn_never_dispatched`|
|AC-08|안내문에 "형식 확인은 탭 확인 전에 끝낸다"가 들어 있고 도구 설명과 헤드 안내에 같이 실린다|`tests/head/test_secure_input_guidance.py`|
|AC-09|실제 Hermes의 이벤트 순서가 4절 통과 기준과 같다|PROBE의 격리 검사|

수정 전 실패 확인: TESTS가 끝난 뒤 `mktemp -d`로 만든 폴더에 `git worktree add --detach <폴더> aea3062`, 새 `test_secure_input_relay.py`만 복사해 T1~T7을 돌린다. 기대값은 T1·T6 실패, T2~T5·T7 통과다. 기준 커밋은 `tool_call` 작성 중에 근거를 지워 첫 간접 연결이 없으므로 T1과 T6의 "첫 연결 1회" 단언이 실패한다. T6이 기준 커밋에서 통과하면 시험이 잘못된 것이므로 고친다. 거부 시험 T2~T4·T7은 기준 커밋에서 원래 통과하므로, T1과 같은 프레임 조립 함수를 쓰고 방해 요소 하나만 더해 "방해가 없으면 연결된다"는 대조를 T1이 맡게 한다. `trap`으로 `git worktree remove --force`와 폴더 삭제를 한다. `release-080` 폴더는 쓰지 않는다. 수정 전후에 같은 시험 파일을 쓴다.

전체 검사: `plugin`에서 `uv run pytest`, `bash scripts/check-private.sh`, `bash scripts/check-private.sh --self-test`, `python3 -I scripts/check-examples.py`.

## 6. 롤백

- 대상: 갈래 `hejo/secure-bridge-56b3`의 중계 수정 커밋. `git revert`로 되돌린다. 저장 구조·계약·DB 변경이 없어 이관이 없다.
- 발동 조건: 기존 보안 입력 시험이 하나라도 실패, 간접 경로에서 다른 도구 개입 뒤 카드 발급을 관측, 재설치 뒤 실제 헤드에서 의도하지 않은 탭에 카드가 연결되는 징후.
- 서버 적용과 되돌리기(`scripts/hermes/install.sh`, `rollback.sh`)는 사용자가 한다.

## 7. 증거 수준과 완료 판정 상한

- 필요 수준: AC-01~08은 2(대역 통합), AC-09는 3(실제 실행 환경). 서버의 실제 헤드 동작은 4이며 이 작업에서 얻지 못한다.
- 대역 시험만 통과하고 AC-09가 없으면 실제 장애 해결로 판정하지 않는다.
- 이 대화는 하위 에이전트 결과를 통합·커밋하므로 구현 참여자이고 점검은 자체 점검이다. 고위험이므로 구현에 참여하지 않은 다른 모델의 검증 전까지 판정은 최대 "부분 완료"다. 재설치 뒤 사용자의 실제 확인 전에는 "실제 헤드에서 해결됨"이라고 적지 않는다.

## 8. 갈래

병렬 갈래: 있음.

|갈래|담당 파일|선행|난이도|완료 조건|
|---|---|---|---|---|
|PROBE|`scripts/hermes/`|없음|어려움|AC-09 통과 또는 불일치 보고|
|RELAY|`plugin/hejo_app/head/secure_input_relay.py`|PROBE|보통|4절 고정 규칙만 반영|
|TESTS|`plugin/tests/test_secure_input_relay.py`|RELAY|보통|T1~T7 통과, 기존 시험 무수정|
|GUIDE|`plugin/hejo_app/head/secure_input_tool.py`, `plugin/tests/head/test_secure_input_guidance.py`|없음|단순|AC-08|

이 대화 담당: `docs/changes/56b39710-cbef-462f-a41c-9f18ba28bff9/`, 수정 전 실패 확인, 통합, 전체 검사, 커밋.

## 9. 개정 1 (2026-12-20, PROBE 관측 뒤) — 위 절과 다르면 이 절이 우선한다

### 9.1 관측 `[확인: 실제 실행]`

`bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --bridge-events`(종료 0, 격리 환경)에서 한 턴의 이벤트 순서는 다음과 같았다.

`message.start` → `session.info` → `agent.step` → `thinking.delta` → `tool.generating:tool_call` → `thinking.delta` → `tool.start:<실제 도구>` → `tool.complete` → `agent.step` → `session.usage` → `thinking.delta` → `message.delta` → `message.complete`

- 4절의 가설(작성 중은 `tool_call`, 시작은 실제 도구 이름과 벗긴 인자)은 맞았다.
- 새로 드러난 사실: Hermes는 모델 호출 한 차례가 시작될 때마다 `agent.step`을 낸다. 따라서 탐침(`browser_exec`)의 `tool.complete`와 다음 응답의 보안 입력 호출 사이에는 항상 `agent.step`이 온다.
- `secure_input_relay.py:138-142`의 허용 목록에 `agent.step`이 없어서, 이 이벤트가 오면 `_binding`이 지워진다. 즉 탐침과 보안 입력이 서로 다른 모델 응답에 있으면 직접 호출이든 대행 호출이든 카드가 연결되지 않는다. `tool_call` 예외 하나로는 장애가 고쳐지지 않는다.
- 기존 시험과 수락 시험은 가짜 게이트웨이 프레임을 쓰며 `agent.step`을 넣지 않는다(`plugin/tests/test_gateway_frames.py:87`만 번역기가 이 이벤트를 버리는지 본다).
- `[미확인]` 탐침 뒤 두 번째 도구 호출까지 이어지는 두 차례 순서는 아직 실제로 관측하지 않았다(위 관측은 도구 한 번). 9.3의 PROBE 확장이 맡는다.

### 9.2 고정 규칙(4절 대체)

1. `secure_input_relay.py`에 상수 `BRIDGE = "tool_call"`.
2. `_accept`에서 실행 중인 도구가 없을 때(`_running` 없음) 다음 두 이벤트는 `_binding`·`_probe`를 유지한다: (가) 이름이 `TOOLSET` 또는 `BRIDGE`인 `tool.generating`, (나) `agent.step`.
3. 도구 실행 중(`_running` 있음)의 `agent.step`과 `tool.generating`은 지금처럼 근거를 지우고, 보안 입력이 진행 중(`_active` 있음)이면 지금처럼 턴을 무효로 한다.
4. `agent.step`도 다른 이벤트와 같은 순번·세션·재생·접수·세대 검사를 그대로 받는다. `tool.start` 검증과 그 밖의 판정은 바꾸지 않는다.

`agent.step`은 도구 실행이 아니라 모델 호출 차례의 경계 표시다. 다른 도구가 실제로 실행되면 `tool.start`가 와서 근거가 지워지므로 "다른 도구의 개입 시 근거를 쓰지 않는다"(계약 6절)는 그대로 지켜진다. 3절의 폐기 조건 중 바뀌는 것은 이 두 가지뿐이다.

### 9.3 선행 게이트 PROBE 확장

이미 추가된 `--bridge-events` 검사를 두 차례 순서로 넓힌다: 가짜 모델이 첫 응답에서 시험 도구를 한 번 부르고, 그 결과를 받은 다음 응답에서 `tool_call` 대행으로 시험 도구를 다시 부른다.
- 통과 기준: 첫 `tool.complete`와 두 번째 `tool.start` 사이의 이벤트가 모두 {`agent.step`, `session.info`, `session.usage`, `message.delta`, `thinking.delta`, `reasoning.available`, `tool.generating:tool_call`} 안에 있고, 두 번째 `tool.start`가 실제 도구 이름과 벗긴 인자다. 관측한 순서를 보고서에 남긴다.
- 불일치 처리: 목록 밖 이벤트가 하나라도 끼면 RELAY·TESTS를 시작하지 않고 그 이벤트 이름과 함께 보고한다. 목록을 임의로 넓히지 않는다.

### 9.4 수락 기준 변경

- T1~T7의 "성공 경로" 프레임은 9.1의 실제 순서를 따른다: 탐침 완료 → `agent.step` → `thinking.delta` → `tool.generating`(`tool_call`) → `thinking.delta` → 보안 입력 시작.
- AC-10(새 T8): 탐침 완료 → `agent.step` → 직접 호출(`hejo_secure_input` 작성 중) → 보안 입력 시작: 연결 1회. 기준 커밋에서는 실패해야 한다.
- AC-11(새 T9, 매개변수): 도구 실행 중에 온 `agent.step`, 재생 표시·세대 불일치·순번 중복인 `agent.step`은 연결 0회.
- AC-09는 9.3의 통과 기준으로 바꾼다.
- 수정 전 기대값: T1·T6·T8 실패, T2~T5·T7·T9 통과. T5(직접 호출 유지)는 `agent.step` 없는 기존 프레임 순서를 그대로 써서 기준 커밋에서도 통과해야 한다.

### 9.5 갈래 상태

GUIDE는 끝났다(미커밋, 통합 때 확인). PROBE는 1차 관측을 끝냈고 9.3 확장이 남았다. RELAY·TESTS는 미착수다.

### 9.6 두 차례 순서 관측 결과 (9.1의 `[미확인]` 해소)

`--bridge-events` 확장 검사(Hermes v1.0.7, 종료 0)에서 첫 `tool.complete`와 두 번째 `tool.start` 사이는 `agent.step` → `session.usage` → `thinking.delta`×2 → `tool.generating:tool_call` → `thinking.delta`였고 허용 목록 밖 이벤트는 없었다. `agent.step`의 payload 키는 `iteration` 하나이고, 구간의 모든 이벤트에 `seq`·`session_id`·`replay_epoch`·`execution_generation`·`admission_id`가 있었다. 첫 호출도 대행이었으므로 "첫 호출이 직접인 경우"는 실제로 관측하지 않았다.
