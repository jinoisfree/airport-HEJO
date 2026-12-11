# [구현 보고: hejo-v1-1 / 화면 수정 1차 + 후속 정리]

- 인계서: [handoff.md](handoff.md) 보완 2. base_commit `013ef61fb9f74b21d045b2c876a6780cf5caac60`.
- 운영: 병렬개발. 갈래 6개(CHAT·BOARD·PET·PLUGIN·FONT·SCRIPTS)를 하위 에이전트로 동시에 진행했다. 공유 파일(`HejoButtonStyle.swift`, `docs/`, `scripts/ui-smoke/`)과 통합·전체 검사·커밋은 구현 담당이 맡았다.
- 이 보고서 커밋 자체의 C1–C8 결과(해시·종료 코드·로그 경로)는 `result`에 적는다. 보고서는 자기 커밋을 가리킬 수 없기 때문이다.

## 1. 커밋

| 커밋 | 내용 |
| --- | --- |
| `aa8fd70` | contract: 계약 2절 끝에 '도구 진행 이벤트 보장' 문단 추가(REQ-03 AC-03, `docs/api-contract.md`만 수정) |
| `7ae2b06` | 공유 버튼 스타일 `HejoButtonStyle`과 수치 시험(REQ-08) |
| `f0f32df` | 수치 시험을 PET 갈래 시험 파일로 옮김(`Terminal/HejoButtonStyleTests.swift`가 어느 갈래 소유 범위에도 속하지 않아서. 시험 내용 무변경) |
| `4e9ae90` | 플러그인: 세션별 진행 모드 보장(REQ-03) |
| `48b6f32` | 플러그인: 중지 요청 경합 수정(REQ-11) |
| `d2c891a` | 토큰 픽스처를 조각으로 저장(REQ-10) |
| `34fa3dc` | `gate-read.sh` 읽기 전용 도구(REQ-12) |
| `7b4c52e` | 본문 글자 크기(REQ-14) |
| `bea370c` | 작업 줄 진행 단계·경과 시간 위치·말풍선 폭(REQ-01·02·04) |
| `85e3d03` | CREW 열 제거·프로젝트 고정과 순서·New 버튼 맞춤(REQ-05·06·07), ui-smoke 글자 갱신 |
| `4aa8c84` | 펫 열기·닫기(REQ-09), 펫 말풍선 버튼 효과(REQ-08 AC-02) |
| `5d1fc68` | 계획 문서를 내용 수정 없이 커밋(REQ-13) |

REQ-03과 REQ-11은 파일이 겹치지 않아 따로 커밋했다. 각 커밋만 얹은 임시 worktree에서 C4를 돌려 둘 다 독립적으로 통과했다(489 passed, 492 passed). 앱 갈래 커밋 4개는 갈래 단위로 나눴고, 중간 커밋 하나하나의 빌드는 따로 확인하지 않았다. 전체 검사는 마지막 커밋에서 했다.

## 2. REQ별 근거

| REQ | 구현 위치 | 근거 시험 |
| --- | --- | --- |
| 01 경과 시간 위치 | `Terminal/Logic/ActivityText.swift`(`WorkLineMetrics.frames`), `Terminal/Views/ActivityViews.swift`(`TrailingTagLayout`, `Spacer` 제거) | `WorkLineTests`(글 뒤 6pt, 말줄임 때 경과 시간 유지) |
| 02 진행 과정 표시(앱) | `ActivityText.line(for:detail:)`·`pastSteps`, `Settings/Logic/ChatPreferences.swift`(`workSteps`·`workLine`), `ActivityViews.swift`(`WorkLine`) | `WorkLineTests`(문구 AC-01·05·06, 지나간 단계 3개, `이전 N단계`, S15 세 모드, 실패 단계, 스킬 이름: context 있음·없음·` → `·40자 초과, AC-07 연속 두 스킬), `ComposerLogicTests`·`ControlInventoryMessageTests`·`ChatSettingsEffectTests`·`SettingsEffectTests` 문구 갱신 |
| 03 진행 모드 보장(플러그인) | `plugin/hejo_app/adapter.py`(`_ensure_tool_progress`, `session.create`·`session.resume` 직후) | `plugin/tests/test_tool_progress_mode.py` 4개(모드 off에서 활동 이벤트, resume 경로, 구조 불일치 두 경우: 전달 지속·경고 1회·설정 파일 바이트 동일·`config.set` 0회·다른 세션 off 유지) |
| 03 AC-03 계약 | `docs/api-contract.md` 2절 | C7 |
| 04 말풍선 폭 | `Terminal/Logic/BubbleMetrics.swift`, `ChatView.swift`(`BubbleWidthLayout`, 고정 폭 300·360 제거), `CustomerCardViews.swift`(고정 340 제거) | `ChatBubbleWidthTests`(408→301, 405→300, 800→592, 1163→860, 2000→860, 카드 하한 360, 행보다 넓지 않음 / 실제 `MessageRow`를 448·900에 그려 사용자·직원 말풍선 폭이 301·636이고 900에서 더 낮음, 짧은 글은 글 길이만큼만 차지), `ChatLayoutHangTests` 유지 |
| 05 CREW 열 제거 | `CenterView.swift`, `CenterMetrics.swift`(`crewColumn` 삭제, 주제 열 최소 96→134) | `CenterMinimumWidthTests`(`departuresBoardHasNoCrewColumn` 추가) |
| 06 고정·순서 | `Terminal/Logic/ProjectPins.swift`, `TerminalModel`(`pinnedProjectIDs`, `gatePosition(of:)`, `visibleProjects`), `TerminalAction`, `GatesView.swift`(문맥 메뉴, 핀 그림, 고정된 박스만 끌기) | `ProjectPinsTests`(`ProjectPinsRuleTests`·`ProjectPinsModelTests`: 고정·해제·3개 제한·이동·끌어 놓기·정렬·게이트 번호 불변·검색·재시작 유지·삭제 ID 정리·깨진 저장값). 시험마다 격리된 UserDefaults 묶음을 쓴다 |
| 07 New 버튼 | `Components.swift`(`DashedButton` 높이 40·모서리 12·글자 12 단일 상수), `CenterMetrics.cardBottomPadding` | `ControlInventoryLayoutTests.l1_newProjectAndNewTopicButtonsLineUp`(창 크기 4개에서 높이와 위·아래 가장자리 차이 ≤1pt) |
| 08 버튼 효과 | `Terminal/Views/HejoButtonStyle.swift`, 각 갈래 화면, `Pet/Views/HejoFeedbackButton.swift` | `HejoButtonMetricsTests`·`PetBubbleButtonFeedbackTests`(둘 다 `Tests/HejoAppTests/Pet/PetBubbleButtonFeedbackTests.swift`), `grep -rn 'buttonStyle(.plain)' apps/macos/HejoApp/Sources` 0건 |
| 09 펫 열기·닫기 | `Pet/Logic/PetTerminalFlow.swift`·`PetLayout.swift`, `Pet/Window/PetController.swift`, `Terminal/Window/TerminalWindowController.swift`(`applyAppearance`), `App/AppDelegate.swift`(시험용 연결부) | `Window/PetOpenTimingTests`(3절), `PetTerminalFlowTests`·`PetTerminalDockingTests`·`PetDockRealWindowTests` 갱신(실제 창 시험 3개 추가) |
| 10 픽스처 조각 | `scripts/fixtures/private-samples.txt`, `scripts/check-private.sh` | `--self-test`: 종류별 탐지 수가 전과 같음(home-path 5, private-ip 9, token 14, email 5, clean 35), 픽스처 원문의 토큰 패턴 탐지 14→0, 임시 저장소 네 시나리오 통과 |
| 11 중지 경합 | `plugin/hejo_app/engine.py`(`_interrupting` 표시 뒤 한 경로로 닫기) | `test_stage6_send.py` 시험 3개 추가(응답 먼저·완료 이벤트 먼저·중지 실패 503). 대상 시험 100회 반복(5절), C4 |
| 12 gate-read | `scripts/hermes/gate-read.sh`, `gate_read.py`, `fake_hermes_server.py`(게이트 흉내 시나리오) | `bash scripts/hermes/gate-read.sh --self-test` 23항목 통과(허용 GET 7종, 밖 경로 15개·메서드 5개 거절 때 서버 요청 0건, 600이 아닌 파일·심볼릭 링크·인자 비밀번호 거절, 401·429·게이트 꺼짐 종료 코드, 임시 폴더 삭제, 출력에 비밀번호·쿠키 없음) |
| 13 계획 문서 | `5d1fc68` | 커밋 전 C5 종료 0, 커밋 뒤 C8은 `result` |
| 14 본문 글자 크기 | `Settings/Logic/BodyTextSize.swift`, `Settings/Model/SettingsStore.swift`, `Settings/Views/GeneralTabView.swift`, `Terminal/Markdown/BodyTextSizeSource.swift`·`FormattedMessageText.swift` | `BodyTextSizeTests`(네 값·없음·잘못된 값 14종·키·유지·알림), `MarkdownBodySizeTests`(15에서 본문·제목·코드·표 머리·표 칸이 15/13.5배, 기본값 무변경, **즉시 반영**: 표가 든 메시지를 그려 둔 호스팅 뷰에서 저장값 13.5→15로 바꾸면 뷰를 새로 만들지 않아도 15로 처음 그린 것과 0.5pt 안에서 같아짐), 기존 `Markdown/` 시험 무변경 통과 |

## 3. REQ-09 측정(입력 경로 4개 × 열기·닫기, 각 10회, 단위 ms, 중앙값)

명령: `HEJO_PET_TIMING=1 swift test --package-path apps/macos/HejoApp --filter PetOpenTimingTests`. 모의 서버(프로젝트 3, 주제 1, 메시지 30)와 메모리 인증 정보로 실제 `TerminalWindowController`·`PetController`를 띄웠다. gap 열은 34ms 이하인 회차 수다.

**고치기 전**(`aa8fd70` + 측정 시험. PET 갈래가 `git archive`로 만든 임시 복사본에서 측정했다): 판정 32개 모두 FAIL.

| 경로 | 열기 first / shown / ready | 열기 gap≤34 | 닫기 first / shown | 닫기 gap≤34 |
| --- | --- | --- | --- | --- |
| 펫 클릭 | 277.8 / 611.6 / 612.3 | 0/10 | 287.2 / 287.2 | 0/10 |
| 세 손가락 탭 | 279.3 / 616.4 / 617.3 | 0/10 | 290.4 / 290.4 | 0/10 |
| 메뉴 막대 | 281.0 / 617.4 / 618.1 | 0/10 | 292.9 / 292.9 | 0/10 |
| 전역 단축키 | 276.5 / 601.7 / 602.4 | 0/10 | 290.5 / 290.5 | 0/10 |

**고친 뒤**: 측정을 세 번 했다. 첫 번째는 PET 갈래가 했고, 두 번째와 세 번째는 구현 담당이 통합 뒤 같은 코드에서 다시 했다. 아래 표는 세 번째 측정이다.

| 경로 | 열기 first / shown / ready | 열기 gap≤34 | 닫기 first / shown | 닫기 gap≤34 |
| --- | --- | --- | --- | --- |
| 펫 클릭 | 4.3 / 4.3 / 28.0 | 10/10 | 10.3 / 163.1 | 10/10 |
| 세 손가락 탭 | 7.3 / 7.3 / 29.7 | 10/10 | 10.9 / 162.2 | 10/10 |
| 메뉴 막대 | 5.2 / 5.2 / 27.8 | 10/10 | 9.6 / 163.6 | 10/10 |
| 전역 단축키 | 7.7 / 7.7 / 29.9 | 10/10 | 10.6 / 172.0 | 10/10 |

세 번 측정의 판정 요약:

| 측정 | 시각 조건 | 판정 PASS | 비고 |
| --- | --- | --- | --- |
| 1. PET 갈래(측정 시험 최종판) | 부하 있음 | 32/32 | 열기 first 중앙값 4.8–5.9, ready 28.4–33.4. 닫기 first 4.0–10.5. 세 손가락 탭 닫기·단축키 열기와 닫기 gap 9/10 |
| 2. 구현 담당 통합 뒤(시험 파일의 대기 축소 뒤) | 부하 평균 약 7 | 31/32 | **세 손가락 탭 열기 gap 8/10 FAIL**(49.1·50.3ms 두 회). 열기 first 중앙값 15.8–19.0, ready 34.6–38.6, 닫기 first 11.6–14.0 |
| 3. 구현 담당 재측정 | 부하 평균 약 5.7 | 32/32 | 모든 경로 gap 10/10 |

닫기의 `shown`(창이 화면에서 사라짐)이 160–172ms인 것은 0.16초 전환 길이 때문이다. AC-01의 닫기 기준은 `first`다.

- AC-01(지연)은 세 번 모두 네 경로 전부에서 충족했다.
- AC-02(gap 9/10)는 세 번 중 한 번, 세 손가락 탭 열기에서 8/10으로 미달했다. 넘친 회차는 약 50ms짜리 한 프레임이고 다른 경로에서도 가끔 나온다. 이 Mac에서 다른 프로그램(설치된 HEJO 앱 등)이 함께 돌던 상태라 부하 탓으로 보이지만, 확인하지 못했으므로 **문턱 근처의 불안정**으로 남긴다.
- 로그: 전 `/tmp/hv11-pet-timing-before.log`, 후 `/tmp/hv11-pet-timing-after.log`(1), `/tmp/hv11-pet-timing-after2.log`(2), `/tmp/hv11-pet-timing-after3.log`(3). 임시 경로라 저장소에는 넣지 않았다.
- AC-03 방식: 지니는 유지할 수 없었다. 창 전체를 동기로 캡처(`cacheDisplay`)하고 흐림 처리하는 데 입력마다 약 280ms 메인 스레드가 막혔기 때문이다. 그래서 실제 창을 입력 프레임에 바로 띄우고 0.16초 동안 불투명도 0→1, 펫 몸통 쪽 기준 0.94→1배로 나타나게 바꿨다. 창 프레임은 그대로 두고 내용 층 배율만 바꾼다. `GenieView`, `PetGenieWindow`, 캡처 경로, 지니 단계는 같은 커밋에서 지웠다(공존 없음). 키 창 만들기는 다음 프레임으로 미뤘다.
- AC-04: 1:1 붙기, 도중 방향 뒤집기, 동작 줄이기에서 즉시 표시, 닫은 뒤 키 창 해제는 `PetDockRealWindowTests`(추가 3개 포함)와 `PetTerminalFlowTests`에서 통과했다.
- **측정 정의 보정**(PET 갈래가 측정 도중 바꿨고, 전·후 모두 같은 최종판으로 쟀다. 계획 담당 확인 필요):
  1. gap의 끝은 흐름의 마지막 단계와 펫 뒤처리(`onSettled`)가 끝난 프레임이다.
  2. 펫 클릭의 mouseDown 준비는 t0 전에 해 둔다.
  3. `ready`는 제품의 첫 응답자를 그대로 두고 왼쪽 화살표 키를 보내, 앱 이벤트 처리가 끝난 시각이다. 41회 모두 입력창 `ComposerNSTextView`가 받았다.
  4. 첫 1회는 예열로 판정에서 뺐다(값은 로그에 남김).
- **참고(판정 밖)**: 닫은 직후 다음 프레임에서 10회 중 1~3회꼴로 약 81~85ms 멈춘다(로그의 `post(참고)`). 샘플링으로 본 원인은 키 창이 풀릴 때 입력기(IMK)를 끄는 시스템 동기 호출이다. 창이 사라진 뒤라 gap에는 넣지 않았다.

## 4. 통합 중 발견하고 고친 것

갈래를 합친 뒤 전체 C6이 실패했다. 실패하는 시험이 실행마다 달랐고, 대부분 `TerminalHarness.waitReady`가 20초 안에 준비되지 않아 실패했다. 마지막에는 `Index out of range`로 프로세스가 죽었다.

원인은 메인 스레드를 오래 붙잡는 두 시험 묶음이 겹친 것이었다.
- `PetDockRealWindowTests`: 고정 시간 `RunLoop.main.run` 대기가 많아 단독 12초.
- `MarkdownBodySizeTests`: 고정 시간 런루프 반복으로 3.4초.

둘 중 하나를 빼면 통과했다. 각 갈래에 자기 시험 파일 안에서 고치게 했다.
- PET: 조건을 만족하면 바로 끝나는 대기로 바꾸고, 스프라이트 시트를 공용 한 벌(`PetFixtures.sharedPetAtlas`)로 읽게 했다. `PetDockRealWindowTests`가 기준 커밋 10.4초(시험 5개)에서 4.7초(시험 8개)가 됐다. `TerminalWindowMinimumTests`의 고정 대기도 0.2초에서 0.05초로 줄였다.
- FONT: 고정 대기를 지우고 바로 다시 배치하게 했다. 3.4초에서 0.07초가 됐다.

단정은 약해지지 않았다. 고친 뒤 전체 C6을 두 번 돌려 둘 다 통과했다(609개, 0 실패).

## 5. REQ-11 반복과 재현

- 고치기 전 코드에서 대상 시험 `test_interrupt_without_profiles_hits_every_running_delivery_and_leaves_queued_ones_to_start`를 100번 돌려 2번 실패했다(응답에서 전달 하나가 빠짐). 경합을 재현한 것이다. 새로 넣은 '완료 이벤트 먼저' 강제 시험도 고치기 전에는 `{'interrupted': []}`로 실패했다.
- 고친 뒤 같은 시험을 100번 연속, 매번 새 pytest 프로세스로 돌려 **0번 실패**했다(`/tmp/hv11-plugin-repeat100.log`의 마지막 줄 `TOTAL runs=100 failures=0`). 중단 관련 시험 묶음도 30회 반복해 0번 실패했다.

## 6. 계획과 다르거나 판단이 필요한 점

1. **REQ-12 허용 경로 `GET /projects/<id>/customer-channel`이 실제 플러그인에 없다.** 계약 4절 경로 표(`docs/api-contract.md`)와 `plugin/hejo_app/api.py`에는 이 경로의 PUT·DELETE만 있다. 인계서대로 허용 목록에 넣었고 가짜 서버는 응답하지만, 실제 서버에서는 405나 404가 나서 종료 7이 된다. 고객 채널 상태는 `GET /projects/<id>`의 `customer_channel`로 읽을 수 있다. 허용 목록을 고칠지는 계획 담당이 정한다(수락 기준은 고치지 않았다).
2. **REQ-06 새 동작을 대응표의 G1에 붙였다.** 문맥 메뉴의 고정·해제·위로·아래로 이동, 끌어 놓기를 `TerminalControlMap`의 G1(프로젝트 박스)에 붙였다. `docs/changes/hejo-v1/controls.md`에 새 ID를 만들지 않았다. 따로 ID를 두려면 `controls.md`와 대응표, 시험 이름을 함께 옮기면 된다.
3. **REQ-05 가운데 최소 폭은 그대로다.** CREW 폭(26 + 간격 12)을 주제 열 최소 폭에 더해(96→134), 가운데 최소 424와 창 최소 1228이 바뀌지 않았다.
4. **REQ-04 고객 카드 폭이 바뀌었다.** 고객 카드 안의 고정 폭 340을 지워, 채팅 칸 448에서 카드 폭이 360이 된다(카드 하한 규칙에 따른 결과).
5. **REQ-02 끝난 답의 접힌 목록(H5).** 펼친 목록의 각 줄은 지금처럼 이름만 보인다. 새 문구('… 사용 중')는 화면 읽기용 이름표에만 적용했다.
6. **REQ-09 측정 정의를 보정했다**(3절). AppDelegate에는 시험에서 부를 수 있게 `menuCommand`·`toggleTerminal`을 열고 `attachForTesting(terminal:pet:)`를 더했다. 동작은 바뀌지 않았다.
7. **REQ-09 측정 시험의 성공 기준.** `PetOpenTimingTests`는 판정 결과를 로그의 `VERDICT` 줄로 남기고, FAIL이 있어도 시험 자체는 종료 0이다(측정용 시험). 판정은 로그로 한다.
8. **REQ-14 크기 원본.** `FormattedMessageText`의 기본 원본은 표준 UserDefaults(`BodyTextSizeSource.shared`)를 읽는다. 키가 없으면 13.5로 보므로, 기존 시험의 동작은 바뀌지 않는다.
9. 소스 머리의 기존 관례에 맞춰, 갈래가 일부 파일에 `hejo-v1-1 REQ-…` 주석을 남겼다(4.9의 판 이력 주석 금지와 충돌할 수 있음. 정리는 후속 판단).

## 7. 도달 증거 수준과 미검증 범위

- 앱 로직·화면: 2(단위·모의 서버·실제 창 시험). REQ-09: 3(실제 창 측정, 모의 서버). 플러그인: 2(가짜 Hermes). REQ-12: 2(로컬 시험 서버).
- 미검증:
  - UI 스모크 실행(글자만 고쳤고 `bash -n`만 확인. AGENTS.md의 웹앱 실행 금지).
  - 실제 대시보드에서의 `gate-read.sh` 호환(쿠키 이름·로그인 응답 형식).
  - 실제 호스트에서의 도구 진행 이벤트(REQ-03 증거 수준 4, 설치 뒤).
  - 숨김 입력 비밀번호 경로(터미널이 필요해 자동 시험하지 못했다. 터미널이 아니면 거절하는 것만 확인).
  - 실제 트랙패드 세 손가락 탭과 실제 서버 연결 상태의 체감.
- 사용자 수동 확인(판정 뒤): 버튼 올림·누름 느낌(프로젝트 박스 `.row` 바탕이 반투명 박스 위에서 보이는지 포함), 펫 열기·닫기 체감(닫은 직후 멈춤 포함), 고정 프로젝트 끌어다 놓기와 클릭이 서로 방해하지 않는지, 실제 직원 답의 도구·스킬 진행 줄, 본문 글자 크기, next-tasks 7의 다섯 가지(한글 입력, 알림 권한, 로그인 항목, 전역 단축키, 다크·라이트 모양).

## 8. 검사(커밋 전, 통합본)

| 검사 | 결과 |
| --- | --- |
| C1 `swift build --package-path apps/macos/HejoCore` | 0 |
| C2 `swift test --package-path apps/macos/HejoCore` | 0, 183개 통과 |
| C3 `swift build --package-path apps/macos/HejoApp` | 0 |
| C4 `uv run --directory plugin --with pytest python -m pytest -q tests` | 0, 492 passed, 3 skipped |
| C5 `bash scripts/check-private.sh --self-test && bash scripts/check-private.sh` | 0 |
| C6 `swift test --package-path apps/macos/HejoApp` | 시험 파일 대기 축소 뒤 두 번 모두 0, 609개 통과(그 전 두 번은 4절의 이유로 1) |
| C7 `python3 -I scripts/check-examples.py` | 0 |
| `bash scripts/hermes/gate-read.sh --self-test` | 0 |
| `bash -n scripts/ui-smoke/run.sh` | 0 |
| `grep -rn 'buttonStyle(.plain)' apps/macos/HejoApp/Sources` | 0건 |

마지막 커밋(이 보고서 커밋)에서 깨끗한 작업 트리로 돌린 C1–C8은 `result`에 적는다.

## subagentRuns

| 갈래 | 제공자·모델·추론 | 최종 변경 파일 |
| --- | --- | --- |
| CHAT | claude · claude-opus-5-5 · medium | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/{ActivityText,BubbleMetrics}.swift`, `Settings/Logic/ChatPreferences.swift`, `Terminal/Views/{ActivityViews,ChatView,ComposerView,CustomerCardViews,CustomerChannelCard}.swift`, `Terminal/Header/BoardingPassHeader.swift`, `Tests/HejoAppTests/Terminal/{WorkLineTests,ChatBubbleWidthTests,ComposerLogicTests,ControlInventoryMessageTests,ChatSettingsEffectTests}.swift`, `Tests/HejoAppTests/Settings/SettingsEffectTests.swift` |
| BOARD | claude · claude-opus-5-5 · medium | `Terminal/Logic/{CenterMetrics,ProjectPins}.swift`, `Terminal/Model/{TerminalModel,TerminalAction}.swift`, `Terminal/Views/{GatesView,CenterView,Components,TerminalRootView,CrewManagerPopover,OverlayHost}.swift`, `Tests/HejoAppTests/Terminal/{ProjectPinsTests,CenterMinimumWidthTests,ControlInventoryLayoutTests}.swift` |
| PET | claude · claude-opus-5-5 · medium | `Pet/` 아래 여러 파일(지움: `Pet/Views/GenieView.swift`, `Pet/Window/PetGenieWindow.swift` / 새 파일: `Pet/Views/HejoFeedbackButton.swift`), `App/AppDelegate.swift`, `Terminal/Window/TerminalWindowController.swift`, `Tests/HejoAppTests/Pet/`·`Window/` 아래 시험(새 파일: `Window/PetOpenTimingTests.swift`, `Pet/PetBubbleButtonFeedbackTests.swift`) |
| PLUGIN | claude · claude-opus-5-5 · medium | `plugin/hejo_app/{adapter,engine}.py`, `plugin/tests/{test_tool_progress_mode,test_stage6_send,fake_hermes}.py` |
| FONT | claude · claude-opus-5-5 · medium | `Settings/Logic/BodyTextSize.swift`, `Settings/Model/SettingsStore.swift`, `Settings/Views/{GeneralTabView,AgentTabViews}.swift`, `Terminal/Markdown/{BodyTextSizeSource,FormattedMessageText}.swift`, `Tests/HejoAppTests/Markdown/MarkdownBodySizeTests.swift`, `Tests/HejoAppTests/Settings/BodyTextSizeTests.swift` |
| SCRIPTS | claude · claude-opus-5-5 · medium | `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt`, `scripts/hermes/{gate-read.sh,gate_read.py,fake_hermes_server.py,README.md}` |

정확한 경로 목록은 `result` 상태 블록의 `subagentRuns`에 있다. 원복한 파일은 없다.
