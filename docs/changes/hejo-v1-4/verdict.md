## 검증 판정: hejo-v1-4 / 고객 카드 승인 대기를 주제 목록에 `HOLDING`으로 표시

1. **판정: 완료.** (2026-12-12)
2. 검증 조건: **자체 점검.** 계획 담당 대화가 하위 에이전트(Opus 5.5, 추론 medium, 갈래 K·P·A 각 1회)의 구현을 지휘했으므로 같은 대화의 이 확인은 독립 검증이 아니다. 위험도는 일반이라 독립 최종 검증이 완료 조건은 아니다. 구현 전 계획은 다른 모델의 계획 검증을 2회차에 통과했다([plan-review.md](plan-review.md)). 검토한 코드 상태: 브랜치 `hejo/v1`, 커밋 `04b62504eb2324148fc00c9313f86d3f244c80ae`(기준 `13ab1da` 뒤 4건: `fb04ac4` 계약, `9d7a226` 플러그인, `c77153c` 앱, `04b6250` 보고서).
3. 설계 적합성: [handoff.md](handoff.md) 보완 1의 REQ-HV14-01·02, AC-01~14에 대응하는 시험 T-P1~P11, T-C1~C3, T-A1~A3이 모두 있고 기대값이 명세와 같다(시험 코드의 단정문을 직접 읽어 대조).
   - 판정의 단일 위치: 고객 카드 대기는 `plugin/hejo_app/status.py`의 `card_waits` 한 곳에서만 판정하고 주제 상태·직원 상태·`card_topics`·알림이 그 결과를 쓴다. 버튼 글자는 `constants.py`의 `CUSTOMER_CARD_APPROVE_LABEL` 하나다.
   - 이륙 예외: `Announcer.topic(..., takeoff_allowed=False)`를 가져오기 경로(자동 보관 해제 포함)만 쓴다.
   - 앱: '내 답 필요' 주제 목록은 `PendingBoard` 한 곳에서 만든다. 화면 뷰와 `TerminalModel`은 바뀌지 않았고 `PetSignals.asked`도 그대로다(AC-13).
   - 인계서와 다르게 된 점(요구를 낮추지 않는다): (가) `plugin/hejo_app/engine.py`에 3줄을 더했다. 인계서 4절은 고칠 필요가 없을 것으로 봤으나, 사장 전송 직후 경로가 `topic.updated`만 내서 계약 11.4절 2항의 `agent.status` → `topic.updated` 순서를 지키지 못했다(설계 조사 누락). 이 순서를 보는 시험이 하나 더해졌다. (나) 갈래 K가 인계서 9절 목록 밖의 계약 문장(경로 표 `/pending`·`/summary` 설명, 6절 주제 보관 문장, 11.4절 2항·7항)을 같은 뜻으로 맞췄다. (다) T-P2의 "승인 카드 뒤 사용자 메시지가 마지막"은 실제 전송으로는 만들 수 없어(전달이 시작되면 직원 답 메시지가 바로 마지막이 된다) 시드로 확인한다.
4. 직접 확인한 것(증거 수준 2. 커밋 `04b6250`의 내용에서 실행, 로그는 저장소 밖 `/tmp/hejo-v1-4-logs/`):
   - `python3 -I scripts/check-examples.py`: 종료 0(예시 207개).
   - `bash scripts/check-private.sh` 종료 0, `--self-test` 종료 0, `--history` 종료 0.
   - `uv run --directory plugin --with pytest python -m pytest -q -rs tests`: 종료 0, 736 통과, 3 건너뜀(실제 Hermes 소스 위치가 없을 때 건너뛰는 기존 시험).
   - `swift test`(`apps/macos/HejoCore`): 종료 0, 207개 통과.
   - `swift test`(`apps/macos/HejoApp`): 단독 실행 종료 0, 943개 통과. 그 앞의 1회차는 종료 1이었다(7번).
   - 변경 범위: `git diff --name-only 13ab1da 04b6250`은 25개 파일이고 모두 갈래 K·P·A의 담당 경로 안이다. 시안·`handoff.md`·`scripts/`·DB 스키마는 바뀌지 않았다. 새 예시 파일·새 이벤트·새 상태 단어가 없다.
   - 고친 기존 시험은 옛 계약(카드가 상태를 바꾸지 않음)을 전제하던 것과 예시 변경을 따르는 것뿐이다: `test_stage10_sync.py` 5개, `test_stage10_connected_at.py` 1개, `test_contract_examples.py`의 준비 단계, `ModelAndReducerTests.swift`의 기대값 1곳.
5. 지적 목록과 처분:
   - 차단 지적 없음.
   - **비차단 1 (절차)**: 호스트 기록이 같은 폴더의 이전 작업(hejo-v1-3 기록)과의 충돌로 실행 시작 전에 멈춰 있어, 호스트의 실행 지시와 정식 배정 식별 줄 없이 사용자의 채팅 지시로 구현을 시작했다. 호스트의 기계 대조는 이 실행을 확인하지 못할 수 있다. 코드 내용에는 영향이 없다.
   - **비차단 2 (성능)**: 직원 상태를 계산할 때마다 그 프로젝트의 카드 대기를 한 번 조회하고, 필터 없는 `GET /pending`은 모든 주제의 마지막 메시지를 본다. 주제 201개 시험에서 문제는 없었으나 큰 자료에서의 시간은 재지 않았다.
6. 기획설계로 넘긴 것: 없음.
7. 미검증 범위와 남은 위험:
   - **간헐 실패(기존 시험)**: HejoApp 전체 실행이 두 번 종료 1이었다. 판정 때 1회차는 `TopicStartTests.t03_09…`(보내는 동안 시스템 임시 폴더에 새 파일이 없는지 보는 시험)이 실패했는데, 그때 플러그인 시험을 동시에 돌리고 있었다. 갈래 A의 1회차는 `PetTakeoffNoticeTests.backToBackTakeoffsEachGetTheirTurn`(300ms 알림을 기다리는 시험)이 실패했다. 둘 다 이번 변경이 건드리지 않은 시험이고 단독·재실행에서 통과했다.
   - 실제 고객 채널에서의 모습(목록의 `HOLDING`, '내 답 필요 N', 펫 숫자 배지)은 플러그인과 앱을 설치한 뒤 사용자가 본다. 자동 시험은 대역 고객 세션과 대역 서버로만 돈다.
   - 알려진 한계(인계서 10절, 범위 밖): '의견'을 보낸 뒤 새 초안 카드가 가져오기 주기(5초) 안에 늦게 들어오면 주제가 잠깐 `DEPARTED`(이륙)였다가 `HOLDING`이 된다.
   - `scripts/ui-smoke`는 실행하지 않았다.
   - 독립 검증(다른 모델의 구현 결과 검토)은 받지 않았다.
8. 해당 없음(완료).
9. 현재 명세 반영: 계약 `docs/api-contract.md`와 예시는 `contract:` 커밋 `fb04ac4`에서 반영됐다. `docs/ARCHITECTURE.md`의 '관제 방송' 행을 이 판정 문서와 같은 커밋에서 맞췄다.
