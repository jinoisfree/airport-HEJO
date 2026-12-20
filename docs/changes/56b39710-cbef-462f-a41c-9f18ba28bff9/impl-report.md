# 구현 보고 — 보안 입력 카드 간접 호출 수정

2026-12-20 · 병렬개발 · 갈래 `hejo/secure-bridge-56b3` · 기준 `aea3062` · 기준 문서 `handoff.md`(9절 우선)

## 1. 결과

- 판정: **부분 완료**. 고위험이며 구현에 참여하지 않은 다른 모델의 검증을 받지 않았다. 서버 재설치와 실제 헤드 확인도 하지 않았다.
- 원인 `[확인]`: 탐침(`browser_exec`) 완료와 다음 응답의 보안 입력 호출 사이에 Hermes가 `agent.step`을 내고, 대행 호출이면 `tool.generating`의 이름이 `tool_call`이다. 중계가 두 이벤트 모두에서 탭 확인 근거를 지워 `failed: event`가 났다. 기준 커밋에서 같은 프레임 순서로 재현했다(3절).
- `[미확인]`: 서버에 설치된 Hermes 판과 실제 모델 제공자에서의 이벤트 순서, 실제 헤드에서의 동작, 금고 인증번호 입력 실패 원인(범위 밖).

## 2. 변경

|갈래|파일|내용|
|---|---|---|
|RELAY|`plugin/hejo_app/head/secure_input_relay.py`|상수 `BRIDGE`, `_accept` 조건식 하나. 실행 중인 도구가 없을 때 `agent.step`과 이름이 `hejo_secure_input`·`tool_call`인 `tool.generating`은 근거를 유지한다. 그 밖은 그대로다.|
|TESTS|`plugin/tests/test_secure_input_relay.py`|T1~T9 추가(190줄 추가, 삭제 0). 기존 시험 무수정.|
|GUIDE|`plugin/hejo_app/head/secure_input_tool.py`, `plugin/tests/head/test_secure_input_guidance.py`|안내문 한 문장과 단언 한 줄.|
|PROBE|`scripts/hermes/compat_bridge.py`(신규), `check-compat.sh`, `fake_model_server.py`, `README.md`|선택 옵션 `--bridge-events`. 기본 실행과 `--vault`·`--agent-tools` 경로는 바꾸지 않았다.|

계약(`docs/api-contract.md`, `docs/api-examples/`), 저장 구조, 앱, Hermes 본체 변경은 없다. 새 경로나 우회 경로를 만들지 않았다.

계획과 달라진 점: 첫 계획은 `tool_call` 예외 하나였다. PROBE의 실제 관측에서 `agent.step`이 드러나 `handoff.md` 9절로 개정했다(`plan-review.md` "구현 중 재계획"). 개정 계획을 낸 뒤 호스트의 새 시작 지시를 받아 진행했으며, 개정본에 대한 계획 검증 결과는 이 대화에 전달되지 않았다.

## 3. 검증 (이 대화가 직접 실행, 자체 점검)

|명령|결과|수준|
|---|---|---|
|`plugin`에서 `uv run pytest -q -p no:cacheprovider`|종료 0, 4233 passed, 4 skipped|2|
|기준 `aea3062`의 임시 작업 폴더에 새 시험 파일만 넣고 `uv run pytest tests/test_secure_input_relay.py -q`|4 failed(T1, T6 두 경우, T8), 106 passed. 실패 로그에 `hejo_secure_input failed: event`. 기대값과 일치|2|
|`bash scripts/check-private.sh`, `--self-test`|종료 0, 0|-|
|`python3 -I scripts/check-examples.py`|종료 0|-|
|`python3 -I scripts/hermes/compat_bridge.py --self-test`, `bash scripts/hermes/test-check-compat.sh`|종료 0, 0|-|
|`bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --bridge-events --report <임시>`|하위 에이전트가 실행(종료 0). 이 대화는 보고서의 `PASS Bridge`·`OBSERVED`·`RESULT PASS (실패 0개)` 줄을 직접 읽어 확인했다(`handoff.md` 9.1·9.6)|3|

AC 대응: AC-01~07 = T1~T7, AC-08 = 안내문 시험, AC-09 = `--bridge-events`, AC-10 = T8, AC-11 = T9. 임시 폴더와 임시 작업 폴더는 지웠다.

## 4. 남은 일

1. 다른 모델의 독립 검증.
2. `release/0.8.0` 병합과 서버 재설치(사용자).
3. 재설치 뒤 실제 헤드에서 인증번호 카드가 뜨는지 확인. 그래도 `failed`면 그때의 실패 단계 이름(`event`·`focus`·`cdp` 등)이 다음 단서다.

## 5. 롤백

이 갈래의 커밋을 `git revert`한다. 발동 조건은 `handoff.md` 6절과 같다.
