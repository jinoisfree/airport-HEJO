# scripts/ui-smoke (AX 스모크)

손쉬운 사용(Accessibility) API로 HEJO.app 을 **실제로 눌러** `docs/changes/hejo-v1/controls.md`의 화면 조작을 확인하는 스크립트다(6단계 갈래 U). 대상: T1 · G1 · G3 · C1–C4 · H1 · H4 · I1–I4 · I6 · M1.

```
bash scripts/ui-smoke/run.sh [--app <HEJO.app>] [--strict] [--list] [-h]
```

| 종료 코드 | 뜻 |
| --- | --- |
| 0 | 실패 없음(SKIP 은 미검증이며 요약에 숫자로 나온다) |
| 1 | FAIL 이 있음(`--strict`면 SKIP 도 실패로 본다) |
| 2 | 사용법·도구 오류(예: 앱 빌드 실패, 시드 실패) |
| 3 | **손쉬운 사용 권한 없음** — 아무것도 실행하지 않고 `[미검증] 손쉬운 사용 권한 없음`과 수동 체크리스트를 출력 |

## 권한이 없을 때

권한 점검(`AXIsProcessTrusted`)이 가장 먼저 돈다. 없으면 컴파일·앱·대시보드·임시 폴더 모두 만들지 않고 종료 코드 3으로 끝난다. 이때 출력되는 항목별 수동 확인 목록은 [checklist.md](checklist.md)와 같다(`bash scripts/ui-smoke/run.sh --list`로도 볼 수 있다). 권한은 사용자가 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 이 스크립트를 실행하는 터미널 앱에 직접 허용한다. 권한 없음 경로만 시험하려면 `HEJO_UI_SMOKE_FAKE_NO_PERMISSION=1 bash scripts/ui-smoke/run.sh`.

## 실행하면 하는 일

1. **임시 대시보드**(`scripts/hermes/e2e-gate.sh`와 같은 방식, 그 파일은 고치지 않았다): `mktemp`로 만든 임시 `HERMES_HOME`, 다른 루프백 포트(`127.0.0.1:<빈 포트>`), 실행마다 무작위로 만든 시험 계정, 게이트 모드(`auth_required: true`). 실제 `~/.hermes`·실제 9119 서비스는 쓰지 않고, 작업 폴더의 `plugin/`을 임시 `plugins/hejo_app`으로 복사해 쓴다. 첫 기동은 `--isolated`가 의존 패키지를 준비하느라 1~2분 걸린다(대기 한도 240초).
2. **시드**(`seed.py`가 임시 플러그인 DB에만 쓴다): 프로젝트 2개, 고용 API로 만든 직원 1명(임시 프로필 `hejo-test-<무작위>`), 주제 6개(조용한 것 1, 허락 대기 2, 진행 중 3).
3. **앱**: `scripts/package/build-app.sh`로 임시 폴더에 HEJO.app 을 만든다(`--app`/`HEJO_UI_SMOKE_APP`으로 만들어 둔 앱을 줄 수도 있다). 번들 ID 를 시험용(`app.hejo.HEJO.uismoke`)으로 바꿔 다시 서명해 실제 앱 설정(UserDefaults)과 분리하고, `-hejo.connection.address http://127.0.0.1:<포트>` 인자로 띄운다. 터미널 창은 메뉴 막대 "터미널 열기/닫기"로 열고, 로그인 카드의 아이디·비밀번호 입력과 로그인 버튼도 AX 로 한다(비밀번호는 표준 입력으로만 넘기며 출력하지 않는다).
4. 항목별로 누르고, 결과를 **플러그인 DB(`$HERMES_HOME/hejo_app/hejo.db`를 `sqlite3 -readonly`로 읽기)** 와 **화면 AX 상태**로 확인한다. 항목마다 `[PASS|FAIL|SKIP] ID 이유` 한 줄, 마지막에 요약.
5. 끝나면(성공·실패·중단 모두, `trap`): 앱 종료 → 대시보드 프로세스 그룹 종료 → 시험 키체인 항목·시험 앱 설정 삭제 → 임시 폴더 삭제 → "정리 확인" 한 줄.

## 항목별로 무엇을 눌러 무엇으로 확인하나

| ID | 누르는 것 | 확인 근거 |
| --- | --- | --- |
| (로그인) | 메뉴 막대 "터미널 열기/닫기" → 로그인 카드 입력 → "로그인" | 위쪽 막대 "Hermes 연결됨", 프로젝트 목록 표시 |
| G1 | 다른 프로젝트 박스 → 원래 프로젝트 박스 | 위쪽 경로(`G2 이름`) 변화, 주제 목록 복귀 |
| C2 | ALL·ACTIVE·DONE | 카운트 `ALL 6·ACTIVE 5·DONE 1`, 필터마다 보이는 행 |
| C3 | 주제 행 | 채팅 머리 `탑승권 <편명>` |
| T1 | "내 답 필요 2" 세 번 | 탑승권 편명이 held1 → held2 → held1(순환) |
| H1 | 허락 카드 "한 번 허락"·"이 주제에서 항상"·"거절" | `events`의 `approval.resolved`(choice·resolved_by=user), 허락한 답 `messages.cleared` |
| C4 | "＋ 새 주제" → 제목 → 만들기 | `topics` 행·편명, 탑승권 표시 |
| G3 | "＋ 새 프로젝트" → 이름 → 만들기(빈 이름이면 비활성) | `projects` 행, 경로 표시 |
| C1 | "＋" → 개발자 카드 → 이름 → "고용" | `hired_profiles`·`project_members` 행, 임시 `HERMES_HOME/profiles/<이름>` 폴더, 결과 문구 |
| I1 | 입력창에 `@직원 글` → 입력칸 확인(Enter 제출) 동작 | `messages`(사용자)·`deliveries`(받는 직원), 입력창 비워짐 |
| I3 | 같은 글 → "보내기" 버튼 | `messages` 행 |
| I2 | `@` 입력 → "멘션 후보 <이름>" 선택 | 입력칸에 `@이름` 토큰 |
| I6 | 허용 칩 → Accept edits, 추론 칩 → High | `agent_settings.permission`·`reasoning` |
| H4 | 진행 중 주제의 작업 줄 "중지" | `deliveries` = `failed`/`interrupted`, 답 `cancelled` |
| I4 | 진행 중 주제의 입력창 "정지"(초안 유지) · Esc(최선) | `deliveries` = `failed`/`interrupted`, 입력창 초안 그대로 |
| M1 | 메뉴 막대 "터미널 열기/닫기"(숨김↔표시) → "펫 설정…" → "HEJO 종료" | 창 수, 프로세스 종료 |

## AX 라벨 가정과 필요한 라벨

스크립트는 요소를 **역할 + 접근성 텍스트**(`AXTitle`·`AXDescription`·`AXValue`·`AXHelp`·`AXIdentifier`·`AXPlaceholderValue` 중 하나)로 찾는다. 6단계 화면(입력창·작업 줄 반영본, 빌드 `e2242d0` 작업 트리)을 읽고 실제로 돌려 맞춘 라벨:

| 쓰는 것 | 찾는 방식 | 화면 |
| --- | --- | --- |
| 로그인 카드 | `AXTextField` 자리표시 "아이디", 보안 입력칸 "비밀번호", 버튼 "로그인" | 있음 |
| 위쪽 막대 | 버튼 설명 `내 답 필요 N`, 상태 글자 "Hermes 연결됨" | 있음 |
| GATES·주제 행 | 버튼 설명 `이름, 주제 N, 상태` / `HJ001 제목 상태` | 있음, 단 **AXPress 동작이 없다**(아래) |
| 새 프로젝트·새 주제·고용 | 버튼 "＋ 새 프로젝트"·"＋ 새 주제"·"직원 고용", 카드의 "만들기"·"고용"·"닫기", 자리표시 "프로젝트 이름"·"주제 제목"·"이름 (영문 프로필 이름)" | 있음 |
| 필터 | 버튼 설명 `ALL n`·`ACTIVE n`·`DONE n` | 있음 |
| 허락 카드 | 버튼 "한 번 허락"·"이 주제에서 항상"·"거절" | 있음 |
| 입력창 | 라벨 `메시지 입력`(`composer.input`, `AXTextArea`). 라벨이 없으면 창의 마지막 입력칸. 값 설정은 `AXValue`, 제출은 `AXConfirm`(있으면) 아니면 클릭+Return 키 | 있음 |
| 보내기 버튼 | 설명 `보내기`(`composer.send`) | 있음 |
| 정지 버튼(I4) | 설명에 `정지`(`composer.stop`), 진행 중일 때만 | 있음 |
| 작업 줄 중지(H4) | 버튼 설명에 `중지`(`<이름> 중지`, `workline.stop`) | 있음 |
| 멘션 후보(I2) | `@` 입력 뒤 나타나는 버튼 `멘션 <이름>` | 있음 |
| 모델·추론·허용 칩 | `AXMenuButton` 제목이 현재 값(모델/기본/Ask), 메뉴 항목 제목에 `Accept edits ·`·`High ·` | 있음 |
| 메뉴 막대 | 메뉴 항목 "터미널 열기/닫기"·"펫 설정…"·"HEJO 종료" | 있음 |

앱 화면이 이 라벨을 바꾸면 해당 항목은 **FAIL 이 아니라 SKIP(라벨 없음)** 으로 나온다. 구현 담당이 지켜야 할 목록:

- 입력창 `메시지 입력` · 보내기 `보내기` · 정지 `정지` · 작업 줄 중지 `… 중지` · 멘션 후보 `멘션 <이름>` · 칩 제목=현재 값. (이미 반영돼 있음. 이름 변경 시 `run.sh`의 쿼리도 같이 바꾼다.)
- 작업 줄 중지 뒤 정적 글자 `중지를 요청했어요`(있으면 H4 이유에 표시, 없어도 실패는 아님).
- **AXPress 동작이 없는 요소(접근성 결함 후보):** GATES 프로젝트 박스, 출발 안내판 주제 행은 `.accessibilityAddTraits(.isButton)`만 있고 `onTapGesture`라 AX 에 `AXPress` 동작이 노출되지 않는다(VoiceOver 로도 활성화가 어렵다). 스크립트는 이런 요소만 마지막 수단으로 **좌표 클릭**으로 대신하고, 요약에 그 목록을 찍는다. `Button`으로 바꾸거나 `.accessibilityAction(.default)`를 더하면 좌표 클릭이 필요 없어진다.
- (권장) 입력창 외의 키 입력(Shift+Enter 줄바꿈·⌘↩·한글 조합 중 Enter)은 AX 로 확인할 수 없어 수동이다.

## 실행 중 주의(좌표 클릭·키 입력)

- 좌표 클릭은 실제 마우스 클릭(전역 이벤트)이다. 클릭 좌표의 맨 앞 창이 HEJO 창일 때만 보내고(Dock·알림 센터의 전체 화면 투명 창은 건너뜀), 끝나면 커서를 원래 자리로 돌려놓는다. 실행 중(보통 2~4분)에는 마우스·키보드를 만지지 않는다.
- 키 입력(`key` 명령, I1의 Return 대체·I4의 Esc)은 HEJO 가 맨 앞 앱일 때만 보낸다(아니면 앞으로 가져오고, 그래도 아니면 보내지 않고 SKIP/미확인). 엉뚱한 앱에 글자가 가지 않게 하려는 장치다.
- 입력은 가능한 한 AX 값 설정(`AXValue`)과 `AXPress`/`AXConfirm`으로 한다.

## 시험 환경의 한계

- 시험 대시보드에는 실제 LLM 연결이 없다. 직원에게 보낸 메시지는 "AI 공급자가 연결되지 않았다"는 오류로 빠르게 실패하고(`deliveries.failed`), 그 사실이 I1·I3의 확인 근거(메시지·전달 행)다. 실제 답 내용은 다루지 않는다.
- **H1**: 허락 대기 행은 DB 시드(Hermes 세션 없음)라서 응답해도 Hermes 로 전달되지 못해 플러그인이 대기를 되돌린다(카드가 다시 나온다). 그래서 확인 근거는 "요청이 플러그인에 닿아 `approval.resolved` 이벤트가 `choice`와 함께 기록됐다"까지다. "허락하면 그 답에 CLEARED"는 `messages.cleared`로 확인한다.
- **H4·I4**: 진행 중(running) 전달은 시드라서 Hermes 중단 호출 없이 플러그인이 전달을 `failed`(`interrupted`), 답을 `cancelled`로 닫는 것까지만 확인한다.
- GET 요청(목록·주제 조회·필터)은 서버 요청 기록이 없어 **화면 상태**(경로·탑승권·행 목록)로만 확인한다. 요청 본문·경로 자체는 `ControlInventoryTests`(모의 전송)가 맡는다.
- 한글 IME 조합, ⌘/ · ⌘⇧/ · ⇧Tab, 모델 칩(모델 목록 의존), 펫 동작(P1–P4), 컨텍스트 팝오버는 이 스크립트 범위가 아니다(수동 체크리스트).
- 6단계 화면 변경 전 앱(`@` 목록·정지·중지 라벨 없음)으로 돌리면 I2·H4·I4가 SKIP 이다. 반영본으로는 모두 실제로 눌러 통과했다.
- I1의 Return 키 입력은 HEJO 가 맨 앞 앱이 되어야 해서 몇 번 다시 시도한다. 끝내 안 되면 SKIP(수동 확인).

## 정리 방법(자동 정리가 실패했을 때)

스크립트는 종료할 때 스스로 아래를 지우고 결과를 "정리 확인"/"정리 실패"로 알린다. 중간에 강제 종료되어 남았다면 직접 지운다.

- 임시 폴더: `${TMPDIR:-/tmp}/hejo-uismoke.*` 삭제. 남은 대시보드/앱 프로세스: `ps`에서 `hermes dashboard ... --isolated --port <포트>` 와 임시 폴더 안의 `HejoApp` 을 종료.
- 키체인: 앱이 로그인 직후 `hejo.app.credentials` 서비스에 `hermes-connection@127.0.0.1:<포트>` 계정으로 쿠키를 저장한다(포트는 실행마다 달라 그 실행 것만 생긴다). 지우기:
  `security delete-generic-password -s hejo.app.credentials -a "hermes-connection@127.0.0.1:<포트>"`
  또는 키체인 접근 앱에서 서비스 `hejo.app.credentials` 중 계정이 `127.0.0.1:<임시 포트>`인 항목 삭제. 실제 서버 항목(다른 주소)은 지우지 않는다.
- 시험 앱 설정: `defaults delete app.hejo.HEJO.uismoke` 와 `~/Library/Preferences/app.hejo.HEJO.uismoke.plist` 삭제.

## 파일

- `run.sh` 진입점(권한 점검, 대시보드, 시드, 앱, 항목별 시험, 정리).
- `ax-helper.swift` AX 도우미 CLI(`swiftc`로 임시 폴더에 컴파일; `trusted`·`probe`·`tree`·`count`·`press`·`set`·`get`·`confirm`·`click`·`wait`·`menubar`·`windows`·`key`·`close-window`). 비밀번호는 표준 입력으로만 받고, `tree`는 보안 입력칸 값을 가린다. 디버그: `HEJO_UI_SMOKE_DEBUG=1`이면 실패 시 AX 트리를 표준 오류로 찍는다(`HEJO_AX_FRAMES=1`을 주면 좌표 포함).
- `seed.py` 임시 플러그인 DB 시드(held·busy 주제의 세션·메시지·전달·허락 대기).
- `checklist.md` 수동 체크리스트(권한 없음 때 출력하는 원본).
