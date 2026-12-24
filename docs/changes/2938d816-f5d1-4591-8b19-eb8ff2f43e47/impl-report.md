# [구현 결과: 2938d816 / 미병합 9개 브랜치 통합과 HEJO 0.8.14 릴리스 준비]

- 계획: [handoff.md](handoff.md). 계획 검토: [plan-review.md](plan-review.md). 브랜치 조사: [branch-audit.md](branch-audit.md).
- 통합 브랜치: `hejo/integrate-0814`(원격 `main` `23c24826cdd4d32303aa97b7ddade85a6e56c7b3` 기준).
- 전체 점검을 돌린 커밋: `952db1a46cd6627444e9980ace8c2aabb0dbf60b`. 이 문서를 더한 커밋은 그 뒤의 문서 커밋이며, 둘 사이의 차이는 8절에 적는다.
- 진행 방식은 병렬개발이다. 이 문서의 점검은 자체 점검이며, 독립 검증(AT-15)의 판정은 [verdict.md](verdict.md)에 따로 적는다.

## 1. 한 일

원격 `main`에 없던 브랜치 아홉 개를 `git merge --no-ff`로 한 번씩 차례로 합쳤다. 충돌은 양쪽 의도를 모두 남겨 풀었고, 한쪽을 통째로 고르는 방법·rebase·cherry-pick·squash는 쓰지 않았다. 합친 뒤 브랜치끼리 어긋난 곳을 맞추고, 영역별 읽기 검토의 지적을 고쳤다.

| 차례 | 병합 커밋 | 브랜치(끝 커밋) | 손으로 맞춘 파일 수 |
| --- | --- | --- | --- |
| M1 | `ec1d6221` | `hejo/latest-button`(`7ac302b0`) | 0 |
| M2 | `25b488a3` | `hejo/window-order`(`9b6d4643`) | 1 |
| M3 | `8b907c75` | `hejo/smooth-answer-text`(`7e15db33`) | 4 |
| M4 | `00c15206` | `hejo/skill-catalog`(`9c2b12d7`) | 1 |
| M5 | `ae82b4f5` | `hejo/webapp-light`(`763273d4`) | 7 |
| M6 | `2b826d16` | `hejo/chat-order-instant`(`e0a133d9`) | 19 |
| M7 | `fff5f42d` | `hejo/approval-delivery`(`9cf73fe1`) | 26 |
| M8 | `8c9f4c69` | `hejo/preview-actions`(`6058b091`) | 21 |
| M9 | `72286f9b` | `hejo/head-voice-ticket`(`48bae025`) | 40 |

'손으로 맞춘 파일'은 `git show --cc --name-only <병합 커밋>`이 내는 파일, 곧 병합 결과가 두 부모 어느 쪽과도 다른 파일이다. 파일 이름은 같은 명령으로 볼 수 있고, 병합 커밋의 메시지에 맞춘 내용이 적혀 있다.

병합 뒤의 커밋(차례대로):

| 커밋 | 내용 |
| --- | --- |
| `660590c5` | `contract:` 계약 15절 변경 기록에 M5(아이폰 웹앱 알림·음성 통화·보안 입력) 한 줄을 더했다. M5 브랜치가 본문 규칙과 예시만 넣고 기록 줄을 빠뜨렸기 때문이다. 본문 규칙·예시·경로는 그대로다 |
| `71c530db` | 브랜치 사이의 어긋남을 맞췄다(2절) |
| `33db59b5` | 작업 문서(계획, 계획 검토, 브랜치 조사) |
| `40587b45` | 영역별 검토의 지적을 고쳤다(3절) |
| `3c9b5b47` | 위 수정을 다시 검토해 나온 지적을 고쳤다(3절) |
| `952db1a4` | 전체 점검에서 실패한 두 곳을 고쳤다(5절) |

## 2. 합친 뒤 맞춘 것(`71c530db`)

| 곳 | 어긋남 | 맞춘 내용 |
| --- | --- | --- |
| `BrowserPreviewHistory` | M8은 살아 있는 답을 `seq` 순서로 두는데, M6부터 `seq`는 답하는 중에 커질 수 있다(P10). 자동 후속 답과 일반 답이 함께 쓰는 중일 때 순서가 뒤집힐 수 있었다 | 순서를 `(createdAt, seq)`로 정한다. 시험 `movedReplyKeepsItsPlace` |
| `TerminalModel.attachBrowserPhoto` | 방금 붙인 사진 칩을 이름으로 찾아, 같은 이름의 칩이 이미 있으면 옛 칩을 집을 수 있었다 | `uploadOrdinary`가 붙인 칩 id를 돌려주고 그 id로 찾는다. 시험 `ac07_returnedPhotoIsNotTakenForTheNewOne` |
| 큰 화면의 한마디 보내기 | 첫 전송이 실패한 뒤 헤드가 답을 시작하면 재시도가 새 번호로 나가 두 번 저장될 수 있었다 | 같은 글의 재시도는 같은 번호를 쓴다. 시험 `noteRetryReusesNumberWhenHeadStarts` |
| `ChatView.MessageRowKey` | M9가 `Member`에 `replyCount`를 더해, 답이 끝날 때마다 모든 행의 키가 달라져 전부 다시 그렸다 | 키 비교에서 `replyCount`만 뺀다. 시험 `MessageRowKeyTests` |
| 쓰는 중 표시(`WorkLine`, `FlightGate`) | 화면 밖 행의 쓰는 중 움직임이 계속 돌았다(P8의 `isRowVisible`) | 화면 밖이면 쉰다. 시험 `hiddenRowRestsOnlyWhileWriting` |
| 웹앱 사진 이름표 | M8의 부탁한 결과 사진이 웹앱에서 '검색 결과 화면 결과 화면.jpg'로 읽혔다 | 맥과 같은 규칙('결과 화면', '검색 결과 화면')으로 가른다. `chatrow.test.mjs` |
| 웹앱 브라우저 단계 | 보안 입력 단계(`browser_type`, `browser_vault`)의 설명이 웹앱에 그대로 보였다 | 맥과 같이 설명을 숨긴다 |
| 창 시험 | `.memoryPhotos()`가 빠진 시험이 있었다(P7) | 보충했다 |
| 문서 | `docs/ARCHITECTURE.md`, `plugin/README.md`의 저장 목록에 새 표·파일이 빠져 있었다 | 더했다 |
| 서버 시험 | 직원 단위 허용이 결제 요청에 닿지 않는다는 시험이 없었다 | `test_agent_wide_grant_never_covers_a_payment` |

## 3. 읽기 검토의 지적과 처분

통합 담당이 띄운 읽기 전용 검토(자체 점검의 일부)가 영역 여덟 개를 보았다. 채팅 목록, 계약, 미리보기 창, 서버·헤드, 창·알림 영역은 지적이 없었다.

| 지적 | 처분 |
| --- | --- |
| 큰 화면을 닫아도 한마디 재시도 번호가 남아, 다음에 같은 글을 보내면 옛 번호가 나간다 | 고침(`40587b45`). 창을 닫거나 연결을 멈추면 번호를 버린다. 늦게 온 성공이 새 번호를 지우지 않게 했다(`3c9b5b47`). 시험 `noteAfterLostOneUsesNewNumber` |
| 웹앱이 맥의 브라우저 단계 가리기 규칙 가운데 일부만 옮겼다 | 고침(`40587b45`). 맥의 규칙 다섯 개를 같은 뜻으로 옮겼다(`browserSummary`) |
| 웹앱에서 긴 답 도중 끼어든 내 글이 화면 밖에 놓인다 | 고침(`40587b45`, `3c9b5b47`). 끼어든 글을 위쪽에 맞추고, 화면이 커지면 따라가기로 돌아가며, 손가락이 닿은 동안에는 옮기지 않는다. 시험 `plugin/tests/webapp/chat.test.mjs` |
| 웹앱에서 '이 직원은 항상'으로 자동 허락될 때 배너와 카드가 잠깐 뜬다 | 고치지 않음. 6절 알려진 한계 |
| `noteAfterLostOneUsesNewNumber`가 실제 화면 연결(창 → 초안)을 지나지 않는다 | 고치지 않음. 6절 |

## 4. 수락 시험 결과

모두 통합 작업 사본의 깨끗한 작업 트리에서 커밋 `952db1a46cd6627444e9980ace8c2aabb0dbf60b`로 돌렸다(시작과 끝의 `git status --porcelain`이 비어 있고 HEAD가 같다). 로그는 저장소 밖 `hejo-logs/integrate-0814/final4/`에 있고, `summary.txt`에 명령별 종료 코드가 있다. 화면이 필요 없는 AT-05·AT-06은 시험용 컴퓨터 도구로, 창·브라우저 시험은 서버에서 돌렸다.

| ID | 명령 | 종료 | 결과 | 로그 |
| --- | --- | --- | --- | --- |
| AT-01 | 아홉 끝 커밋마다 `git merge-base --is-ancestor <끝> HEAD` | 0 | 아홉 모두 조상 | `at01-ancestors.log` |
| AT-02 | 계획 8절의 충돌 표식 검색 | 1 | 찾은 것 없음(종료 1이 합격) | `at02-markers.log` |
| AT-03 | 줄 대조 스크립트(브랜치별 두 방향) | 0 | 통합본에 없는 줄 190, 되살아난 줄 3. 모두 분류함(아래) | `at03-lines.log`, `line-audit/` |
| AT-04 | `bash scripts/test-app.sh` | 1 | 3,929개 중 실패 1(`GatePresentationTests.restingProjectHasNoColor`). 같은 커밋에서 다시 돌린 결과는 표 아래 | `at04-app.log` |
| AT-05 | `swift test --disable-sandbox --package-path apps/macos/HejoCore` | 0 | 526개 통과 | `at05-core.log` |
| AT-06 | `bash scripts/test-plugin.sh` | 0 | 통과 7,780, 실패 0, 건너뜀 465(브라우저가 필요한 시험. AT-07에서 브라우저를 지정해 따로 돌림) | `at06-plugin.log` |
| AT-07 | `node --test plugin/tests/webapp/*.test.mjs` | 0 | 677개 통과 | `at07-node.log` |
| AT-07 | 브라우저 시험(`HEJO_TEST_BROWSER` 지정, `test_webapp_smooth.py` 제외). `test_webapp_light.py`는 세 묶음으로 나눔 | 0 | 154 + 64 + 130 = 348개 통과, 나머지 파일 775개 통과 | `at07-browser-light-0..2.log`, `at07-browser-rest.log` |
| AT-07 | `bash scripts/webapp/check-webkit.sh` | 0 | 통과 | `at07-webkit.log` |
| AT-07b | `test_webapp_smooth.py`만 따로 | 1 | 14건 중 6건 실패. M5 기록(6건)과 같다. **미충족(환경 한계)** 으로 보고한다 | `at07b-smooth.log` |
| AT-08 | `bash scripts/test-voice.sh` | 0 | 통과 | `at08-voice.log` |
| AT-08 | `scripts/hermes`의 `test-*.sh` | 0 | 통과 | `at08-hermes-sh.log` |
| AT-08 | `scripts/hermes`·`scripts/package`·`scripts/plugin-tests` pytest | 0 | 299개 통과, 1개 제외(`test_sandbox_denies_unlisted_executable`). 이 시험은 사용자 폴더 아래 가상 환경의 파이썬으로 돌리면 실패한다(시험의 실행 제한이 사용자 폴더 읽기를 막는다). 시험과 대상 코드는 원격 `main`과 같다. 그래서 그 파일은 아래 줄처럼 시스템 `python3`로 따로 돌렸다 | `at08-pytest.log` |
| AT-08 | `python3 scripts/hermes/test_vault_compat.py` | 0 | 24개 통과(위에서 뺀 시험 포함) | `at08-vault-compat.log` |
| AT-09 | `python3 -I scripts/check-examples.py` | 0 | `checked 512 examples`, 실제 파일 512개(JSON 511 + `events.sse` 1) | `at09-examples.log` |
| AT-10 | 계약 개수 대조 | - | 아래 표. 계획 P2의 M9 뒤 기대값과 모두 같다 | AT-05·AT-06 로그 |
| AT-11 | 약속 P1~P14 | - | 아래와 [promise-checks.md](promise-checks.md) | - |
| AT-12 | `bash scripts/check-private.sh`, `--self-test`, `--history` | 0 | 셋 모두 통과 | `at12-private.log` |
| AT-13 | `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.7`와 모드 여덟 | 아래 | 기본·`agent-tools`는 알려진 두 건만 실패, 나머지 일곱은 실패 0 | `compat/` |
| (추가) | `tests/acceptance/*.py`(계획 범위 밖) | 1 | 45개 중 실패 2. 둘 다 원격 `main`에서도 실패한다(5절) | `at07-acceptance.log` |

**AT-04 다시 돌림.** 첫 실행에서 `GatePresentationTests.restingProjectHasNoColor` 한 건이 실패했다(두 그림의 화소가 같아야 한다는 단정). 그 시험만 다섯 번 돌려 모두 통과했고, 같은 커밋 `952db1a4`에서 코드를 바꾸지 않고 전체를 다시 돌려 **종료 0, 3,929개 모두 통과**했다(`at04-app-rerun.log`, `summary-rerun.txt`, 끝난 뒤 작업 트리 깨끗함). AT-04의 합격 근거는 이 재실행이다. 자세한 내용은 5절에 있다.

**AT-13 모드별 결과(Hermes v1.0.7).**

| 모드 | 결과 |
| --- | --- |
| 기본 | 실패 2: 직원 기본 모델(`profiles.configure`) HTTP 502, `plugins validate` 종료 1. 둘 다 원격 `main`에서 알려진 실패다 |
| `agent-tools` | 같은 두 건 |
| `vault`, `vault-rpc-only`, `bridge-events`, `devroom-profile`, `learning`, `skills`, `follow-up` | 실패 0 |

**AT-10 계약 개수.**

| 경로 표 행 | HTTP 예시 | HejoCore `pluginCases` | `plugin/` 파일 | 이벤트 예시 | 이벤트 변형 | 전체 예시 | 표 밖 확장 경로 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 117 | 428 | 420 | 446 | 17 | 7 | 512 | 11 |

**AT-03 분류.** 통합본에 글자 그대로 없는 줄 190개와 되살아난 줄 3개는 모두 아래 가운데 하나다.
- 아홉 병합에서 생긴 것(없는 줄 147, 되살아난 줄 2): 병합 사유와 계획의 약속(P2·P5·P7·P8·P9 등)으로 분류했다. 묶음별 이유는 [at03-classification.md](at03-classification.md)에 있다. 줄 목록은 로그의 `line-audit/<브랜치>.json`이다.
- 병합 뒤 커밋에서 생긴 것(없는 줄 43, 되살아난 줄 1). 모두 2·3절의 수정이 브랜치의 줄을 바꾼 것이다.

| 브랜치 | 파일 | 줄 수 | 이유 |
| --- | --- | --- | --- |
| M8 | `BrowserPreviewHistory.swift` | 8 | 순서를 `(createdAt, seq)`로 바꿈(`71c530db`) |
| M8 | `BrowserPreviewHistoryTests.swift` | 1(되살아남) | 위 변경의 시험이 같은 모양의 줄을 다시 씀 |
| M8 | `TerminalModel.swift` | 4 | 붙인 사진 칩을 id로 찾음(`71c530db`) |
| M8 | `BrowserPreviewWindow.swift` | 5 | 창을 닫을 때 재시도 번호를 버리는 연결(`40587b45`) |
| M8 | `BrowserPreviewRequestTests.swift` | 1 | 시험 보강으로 줄이 바뀜(`71c530db`, `40587b45`) |
| M9 | `ReplyReadTracker.swift` | 1 | 주석 한 줄에 '쓰는 중에 글이 끼어들면 뒤로 옮겨진다'를 더함(`71c530db`) |
| M3 | `ChatView.swift` | 1 | `MessageRowKey`의 `private`을 떼어 시험할 수 있게 함(`71c530db`) |
| M5 | `chat.js` | 14 | 끼어든 내 글 맞춤(`40587b45`, `3c9b5b47`) |
| M5 | `chatrow.js` | 8 | 사진 이름표와 브라우저 단계 가리기(`71c530db`, `40587b45`) |
| M5 | `plugin/README.md` | 1 | 저장 목록을 보강하며 문장이 바뀜(`71c530db`) |

**AT-11 약속 확인(요약).** 항목별 근거는 [promise-checks.md](promise-checks.md)에 있다(갈래 열 개가 `72286f9b`에서 읽거나 돌려 확인한 기록이며, 줄 번호는 그때 기준이다. '고침'은 `71c530db`에 들어갔다).

| 약속 | 확인 |
| --- | --- |
| P1 병합 방식 | 병합 커밋 아홉 개가 모두 부모 둘인 `--no-ff` 병합이고 끝 커밋이 조상이다(AT-01) |
| P2 계약 개수 | 위 표. 계획의 기대값과 같다 |
| P3 예시 필수 키 | `check-examples.py`의 두 검사가 남아 있고 통과한다(AT-09) |
| P4 계약 문서 자리 | 11.4절 번호 1~14가 하나씩이고 14번 참조가 맞다(갈래 CONTRACT) |
| P5 알림 대리자 하나 | `delegate` 대입은 `SystemServices.swift` 한 곳뿐이다(최종 커밋에서 검색) |
| P6 보고 있음 | `windowSeen` 규칙으로 맞춤(갈래 SHELL), `WindowSeenConsumersTests` 통과 |
| P7 창 시험 규칙 | `TerminalWindowController(`를 만드는 시험 파일 11개가 모두 가림을 정하고 `.memoryPhotos()`를 붙인다(`TerminalWindowOrderTests`는 M2의 가림 조작 클로저를 쓴다) |
| P8 채팅 목록 한 벌 | `"pending-"` 접두는 `ChatView.swift`의 `frontRequests` 한 줄뿐이다(최종 커밋에서 검색). 각 브랜치의 창 시험(`LatestMessageFlowTests`, `AnswerRevealWindowTests`, `InstantSendWindowTests`, `PendingDeliveryTests`, `VoiceTicketFlowTests`)이 AT-04에 들어 있다. P8-7b(미리보기 높이 항)는 원래 동작으로 남겼다(6절) |
| P9 `TerminalModel` | 갈래 MODEL이 읽어 확인하고 맞춤 |
| P10 `seq`는 커질 수 있다 | 갈래 CORE·SERVER·MODEL·PANEL이 사용처를 읽음. 미리보기 순서 한 곳을 고침(2절) |
| P11 서버의 순서 | 갈래 SERVER·HEAD가 읽고 각 브랜치의 서버 시험이 AT-06에서 통과 |
| P12 웹앱 | 갈래 WEBAPP이 읽고 M5·M6의 웹앱 시험이 AT-07에서 통과 |
| P13 아이폰 알림 규칙 | `test_push.py` 통과. 맥과의 차이는 6절 |
| P14 변경 기록 | `[Unreleased]`에 아홉 브랜치의 줄이 병합 차례로 있다. `VERSION`은 고치지 않았다 |

## 5. 흔들린 시험과 원래 있던 실패

**`InstantSendWindowTests.ac10_bottomIsKeptWhenTheVisibleHeightChanges`(시험을 고침).** 계획의 '기록에 있는 흔들림' 목록에 없던 시험이다. 숨기지 않고 적는다.
- 그 시험만 되풀이한 결과: M6 브랜치 끝(`e0a133d9`) 13번 중 실패 0, 아홉 병합 직후(`72286f9b`) 9번 중 실패 2, `3c9b5b47` 약 13번 중 실패 3.
- 실패한 단정은 마지막 줄 '새 말풍선이 통째로 보인다'였다. 진단용으로 값을 찍어 25번 돌렸더니, 처음에 말풍선이 잡히지 않은 4번 모두 0.30~0.36초 뒤에는 온전히 잡혔다. 새 말풍선이 올라오는 움직임(0.3초)이 끝나기 전에 재서 생긴 일이다. 병합으로 응답이 빨라져 전달 줄이 움직임보다 먼저 자리 잡는 경우가 생겼다.
- 제품 동작은 같다(같은 파일의 `ac03…`은 계속 통과). 시험이 같은 파일의 다른 시험처럼 움직임이 끝나기를 기다린 뒤 재도록 고쳤다(`952db1a4`). 고친 뒤 그 시험만 6번 돌려 모두 통과했다.
- 병합 뒤 달라진 시점 때문에 시험을 고친 것이므로, 계획 7절의 '기대값을 바꾸지 않는다'에서 벗어나는 곳이다. 기대값(말풍선이 통째로 보인다)은 그대로이고 재는 때만 바꿨다.

**`GatePresentationTests.restingProjectHasNoColor`(고치지 않음).** 마지막 전체 점검의 첫 실행에서 한 번 실패했다. 계획의 '기록에 있는 흔들림' 목록에 없던 시험이다.
- 쉬는 프로젝트의 칸을 두 번 그려 화소가 모두 같은지 본다. 혼자 돌리면 0.05초에 끝나는데, 실패한 전체 실행에서는 7.75초가 걸렸다.
- 시험 파일과 그리는 코드(`GatesView.swift`, `FlightGate.swift`)는 M9 브랜치 끝과 같다. `Components.swift`만 M3의 `isRowVisible` 인자 때문에 9줄 다르다.
- 그 시험만 5번 돌려 모두 통과했고, 같은 커밋에서 전체를 다시 돌려 통과했다. 직전 전체 점검(`3c9b5b47`)에서도 통과했다. 네 번의 전체 실행 가운데 한 번 실패한 것이다.
- 원인은 찾지 못했다. 컴퓨터가 바쁠 때 두 그림 사이에 시간에 따라 달라지는 것이 끼는 것으로 추측한다. 다음에도 흔들릴 수 있다.

**`plugin/tests/test_webapp_static.py::test_no_external_address`(제품 주석을 고침).** `40587b45`가 웹앱 `chatrow.js`의 정규식 옆 주석에 예시 주소를 적어 외부 주소 검사에 걸렸다. 주석을 말로 바꿨다(`952db1a4`).

**받아들임 시험 `tests/acceptance/`(계획의 AT-07 범위 밖, 추가로 돌림).**
- `browser_help_control.py::test_help_on_same_document_and_delivery[True-single]`, `[True-continuous]`: 원격 `main`에서도 같은 명령으로 실패한다. 통합으로 생긴 실패가 아니다.
- `browser_stream.py::test_scroll_safety`: `3c9b5b47` 전체 점검에서 한 번 실패했다(행 차이 3, 허용 2). 원격 `main`에서는 통과했고, 통합본에서 그 시험만 5번 돌려 모두 통과했다. 시점에 기대는 단정이며 기록에 없던 흔들림이다.

## 6. 알려진 한계(고치지 않음)

계약과 다른 곳:
- 계약 5·6·8절은 알림과 '내 답 필요'가 답할 주제(헤드가 넘긴 일은 헤드 대화)를 가리킨다고 적는다. 맥 앱은 그렇게 한다. 아이폰 웹앱은 개수와 알림 모두 대기 항목의 `topic_id`(직원 주제)를 쓴다. 계획 P13이 정한 차이이며, 맞추려면 계약 또는 웹앱을 바꿔야 해서 사용자 승인이 필요하다.

웹앱:
- '이 직원은 항상'으로 자동 허락될 때 배너와 카드가 잠깐 떴다 사라진다. 통화 중이면 그 사이의 말이 헤드에 가지 않을 수 있다.
- 주제 머리와 목록이 `waiting_on` 없이 `Topic.status`를 그대로 보인다.
- 보안 화면의 글 입력은 64자까지다(맥은 붙여넣기 2,000자).
- 손가락이 닿은 채 끼어든 글이 오면, 손을 뗄 때 맨 아래로 간다.

서버:
- `browser_type`의 입력 글이 활동 설명으로 DB에 최대 120자 저장되고 전달된다. 화면에서만 가린다(원래 동작).
- 자동 허락을 전하지 못한 뒤 멈추는 순서에서 대기 카드가 남을 수 있다(읽어서 본 추측이며 재현하지 않았다).

맥 앱:
- 따라가기 신호 `growth`에 미리보기 높이 항이 없다(P8-7b, 원래 동작. 나타나는 중에는 행 높이 증가로 따라간다).
- 직원 상태가 바뀌면 모든 행을 다시 그린다. 직원 답 행은 답 수가 바뀔 때도 다시 계산한다.
- 라이트 창의 주제 목록이 `topic.status`를 그대로 보인다.
- 앱 업데이트의 '보내지 않은 일' 판정에 큰 화면의 한마디가 들어 있지 않다.
- 큰 화면에서 글을 지웠다가 같은 문구를 다시 보내면 같은 번호가 나간다.
- 주제가 없는 알림을 눌렀을 때 창이 올라오는지는 확인하지 못했다.
- `noteAfterLostOneUsesNewNumber`는 모델만 지나고 화면 연결은 지나지 않는다.

도구·문서:
- 설치 스크립트와 README에 게이트웨이를 다시 시작하는 단계가 없다. 이번 게시에서는 운영 명령에 직접 넣는다.
- 실제 Hermes 호환 검사기에 M7·M8·M9의 각본이 없다.

## 7. 확인하지 못한 것(릴리스 뒤 사용자 실물 확인)

자동으로 볼 수 없어 미실행으로 남는다.
- 실제 노션 승인 세 가지(M7).
- 아이폰 웹앱 17항목(M5 `iphone-check.md`), 끼어든 글의 자리와 키보드.
- 실제 한글 입력기, 번역, ClawHub 설치(M4).
- VoiceOver와 직원 사진 선명도(M9).
- 세 손가락 탭과 Dock 설정(M2).
- 실제 알림 배너와 누름, 큰 화면에서 사진을 붙인 뒤 입력칸 커서.

## 8. 문서 커밋과 시험한 커밋의 차이

문서 커밋은 아래 파일만 바꾼다. 제품 코드, 시험, 시험 실행 도구는 `952db1a4`와 같다. 커밋 뒤 `git diff --name-only 952db1a4 HEAD`로 확인하고, AT-02와 AT-12를 다시 돌린 결과는 [verdict.md](verdict.md)의 첫머리에 적는다.

- `CHANGELOG.md`: `[Unreleased]`의 세 줄을 고쳤다. 헤드가 맡긴 일의 승인이 헤드 대화로 모이는 것은 맥 앱이고 아이폰 웹앱은 직원 대화에 보인다는 것, 끼어든 글이 위쪽에 보이는 것과 브라우저 단계를 쉬운 말로 보이는 것이 아이폰 웹앱에도 해당한다는 것.
- `docs/changes/2938d816-f5d1-4591-8b19-eb8ff2f43e47/impl-report.md`, `at03-classification.md`, `promise-checks.md`.

