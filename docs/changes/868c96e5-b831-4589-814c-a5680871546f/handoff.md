# [설계 인계] 고정 세션 작업 통합과 HEJO 0.8.13 릴리스

## 0. 기준
- 기준 커밋: 원격 `main` `c7f93d80`. 2판, 2026-12-23(1회차 계획 검증 반영, 기록은 [plan-review.md](plan-review.md)). 구현 중 승인받은 변경은 11절에 더했다. 진행 방식: 병렬개발(자체 점검).
- 소유 칸: 공용 칸(앱·플러그인·검사 도구·문서)만 고친다. 새 칸과 새 저장 위치는 없고, 각 브랜치에서 정한 칸 판정(아티팩트와 음성 표시는 플러그인 DB)을 그대로 쓴다.
- 합칠 끝 커밋 11개(모두 `hejo/` 브랜치):

| 묶음 | 브랜치 | 커밋 |
| --- | --- | --- |
| 먼저(하나씩 병합) | fix-table-overlap | `4219ad84` |
| | pet-click-through | `a3506ca6` |
| | question-direct-reply | `d21c061d` |
| | fix-flaky-plugin-tests | `6e1d08a2` |
| 함께(병합 커밋 하나) | head-tool-relay | `4ada5f8d` |
| | machine-status | `fc7f6dfb` |
| | webapp-ios | `9157bcba` |
| | chat-declutter-motion | `4af1669c` |
| | follow-up-turns | `c8b3e659` |
| | voice-call | `e70469d3` |
| | artifact-menu | `6ba1c662` |

- `main`에 이미 있음: skill-market, head-devroom, 릴리스 자동화. 제외: `hermes-features`(HF-1은 계획만 있다).

## 1. 공식 문서
[계약](../../api-contract.md), [구조](../../ARCHITECTURE.md), [패키징 안내](../../../scripts/package/README.md), 각 작업의 `docs/changes/` 문서.

## 2. 요구와 수락 기준
- **REQ-IN13-01 모두 합친다.** AC-01: 위 11개 커밋이 모두 통합 HEAD의 조상이다. AC-02: 브랜치마다 더한 줄이 최종본에 있거나, 없는 줄마다 이유가 `impl-report.md`에 있다. AC-03: 충돌 표식이 0개다.
- **REQ-IN13-02 기능이 맞물려도 깨지지 않는다.** AC-01~AC-06은 4절 약속 1~6을, AC-07은 약속 7을 시험으로 확인한다. AC-07: 질문 카드가 열린 채 아티팩트 고치기를 보내면 `mode`가 없고 `artifact_context`가 실리며 질문 카드는 그대로다. 같은 상태에서 일반 글을 보내면 `.steer`이고 카드가 닫힌다.
- **REQ-IN13-03 검사를 통과한다.** 8절 '돌릴 검사' 표의 모든 줄을 통합본에서 돌린다. 실패는 기준 커밋에서도 같은지 비교해 숨기지 않고 적는다. 돌리지 못한 것은 이유를 적고 통과로 세지 않는다.
- **REQ-IN13-04 릴리스를 준비한다.** 0.8.13 릴리스 커밋과 고정 인증서로 서명한 ZIP. 그 뒤의 푸시, GitHub 공개, 서버 설치·재시작·게시는 각각 사용자 승인을 받는다.

## 3. 유지할 계약
각 브랜치에서 승인된 계약을 모두 남긴다. DB 스키마 번호 4, `contract_version` 1, 이벤트 10종은 그대로다. 표·열은 더하기만 한다. 합치면서 새로 정한 계약은 약속 2~4뿐이다(11절에 승인 기록).

## 4. 갈래 사이의 약속(모든 갈래가 지킨다)
1. **엔진 서명.** `_on_completed(self, d, ev, accumulated, plan, photo=None, at=None, artifacts=None)`(`reply` 인자는 없다), `_finish(..., photo=None, at=None, artifacts=None)`.
2. **후속 답과 아티팩트.** 후속 답도 완료되면 아티팩트를 저장한다. 이어진 원래 전달이 보고(`head_relay`)·깨우기(`head_wake`)이거나 금융 공간·고객 채널이면 저장하지 않는다. 파일 사본의 수정 시각은 원래 전달(`follow_up_of`)의 `started_at`과 비교한다.
3. **후속 답과 음성.** 음성 글에 이어진 후속 답에는 `voice`를 붙이지 않는다.
4. **음성과 아티팩트.** 음성 전달에는 아티팩트 안내와 고친 판 블록을 붙이지 않고 보냈다는 표시도 남기지 않는다. `voice`와 `artifact_context`가 함께 오면 `400 invalid_request`다. 답에 펜스가 있으면 저장은 한다.
5. **도구 통로.** `_shared_runtime`과 `sys.modules` 중계를 없애고 `_ask_body` 통로 하나만 쓴다. 헤드의 `dev_list`·`dev_start`·`dev_tell`과 개발팀장 도구도 이 통로로 간다. 요청 범위 홈으로 프로필을 대조하는 규칙은 지킨다.
6. **화면 전환.** 채팅을 덮는 화면은 `TerminalNavigation`의 상태 하나(채팅·설정·아티팩트·스킬)로 정하고 둘이 함께 켜질 수 없다. `showingSettings`·`showingArtifacts`·`showingSkillMarket`은 그 상태를 읽는 값이다. 금융은 지금의 상태를 쓰되 열리면 채팅 상태로 돌린다. `showingHeadMemory`·`closeHeadMemory`는 없애고 관제 기록부는 설정 탭으로 연다. 스킬 화면의 저장 안 한 글 확인과 아티팩트의 '보던 대화로 돌아가기'는 지킨다. 왼쪽 메뉴 순서: 채팅, 아티팩트, 금융, 스킬, 설정.
7. **보내기.** 아티팩트 고치기는 항상 새 전달(`mode` 없음)이다. 그 밖에 질문 카드가 열려 있으면 `.steer`다.
8. **계약 절 번호.** 아티팩트는 9.8절, 음성은 9.9절이다. 음성 쪽 `9.8절` 참조를 `9.9절`로 바꾼다. 아티팩트의 참조는 그대로다. 바꿀 줄(브랜치 `voice-call` 기준): `constants.py:137`(P2), `engine.py:208·339·374`와 `voice_guide.py:1·82`와 `test_voice_turn.py:1`(P1), `docs/ARCHITECTURE.md:45`와 `docs/api-contract.md:459·2037`(D1). 그대로 둘 줄(브랜치 `artifact-menu` 기준): `engine.py:280·381`, `service.py:1728`, `artifacts/`, `harness.py:56`.
9. **개수.** 경로 113행(99 + 컴퓨터 1 + 음성 3 + 아티팩트 10), 병합 직후 HTTP 예시 407개(367 + 2 + 8 + 30)와 예시 파일 489개. 계약 보충 뒤 약속 4의 거절 예시(`plugin/messages-send-voice-artifact-invalid.json`)가 더해져 408개와 490개.
10. **창 시험 차례.** 잠금이 `.skillWindow`와 `.oneWindow` 두 벌이라 서로를 막지 못한다. `.oneWindow` 하나로 합치고, 창을 띄우거나 누르는 새 시험 묶음에도 붙인다.
11. 양쪽 뜻이 다르고 이 문서에 답이 없으면 추측하지 않고 보고한다.

2~4는 두 기능이 만나는 곳을 정한 계약 보충이다. 9절 2단계에서 계약 6·9절에 한 문장씩 적고, 코드는 그 `contract:` 커밋 뒤에 고친다. 1단계 병합에서는 각 브랜치의 동작을 그대로 둔다(후속 답은 아티팩트를 저장하지 않는다).

## 5. 기존 경로 판정
교체: `_shared_runtime` → 도구 통로. 통합: 창 시험 잠금 두 벌, 화면 덮기 상태 세 개. 제거: 채팅 칸의 관제 기록부 화면 상태. 나머지는 유지.

## 6. 위험도와 증거
고위험(동시성, DB, 로그인하는 웹앱). 필요한 증거 수준 3. 다른 모델의 독립 검증 전에는 최대 '부분 완료'다. 되돌리기: 푸시 전에는 원격이 바뀌지 않는다. 서버는 설치 전에 플러그인 DB의 사본을 따로 만들고, 되돌릴 때는 이전 커밋의 `scripts/hermes/install.sh`로 다시 설치한다(`rollback.sh`는 플러그인과 서비스를 내리는 도구라 이전 버전으로 돌아가지 않는다). DB는 더하기만 하므로 옛 플러그인도 읽는다.

## 7. 변경 성격
여러 기능의 통합이다. 4절에 적은 것 말고는 각 브랜치의 동작을 바꾸지 않는다.

## 8. 시험

앱 시험은 `apps/macos/HejoApp/Tests/HejoAppTests/`, 플러그인 시험은 `plugin/tests/` 아래다. 상태는 모두 '명세'이고 코드는 구현 때 쓴다.

| 시험 | 내용 | 파일 | 기대값 출처 | 담당 |
| --- | --- | --- | --- | --- |
| TEST-01 | 후속 답의 펜스 저장, 보고·깨우기 뒤 제외, 파일 시각 기준, 음성 표시 없음 | `test_follow_up_artifacts.py` | 약속 2·3(사용자 승인), 계약 6절 **아티팩트** | P1 |
| TEST-02 | 음성 전달에 아티팩트 안내·고친 판·보냄 표시 없음. 함께 온 맥락은 `400`이고 아무것도 저장하지 않음 | `test_voice_turn.py`, `test_contract_examples.py` | 약속 4(사용자 승인), 계약 6절 **음성 전달** | P1, P2, D2 |
| TEST-03 | 헤드의 개발 도구와 개발팀장 도구가 통로로 본체에 닿고 다른 직원은 거절됨 | `test_devroom_home_profile.py`, `test_tools_two_process.py` | 계약 1.9.1절 | P4 |
| TEST-04 | 채팅·설정·아티팩트·스킬·금융이 한 번에 하나만 보임. 저장 안 한 스킬 글 확인과 보던 대화로 돌아가기 유지 | `Terminal/ScreenSwitchTests.swift` | 약속 6, 두 브랜치의 기존 시험 | U1 |
| TEST-05 | 앱이 글을 바꾼 뒤 ⌘Z를 눌러도 채팅 입력창이 죽지 않음 | `Terminal/ComposerUndoTests.swift` | 앱이 종료되지 않고 글이 어긋나지 않음 | 통합 담당 |
| TEST-06 | 창 시험 묶음이 서로 겹치지 않음 | 앱 전체 시험 3회 | 약속 10 | W1, 통합 담당 |
| TEST-07 | 질문 카드가 열린 채 고치기는 `mode` 없음, 일반 글은 `.steer` | `Terminal/ArtifactSendModeTests.swift` | AC-07, 계약 6절 **고치기 맥락**(steer와 함께면 `400`) | U1 |

TEST-05에서 실제로 앱이 꺼지면 고친 뒤 릴리스한다.

**돌릴 검사.** 각 브랜치가 고치거나 들여온 시험 도구를 모두 넣었다.

| 묶음 | 명령 | 이유 |
| --- | --- | --- |
| 플러그인 전체 | `bash scripts/test-plugin.sh` | 웹앱의 JS 시험도 여기서 돈다. 브라우저 시험은 `HEJO_TEST_BROWSER`를 지정해야 돌므로 따로 한 번 더 돌린다. 건너뛴 시험 수와 이유를 적는다 |
| 앱 | HejoCore `swift test`, `bash scripts/test-app.sh` 3회 | |
| 음성 | `bash scripts/test-voice.sh` | voice-call |
| 웹앱 화면 | `bash scripts/webapp/check-webkit.sh` | webapp-ios |
| 시험 실행기 | `scripts/plugin-tests/test_runner.py` | fix-flaky-plugin-tests |
| 설치 | `bash scripts/hermes/test-install.sh` | head-tool-relay가 `install.sh`를 고쳤다 |
| 패키지·릴리스 | `scripts/package/test_*.py` 전부 | voice-call이 `build-app.sh`를 고쳤다 |
| 검사기 자체 | `bash scripts/hermes/test-check-compat.sh`, `scripts/hermes/test_*.py` 전부 | 앞 명령은 `test_*.py` 중 둘만 돌린다 |
| 실제 Hermes(격리) | `check-compat.sh --hermes-ref v1.0.7` 기본(웹앱 포함), `--devroom-profile`, `--skills`, `--follow-up`, `--agent-tools`, `--vault`, `--learning` | 도구 통로와 후속 답이 훅·금고·학습 알림까지 고쳤다 |
| 계약·개인정보 | `check-examples.py`, `check-private.sh`와 `--self-test`, `--history` | |

넣지 않은 것: `scripts/studio/`·`scripts/finance/`의 시험(합치는 브랜치가 그 폴더를 고치지 않았다), `--bridge-events`(판정 없이 관측만 한다). 자동으로 확인할 수 없는 것: 실제 통화, 아이폰, 설치한 앱 화면.

## 9. 작업 범위와 갈래
병렬 갈래: 있음(11개, 서로 선행 없음). 가장 긴 선행 사슬은 1이다. 커밋은 통합 담당만 만들며 순서는 아래 1~4단계다.

**1단계 병합. 시작 전(통합 담당).** 새 worktree에서 앞의 4개를 하나씩 병합한다. 나머지 7개는 겹치지 않는 변경을 모두 넣은 파일을 만들고, 넣지 못한 덩어리는 브랜치별 목록으로 저장소 밖에 둔다. 갈래는 자기 파일에 그 덩어리를 옮긴다.

**갈래 공통.** 담당 파일은 Write/Edit로만 고친다. 셸로 파일을 고치지 않는다. 커밋하지 않는다. 자기 파일을 고친 모든 브랜치의 의도(커밋, `docs/changes/`)를 읽고 최종본 하나를 만든다. 자동으로 합쳐진 줄도 뜻이 맞는지 본다. 전체 앱 빌드는 하지 않는다(메모리 보호). 확인은 문법 검사까지 하고, 시험은 통합 뒤에 돈다. 보고: 옮긴 덩어리, 뺀 줄과 이유, 새 시험, 확신이 없는 곳.

| ID | 맡은 일 | 난이도 |
| --- | --- | --- |
| D1 | 계약·구조 문서와 약속 8·9. 2단계는 약속 2~4의 문장과 거절 예시 | 어려움 |
| D2 | 플러그인 계약 예시 시험. 3단계는 개수 408 | 보통 |
| P1 | 답 처리 엔진. 1단계는 약속 1·8, 3단계는 약속 2~4 | 어려움 |
| P2 | 서버 요청·저장·조립과 약속 8의 `constants.py`. 3단계는 약속 4의 `400` | 보통 |
| P3 | Hermes 연결과 음성 턴 | 보통 |
| P4 | 도구 통로와 약속 5 | 보통 |
| H1 | 호환 검사기와 가짜 모델 서버 | 보통 |
| C1 | 앱 통신 모델과 계약 예시 시험 | 보통 |
| U1 | 화면 전환과 약속 6·7 | 어려움 |
| U2 | 채팅 화면(스크롤, 읽음, 통화 표시, 개발실 줄) | 어려움 |
| W1 | 창 시험 차례와 약속 10 | 단순 |

**1단계 끝(통합 담당).** 줄 누락 대조와 충돌 표식 0개를 확인하고 병합 커밋을 만든다(부모: 앞의 병합 결과와 나머지 7개의 끝 커밋). 빌드 오류와 시험 실패는 이어지는 `fix:` 커밋으로 고친다.

**2단계 계약 보충.** 약속 2~4의 문장과 거절 예시만 담은 `contract:` 커밋을 만든다(`docs/api-contract.md`와 `docs/api-examples/`만). 앞뒤로 `check-private.sh`와 `check-examples.py`를 통과시킨다.

**3단계 보충 구현.** 같은 갈래(P1, P2, D2, 필요하면 C1)가 약속 2~4의 코드와 TEST-01·02를 더한다. 통합 담당은 TEST-05를 확인한다.

**4단계 점검과 릴리스 준비.** 8절의 검사를 모두 돌리고, 구현에 참여하지 않은 하위 에이전트가 서버, 앱, 계약·검사기를 나눠 검토한다. 지적을 처리한 뒤 `bash scripts/release.sh auto --prepare`로 릴리스 커밋과 ZIP을 만든다. 이 검토는 자체 점검이며 독립 검증으로 세지 않는다. 푸시 승인 요청에는 '부분 완료·독립 검증 없음'을 적고, GitHub 공개와 서버 게시 전에 다른 모델의 검증을 받을지 사용자에게 묻는다.

**갈래 담당이 없는 겹침 파일.** 글자 충돌은 없지만 둘 이상이 고친 파일이다. 통합 담당이 1단계 끝에 양쪽 의도를 읽고, 4단계 검토자도 이 목록을 받는다: `PetBubbleNotice.swift`, `PetController.swift`, `SettingsAnchor.swift`, `SettingsSearch.swift`, `SettingsContext.swift`, `SettingsServerAPI.swift`, `ControlRoomTabView.swift`, `StudioWorkspaceModel.swift`, `FormattedMessageText.swift`, `TopicStartTests.swift`, `plugin/hejo_app/head/types.py`.

**임시 폴더.** 저장소 밖의 `/tmp/hejo-integrate`(충돌 목록, 대조 스크립트, 시험 기록)는 릴리스 커밋과 보고가 끝나면 지운다. 증거로 남길 기록은 요약해 `impl-report.md`에 옮긴다.

금지: 실제 `~/.hermes`·키체인·호스트 서비스, 각 브랜치의 worktree 수정, 새 기능 추가, 시험 기대값 낮추기.

호스트의 범위 경고에는 브랜치가 원래 고친 파일이 많이 나온다. 병합으로 들어온 파일이다.

## 10. 미확정
없음. 버전은 사용자가 따로 정하지 않으면 0.8.13이다. 실제 통화, 아이폰, 설치한 앱 화면은 자동으로 확인할 수 없어 배포 뒤 사용자가 본다.

## 11. 사용자 확인
- 범위: 시작 화면에서 승인(2026-12-23).
- 계약 보충 세 건: 질문 도구로 물어 모두 승인받았다(2026-12-23).
  - 약속 2: 나중에 온 답의 결과물도 저장한다. 헤드의 보고·깨우기에 이어진 답, 금융 공간, 고객 채널은 제외하고 파일은 원래 질문을 시작한 뒤에 만들어진 것만 저장한다.
  - 약속 3: 음성 글에 이어 나중에 온 답에는 음성 표시를 붙이지 않는다.
  - 약속 4: 음성 전달에는 아티팩트 안내를 붙이지 않고, 음성 글과 고치기 요청이 함께 오면 `400`으로 거절한다. 예시 파일 1개를 더한다.
- 구현 중 추가 승인 세 건: 질문 도구로 물어 승인받았다(2026-12-23). 셋 다 계약 문장을 먼저 고친 뒤 구현한다.
  - 아티팩트 요청 상태("고친다"): 실패와 다시 시도는 원래 답을 기준으로 정하고, 나중 답이 진행 중이면 '작업 중'이다. 둘 중 하나라도 결과물을 저장하면 요청이 끝난다.
  - Hermes v1.0.7의 묶인 답("고친다"): Hermes가 백그라운드 알림과 내 질문을 한 차례로 처리하면 답 하나를 내 질문의 답으로 보이고 보안 입력도 평소처럼 쓴다. 고친 뒤 실제 v1.0.7로 다시 검사한다.
  - 웹앱의 결과물("칩을 만들고 릴리스"): 웹앱 채팅에 결과물의 제목과 종류를 보이는 칩을 새로 만든다. 웹페이지와 그림은 실행하지 않고 원문으로 보인다. 9절의 갈래에 없던 일이라 웹앱 갈래 하나(`plugin/dashboard/webapp/`와 그 시험)를 더한다.
