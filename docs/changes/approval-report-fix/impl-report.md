# [구현 결과: approval-report-fix / 0.8.14 뒤에 남은 두 지적 처리]

## 1. 요약

- 판단 상태: 구현 완료. 판정은 **부분 완료**다(`verdict.md`). 독립 검증이 낸 차단 지적 V-10의 수정을 독립 검증에 다시 보이지 않았기 때문이다(사용자 결정 2026-12-25).
- 기준: `b0df62b5816832d665fdf6ab5c9fd40b6d19c36a`(`release: HEJO 0.8.14`). 브랜치 `hejo/approval-report-fix`.
- 릴리스는 이 작업에 없다. `VERSION`은 바꾸지 않았다.

| 커밋 | 내용 |
| --- | --- |
| `4fb40c98` | V-06, V-09 첫 수정: 응답 전송이 끝난 뒤 헤드 보고 만들기 |
| `d007ce95` | V-04: 아이폰 알림과 웹앱의 '확인 필요'가 답할 주제를 열기 |
| `5defdf15` | V-10, V-09 보강, V-11: 응답 처리 작업이 취소돼도 결과가 정해진 뒤 보고 |
| 그 뒤 문서 커밋 | 이 문서, `verdict.md`, `handoff.md`, `CHANGELOG.md`, 이전 작업 `verdict.md`의 처분 갱신 |

## 2. 바뀐 것

### V-06, V-10: 헤드 보고는 응답의 결과가 정해진 뒤에 만든다

- `plugin/hejo_app/engine.py`
  - `deliver_answer(delivery_id, send)`: 허락·질문의 답을 보내는 한 길이다. 부르는 즉시 전달별 '보내는 중' 수를 올리고, 보내기와 실패 복구(`send`)를 따로 도는 작업(`_settle_answer`)에서 끝까지 돌린다. 부른 쪽이 취소돼도 그 작업은 끝까지 가서 결과를 정한다.
  - `_finish`: 전달이 끝났을 때 보내는 중인 답이 있으면 헤드 알림을 미룬다. 마지막 답의 결과가 정해지면 `_settle_answer`가 `_tell_head`를 한 번 부른다. 헤드 알림 블록은 `_tell_head` 한 함수다.
  - `_on_approval`의 자동 허락: 전송, 실패 복구, `approval.resolved` 방출이 `send` 안에 있다.
- `plugin/hejo_app/service.py`의 응답 처리: 선점과 그 뒤의 동기 처리는 그대로이고, Hermes 전송과 실패 복구가 `send` 안에 있다. 선점부터 `deliver_answer`까지 `await`가 없다.
- 전하지 못한 응답은 예상한 Hermes 오류뿐 아니라 전송에서 난 다른 오류에서도 되돌린다.
- 멈춤 요청은 아무것도 새로 기다리지 않는다.
- `head/` 모듈, DB 스키마, 계약은 바꾸지 않았다.

### V-09: 늦은 복구는 자기 응답만 되돌린다

`reopen_pending`은 그 응답이 적은 내용(`resolution`)과 시각(`resolved_at`)이 그대로일 때만 되돌린다. 서비스 경로는 요청 내용(`payload`)도 견준다.

### V-04: 답할 주제

- `plugin/hejo_app/push/rules.py`의 `notice`: 허락·질문 알림의 주제가 `origin.topic_id`다. `origin`이 없으면 대기의 `topic_id`다. 문구·종류·id는 그대로다.
- 웹앱(`plugin/dashboard/webapp/js/`)
  - `store.js`의 `answerTopic`이 답할 주제와 프로젝트를 정하는 한 곳이다. `isAnswerableIn`은 그 화면에 카드를 보일지를 정한다(답할 주제와 직원 주제 모두).
  - `counts.js`, `views/topics.js`, `views/projects.js`, `views/artifact.js`, `session.js`, `secure.js`, `views/approvals.js`, `push.js`가 이 도우미를 쓴다. 옛 계산은 남기지 않았다.
  - 계획에 없던 변경 둘:
    - `push.js`의 앱 안 배너도 답할 주제를 연다. 서버 알림과 같아야 하기 때문이다.
    - `store.js`의 `dropOrigins`: 맡긴 대화가 지워지거나 보관되면 대기에서 `origin`을 뺀다. 계약이 정한 서버 응답과 같은 모양이며, 없으면 '확인 필요'가 지워진 대화를 가리킨다.
  - `views/projects.js`: 대기를 다 알 때는 서버의 요약 상태만으로 '확인 필요'를 띄우지 않는다. 서버 요약은 직원 주제 기준이라, 그대로 두면 답할 것이 없는 직원 쪽 프로젝트에 표시가 남는다.

## 3. 수락 기준과 증거

| AC | 시험 | 결과 |
| --- | --- | --- |
| AC-1, AC-2, AC-4 | `plugin/tests/head/test_report_after_answer.py`의 `test_answer_that_fails_after_the_stop_is_reported_as_unanswered`(네 응답 종류 × 실패 시점 둘) | 통과. 고치기 전 코드에서 8건 모두 실패(보고 글의 건수가 틀림) |
| AC-3 | 같은 파일 `test_answer_that_arrives_after_the_stop_is_reported_as_it_is` | 통과. 고치기 전에는 4건 모두 실패(응답이 붙잡힌 동안 보고가 먼저 만들어짐) |
| AC-5 | 플러그인 전체 시험 | 통과 |
| AC-6 | `plugin/tests/test_agent_grants.py`의 `test_late_restore_does_not_undo_an_answer_that_arrived`(같은 초, 1초 뒤) | 통과. 고치기 전 실패는 새 인자가 없어서 난 오류라 옛 동작을 직접 보인 것은 아니다. 옛 동작의 재현은 독립 검증이 했다 |
| V-10 | `test_cancelled_answer_still_settles_before_the_report`(네 응답 종류 × Hermes 오류·예상 밖 오류·성공), `test_exit_while_answering_leaves_the_report_to_the_next_start` | 통과. 고치기 전(`4fb40c98`)에는 앞의 12건 전부와 뒤의 자동 허락 2건이 실패 |
| V-11 | `test_report_waits_for_the_last_of_two_answers`(실제 승인 둘, 응답 둘, 두 순서) | 통과. 고치기 전에도 통과 |
| AC-7 | `plugin/tests/test_push.py`에 규칙 시험 둘과 서버 흐름 시험 하나 | 통과. 옛 규칙에서는 새 시험 3건만 실패 |
| AC-8, AC-9 | `plugin/tests/webapp/`의 `counts`, `store`, `session`, `push` 시험 | 통과(685건, 전에는 677건) |
| AC-10 | `plugin/tests/test_webapp_light.py`의 `test_delegated_approval_opens_and_answers_in_the_head_topic`(목록, 알림, 직원 주제의 세 길) | 통과. 옛 웹앱 코드에서는 실패 |

기대값을 바꾼 기존 시험은 둘이다. 옛 기준("맡긴 쪽 프로젝트의 개수에는 넣지 않는다")을 적은 `counts` 시험 하나와 `waitingCount`의 옛 반환 모양을 보던 `store` 시험 하나다.

## 4. 통합 검사 (한 번, 커밋 `5defdf15`)

로그는 저장소 밖 `hejo-logs/approval-report-fix/final1/`에 있다. 검사 때 작업 폴더에는 `CHANGELOG.md`와 문서의 커밋 전 변경만 있었다.

| 검사 | 종료 코드 | 결과 |
| --- | --- | --- |
| 충돌 표식 검색 | 1 | 표식 없음(합격) |
| `python3 -I scripts/check-examples.py` | 0 | 통과 |
| `check-private.sh`, `--self-test` | 0 | 통과 |
| `node --test plugin/tests/webapp/*.test.mjs` | 0 | 685 통과 |
| 브라우저 시험 `test_webapp_light.py`(세 묶음) | 0 | 123 + 90 + 138 통과 |
| 브라우저 시험 나머지 파일 | 0 | 775 통과 |
| `scripts/webapp/check-webkit.sh` | 0 | 통과 |
| `bash scripts/test-plugin.sh` | 0 | 통과 7,821 · 실패 0 · 건너뜀 468(브라우저 미지정 등, 위 브라우저 시험에서 따로 돌림). 시험용 컴퓨터에서 돌림 |

돌리지 않은 것: 맥 앱 시험(앱 코드를 바꾸지 않았다), Hermes 호환 검사, 받아들임 시험 `tests/acceptance/`.

## 5. 독립 검증

Codex 별도 세션이 `4fb40c98`의 네 파일을 읽기 전용으로 봤다. V-06은 해소, V-09는 남음, 새 지적 V-10(차단)과 V-11(권고)을 냈다. 넷 모두 `5defdf15`에서 고쳤다. 사용자 결정에 따라 그 수정은 자체 시험으로만 확인했다. 원문과 처분은 `verdict.md`에 있다.

## 6. 알려진 한계

- **전송 도중 플러그인이 꺼지는 경우.** DB에 임시 값(`user`/`auto`)이 남고, 다음 시작의 보고도 그 값으로 센다. 전해지지 않은 거절이 '사용자가 거절한 승인'으로 적힐 수 있다. 계획에서 범위 밖으로 둔 경우다.
- **꺼지는 중의 응답 요청.** 엔진이 꺼질 때 보내던 응답 작업도 함께 취소되어 그 요청은 정상 응답 없이 끊길 수 있다.
- **결과를 모르는 오류.** 시간 초과처럼 실제로는 전해졌을 수 있는 오류도 '전하지 못함'으로 되돌린다. 전부터 그랬고, 이번에 예상 밖 오류까지 같은 처리를 받는다.
- **보고가 늦어지는 길이.** Hermes가 응답 없이 매달리면 보고도 그 호출의 제한 시간만큼 늦는다.
- **같은 초, 같은 내용의 다른 응답 시도**는 늦은 복구가 구별하지 못한다. 응답 API에서는 선점과 409 때문에 그런 호출이 생기지 않는다.
- **카드 입력 허용 경로**(`head/vault_requests.py`)는 따로 선점하고 전송하며 이번 변경에 들어 있지 않다. 전송이 실패해도 DB를 되돌리지 않아 보고와 DB는 서로 같다.
- **아이콘 배지와 '확인 필요' 숫자.** 배지는 대기 건수, '확인 필요'는 주제 수다. 한 헤드 대화에 맡긴 일의 대기가 둘이면 배지는 2, 화면은 1이다. 전부터 세는 단위가 달랐다.

## 7. 확인하지 못한 것

- 실제 아이폰에서 알림을 눌러 헤드 대화가 열리는지.
- 실제 Hermes에서의 응답 전송 실패와 취소.
- V-10 수정에 대한 독립 검증.
