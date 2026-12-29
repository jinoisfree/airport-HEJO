# 개발팀장 읽기 기반: 헤드 개발 기억 구역과 전문 읽기 (1단계 구현 결과)

작성 2026-12-29. 계획은 같은 폴더의 `handoff.md` 11판, 계획 검증 기록은 `plan-review.md`다.

## 1. 받은 설계와 기준
- 설계: `handoff.md` 11판(계획 검증 4회차 APPROVED, planHash `0a2702f0…`). 범위는 1단계(`knowledge`와 `material`)뿐이다.
- base_commit: `7f982ee387f43aa493e16a663ba356afa4775aed`(main). 브랜치 `feat/lead-read-base`.
- 위험도: 고위험(개인 기억의 범위, 저장 값 추가, 세션 교체). 증거 수준: 3. 운영 모드: 병렬개발(갈래 여섯, 이 대화가 통합).
- 사용자 제약: main 병합·푸시·릴리스·설치·재시작을 하지 않는다. 뒤 단계(검수·자동 시작 연동)를 켜지 않는다.

## 2. 구현자 판단
**부분 완료.** 코드와 자동 시험은 끝났고 아래가 남았다.
- 실제 팀장 모델 시험 네 사례(MT-1~4)는 **미실행**이다. 설치 뒤 헤드가 돌린다. 이 넷과 5-2 경계 시험이 모두 통과한 기록이 있어야 뒤 단계를 켠다.
- 다른 모델의 검증을 받지 않았다.
- 전체 호환 검사(기본 모드)는 **실패 2건**이다. 변경 전 main에서도 같은 2건이 난다(9절).
- 새로 고용한 팀장에게 file·terminal·browser·code_execution이 켜져 있는 것을 호환 검사가 관측했다. 제품이 끄도록 강제하지 않는다(10절, 사용자 결정 필요).

## 3. 변경 후 구조
- **구역 소속:** `head_memory.zone` 열 하나. 빈 글(미분류), `dev:<길>:<표>:<지문>`(구역 안), `out`(헤드가 뺌). 쓰는 곳은 `head/memory_store.py`의 `set_zone`·`clear_zone`뿐이고 판정은 `head/scope.py`의 `dev_zone` 하나다.
- **넣는 길 셋:** 주제 정리와 정리 시간의 표시(`auto`), 헤드 `note`의 `dev`(`note`), 헤드 도구 `zone`(`put`). 어느 길이든 `dev_zone`이 같은 규칙으로 본다.
- **팀장의 읽기:** 팀장의 도구 호출 → `studio/devroom` → `JobService` → `studio/development/lead_reads.py` → `head/dev_knowledge.py`(구역 안 기억) 또는 `studio/development/material.py`(문서·코드·바뀐 부분·계획·대화·보고).
- **연결:** 개발실이 확인한 "어느 대화가 HEJO 개발의 팀장 대화인지, 관제실의 어느 글이 지시로 나갔는지"(`JobService.zone_links`)를 조립(`runtime.py`)이 `Scope.dev_links`에 넣어 준다. 헤드 모듈은 개발실을 import하지 않는다.
- **거둔 뒤:** `engine.py`가 팀장에게 글을 보내기 전마다 건넨 것(`decisions.given`)을 다시 판정하고, 거둔 것이 있으면 새 열쇠(`<topic_sessions.id>:<횟수>`)로 새 Hermes 세션을 연다. 횟수는 `meta`의 `session_rotated.<topic_sessions.id>`.

## 4. 더한 것과 뺀 것
더한 것
- 새 모듈 셋: `head/dev_knowledge.py`(300줄), `studio/development/material.py`(977줄), `studio/development/lead_reads.py`(329줄).
- `hejo_devroom`의 op 둘(`knowledge`, `material`), `hejo_head`의 동작 `zone`과 `note`의 `dev`, 헤드 `index`의 구역 행.
- 저장: `head_memory.zone` 열과 부분 색인 `head_memory_zone_out`, `studio_jobs.decisions`의 `links`·`read`·`given`, `meta`의 `session_rotated.*`. 스키마 번호는 그대로다.
- `studio/development/git.py`의 읽기 다섯(`commits`·`tree`·`blobs`·`grep`·`diff`), `PaseoConnector.timeline`의 `full`, `ServiceChat.talk`.
- 호환 검사 `--devroom-profile`에 확인 9줄(`scripts/hermes/compat_devroom.py`).
- 분량: 제품 코드 +2632/-119, 시험 +5066/-13, 호환 검사 +983/-34.

뺀 것: 없다. 기존 op의 인자·결과·가림, 팀장 `read`의 2000자, 연결부와 개발 화면의 20000자는 그대로다.

## 5. 설계와 달라진 점
이름과 모양
- `JobService.dev_links()` → `zone_links()`. `views.dev_links`와 이름이 겹쳐서다. `DevLinks.head_messages`는 `{관제실 글 → 팀장 대화 주제}` 사전이다. 받는 자리로 `Scope.dev_links`와 `Scope.links()`를 더했다.
- 읽기를 작업 행에 잇는 코드를 `jobs.py`에 넣지 않고 새 파일 `lead_reads.py`로 뺐다(`jobs.py`가 이미 4000줄을 넘는다).
- 항목에 `by`(쓴 이 목록, 값 `system`·`unknown` 추가), `state`의 `archived`, `read`의 `conflicts`를 더했다. 계약에 반영했다.

판정
- `source_gone`: `messages.cleared`는 "지워짐"이 아니라 허락 도장이었다. 그래서 출처 범위의 첫 글이나 끝 글 행이 없을 때, 또는 사용자 글이 `cleared`일 때로 정했다.
- 찾기의 순위에서 BM25와 사용 횟수를 뺐다. 구역 밖 기억이 순위를 바꾸면 K-2를 어긴다. 맞은 낱말 수와 고친 시각만 본다.
- `source`의 관제실 답은 안내 문장과 날짜뿐이다. 계획서 185줄의 "그 지시가 팀장 대화에 남긴 기록의 참조"는 K-4·K-15의 정답에 맞춰 넣지 않았다.
- 글은 조각마다가 아니라 **전체를 가린 뒤에** 나눈다. 조각 경계에 걸친 값이 새지 않게 하려는 것이다.

시험
- K-12의 "409"는 실제로는 `NO_LEAD_JOB` 문장으로 온다.
- K-18 ⑥은 권고 R5대로 기존 행을 두는 재요약(`Consolidator._resummarize_topic` → `summarizer.apply(full)`)으로 시험했다. `worker._rebuild_topic`은 행을 지우고 새 번호로 만들어 `ref`가 달라지는 것이 정상이다.
- K-18 ②(출처 순서만 바뀜)를 만드는 실제 쓰는 길이 없어 `mem.update(sources=…)`로 직접 만들었다. K-5 다(글 하나 지움)도 제품 경로가 없어 행 삭제로 만들었다.
- K-14(실제 Hermes의 도구 목록)의 기준을 고쳤다. 9절에 적었다.

동작
- `note`의 `dev`는 그 지시가 연결(`links`)에 들어간 뒤에만 참이 된다. 헤드가 지시를 먼저 보내야 한다.
- `note` 길로 넣은 항목은 고쳐 쓰면 거둔 것이 되어 팀장 세션이 바뀐다. 구역 안 요약도 글을 다시 쓰면 표시가 다시 있어야 남는다.
- 헤드에게 말로 한 푸시(`dev_ship`)의 글은 `links`에 넣지 않는다. 이 기능 전에 맡긴 개발에는 `links`가 없다.
- 짝이 아니고 아직 발주하지 않은 개발에서는 `material`이 구조 문서와 코드는 주지만 팀장 대화의 글은 주지 않는다.
- `decisions.read`에 `knowledge`로 읽은 곳도 적는다.
- 새 세션에 앞 대화를 다시 보내지 않는다. 헤드 알림은 짝인 작업에만 간다.

통합하며 더한 것(갈래 밖)
- 주제나 프로젝트를 지우면 `session_rotated.*`도 지운다(`engine.forget_rotated`, `service.py` 두 줄, 시험 `test_ac4_projects_topics.py`).
- `near_out` 질의가 3000건에서 1.2초 걸려 부분 색인을 더했다(0.306초 → 0.054초).
- `HEAD_GUIDE_GEN` 12 → 13과 헤드 안내문(`head/recall.py`). 안내문 줄 수 한도(35줄) 때문에 줄을 늘리지 않고 기존 줄에 이었다.
- `scripts/hermes/README.md`와 `check-compat.sh` 주석의 `--devroom-profile` 설명.

## 6. 임시 코드와 덧댄 곳
- 임시 코드와 기능 스위치는 없다.
- 덧댄 곳 하나: `material.py`의 가림이 `head/screen.py`의 내부 이름(`_PREFIXED_TOKEN`, `_B64`, `_HEX`, `_RRN`, `_CARD`, `_b64_sub`)을 가져다 쓴다. 헤드 가림의 규칙이 바뀌면 함께 봐야 한다.
- 개발실이 헤드 패키지를 import하게 됐다(`DevLinks`, `screen`, `Refused`). 전에는 없던 방향이다. `hejo_app.head`를 불러오면 패키지 전체가 올라온다.

## 7. 변경 성격
새 기능(읽기 전용 op 둘과 헤드 동작 하나), 저장 값 추가(열 하나·색인 하나·JSON 칸 셋·meta 키), 기존 동작 변경 하나(팀장에게 건넨 기억을 거두면 그 팀장 대화의 Hermes 세션이 바뀜). 기존 DB는 열 유무를 보고 열을 더하며 옛 코드는 새 열과 칸을 읽지 않는다.

## 8. 시험과 mutation check
- 수락 기준: AC-1·1c·1d·1e·1g·2·3·4·4b·4c·4d는 `tests/studio/test_lead_material.py`(64개)와 `tests/studio/paseo/test_timeline_full.py`(5개), AC-15는 `tests/studio/test_devroom.py`, AC-1b·AC-1f는 호환 검사.
- 경계 시험: K-1~K-9, K-11~K-18은 플러그인 시험(`tests/head/test_dev_knowledge.py`, `test_scope.py`, `test_tool.py`, `test_consolidate.py`, `test_worker.py`, `test_summarizer.py`, `test_memory_store.py`, 실제 조립을 이은 `tests/test_lead_knowledge.py` 15개). K-10·K-10b·K-10c와 K-14의 도구 목록은 호환 검사.
- 기대값을 고친 기존 시험 넷: `test_devroom.py`의 op 목록, `test_head_link.py`의 `decisions` 칸(`{"told"}` → `{"told","links"}`), `test_tool_dev.py`의 스키마 칸과 `HEAD_GUIDE_GEN`, `test_memory_store.py`의 옛 DB 흉내에 색인 지우기 한 줄. 모두 계약이 바뀐 값이다.
- mutation check: 갈래마다 구현을 일부러 틀리게 해 시험이 떨어지는지 봤다. ZONE 5건, MAT 10건, WRITE 9건, KNOW 14건, ROOM 9건, 통합 2건(`forget_rotated` 호출 둘을 각각 빼면 시험이 떨어짐). 모두 떨어졌다.

## 9. 실행한 검증
이 대화가 최종 코드로 직접 돌린 것

| 명령 | 결과 | 비고 |
| --- | --- | --- |
| `bash scripts/test-plugin.sh` (2회차, 최종 코드) | **통과**: 통과 10631 · 실패 0 · 건너뜀 559, 종료 0 | 시험용 컴퓨터에서 돌림 |
| `bash scripts/test-plugin.sh` (1회차) | **실패 1**: 통과 10630 · 실패 1 · 건너뜀 559, 종료 1 | 시험용 컴퓨터에서 돌림. 아래 "간헐 실패" |
| `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7 --devroom-profile` | **통과**: `RESULT PASS (실패 0개)`, 종료 0 | Hermes `364f6582025d`, 임시 홈·가짜 모델 |
| `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7` (기본) | **실패 2**, 종료 1 | 아래 "기본 호환 검사" |
| `bash scripts/hermes/test-check-compat.sh` | 통과, 종료 0 | |
| `python3 -IB scripts/hermes/test_devroom_compat.py` | 17개 통과 | |
| `bash scripts/check-private.sh` | 종료 0(파일 3278개) | 이 작업 폴더에 `.private-patterns`가 없어 로컬 개인 패턴은 적용되지 않음 |
| `bash scripts/check-private.sh --self-test` | 종료 0 | |
| `bash scripts/check-private.sh --history` | 종료 0 | 기능 커밋 뒤에 돌림. 로컬 개인 패턴은 적용되지 않음 |
| `python3 -I scripts/check-examples.py` | `checked 579 examples`, 종료 0 | |

**간헐 실패(1회차).** `tests/test_secure_input_default_screen.py::test_direct_input_hands_off_existing_tab[결제해-keypad-True]`. 보안 입력의 IPC 연결(`ipc_connect`·`ipc_accept`)이 실패한 것이고 이번 변경과 닿는 코드가 아니다. 그 시험을 네 개씩 동시에 12번 돌려 견줬다: 이 브랜치 48번 중 5번, 변경 전 main(`7f982ee3`) 48번 중 6번 실패, 증상이 같다. 원인은 찾지 않았고 고치지 않았다.

**기본 호환 검사의 실패 2건.** `관리: 직원 기본 모델(profiles.configure, 비싼 모델 확인): HTTP 502`와 `plugins validate 종료 1: 실패 1건`. 변경 전 main(`7f982ee3`)에서 같은 명령을 돌려도 같은 2건이 난다. 이번 변경이 만든 것은 아니지만 **전체 호환 검사는 통과가 아니다.** 원인은 찾지 않았다.

**호환 검사의 관측(실제 Hermes v1.0.7, 가짜 모델)**

| 항목 | 결과 | 값 |
| --- | --- | --- |
| AC-1b 전문 이어 읽기 | 통과 | 조각 2·3개, 25004·48032자. 이은 글의 해시가 같고 잘린 표시 없음 |
| AC-1f 알림 차례의 기억 | 통과 | 새 개발의 첫 요청에 보임 |
| K-10 처음부터 막힌 것 | 통과 | 검토에서 `hejo_devroom`·`read_file`·`terminal` 실행 안 됨, 기억 도구는 됨, 구역 밖 표식 0개(요청 77개) |
| K-10b 건넨 뒤 거둠(빼기, 관리 끔) | 통과 | 거둔 뒤 요청 4개(검토 1번)에 표식 0개 |
| K-10c ① 거두기 전에 기억에 옮긴 것 | 통과, **잔존 있음** | 임시 MEMORY.md 바이트 그대로, 새 세션에 보낸 글에 0개, 헤드 알림 1번. 표식은 Hermes가 붙이는 기억 글(요청 3개)에 남음 |
| K-10c ② 도는 차례에 거둠 | 통과, **잔존 있음** | 그 차례의 다음 읽기는 거절. 표식은 돌던 차례와 그 검토의 요청 4개에 남음 |
| K-14 도구 목록 | 통과(**기준을 고침**) | 아래 |

- **K-14의 기준.** 팀장에게 `read_terminal`·`close_terminal`·`drive_preview` 같은 이름이 보인다. `terminal` 툴셋이 아니라 Hermes가 데스크톱 세션마다 설정과 관계없이 붙이는 `desktop_ui` 툴셋이다. 기준을 "file·terminal·browser·code_execution 툴셋의 이름과 헤드 전용 도구가 없음"으로 하고, 보인 화면 도구 셋(`read_terminal`·`drive_preview`·`read_window_below`)을 실제로 불러 모두 오류로 끝나는지를 더했다. 나머지 화면 도구는 불러 보지 않았다. 이름이 보이는 것만으로 실패로 본다면 K-14는 실패다.
- **대신한 것.** Paseo 세션이 없어 계획·보고 읽기는 커밋된 문서로 대신했다. 헤드의 빼기는 DB 값을 바꿔 흉내 냈다(관리 끔은 실제 REST). 대상 정책은 임시 홈의 플러그인 사본에 덧붙였다.

갈래별 처리 방식과 실제 모델: 여섯 갈래(ZONE, WRITE, KNOW, MAT, ROOM, HERM) 모두 하위 에이전트, claude-opus-5-6 · 추론 xhigh. 통합·공유 파일·전체 검사는 이 대화(claude-fable-5-2).

## 10. 미검증 범위와 남은 위험
미실행
- MT-1~4(실제 팀장 모델): 설치 뒤 헤드가 돌린다.
- `swift test --package-path apps/macos/HejoCore`와 HejoApp 시험: 앱 코드를 고치지 않아 돌리지 않았다.

미확인
- 실제 Paseo가 긴 보고를 자르는지. 자르면 보고의 전문 읽기는 미완료다.
- 운영 서버의 팀장 프로필에 어떤 툴셋이 켜져 있는지(이 대화는 실제 Hermes 홈을 읽지 않는다).
- Paseo 세션이 있어야 읽히는 계획·보고를 실제 Hermes에서 읽는 것, 헤드 도구로 하는 빼기를 실제 Hermes에서 하는 것.

남은 위험과 한계
1. **고용한 팀장의 툴셋.** 고용은 복제 원본의 툴셋을 끄지 않는다. 호환 검사에서 새로 고용한 팀장에게 file·terminal·browser·code_execution이 켜져 있었고, 검사는 그것을 끈 뒤에 K-10·K-14를 봤다. Hermes의 자동 검토는 `read_file`·`search_files`를 허용 목록에 두므로, file이 켜진 팀장의 검토는 파일을 읽을 수 있다(소스로 봤고 돌려 보지 않았다). "팀장에게 file·terminal이 없다"는 지금 운영 설정에 기대고 있다.
2. ~~섞인 항목의 한쪽 주제를 통째로 지우면 출처 행이 사라져 `mixed`가 `not_marked`로 바뀐다.~~ **닫음(2026-12-29, 아래 "병합 뒤 보완").**
3. **잔존.** 거둘 때 이미 돌던 차례, 그 차례 끝의 자동 검토, 팀장의 기억 파일에 옮겨진 글은 막지 못한다(K-10c에서 관측). 헤드에게 건수를 한 번 알릴 뿐이다.
4. `revoked`는 연결을 읽지 못하면 건넨 것을 모두 거둔 것으로 센다. 일시적인 읽기 실패에도 세션이 바뀐다(안전한 쪽).
5. 확인 실패로 한 번 바꾼 뒤 같은 항목을 다시 건넸다 거두면 알림 키가 같아 두 번째 헤드 알림이 없다.
6. Hermes가 오래된 도구 결과를 줄일 때의 알림을 따로 받지 못한다. 읽은 곳은 압축과 세션 교체 때만 비운다.
7. `search`는 가리기 전의 글에서 찾는다. 가려진 값의 낱말로 찾으면 그 항목이 결과에 나온다(값은 가려져 있다).
8. 문서의 64자리 16진수(planHash 등)는 실제 커밋이 아니면 가려진다.
9. 세션 기록은 최근 1000개까지만 읽는다(`cut`으로 표시).

## 11. 범위 밖 기술 부채
- `tests/test_secure_input_default_screen.py`의 간헐 실패(9절).
- 기본 호환 검사의 실패 2건(9절).
- `scripts/hermes/test_vault_compat.py::test_sandbox_denies_unlisted_executable`이 변경 전에도 실패한다(HERM 갈래 보고, 이 대화는 다시 돌리지 않음).
- `head/memory_store.py`의 `_DONE_MSG`가 허락 도장이 찍힌 직원 답을 헤드의 읽기와 정리에서 뺀다. 기존 결함으로 보이고 고치지 않았다.
- `jobs.py`가 4100줄을 넘는다.

## 12. 검증 역할이 봐 줬으면 하는 곳
1. `head/scope.py`의 `dev_zone`: 이유 코드의 순서와 `by`·`marked`가 있을 때와 없을 때의 차이.
2. `engine.py`의 세션 교체: `_execute`의 순서(세션을 비운 뒤 건넨 것을 지움), 끼워 넣는 글의 처리, `rotate_session`의 트랜잭션.
3. `studio/development/material.py`의 `_shield`(가림과 남김의 경계)와 `_working_file`(링크·작업 사본 밖 차단).
4. `studio/development/lead_reads.py`의 `zone_links`: 헤드의 답을 연결에 넣는 조건(전달 종류 셋 제외).
5. `head/dev_knowledge.py`의 `revoked`와 출처 참조(범위의 지문).
6. 10절 1번(팀장의 툴셋)이 이 단계의 수락을 막는지.

## 13. 검토 대상 코드 상태
- 브랜치 `feat/lead-read-base`, 커밋 넷: 구조 문서 정정(`6e73f3cf`) → 계약(`43eeb7b2`) → 계약 보완(`e58354a2`) → 기능(이 문서가 든 커밋).
- main 병합·푸시·릴리스·설치·재시작은 하지 않았다. VERSION은 그대로이고 `CHANGELOG.md`의 `[Unreleased]`에 두 줄을 더했다.
- 뒤 단계(검수·자동 시작 연동, 개발 기록)는 만들지 않았고 켜지 않았다.

## 사용자에게 물을 것
기본값대로 구현했고 아래는 정하지 않았다.

| # | 물음 | 지금(기본) | 다른 선택과 영향 | 추천 |
| --- | --- | --- | --- | --- |
| 1 | 고용한 팀장의 file·terminal·browser·code_execution 툴셋 | 제품이 끄지 않는다. 운영 설정에 맡긴다 | 고용이나 팀장 지정 때 제품이 끈다: 강제되지만 설정을 바꾸는 코드가 생기고, 팀장에게 그 도구를 주고 싶은 경우를 막는다 | 지금 팀장의 툴셋을 먼저 확인하고, 켜져 있으면 끄기. 제품 강제는 따로 결정 |
| 2 | 섞인 항목의 한쪽 주제를 지웠을 때 | **정해짐(2026-12-29): 추천대로 닫았다.** 아래 "병합 뒤 보완" | - | - |
| 3 | 관제실의 사용자 원문 | 팀장에게 주지 않는다 | 넓히려면 원문 인용보다 먼저 길을 열지 정해야 한다 | 그대로 |
| 4 | 세션 기록의 1000개보다 앞 | 읽지 않고 `cut`으로 알린다 | 앞까지 읽게 하면 연결부를 고쳐야 한다 | 그대로 |
| 5 | 관리를 껐다 켠 뒤 헤드가 뺐던 표시 | 남기지 않는다 | 남기려면 글 없는 출처 범위를 관리 끔 뒤에도 보관해야 한다 | 그대로 |
| 6 | 도구·스킬 개발의 기억 | 구역에 넣지 않는다 | 넣으려면 `other_target` 판정 하나를 바꾼다 | 그대로 |
| 7 | K-14의 기준(화면 도구 이름이 보임) | 불러도 답을 받지 못하면 통과로 봤다 | 이름이 보이는 것만으로 실패로 보면 Hermes 쪽 설정으로 풀어야 한다 | 지금 기준 |
| 8 | 다른 개발의 문서에 한 줄씩 | 고치지 않았다 | `head-coordination` 0절의 "켜는 조건", `paseo-boundary`의 "연결부 전문 선택" 접점 | 그 개발에서 반영 |
| 9 | 기본 호환 검사의 실패 2건과 간헐 실패 | 고치지 않았다(범위 밖, 변경 전부터 있음) | 따로 고치는 개발을 연다 | 따로 열기 |

합칠 때 주의: 원래 작업 폴더(main)에 커밋되지 않은 `docs/changes/lead-review/`가 있고 이 브랜치가 같은 문서를 커밋한다. 병합 전에 그 폴더를 정리해야 한다. `CHANGELOG.md`는 진행 중인 다른 개발과 같은 자리를 고친다.

## 병합 뒤 보완 (2026-12-29, 사용자 결정)
물음 2번을 추천대로 닫았다. main에 합친 뒤 별도 커밋으로 넣었다.

- **바뀐 동작:** 주제나 프로젝트를 영구 삭제하면, 지워지는 주제가 출처에 있고 지운 뒤에도 다른 주제의 출처가 남는 기억이 같은 트랜잭션에서 "뺌"(`zone = 'out'`)이 된다. 자동으로는 구역에 다시 들어가지 않고(`taken_out`) 헤드가 `zone`으로 다시 넣을 수 있다.
- **코드:** `MemoryStore.out_zone(*, topic_ids)`(`head/memory_store.py`), 부르는 곳은 `service.py`의 `delete_topic_in_transaction`과 `delete_project`. `zone`을 쓰는 곳은 여전히 `memory_store.py`뿐이다. 계약 1.9.1절 **주제를 지울 때**.
- **시험(먼저 쓰고 고치기 전 실패를 확인함):** 다섯 개. 고치기 전에는 M13의 `zone`이 비어 있고 자동 길이 받아들였다(`('', None) == ('out', 'taken_out')` 실패). 두 호출을 각각 빼면 시험이 떨어진다.
- 구현은 하위 에이전트(claude-opus-5-6 · xhigh), 계약·문서·`types.py` 선언과 통합은 이 대화.

이 규칙의 부작용(정한 대로 동작하는 것이고 고치지 않았다)
1. 헤드가 다시 넣으면 본문이 그대로 팀장에게 보인다. 본문에는 지운 주제의 내용이 남아 있다.
2. 새로 "뺌"이 된 기억과 종류가 같고 출처가 겹치는 미분류 기억은 자동 길이 막힌다(`near_out`). 이미 구역 안인 기억과 헤드의 넣기는 영향이 없다.
3. 여러 개발의 대화에 걸친 정상 결정도, 그 가운데 한 대화를 지우면 "뺌"이 된다. 전에는 `changed`로 빠졌다가 다시 표시되면 돌아왔다.
4. 프로젝트 요약은 출처가 여러 주제라 주제 하나를 지우면 "뺌"이 되고, 정리 시간이 요약을 새로 써도 헤드가 다시 넣기 전에는 그대로다(코드로 확인, 돌려 보지 않음).
5. 이 규칙 전에 지운 주제에는 소급하지 않는다.

## 병합 뒤 검증 지적 보완 (2026-12-29)
main에 합친 뒤 다른 모델의 독립 검증이 낸 "꼭 고칠 것" 가운데 이 개발에 걸린 일곱(나1~나7)을 고쳤다. 지적마다 실패하는 시험을 먼저 썼다. 구현은 하위 에이전트(claude-opus-5-6 · xhigh), 통합은 이 대화.

| 지적 | 바뀐 동작 | 판정 자리 |
| --- | --- | --- |
| 나1 | 출처 범위 안에 헤드 관리 밖의 글이 하나라도 있으면 그 기억은 구역 밖(`unmanaged`)이다. 이미 저장된 출처에도 적용된다. 팀장 대화의 새 출처는 관리 밖 글을 뺀 범위로 나눠 적는다 | `Scope.dev_zone`, `Summarizer._sources` |
| 나2 | 비밀 값 판정이 API 경로·긴 이름의 보존보다 먼저다. 경로는 남고 그 안의 값만 가린다 | `material._shield` |
| 나3 | 바뀐 부분의 줄은 양쪽 파일 전문을 가린 결과에서 꺼낸다. 전문과 맞지 않으면 `unavailable` | `material._patched` |
| 나4 | 작업 사본의 계획은 HEAD가 읽을 커밋일 때만 연다. 아니면 커밋된 글만 읽는다 | `Material._plan` |
| 나5 | 이어 읽기 `from`·`next`와 읽은 곳의 기준이 가린 뒤의 글이다. 가린 결과가 달라지면 `restart` | `material._Page.mark` |
| 나6 | 팀장의 찾기는 가린 줄과 본문에 남은 낱말만 센다. 키워드에만 있는 말로는 찾지 못한다 | `DevKnowledge.search`, `search.recount` |
| 나7 | 헤드와 개발팀장은 한 직원이 함께 맡지 못한다(409 `role_conflict`). 이미 겸임인 서버에서도 팀장 대화에는 헤드 블록과 `hejo_head`가 들어가지 않는다 | `Service.refuse_head_and_lead`, `Scope.is_head` |

알고 남긴 것
- 전에 한 범위로 저장된 팀장 대화의 기억은, 범위에 관리 밖 글이 끼어 있으면 그 주제를 다시 정리해야 구역에 돌아온다.
- `material`의 `talk`(팀장 대화 원문)은 관리 여부를 보지 않는다. 관리를 끈 팀장이 자기 대화를 읽지 못하게 되는 문제가 있어 정하지 않았다.
- `/`가 든 표준 base64 값이 API 경로 안에서 짧게 쪼개지면 일부가 남을 수 있다.
- 겸임이던 팀장의 Hermes 세션에 이미 들어간 헤드 기억은 맥락에 남는다(세션을 바꾸는 처리는 넣지 않았다).
- 맥 개발실의 팀장 지정 화면은 겸임 거절(409)을 "작업 상태가 바뀌었어요"로 보인다.

## 재검증 지적 보완 (2026-12-29, 2회차)
같은 검증이 위 보완을 다시 보고 낸 "꼭 고칠 것" 가운데 이 개발에 걸린 넷(나1·나2·나7과 나4의 남은 틈)을 고쳤다. 지적마다 실패하는 시험을 먼저 썼다. 구현은 하위 에이전트(claude-opus-5-6 · xhigh), 통합은 이 대화. 위 "알고 남긴 것"의 둘째·셋째·넷째 줄은 이 절이 대신한다.

| 지적 | 바뀐 동작 | 판정 자리 |
| --- | --- | --- |
| 나1 | `material`의 팀장 대화에서 팀장이 쓴 글과 직접 받은 글은 그대로 주고, 다른 직원의 글은 관리 밖이거나 개인 자료를 참고했으면 목록·검색·본문을 만들기 전에 뺀다. 구역(`dev_zone`)과 같은 판정이다 | `Scope._withheld_fn`, `Scope.lead_texts`, `LeadReads._talk` |
| 나2 | `/`가 든 base64 값은 칸으로 나누기 전에 이어진 채로 본다. API 경로와 커밋 해시는 계속 보인다 | `material._shield`의 `joined` |
| 나4 | 읽을 커밋이나 작업 사본의 HEAD를 확인하지 못하면 같다고 보지 않고 커밋된 글만 읽는다 | `Material._plan` |
| 나7 | 겸임이던 팀장의 Hermes 세션에 헤드 안내·목차·기억을 건넨 기록이 있으면 첫 전달 전에 세션을 한 번 바꾼다. 재시작해도 한 번이다. 두 역할의 동시 지정은 저장하는 트랜잭션 안에서 상대 역할을 다시 본다 | `Engine._withdrawn`, `MemoryStore.head_text_in`, `Service.refuse_head_and_lead` |

알고 남긴 것
- 일반 채팅의 맥락 붙이기(`context_attach.plan_context`, 계약 9.3절)는 같은 주제의 다른 직원 글을 관리 여부와 관계없이 팀장 차례에 붙인다. 시험 과제의 답도 거르지 않고 팀장에게 간다. 이번 지적의 범위(팀장의 읽기) 밖이라 바꾸지 않았고 사용자 결정이 필요하다.
- 뺀 글의 번호는 비어 보여 사이에 글이 있었다는 것은 알 수 있다. 이미 팀장의 세션에 들어간 원문은 남는다. 수신자가 적히지 않은 옛 사용자 글은 빠진다.
- 숫자·대문자·소문자 가운데 한 가지가 없는 값은 경로 안에서 남는다(고정 씨앗 표본 2,000개마다 16바이트 18개, 24바이트 5개, 32바이트 1개). 넓히면 평범한 파일 경로가 가려져 넓히지 않았다. 값의 처음이나 끝 칸이 소문자 낱말로 보이면 그 칸만 남는다(약 1%).
- 세션을 바꾸기 전에 Hermes가 옛 세션에서 스스로 시작한 차례는 막지 않는다. 팀장의 Hermes 기억 파일에 이미 옮겨진 글은 남을 수 있다. 첫 이벤트 전에 끊긴 전달은 건넨 기록이 없어 세지 못한다.

## 재검증 지적 보완 (2026-12-29, 3회차)
같은 검증이 세 번째로 보고 낸 것 가운데 이 개발에 걸린 것은 둘이다. 새 지적 하나(시험 과제 답의 중계)는 고쳤고, 나2의 남은 틈은 고치지 않고 알려진 한계로 적었다(사용자 결정 2026-12-29). 구현은 하위 에이전트(claude-opus-5-6 · xhigh), 통합은 이 대화. 2회차 "알고 남긴 것"의 첫째 줄 가운데 시험 과제 부분과 셋째 줄은 이 절이 대신한다.

| 지적 | 바뀐 동작 | 판정 자리 |
| --- | --- | --- |
| 시험 과제 답의 중계 | 시험 과제의 답은 주제 전체가 아니라 보낸 글의 전달로 찾는다. 그 글에 이어진 수혜 직원의 답만 팀장에게 가고, 연결이나 보호 상태를 확인하지 못하면 보내지 않는다. 답한 세션이 개인 자료를 읽었으면 보내지 않는다 | `JobService._trial_events`, `ServiceChat.answers`, `Scope.private_answers` |
| 나2(고치지 않음) | 가림 코드는 그대로다. 계약 **읽기의 가림**에 한계를 적고, `test_lead_material_values.py`가 빼는 값과 그 이유를 설명에 적었다. 남는 수는 `test_the_values_left_out_do_stay_in_the_path`가 센다 | — |

알려진 한계와 알고 남긴 것
- 이름 없이 경로에 섞인 무작위 값은 글자 모양으로 짐작하므로, 대문자·소문자·숫자 가운데 하나가 없거나 낱말처럼 보이면 통째로 남는다. `57b0b2ac`에서 씨앗 `20261229`로 길이별 2만 개를 만들어 `/`가 든 표본을 재면 16바이트 194/5637, 24바이트 49/7831, 32바이트 9/9733이다. 이 가림은 비밀 값을 문서나 보고에 적어도 된다는 보장이 아니다.
- 수혜 직원의 헤드 관리가 꺼져 있는 것만으로는 시험 과제의 답을 막지 않는다(전과 같다). 보내지 않은 답은 따로 알리지 않고, 앱의 제안 카드 문구는 그대로다.
- 답하는 중에 사용자가 끼워 넣은 글이 있으면 두 글의 답이 한 글로 합쳐져 그대로 간다. 수혜 직원이 다른 질문을 받은 뒤에 온 후속 답은 시험 과제의 것이어도 가지 않는다.
- 이전 판이 보낸 시험 과제는 보낸 쪽 id의 기록이 남은 24시간 안에만 답을 잇는다. 그 뒤에 온 답은 보내지 않는다.
- 완료된 작업에서 받아들인 시험 과제의 답은 전부터 팀장에게 가지 않는다(이번에 찾았고 고치지 않았다).
- 일반 채팅의 맥락 붙이기는 이번에도 바꾸지 않았다.
