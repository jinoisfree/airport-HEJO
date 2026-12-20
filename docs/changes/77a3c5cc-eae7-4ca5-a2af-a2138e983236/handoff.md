# 통합 인증 (83~89차) · 인계

0. 기준: base_commit 774a9473c4f81e0a926a199c3e7ceb09ac108e7d(release/0.8.0, 원격 동일 확인 2026-12-20) / 브랜치 hejo/unified-auth / 작업 폴더 `hejo-worktrees/unified-auth` / spec·design 2026-12-20 / 계약 변경 사용자 승인됨 / 병렬개발.
1. 공식 문서: 이 폴더(`docs/changes/77a3c5cc-eae7-4ca5-a2af-a2138e983236/`, 호스트 작업 ID)가 이 작업의 공식 문서 위치다. [명세](spec.md), [설계](design.md), [계획 검증 기록](plan-review.md), [83차 계획](../309d4a14-d056-4874-ac41-bb5554a0eb3b/plan-83.md), [계약](../../api-contract.md) 4·6·9.7·12·14절, [구조](../../ARCHITECTURE.md). 83차 계획 1항의 `X-HEJO-Picture-Keypad` 헤더와 AC83d의 헤더 기반 구버전 호환은 2026-12-20 사용자 승인으로 이 작업의 설계 3절이 대체한다. 83차의 나머지는 그대로 따른다.
2. 요구와 수락 기준: REQ-UA-01~08, NFR-UA-01~03, AC83a~e, AC-UA-01~28(명세 표).
3. 유지할 계약: 기존 `text`·`keypad`의 탭 증명, 요소 고정, 한 번 점유, 결과 불명 시 재전송 금지, 헤드 전용, 구버전 앱 동작, 미리보기·질문 카드·Vault 승인 전부.
4. 책임과 흐름: 카드의 생성·판정·종료는 `head/secure_input.py`만 한다. 브라우저 전달은 `browser_cdp.py`, 대기 감시는 `head/auth_watch.py`, 앱의 목록·전송 상태는 `SecureInputCenter` 하나가 갖는다.
5. 기존 경로 판정: 설계 5절. 앱의 `SecureInputBoard`·`ClosedSecureInputs`·채팅창 폴링은 같은 변경에서 지운다.
6. 위험도: 고위험(보안·인증·개인정보·동시성). 증거 수준 3(시험용 Chromium 실제 실행). 오입력·노출·중복 전송·기존 경로 퇴행이 나오면 통합을 멈추고 계약 커밋과 구현 커밋을 함께 되돌린다.
7. 변경 성격: 의미 변경(새 모드·결과). `text`·`keypad` 기존 동작은 79·80·81 수락 시험으로 보존을 비교한다.
8. 수락 시험: `tests/acceptance/secure_input_83.py`(작성됨, 기준본에서 발급 실패 재현, 독립 검토 전), `secure_input_84.py`·`secure_input_85.py`·`secure_input_86.py`(명세만, 시작 지시 뒤 통합 담당이 갈래 착수 전에 작성). 실제 모델 행동은 격리 시험 밖이며 [미검증]으로 보고한다. 기대값 출처는 명세 표와 계약.
9. 작업 범위와 갈래: 아래 표. 병렬 갈래 있음.
10. 가정·미확정: 실제 쿠팡 결제창 구조와 합성 클릭 수용 여부 미확인. 페이지 이동 없는 사이트의 자동 감지 범위는 구현 뒤 한계로 기록. 이 둘은 착수를 막지 않는다.
11. 사용자 확인: 구조·계약·말풍선 범위 승인(2026-12-20). 운영 설치, 게이트웨이 재시작, 앱 게시, 실제 키체인, 실제 인증정보·실결제 시험, 메일 계정 연결은 승인되지 않았다.

## 순서

1. 통합 담당: 83차 문서·시험 인수 커밋, `contract:` 커밋(계약과 예시만, `check-private.sh`·`check-examples.py` 통과), 수락 시험 84·85·86 작성.
2. 동시 시작: CDP, WATCH, SERVER, MACDATA.
3. 선행 뒤 시작: LIVE(CDP 뒤), MACCARD·PET(MACDATA 뒤). 가장 긴 선행 사슬은 2다.
4. 통합 담당: 통합, 전체 검사, 독립 검토, 작업 기록, 커밋.

## 갈래

| ID | 하는 일 | 담당 파일 | 선행 | 난이도 | 완료 조건 |
|---|---|---|---|---|---|
| CDP | 그림 숫자판(plan-83 T83A), 분리 입력칸, 입력 뒤 가림 | `plugin/hejo_app/head/browser_cdp.py`, `plugin/tests/test_browser_cdp.py`, `plugin/tests/test_secure_input_browser.py`, `plugin/tests/test_secure_input_frames.py`, `plugin/tests/test_picture_keypad.py` | 없음 | 어려움 | AC83a, AC-UA-08·09의 CDP 부분, 설계 4.6의 가림, `capture_profile_document`(설계 4.1), 기존 CDP 시험 통과 |
| WATCH | 대기 감시와 요소 그림(설계 4.2) | `plugin/hejo_app/head/auth_watch.py`, `plugin/tests/test_auth_watch.py`, `plugin/tests/test_auth_watch_browser.py` | 없음 | 보통 | AC-UA-02·06·20의 감시·캡처 부분(QR 갱신과 요소 교체 구분, 가림·문서 변경 시 그림 없음), `open_documents`(설계 4.2), 시험용 Chromium 시험 포함 |
| SERVER | 모드 `wait`·`picture`, 제출 본문 분기, 그림 조회 경로, 결과 전달 정확화, 사진 제외, 안내문 | `plugin/hejo_app/head/secure_input.py`, `secure_input_tool.py`, `secure_input_ipc.py`, `secure_input_relay.py`, `plugin/hejo_app/head/__init__.py`, `plugin/hejo_app/head/vault_requests.py`, `plugin/hejo_app/head/search_screen.py`, `plugin/hejo_app/api.py`, `service.py`, `engine.py`, `runtime.py`, `plugin/__init__.py`, `plugin/tests/test_secure_input.py`, `test_secure_input_ipc.py`, `test_secure_input_outcomes.py`, `test_secure_input_processes.py`, `test_secure_input_relay.py`, `test_vault_requests.py`, `test_search_screen.py`, `test_search_screen_browser.py`, `test_contract_examples.py`, `plugin/tests/head/test_secure_input_dispatch.py`, `plugin/tests/head/test_secure_input_guidance.py` | 없음 | 어려움 | AC83d, AC-UA-01·03·04·05·07·10·11·17·19·21(서버)·25·26(라우터 등록)·27·28, 설계 3절 3항의 서버 확인과 4.6의 표식·`screen_ticket`·`screen_allowed` |
| LIVE | 공개 동작만 쓰는 독립 시험(plan-83 T83B): 외부 프레임 그림 숫자판, 분리 입력칸 | `plugin/tests/test_picture_keypad_browser.py` | CDP | 보통 | AC83b, AC-UA-08의 프로세스 경계 |
| MACDATA | HejoCore 모델·클라이언트, `SecureInputCenter`, `TerminalModel` 소유 폴링 | `apps/macos/HejoCore/Sources/HejoCore/Network/SecureInput.swift`, `apps/macos/HejoCore/Tests/HejoCoreTests/SecureInputTests.swift`, `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/SecureInputCenter.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/SecureInputCenterTests.swift` | 없음 | 어려움 | AC83c의 형식 검사, AC-UA-12·13·14·21(앱)·23의 논리 |
| MACCARD | 카드 화면(글자·그림·대기), 옛 보드 삭제, 라이트 모드 장착 | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/SecureInputCardTests.swift` | MACDATA | 보통 | AC83c의 화면, AC-UA-16·23의 화면 쪽 폐기 |
| PET | 펫 말풍선 인증 알림 | `apps/macos/HejoApp/Sources/HejoApp/Pet`, `apps/macos/HejoApp/Tests/HejoAppTests/Pet` | MACDATA | 보통 | AC-UA-15·22 |

통합 담당만 고치는 공유 파일: `docs/api-contract.md`, `docs/api-examples`, `docs/changes`, `tests/acceptance`, `docs/ARCHITECTURE.md`.

모든 갈래 공통 금지: Hermes 본체, `~/.hermes`, 호스트 `hermes` 실행, 운영 포트(9119·9333·9334), 실제 키체인, 담당 밖 파일, 수락 시험·계약 수정, `git commit`·`git push`. 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다. 계약이나 고정 인터페이스가 맞지 않으면 고치지 말고 위치와 제안을 보고한다.

## 검사 명령 (작업 폴더 기준, 임시 HOME·HERMES_HOME)

- 플러그인(작업 디렉터리 `plugin`): `.venv/bin/python -B -m pytest -q -rs tests --tb=short`. `.venv`는 이 작업 폴더의 `plugin/.venv`에 새로 만든다.
- 수락(작업 디렉터리는 저장소 최상위, 파일마다 따로 실행): 79, 80, 81, 83, 84, 85, 86 각각 `HEJO_TEST_BROWSER=<시험용 Chromium> plugin/.venv/bin/python -I -B tests/acceptance/secure_input_<번호>.py`. 파일별 종료 코드와 건너뜀 여부를 따로 기록한다. 건너뜀은 통과가 아니다.
- Mac: `apps/macos/HejoCore`와 `apps/macos/HejoApp`에서 `swift test --no-parallel`
- 계약·개인정보: `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`, `bash scripts/check-private.sh --self-test`, `git diff --check`
- 공개 푸시 전: `bash scripts/check-private.sh --history`

## 인계 전 점검

- 기준 호환: 로컬·원격 release/0.8.0이 base_commit과 같다.
- G1 요구: 명세와 사용자 승인 기록 있음. G2 현황·설계: 설계 1·2·5절. G3 시험: AC↔시험 연결 있음, 84·85·86 코드는 착수 직전 작성, 계획 검증 1회차 지적은 plan-review.md에 처분, 독립 검토는 통합 뒤. G4: 위험·되돌리기 설계 7절.
