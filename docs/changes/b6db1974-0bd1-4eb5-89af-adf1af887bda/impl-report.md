# 능동형 헤드 1차 — 구현 보고

진행 방식: 병렬개발(계약12). 계획·구현·통합·자체 점검을 같은 대화가 했다. 독립 검증은 계획 검증(4회차 통과)까지이며 구현 결과는 자체 점검이다.

## 기준

- 계획 기준 커밋 `7d72374`, 구현 시작 시 HEAD `2cbd9ac`(펫 관련 커밋 하나가 더해짐. 이 작업의 파일과 겹치지 않음을 확인).
- 계약 커밋 `1736ee7`, `c526660`과 그 뒤의 구현 커밋(이 문서를 담은 커밋).

## 갈래별 결과

| 갈래 | 결과 |
|---|---|
| STORE | `head/memory_store.py`에 알림 상태·설정·정산 함수. 기억을 `removed`로 바꾸면 알림 행도 지운다 |
| SUMM | 정리 연산 `add_record`, 물음의 `[현재 기록]`, `record`의 낡음·보관 예외 |
| GUIDE | 종류 이름 `기록`, 헤드 안내문 네 가지 추가 |
| TOOL | `note`의 `record`·`remind_at`·`requested`, action `remind`, 깨우기 턴의 쓰기 action 거절 |
| WAKE | `head/remind.py`, `HeadDesk.wake`, 엔진의 `head_wake` 분기와 턴 직전 확인, 다섯 도구 진입점 거절, `runtime.tool_guard` |
| API | `GET·PUT /head/proactive`, `PATCH`의 `remind_at`, 응답의 `remind_at`, 깨우기 전달 다시 시도 409 |
| APPCORE | `Memory.remindAt`, `HeadProactive`, 클라이언트 함수 |
| APPMEM | 관제 기록부의 기록 종류, 다시 볼 날 표시와 편집 |
| APPSET | 설정 > 업무 관리 > 관제실의 `먼저 말 걸기` 카드, 설정 검색 |
| 통합 | 계약 문서와 예시, 공유 파일, `plugin/__init__.py`의 훅 등록, 두 계약 시험, `docs/ARCHITECTURE.md` |

## 계획과 다르게 한 점

1. **`HEAD_MEMORY_GEN`을 올리지 않았다(1 그대로).** 2로 올리면 지금 세대를 싣는 기존 예시(`head-get-ok.json` 등)를 고쳐야 해서 "기존 예시는 바꾸지 않는다"와 어긋난다. 이 판 전 대화의 기록은 기억 다시 만들기의 전체 또는 주제 범위로 만든다(계약 정정 커밋 `c526660`).
2. **새 예시는 6개가 아니라 7개다.** 계약 검사가 경로 행마다 오류 예시를 요구해 `head-proactive-get-db-unavailable.json`을 더했다.
3. **관문 준비 상태를 프로세스 공용 자리(`sys.modules`의 한 이름)에 둔다.** 훅을 등록하는 플러그인 루트는 대시보드 런타임과 다른 모듈 인스턴스로 올라오고 런타임보다 먼저 등록될 수 있어, 런타임 모듈의 변수에만 두면 준비 상태가 전해지지 않는다.
4. **공용 시각 도우미를 `clock.py`에 더했다**(`in_zone`, `normalize_ts`). 도구와 API가 같은 규칙으로 날짜를 읽게 하려는 것이다. 계획의 공유 파일 목록에는 없던 파일이다.
5. **계획 밖 시험 파일 하나를 고쳤다.** `plugin/tests/test_usage_tokens.py`는 전달 표에 더해진 열 집합을 고정값으로 검사해 `head_wake`를 더했다.
6. **`wake_settle`이 다시 시도 시각(`retry_at`)을 인자로 받는다.** 저장소가 시계를 갖지 않게 하려는 것이다.
7. **헤드가 바뀌면 진행 중이던 깨우기 전달을 실패로 닫는다.** 옛 헤드에게 알리지 않는다.
8. **앱의 조용한 시간 선택은 시·분 메뉴다.** 날짜 선택 칸은 조작 한 번마다 저장 요청이 나갈 수 있어서다.
9. **`{"remind_at": null}`만 보낸 `PATCH`는 사용자 확인 표시를 바꾸지 않는다.** 지울 것만 있는 요청이기 때문이다.

## 자체 점검 결과

| 검사 | 결과 |
|---|---|
| `uv run --directory plugin --with pytest python -m pytest -q -rs tests` | 3508 passed, 2 skipped(실제 Hermes 스킬 조회, 환경 변수 없음) |
| `swift test --package-path apps/macos/HejoCore` | 310 passed |
| `swift test --package-path apps/macos/HejoApp --skip ChatLayoutHangTests` | 1810 passed |
| `swift test --package-path apps/macos/HejoApp`(전체) | `ChatLayoutHangTests`에서 15초 제한으로 중단. 이 변경 전 커밋(`c526660`)을 별도 작업 폴더에 꺼내 같은 조건으로 돌려도 같은 자리에서 중단됨을 확인했다. 그 시험만 따로 돌리면 통과한다(6초) |
| `python3 -I scripts/check-examples.py` | 종료 0, 예시 372개 |
| `bash scripts/check-private.sh`, `--self-test` | 종료 0 |

도달한 증거 수준: 2(대역 통합). 수준 3은 미실행이다.

## 미실행(사용자 확인이 필요한 것)

- T-B6DB-11: 실제 설치본에서 헤드에게 알림을 부탁하고 정한 시각에 관제실 `챙길 일` 주제와 알림을 확인.
- T-B6DB-12: 실제 설치본의 깨우기 턴에서 기본 도구 호출이 거부되는지 확인. 호출 시도가 보이지 않으면 통과가 아니라 미확인이다.
- 앱 화면의 실제 배치(관제 기록부의 날짜 선택, 설정 카드의 조용한 시간 줄)는 띄워 보지 않았다.
- `bash scripts/hermes/check-compat.sh`(새 표면 `register_hook`이 후보 Hermes에 있는지)는 돌리지 않았다.

## 알려진 한계

- 훅이 실제 게이트웨이 세션에서 불리는지는 대역으로 볼 수 없다. 등록이 안 되면 먼저 말 걸기가 보류된다(`hold: guard_unavailable`).
- 턴이 끝난 뒤 Hermes가 스스로 하는 배경 검토는 이 작업이 바꾸지 않는다.
- 안내 글(주제를 만들 때 넣는 첫 글)은 이벤트를 내지 않아, 열려 있는 화면에는 다음 조회 때 보인다.
- 정리 작업의 모델 호출이 오래 걸리면 다음 깨우기 틱이 그만큼 늦어진다.
