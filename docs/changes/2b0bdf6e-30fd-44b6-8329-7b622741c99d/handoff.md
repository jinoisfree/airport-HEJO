# 인스타그램 초안 등록 막힘 수정

0. 2026-12-15 병렬개발 계획 보완안 1(검토 처분은 [검토 기록](plan-review.md)). 대상은 HEJO 저장소 밖의 고객 응대 플러그인 instagram-dm이다(`$HERMES_HOME/profiles/<고객 응대 직원 프로필>/plugins/instagram-dm`, git 저장소 아님, 다른 원본 없음). HEJO 기준 커밋은 `b855fe137b1cc60aa85f3d0e4aef765a5f096b1c`(hejo/v1)이다. 앞선 조사는 [초안 조사 기록](../9ff5f3af-eaf6-4b3b-a6ef-59b31bd654f2/investigation.md)이며 그때 미확정이던 원인을 이번에 코드로 확정했다.
1. 사용자 승인(2026-12-15, 질문 도구).
   - (a) 이번 건에 한해 그 플러그인 코드 읽기.
   - (b) `__init__.py`·`watch.py`·`tests/` 직접 수정.
   - (c) 수정 방식은 "첨부 없는 빈 메시지만 대조에서 제외".
   - (d) 시험 준비: 플러그인 시험 도구(`tests/conftest.py`)가 플러그인 밖 파일 세 가지(고객 응대 고정 지침 조각 파일 하나, team-kit 파이썬 코드, 네이버톡 연결 스크립트 `bridge.py`)를 임시 폴더로 **복사해 쓰는 것만** 허용. 에이전트와 하위 에이전트는 그 파일 내용을 열어 읽거나 출력하지 않는다.
   - 세션·고객 데이터·SOUL·키·상태 파일은 열지 않는다. HEJO 계약(`docs/api-contract.md`) 변경은 없다.

## 원인 [확인: 코드]

- 고객 세션이 복구 상태(`recovery_ids` 있음)이면 `_draft_checked`가 `_recovery_digest`를 요구한다. `_recovery_digest`는 인스타그램의 미답변 메시지(`_waiting_snapshot`의 `waiting`: 마지막 우리 답 이후 모든 고객 메시지)가 열린 문의(`posts`)와 개수·id·본문까지 1:1로 맞지 않으면 `None`을 돌려 "미답변 전체의 원문과 발신자를 대조할 수 없어"로 거절한다.
- 감시기의 수집은 본문이 있는 메시지만 문의로 올린다(`text.strip()` 조건). 본문이 빈 메시지는 `posts`에 없는데 `waiting`에는 있으므로 개수가 맞지 않고, 사장이 직접 답장하기 전까지 모든 초안이 거절된다.
- 승인 뒤 전송 검사(`watch.py`의 `_take_conduit_decision`)도 `snapshot["ids"]`를 초안의 `inquiry_ids`와 비교하므로 같은 이유로 "새 문의를 확인한 다음 초안을 다시 등록해 줘"가 된다(복구 상태가 아니어도).
- [미확정] 실제 사건의 거절 문구와 그 빈 메시지의 종류는 고객 데이터라 확인하지 않았다. 직원 설명("빈 메시지 때문에 막힘")과 코드 경로가 일치한다는 데까지가 근거다.

## 요구와 수락 기준

"무시해도 되는 행"은 아래 고정 사항의 `_ignorable_inbound`가 참인 행이다: 본문·첨부·공유·스토리가 모두 없고, 발신자 id가 그 대화의 고객(`recipient_id`)과 같다.

| 기준 | 내용 |
| --- | --- |
| AC1 | 복구 상태에서 무시해도 되는 행이 미답변에 섞여 있어도 초안이 등록된다 |
| AC2 | 본문 없이 첨부·공유·스토리 중 하나라도 있는 미답변 행은 등록에서 계속 거절하고 고정 문구로 이유를 말하며, 승인(일반·복구)에서도 제외되지 않고 거절된다 |
| AC3 | 승인 전송 검사(일반·복구)는 무시해도 되는 행만 빼고 비교해 통과한다 |
| AC4 | 안전장치 유지: 본문 있는 새 문의, 다른 발신자의 행(빈 행 포함, 발신자 누락 포함), 같은 id의 본문이 달라진 문의는 등록·승인 모두에서 지금처럼 거절한다 |
| AC5 | 자동 전송 경로(`_waiting_snapshot` 자체와 그 다른 호출자)는 바뀌지 않는다 |

## 수락 시험 (새 파일 `tests/test_blank_inbound.py`)

기대값은 위 수락 기준과 사용자 결정에서 정했다. 모든 시험은 가상 값만 쓰고, `_waiting_snapshot`이 부르는 `_request`를 가짜로 바꿔 미답변 목록을 만든다. 승인 시험은 **실제로 `inquiry_ids`가 들어 있는 등록된 초안**을 쓰고, 시험 안에서 그 키가 있음을 먼저 단언해 검사 경로를 건너뛴 거짓 통과를 막는다.

| 시험 | 기준 | 상황 | 기대 |
| --- | --- | --- | --- |
| T1 | AC1 | 복구 상태, 문의 1건 + 고객이 보낸 빈 행 1건 | `_draft_checked` `ok: true`, `status == "awaiting_user_approval"`, 기록된 초안에 `inquiry_digest` 있음 |
| T2 | AC2 | 복구 상태, 문의 1건 + 본문 없는 행 1건. `attachments`·`shares`·`story` 각각(매개변수 3개) | `ok: false`, 오류가 고정 문구와 정확히 같다 |
| T3 | AC3 | 일반(복구 아님) 상태, 등록된 초안(`inquiry_ids` 단언) + 고객의 빈 행 1건 | `_take_conduit_decision(…, "approve")`가 거절 없이 초안 키를 돌려준다 |
| T4 | AC3 | 복구 상태, T1로 등록한 초안 + 같은 빈 행 | 승인이 거절 없이 통과한다 |
| T5 | AC4 | 일반·복구 각각, 등록된 초안 + **다른 발신자**의 빈 행(발신자 id 다름, 발신자 누락 두 경우) | 승인이 `DecisionRefused("inquiries_changed")` |
| T6 | AC4 | 복구 상태, 문의 1건 + 다른 발신자의 빈 행 | 등록 `ok: false`(기존 문구) |
| T7 | AC4 | 복구 상태, 같은 id의 본문이 문의 기록과 다름 | 등록 `ok: false`(기존 문구). 등록 뒤 본문이 달라지면 승인 `inquiries_changed` |
| T8 | AC4 | 일반·복구 각각, 본문 있는 미등록 새 행 | 등록(복구) `ok: false`(기존 문구), 승인 `inquiries_changed` |
| T9 | AC2 | 일반·복구 각각, 등록된 초안 + 본문 없는 첨부·공유·스토리 행(매개변수 3개) | 승인 `inquiries_changed` |
| 대조 | AC5 | `watch.py`의 수정 전 백업과 수정본 diff | 바뀐 곳이 `_take_conduit_decision` 한 곳뿐이다 + 기존 시험 전체 통과 |

## 갈래 사이에 고정하는 것

- `__init__.py`에 모듈 함수 세 개를 둔다(`_recovery_digest` 바로 위).
  - `_blank_inbound(row) -> bool`: `_message_text(row)`가 공백뿐이고 `attachments`·`shares`·`story`가 모두 거짓일 때 참.
  - `_attachment_only(row) -> bool`: `_message_text(row)`가 공백뿐이고 셋 중 하나라도 참일 때 참.
  - `_ignorable_inbound(row, recipient_id) -> bool`: `recipient_id`가 비어 있지 않고, `str((row.get("from") or {}).get("id") or "") == str(recipient_id)`이고, `_blank_inbound(row)`일 때만 참. 발신자가 없거나 다르면 거짓이다.
- `_recovery_digest`: `waiting`에서 `_ignorable_inbound(row, recipient)` 행만 뺀 목록으로 기존 검사를 그대로 한다(개수, id 집합, 행별 발신자·첨부·본문 대조). `snapshot["ids"]` 대신 걸러낸 행의 id 집합(`{str(row["id"])}`)을 쓴다. 다른 발신자의 빈 행은 걸러지지 않으므로 기존 발신자 검사에서 `None`이 된다. 해시 입력(`live`)의 모양은 바꾸지 않는다.
- `_draft_checked`: `digest`가 없고 `snapshot["waiting"]`에 `_attachment_only` 행이 있으면 오류 문구는 정확히 `본문 없이 첨부만 온 메시지가 있어서 초안을 등록하지 못했어. 고객 채팅에서 첨부를 직접 확인하고 답해 줘.` 그 밖에는 기존 문구 그대로.
- `watch.py` `_take_conduit_decision`: `live = {str(m["id"]) for m in snapshot["waiting"] if not plugin._ignorable_inbound(m, thread.get("recipient_id"))}`. 그 밖의 줄은 그대로. 다른 발신자·발신자 누락·첨부만 있는 행은 `live`에 남아 `inquiry_ids`와 달라지므로 일반 승인에서도 거절된다.
- 시험은 기존 `tests/test_conduit_customer.py`의 `world` 픽스처와 등록 방식을 가져다 쓰고 그 파일은 고치지 않는다.

## 위험과 되돌리기

- 고객에게 나가는 답장의 안전 검사를 완화하므로 고위험으로 다룬다. 완화 범위는 "그 고객이 보낸, 내용이 전혀 없는 메시지" 하나로 한정하고 AC2·AC4·AC5로 나머지 유지를 확인한다.
- 수정 전 원본 해시(sha256): `__init__.py` `4628563c520d5f9ca3db044dc9bcddec4fb66ad9fb3a856427113360267c41cb`, `watch.py` `e99061c19219137f78e216d59a049d68252184167336e0d72ea7a6fe222cdb5d`. `tests/test_blank_inbound.py`는 작업 전 없음(확인함).
- 백업: 기존 두 파일(`__init__.py`·`watch.py`)만 사용자 홈의 기존 백업 폴더 아래 작업 ID 이름의 새 폴더에 복사한다. 관리 주체는 통합 담당(이 대화)이고, 복사 뒤 해시가 위 값과 같은지 확인한다. 보관은 사용자가 게이트웨이를 다시 시작해 실제 초안 등록이 되는 것을 확인할 때까지이며, 그 뒤 폐기는 사용자가 결정한다(에이전트가 임의로 지우지 않는다). 백업 위치는 결과 보고에 적는다.
- 되돌리기: 두 파일은 백업으로 덮어쓰고 해시를 다시 확인한다. 새 시험 파일은 이번 작업이 만든 것이므로 그 파일만 지운다. 다른 파일은 건드리지 않는다.
- 시험 준비(사용자 승인 (d)): 플러그인 `conftest.py`가 임시 폴더에 가짜 프로필을 만들고 플러그인 코드, team-kit 파이썬 코드, 고정 지침 조각 파일 하나, `bridge.py`를 복사해 돈다. 실제 프로필의 생성된 `SOUL.md`는 쓰지 않는다(`conftest.py` 주석과 코드로 확인). 에이전트는 복사된 파일을 열거나 출력하지 않고, 시험 출력은 통과·실패 요약과 이번 시험 파일의 실패 내용만 본다. 임시 폴더는 시험 도구가 끝날 때 지운다.
- 실행 환경: Hermes 소스 폴더의 파이썬 환경으로 `pytest`를 실행한다. `hermes` 명령과 호스트 서비스는 실행하지 않는다. 시험 도구의 보호 장치가 실제 프로필 쓰기와 네트워크를 막는다. 실행할 수 없으면 `[미실행]`으로 보고하고 완료로 판정하지 않는다.
- `__init__.py` 변경은 그 직원의 게이트웨이를 다시 시작해야 적용된다. 재시작은 사용자가 한다.

## 갈래

| 갈래 | 담당 파일 | 선행 |
| --- | --- | --- |
| CORE | `__init__.py` | 없음 |
| WATCH | `watch.py` | 없음 |
| TEST | `tests/test_blank_inbound.py`(새 파일) | 없음 |

통합 담당(이 대화): 백업과 해시 확인, 세 갈래 통합, 새 시험과 기존 플러그인 시험 전체 실행, diff 대조(AC5), 이 폴더의 결과 기록, HEJO 저장소 검사(`check-private.sh`)와 문서 커밋.
