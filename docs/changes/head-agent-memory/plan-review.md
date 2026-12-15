# 계획 검증 기록: head-agent-memory

## 1회차 (2026-12-16)

- 판정: BLOCKED · 계획 지문 `034f4c1f189b6959a168c0fc895ebe325f8a39d148eb19238041fcf985639950` · 대상 `handoff.md` v3
- 처분 결과: 차단 4건과 권고 6건을 모두 수용해 `handoff.md`를 v4로 고쳤다. 반박·보류 없음.
- 근거는 계획 담당이 다시 확인했다(아래 "확인" 칸).

| 지적 | 처분 | 확인 | 반영 |
| --- | --- | --- | --- |
| D1 차단: 새 예시 파일이 앱 계약 시험의 파일 수(236)·경우 등록을 깨는데 `apps/` 수정이 금지돼 있고, `plugin/tests/test_contract_examples.py`의 소유도 없음 | 수용 | `ContractExampleTests.swift:1066-1071`은 파일 수와 "시험이 다루지 않는 예시 파일 금지"를 단정하고, 예시마다 HejoCore 호출 함수를 쓰는 경우가 필요하다(예: `finance-chat-assign-ok.json`). `test_contract_examples.py:37,101,332`는 예시 수 223·경로 수 61을 고정하고 예시를 재생한다 | 사용자에게 물어 "HejoCore 통신 코드만 추가"로 결정받았다(2026-12-16, `brainstorm.md` 결정 13). REQ-HEAD-17과 갈래 CORE(`apps/macos/HejoCore`, 선행 CONTRACT)를 더하고 금지 범위를 HejoApp으로 좁혔다. `test_contract_examples.py`는 `sharedFiles`에 넣었다. 시험 T-17 추가 |
| D2 차단: `/settings`에 `hire_template`을 더하면 검사기의 설정 키 고정(`SETTINGS_KEYS`)과 기존 시험의 전체 비교가 깨지고, 검사기 수정 커밋의 자리도 없음 | 수용(설계 변경) | `scripts/check-examples.py:348,373,417`, `test_stage7_settings.py`, `test_stage10_format.py` | `/settings`를 바꾸지 않는다. 고용 템플릿은 새 경로 `GET`·`PUT /hire-template`으로 둔다(REQ-HEAD-15.AC-01·04). 그래서 검사기와 기존 설정 시험은 고치지 않고, 계약 커밋 규칙(계약과 예시만)도 그대로 지킨다 |
| D3 차단: `create_profile`에 `clone_from`이 필수가 되면 `test_natural_admin.py:29`가 실패하는데 소유가 없음 | 수용 | `plugin/tests/test_natural_admin.py:29`는 `clone_from` 없이 부른다 | 인자 모양을 `clone_from: str = "default"`로 고정했다(3절). 기존 호출은 그대로 동작하므로 그 시험 파일은 고치지 않는다 |
| D4 차단: 끈 직원에게만 보낸 사용자 글이 기억·검색·read·브리핑에 새는 구현도 통과함 | 수용 | `handoff.md` v3의 REQ-HEAD-02 AC-02·04와 T-02-4가 "그 직원 글"·"끈 직원의 표식"만 적었다 | 메시지 단위 범위 규칙을 AC-02에 적었다(직원 답은 작성 직원 기준, 사용자 글은 받는 직원 중 켠 직원이 하나라도 있을 때만 범위 안). `head_memory_sources.profiles`를 범위 안 메시지의 답한 직원과 받는 직원으로 정의했다. T-02-4를 표식 세 가지(끈 직원 답, 끈 직원에게만 보낸 사용자 글, 양쪽 모두에게 보낸 사용자 글)로 넓혔다 |
| R1 권고: FTS5 가상 표는 CASCADE로 지워지지 않음 | 수용 | 4.3절에 색인 삭제 규칙이 없었다 | `head_memory` 행의 추가·수정·삭제에 맞춘 색인 트리거를 4.3절에 적고, 주제 삭제 뒤 조회·검색에 나오지 않는 시험 T-02-5를 더했다 |
| R2 권고: trigram은 세 글자 미만을 `MATCH`로 못 찾음 | 수용 | REQ-HEAD-05.AC-01이 두 글자 검색을 요구한다 | 검색 규칙을 4.3절에 적었다(세 글자 이상은 `MATCH`, 미만은 `LIKE`, 색인이 없으면 모두 `LIKE`, 결과 규칙과 순위는 같음) |
| R3 권고: 정리 담당 검증에도 거르지 않은 목록이 필요하고, 두 갈래가 서로의 지정 상태로 409를 가림 | 수용 | 5절이 "고용 템플릿 검증만"이라고 적었다 | 5절을 고쳤다. 세 지정의 검증이 거르지 않은 목록을 보고, 겹침 판정은 `service` 통합 코드 한 곳에 둔다. `hire_template.py`와 `head/scope.py`는 자기 값의 읽기·쓰기만 하고 서로를 import하지 않는다(4.2절 표도 맞춤) |
| R4 권고: 도구는 동기, 전송은 비동기. `connect.py`의 의존 방향 | 수용 | `plugin/__init__.py`의 동기 처리기와 `studio/service.py:248` 선례 | 4.2절 `head/connect.py` 행에 호출 함수 주입과 `run_coroutine_threadsafe` 선례를 적었다 |
| R5 권고: 헤드가 된 기본 프로필을 복제한 새 직원이 `hejo_head` 툴셋을 켠 채 받을 수 있음 | 수용 | `hermes_admin.py:173` | T-07-2에 "툴셋은 켜졌지만 헤드가 아닌 프로필" 경우를 넣었다 |
| R6 권고: 이번 검증은 시험 명세까지만 봄 | 수용 | 8절 | 8절 상태 줄에 적었다. 완료 보고에 "시험 코드의 거짓 통과 여부는 다른 모델의 최종 검증에서 따로 본다"를 넣는다 |

### 계획 담당이 함께 고친 것

- 갈래 수 14 → 15(CORE 추가), 선행 사슬은 CONTRACT → CORE 하나.
- 커밋 순서에 "계약 커밋만 있는 중간 상태에서는 예시 수 고정 시험이 실패하고, 기능 커밋에서 통과시킨다"를 적었다(9절).

## 2회차 (2026-12-16)

- 판정: APPROVED · 계획 지문 `fa5c3069cfda80b51526c878411b620190105ec44bf40ffee44ec3b6f756400a` · 대상 `handoff.md` v4
- 처분 결과: 권고 4건을 모두 수용한다. 반박·보류 없음. 요구·갈래·담당 파일·수락 시험은 달라지지 않으므로 계획은 유지한다.
- 반영 방식: 통과한 지문을 지키려고 `handoff.md` v4 본문은 구현 시작 전까지 고치지 않는다. 아래 "확정 문구"가 `handoff.md`의 해당 문장보다 우선하며, 갈래 지시에 그대로 넣는다. `handoff.md`의 문구 정리는 구현 턴의 문서 갱신 때 함께 한다.

| 지적 | 처분 | 확인 | 확정 문구(갈래 지시에 넣는다) |
| --- | --- | --- | --- |
| R7 권고: `Message` 생성자에 `route`를 필수 인자로 더하면 HejoApp 빌드가 깨진다 | 수용 | `grep 'Message(id:' apps/macos/HejoApp` 9건, `Resources.swift`의 `Message`는 명시적 `public init`을 가진다 | CORE: `route`는 `Message`의 저장 속성 맨 뒤에 선택 값으로 더하고, 생성자에서는 기본값 `nil`인 마지막 인자로 둔다. 기존 공개 생성자·함수의 인자 순서와 이름을 바꾸지 않는다. HejoApp이 쓰는 기존 공개 열거형에 새 경우를 더하지 않는다(새 값은 새 자료형으로 둔다). 완료 조건에 `swift build --package-path apps/macos/HejoApp` 통과를 넣는다 |
| R8 권고: 3절(`clone_from: str = "default"`)과 5절 "고용의 복제 원본" 행의 문구가 다르다 | 수용 | `handoff.md` 3절, 5절 249행 | HIRE: 3절이 기준이다. `create_profile(name, clone_from: str = "default")`로 두고 요청 인자에는 받은 `clone_from`을 넣는다. 5절의 "고정값을 없앤다"는 "요청에 박아 둔 값을 인자로 바꾼다"는 뜻이며 기본값은 남긴다. 인자 없이 부르는 기존 호출(`test_natural_admin.py:29`)은 그대로 동작해야 한다 |
| R9 권고: HIRE 완료 조건의 "목록 가림 판정"이 4.2·5절과 어긋나고, NATURAL의 "고용 템플릿 지정·해제 문구"는 요구·시험에 대응이 없다 | 수용 | `handoff.md` 9절 344·345행, 4.2절, 5절 250행, REQ-HEAD-12 AC-01, T-12 | HIRE: `hire_template.py`는 자기 값의 읽기·쓰기와 복제 원본 결정만 한다. 직원 목록에서 내부 프로필을 빼는 일과 지정 겹침(409) 판정은 이 대화가 `service` 통합에서 한다. NATURAL: 문구 해석은 REQ-HEAD-12 AC-01의 4종만 만든다. 고용 템플릿 지정·해제 문구는 만들지 않는다(고용 템플릿은 `PUT /hire-template`으로 정한다) |
| R10 권고: 11절이 "결정 1~11"이고 계약 승인 목록에 `/hire-template`과 HejoCore 변경이 없다 | 수용 | `handoff.md` 11절 367행, `brainstorm.md` 결정 12·13 | 11절은 "사용자 결정 1~13"으로 읽는다. 시작 지시로 승인받는 계약 변경에는 `GET`·`PUT /hire-template`이 들어가고, HejoCore 변경은 결정 13의 범위다. 문서 정리는 구현 턴에 한다 |
