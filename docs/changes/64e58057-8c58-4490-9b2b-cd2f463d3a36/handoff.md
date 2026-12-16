# HJ040 인스타그램 초안 등록 반복 거절 — 경로 전환 전 문의가 닫히지 않는 문제

[설계 인계: HJ040 / 경로 전환 전 문의 닫기와 흑우 안내 보완]

## 0. 기준

- 작성일 2026-12-16, 진행 방식 병렬개발, 승인 상태: 사용자 승인(2026-12-16 질문 도구, 아래 11번).
- HEJO 기준 커밋 `f71f50ebbecb3d886c1ec061512258077e3ec9ae`(hejo/v1). HEJO 저장소에는 이 폴더의 문서만 들어간다.
- 대상은 HEJO 저장소 밖의 고객 응대 플러그인 instagram-dm이다(`$HERMES_HOME/profiles/<고객 응대 직원 프로필>/plugins/instagram-dm`, git 저장소 아님). 아래 갈래의 파일 경로는 이 플러그인 폴더 기준이다.
- 수정 전 해시(sha256, 2026-12-16 확인): `watch.py` `5370ed705ee2bf9021a203b081b461fdbd74784c4334744d8fd4c4a452029571`, `__init__.py` `cb1adf92e654b5195327dfd836acdcf1bd32a0e7fcff5fd0850623772b66918a`. 둘 다 12-15 작업 [2b0bdf6e](../2b0bdf6e-30fd-44b6-8329-7b622741c99d/impl-report.md)의 수정 뒤 값과 같다. 착수 때 다시 계산해 다르면 멈추고 보고한다.

## 1. 현황과 근본 원인 [확인: 코드 + 상태 메타데이터]

증상: 흑우의 초안 등록 도구가 2026-12-15 09:03부터 12-16 08:46까지 모두 "미답변 전체의 원문과 발신자를 대조할 수 없어"로 거절됐다. 고객 카드는 이미 답한 두 질문("Hello…", "I have only reserved this…")을 매번 "이전 문의 2건"으로 다시 보여 줬다. 고객은 12-15 22:10에 "Okay. Thank you"로 대화를 마무리했다.

상태 파일 메타데이터(사용자 승인, 본문 미열람). 이 대화의 기록은 아래와 같다.

| 기록 | platform | status | at | 복구 목록 |
|---|---|---|---|---|
| post1 | hejo | new | 12-11 19:55:49 | 포함 |
| post2 | hejo | new | 12-11 19:56:27 | 포함 |
| post4 | conduit | done | 12-14 21:54:32 | 포함 |
| post5 | conduit | done | 12-15 16:51:55 | - |
| post6 | conduit | new | 12-15 22:10:26 | - |

나머지 기록과 상태:
- 그 밖에 conduit 경로의 done 기록 2건이 더 있다.
- 스레드: `platform=conduit`, `recovery_ids` 3건, `recovered_at` 12-14 21:54.
- 마지막 사장 답장: 12-15 17:05(인스타 앱에서 직접 보냄).

원인 고리:
1. `watch.py:_set_status`(431행)는 `post.platform`이 `_customer_platform()`(지금은 conduit)과 다르면 아무것도 하지 않고 돌아간다. 12-12에 고객 채널 경로가 hejo에서 conduit으로 바뀌기 전에 기록된 post1·post2는 hejo 경로라서, `_poll`의 답장 정리 반복문(1599~1609행)이 "done"으로 바꾸려 해도 바뀌지 않는다.
2. 12-14 복구 때 `_conduit_thread`가 열린 문의 id를 `recovery_ids`에 넣었다. 복구 상태는 `_publish_inbound_group`(1338~1343행)에서 목록이 모두 닫혔을 때만 풀린다. post1·post2는 닫힐 수 없으므로 영원히 풀리지 않는다.
3. 복구 상태가 계속되면서 생긴 결과:
   - 카드: `_latest_customer_batch`가 열린 기록 전부를 이전 문의로 붙인다.
   - 등록: `__init__.py:_recovery_digest`는 열린 기록 3건과 인스타의 미답변(마지막 답장 뒤 1건)을 1:1로 대조하다 실패해 `None`을 돌려준다. 그래서 `_draft_checked`가 거절한다.
   - 자동 초안·자동 답장·감사 인사(`_send_thanks`·`_auto_reply`)가 꺼진다.
4. 12-15 작업은 "12-11 19:55 빈 메시지"를 원인으로 보고 빈 행만 대조에서 빼도록 고쳤다. 그런데 그 19:55 기록은 본문이 있는 post1이었다. 그 수정은 범위가 좁고(그 고객의 내용 없는 행만) 해가 없으므로 유지한다.

흑우의 잘못된 설명도 확인했다:
- 16:32 '직접 보낸 답장' 카드를 "자기가 확인 없이 올린 것, 실제로 나가지 않음"이라고 했다. 이 카드는 감시기가 사장의 직접 답장을 기록한 것이다(`watch.py` `reply_label="직접 보낸 답장"`).
- 거절 원인을 근거 없이 빈 메시지 탓으로 단정했다.
- 해석 요청에 고객 글이 아니라 자기 문안을 해석했다.

이 문제들은 고객 채팅 안내(`__init__.py:_customer_chat_context`, 인스타 분기 3299행 부근)에 카드의 의미와 거절 처리 원칙이 없어서 생겼다.

## 2. 요구와 수락 기준

| ID | 요구 | 수락 기준(Given/When/Then) | 종류 |
|---|---|---|---|
| REQ-HJ040-01 | 경로 전환 전 기록도 사장 답장으로 닫힌다 | AC1: 지금 경로는 conduit이고, 열린 기록의 platform이 `hejo`이거나 경로 표시가 없다(slack). 그 기록의 `at`이 마지막 우리 답장 이전일 때 `_poll`이 한 번 돌면 status가 `done`이 된다. 옛 경로 화면 고치기(`_delivery().edit`, `_slack_call`)는 부르지 않는다 | 정상 |
| REQ-HJ040-02 | 그 밖의 동작은 그대로다 | AC2: 마지막 답장보다 뒤인 옛 경로 기록은 `new`로 남는다. 경로가 다른 기록에 종결이 아닌 상태(`draft`·`new`)를 주면 지금처럼 바꾸지 않는다. 같은 경로 기록의 처리는 바뀌지 않는다 | 경계 |
| REQ-HJ040-03 | 복구 목록이 모두 닫히면 같은 주기에 복구 상태가 풀린다 | AC3: 복구 목록 전부가 done/resolved가 되면 `_poll`의 답장 정리 직후 `recovery_ids`가 없어진다. 그 뒤 `_draft_checked`는 남은 열린 문의로 등록에 성공한다(`ok: true`, `status == "awaiting_user_approval"`, `inquiry_ids`는 남은 문의 id). 다음 새 문의 카드에는 이전 문의가 붙지 않고 일반 경로(`drafts_due`)로 간다. 하나라도 열려 있으면 지금처럼 복구 상태를 유지한다 | 정상·경계 |
| REQ-HJ040-04 | 흑우가 카드와 거절을 바르게 설명한다 | AC4: 인스타 고객 채팅의 일반 입력 맥락(`_customer_chat_context`)에 아래 고정 문구가 그대로 들어간다. 승인·종결 단어의 맥락 문구는 바뀌지 않는다 | 정상 |
| REQ-HJ040-05 | 회귀 없음 | AC5: 기존 시험 전체를 수정 전 사본과 수정본 사본에서 같은 방법으로 돌렸을 때 실패·오류 목록이 같다. `tests/test_blank_inbound.py`는 모두 통과한다 | 회귀 |
| REQ-HJ040-06 | 실환경 복구 | AC6(수동): 적용 뒤 첫 감시 주기(영업시간 안) 다음, kky_1116 대화의 메타데이터에서 post1·post2가 done이고 `recovery_ids`가 없다. 상태 파일은 손으로 고치지 않는다 | 실환경 |

AC4 고정 문구는 아래 세 문장을 이 순서로, 기존 인스타 분기 맥락의 `_REVISED_DRAFT_SHOW` 뒤에 공백 하나로 붙인다.

> '직접 보낸 답장' 카드는 사장이 인스타그램 앱에서 직접 보낸 실제 답장을 감시기가 기록한 것입니다. 초안 등록이나 전송이 거절되면 원인을 추측하지 말고 도구가 돌려준 이유를 그대로 짧게 전합니다. 해석 요청은 가장 최근 고객 카드의 고객 글을 해석합니다.

## 3. 반드시 유지할 기존 계약

- 고객에게 나가는 전송 검사와 승인 검사는 완화하지 않는다: `_recovery_digest`, `_take_conduit_decision`, `_auto_send_problem`, 12-15 빈 행 처리.
- 상태 파일 모양: 새 키를 만들지 않는다. `recovery_ids`를 없애는 것은 기존 동작과 같다.
- 같은 경로 기록의 화면 고치기(hejo `_delivery().edit`, slack `chat.update`)는 그대로 둔다.
- 상태 파일은 손으로 고치지 않는다. 코드 수정 뒤 다음 감시 주기에 저절로 복구된다.

## 4. 변경 뒤 책임과 흐름

- 문의 상태의 권위 원본은 상태 파일의 `post["status"]`다. 화면 고치기는 그 원본을 따라가는 부수 효과다. 따라서 화면을 고칠 수 없는 옛 경로 기록이라도 종결 상태는 원본에 기록한다.
- 복구 상태를 풀지 판정하는 곳은 watch.py의 새 함수 하나로 모은다. `_publish_inbound_group`과 `_poll`의 답장 정리가 둘 다 이 함수를 부른다.

## 5. 기존 경로 판정

| 대상 | 판정 | 내용 |
|---|---|---|
| `_set_status`의 경로 불일치 즉시 반환 | 교체 | 종결 상태(`done`·`resolved`)는 `post["status"]`만 고치고 반환한다. 종결이 아닌 상태는 지금처럼 반환한다 |
| `_publish_inbound_group`의 복구 해제 판정(1338~1343행) | 통합 | 새 함수 `_release_settled_recovery(state, conversation_id, thread) -> set`으로 옮긴다. 닫힌 id 집합을 돌려주고, 복구 목록이 모두 그 안에 있으면 `recovery_ids`를 없앤다. `_publish_inbound_group`은 돌려받은 집합을 기존 `missing` 계산에 그대로 쓴다 |
| `_poll` 답장 정리(1605~1609행) | 유지 + 호출 추가 | 반복문과 `_repaint_digests` 다음에, 이 대화에 스레드가 있으면 `_release_settled_recovery`를 부르고 바뀌었으면 `_save_state`한다 |
| 12-15 빈 행 처리 | 유지 | 진단은 틀렸지만 범위가 좁고 시험으로 확인된 동작이라 그대로 둔다 |

## 6. 위험도와 증거

- 위험도는 높음으로 다룬다. 고객 답장 경로에 영향을 주기 때문이다. 다만 전송 검사는 바꾸지 않고, 바뀌는 것은 "이미 답한 문의를 답변 완료로 기록"하는 것뿐이다.
- 증거: 시험 실행(새 시험과 기존 시험의 전·후 비교), diff 대조(바뀐 함수가 위 표의 범위뿐인지), 실환경 메타데이터 확인(AC6).
- 되돌리기: 두 파일을 백업으로 덮어쓰고 해시를 확인한 뒤 새 시험 파일만 지운다.
- 백업: 사용자 홈의 기존 백업 폴더 아래 이 작업 ID 이름 폴더에 둔다. 폐기는 사용자가 정한다.
- 적용: `watch.py`는 다음 감시 실행부터 적용된다. `__init__.py`는 고객 응대 직원의 게이트웨이를 다시 시작해야 적용되며, 재시작은 사용자가 한다.

## 7. 변경 성격

의미 변경이다(옛 경로 기록의 종결 기록, 복구 해제 시점). 비교 방법은 AC5의 전·후 사본 비교와 diff 대조다.

## 8. 수락 시험 — 새 파일 `tests/test_legacy_platform_status.py`

- 기존 `tests/test_conduit_customer.py`의 `world` 픽스처·`posted_customer`·`cards_in`과 `tests/test_blank_inbound.py`의 `row`, 상수 `GENERIC_ERROR`를 가져다 쓴다. 기존 시험 파일은 고치지 않는다.
- 가짜 값만 쓴다.
- 감시 주기는 `watch._poll(plugin, {})`로 돌리고 `plugin._request`·`plugin._is_ours`·`plugin._account`·`watch._sent_by_tool`을 가짜로 바꾼다.
- 이미 본 메시지는 `state["seen"]`에 넣어 다시 게시되지 않게 한다. `state.update(initialized=True, watching_since=0)`.
- 기대값은 이 문서의 AC에서 정했다. 구현 코드에서 가져오지 않는다.

| 시험 | AC | 상황 | 기대 |
|---|---|---|---|
| L1 | AC1·AC3 | HJ040 재현. 복구 상태 스레드(`recovery_ids`=old1·old2·mid). old1·old2는 `platform: "hejo"`·`new`, mid는 conduit·`done`, new는 conduit·`new`. 인스타 목록: old1, old2, mid, 우리 답장, new 순서 | 주기 전 `_draft_checked`가 `ok: false`, 오류는 `GENERIC_ERROR`와 같음. 주기 한 번 뒤 old1·old2는 `done`, `recovery_ids` 없음, `_draft_checked` 성공, 등록 초안의 `inquiry_ids == ["new"]` |
| L2 | AC1 | L1과 같되 old1·old2에 `platform` 키가 없음(slack) | old1·old2 `done` |
| L3 | AC1 | 옛 경로 기록을 닫을 때 `watch._delivery`와 `watch._slack_call`이 불리면 실패하게 바꿈 | 예외 없이 `done`, 두 함수 호출 0회 |
| L4 | AC2 | 옛 경로 기록의 `at`이 마지막 우리 답장보다 뒤 | 그 기록은 `new`로 남고 `recovery_ids`도 남음 |
| L5 | AC2 | `watch._set_status(옛 경로 기록, "draft", state=...)` | status 그대로, 화면 고치기 호출 0회 |
| L6 | AC3 | L1 주기 뒤 고객의 새 글 1건이 옴 | 새 카드의 고객 글이 그 1건뿐, "복구한 문의" 질문 없음, `drafts_due`에 이 대화 있음 |
| L7 | AC4 | 인스타 고객 세션에서 `plugin._customer_chat_context(session_id=…, user_message="한글로 해석좀")` | 돌려준 `context`에 2절 고정 문구 세 문장이 그대로 있음. `user_message="승인"`의 맥락은 수정 전 문자열과 같음 |
| 회귀 | AC5 | 수정 전 사본과 수정본 사본에서 기존 시험 전체 | 실패·오류 목록 동일, `test_blank_inbound.py` 전부 통과 |

- 상태: 명세 확정 / 코드 미작성 / 미실행 / 독립 검토 없음(병렬개발).
- 실행 환경은 12-15 작업과 같다: Hermes 소스 폴더의 파이썬 + 저장소 밖 임시 폴더에 받은 `pytest`. `hermes` 명령·호스트 서비스는 실행하지 않는다.
- 실행하지 못하면 `[미실행]`으로 보고하고 완료로 판정하지 않는다.

## 9. 작업 범위·갈래

- 병렬 갈래: 있음(3갈래). 파일이 겹치지 않고 각 갈래를 따로 시험할 수 있다. 셋 다 동시에 시작하며 선행 관계는 없다. TEST는 2·5·8절의 고정 사항만 보고 쓴다.

| 갈래 | 담당 파일(플러그인 폴더 기준) | 난이도 | 완료 조건 |
|---|---|---|---|
| WATCH | `watch.py` | 보통 | 5절 표대로 `_set_status` 교체, `_release_settled_recovery` 추가와 두 호출부 연결, 문법 검사 통과 |
| GUIDE | `__init__.py` | 단순 | 2절 고정 문구를 인스타 분기 맥락에만 추가(새 상수 하나 권장), 다른 줄 무변경 |
| TEST | `tests/test_legacy_platform_status.py`(새 파일) | 보통 | 8절 L1~L7 작성, 수정 전 원본에서 L1·L2·L3·L6·L7이 실패함을 확인 |

통합 담당(이 대화):
- 착수 전 해시 확인과 백업.
- 세 갈래 통합, 새 시험과 기존 시험 전·후 비교, diff 대조(5절 범위 밖 변경 없음).
- 이 폴더의 `impl-report.md` 작성, HEJO 저장소 `bash scripts/check-private.sh` 통과 뒤 문서 커밋, 푸시 승인 요청.

금지 범위:
- 상태 파일·세션·고객 글 본문·키·SOUL 열람 및 수정(AC6의 메타데이터 읽기만 예외).
- team-kit 등 다른 플러그인 수정.
- 게이트웨이 재시작(사용자가 함).
- 전송·승인 검사 완화.

## 10. 가정·미확정

- [미확정] 다른 고객 대화에도 열린 옛 경로 기록이 있는지는 승인 범위 밖이라 확인하지 않았다. 이번 수정은 그런 기록도 같은 규칙으로 닫는다. 이 동작은 사장 답장 뒤의 문의를 답변 완료로 보는 기존 의도와 같다.
- [가정] 감시기는 영업시간에만 돈다(`run()`의 시간 조건). 그래서 AC6 확인은 적용 뒤 첫 영업시간 주기 다음에 한다.
- 착수를 막는 미확정 사항은 없다.

## 11. 사용자 확인

2026-12-16 질문 도구 승인:
- (a) 이번 건 한정으로 kky_1116 대화의 상태 메타데이터(platform·status·at·id 존재)만 읽기.
- (b) 플러그인 `watch.py`·`__init__.py`·`tests/` 수정. 범위는 "감시기 수정 + 흑우 안내 보완".
