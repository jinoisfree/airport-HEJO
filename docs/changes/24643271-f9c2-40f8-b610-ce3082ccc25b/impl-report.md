# 구현 인계 24643271-f9c2-40f8-b610-ce3082ccc25b

1. [인계서](handoff.md) 기준은 hejo/v1의 5637ad0b772997869dbbc2414d2d6b2b39223cee다. 교차개발 병렬모델구현, 일반 위험도, 필요 증거 1·2.
2. 세 갈래 구현을 마쳤다. 최종 판정과 기준 브랜치 통합은 남았다.
3. Hermes 목록을 ModelCatalog가 제공자 ID로 거르고 모델 이름과 날짜를 변환한다. ReasoningName은 추론 글자를 정한다. AgentSelectionDisplay는 주제 설정, 직원 설정, 목록의 현재 모델 순서로 표시한다.
4. NAME은 앞부분 비교와 옛 표시 정규식을 교체했다. TERM은 칩과 팝오버의 원시 ID·서버 label 표시를 없앴다. SETUI는 설정과 개발실의 글자를 바꾸고 직원 설정 저장 직후 알림을 보낸다. TerminalModel은 같은 직원의 목록과 설정만 다시 읽는다.
5. 제품 설계 변경 없음. 배정된 시작점 48392016693f49f6ec1e7c0693e536f59a4e3e5b는 인계 기준보다 네 커밋 뒤다. 겹치는 TerminalModel 변경은 답변 읽음과 전송 초안 처리다. 계획 담당의 병합 보완 지시가 필요하다.
6. 같은 대상의 재조회가 겹치면 마지막 요청을 우선한다. 팝오버는 열 때 부여한 식별자로 닫힌 화면의 응답을 버린다. 임시 코드 없음.
7. 표시와 제공자 필터의 의미가 바뀌었다. 개발실 StudioDevelopmentView.swift 124행 `Text(StudioOptionLabel.model($0)).tag($0)`, 129행 `Text(StudioOptionLabel.reasoning($0)).tag($0)`로 원래 값을 유지한다.
8. ModelCatalogTests·ReasoningNameTests는 AC-1~5의 표, 검색, 제공자와 목록 밖 이름을 확인한다. ComposerPickerTests는 보조 글과 접근성 이름, ControlInventory 두 시험은 요청 횟수를 확인한다. DefaultNameDisplayTests는 기본값·주제 우선순위·팝오버 수명과 AC-11 ①~⑥을 검증한다. ModelChoiceTests·EmployeeSettingsViewTests·StudioOptionLabelTests는 설정·개발실 글자와 선택값을, SettingsEffectTests는 성공·실패·확인 거절별 알림 수를 검증한다. 기존 앞부분 일치 허용 시험은 AC-1에 따라 제외를 확인하도록 교체했다. 일반 표시·갱신 변경으로 중요 계산이나 안전 조건이 없어 변이 시험은 생략했다.
9. 증거 1·2. 로그는 구현 worktree 기준 `apps/macos/HejoApp/.build/evidence-24643271/`에 있다. Swift는 apps/macos/HejoApp에서 임시 HERMES_HOME으로 실행했다.
   - `swift test` 첫 실행 종료 1(first.log). Python 실행 파일 누락과 화면 시험 실패 후 배열 범위 오류로 중단. plugin에서 `uv sync --frozen --offline` 종료 0(uv.log), 무시되는 시험 환경만 설치했다.
   - `swift test --no-parallel` 종료 0(serial.log), 153개 모음 1058개 통과. 빌드의 기존 링크 경로·동시성·미사용 반환값 경고는 변경한 줄과 무관하다.
   - `swift test` 재실행 종료 1(swift.log), StudioDividerTests·StudioAccountSheetTests·StudioConsentWireTests 5건. `swift test --filter 'StudioDividerTests|StudioAccountSheetTests|StudioConsentWireTests'` 종료 0(studio.log), 9개 통과. `swift test --parallel --num-workers 4`는 XCTest 전용 옵션이라 종료 1(bounded.log), 시험 미실행.
   - 저장소 루트에서 `bash scripts/check-private.sh` 종료 0(private.log), `bash scripts/check-private.sh --self-test` 종료 0(self.log), `python3 -I scripts/check-examples.py` 종료 0(examples.log, 232개). `git diff --cached --check` 종료 0.
   - 다른 Swift 시험 종료 뒤 `swift test` 종료 1(final.log), StudioDividerTests·StudioAccountSheetTests·StudioKeyboardTests에서 5건. `swift test --filter 'StudioDividerTests|StudioAccountSheetTests|StudioConsentWireTests|StudioKeyboardTests'` 종료 1(studio-final.log), 키보드 시험 48·49·63행 실패. `swift test --filter StudioKeyboardTests` 종료 0(keyboard.log).
10. 실제 Hermes·키체인·구독 로그인은 시험하지 않았다. anthropic의 API 키 연결도 같은 제공자 ID로 표시된다.
11. 범위 밖 개발실 병렬 시험의 실패 원인은 미확정이다. 시험 기준과 시간 제한은 변경하지 않았다.
12. 검토할 곳은 직원 전환 중 응답 격리, 저장 알림 횟수, 기준 브랜치 통합 뒤 전체 시험이다.
13. 구현 브랜치 role-workflow/19-24643271, worktree 끝 폴더 role-workflow-19-24643271, 커밋 7f5759c25f0f14a70e47f32243c0989caac75dac, 검증한 Git 트리 78cb56e98bade5b8f46efa9059cd9dd5cd0a0a71.

## 1차 보완 중간 기록

- V-1. `git merge hejo/v1`은 15dfed96a506819b004c79c69471afb71727c2d7과 StudioDevelopmentView.swift 충돌로 종료 1. 기준 브랜치의 개발 담당 선택기, 게시 화면과 composer를 보존하고 StudioOptionLabel 선언을 유지해 스테이징했다. `git diff --cached --check hejo/v1` 통과, 미해결 인덱스 없음. 별도 로그 없음.
- 기준 브랜치에서 두 선택기가 Studio/Composer/StudioComposerView.swift 161·166행으로 이동했다. MERGE 담당 파일 추가가 필요하다. 이 시점에 병합 커밋과 병합본 전체 시험은 미실행이다.
- V-2. 주제를 바꾸거나 받는 직원이 없어지면 TerminalModel은 기존 조회를 취소하고 composerKey와 ComposerState를 비운다. 이전 대상의 모델과 추론 기본값이 새 조회를 기다리는 동안이나 직원 미선택 상태에서 칩에 잠시 남는 현상을 막는다. 주제별 초안과 서버 설정은 지우지 않는다.

## 2차 보완 결과

- V-1. 병합 커밋 `2817836983a85199ea11d9071b7918351e0aa1fd`의 부모는 `7f5759c25f0f14a70e47f32243c0989caac75dac`와 `15dfed96a506819b004c79c69471afb71727c2d7`다. 로컬 hejo/v1과 origin/hejo/v1 모두 조상이다. 기준 대비 1차 21파일과 StudioComposerView.swift만 달라졌다.
- V-4. MERGE 담당이 StudioComposerView.swift 161행을 `Text(StudioOptionLabel.model($0)).tag($0)`, 166행을 `Text(StudioOptionLabel.reasoning($0)).tag($0)`로 변경했다. StudioDevelopmentView.swift 4행의 선언과 새 개발 담당·게시·입력창 구조, 원래 바인딩·연동 불가·studioControl은 유지했다. 시험과 수락 기준은 변경하지 않았다.
- 로그 폴더는 구현 worktree의 `apps/macos/HejoApp/.build/evidence-24643271/merge/`다. Swift 명령은 각 worktree의 apps/macos/HejoApp에서 임시 HERMES_HOME으로 실행했다.
  - 병합본 `swift test --no-parallel` 종료 0(serial.log). 162개 모음 1,088개 통과.
  - 병합본 `swift test` 종료 1(parallel.log). 1,088개 중 StudioDividerTests.adjustsManagementWidthAndKeepsItAcrossSearchAndCompactLayout 한 건 실패.
  - 기준 `15dfed96a506819b004c79c69471afb71727c2d7`을 임시 worktree에 분리하고 plugin에서 `uv sync --frozen --offline` 종료 0(control-uv.log). 기본 `swift test` 종료 1(control.log). 159개 모음 1,073개 중 같은 시험 한 건만 실패했다. 두 로그 모두 StudioDividerTests.swift:44:17의 ready 검사다. 변경 전에도 재현되며 근본 원인은 미확정이다. 임시 worktree와 상위 임시 폴더를 정리했다.
  - 루트 `bash scripts/check-private.sh` 커밋 전·후 종료 0(precommit.log, private.log, 948파일), `bash scripts/check-private.sh --self-test` 종료 0(self.log), `python3 -I scripts/check-examples.py` 종료 0(examples.log, 232개).
  - `git diff --check hejo/v1 HEAD`와 `git merge-base --is-ancestor` 두 기준 확인 모두 종료 0. 별도 로그 없음.

## 3차 보완

기준 `2817836983a85199ea11d9071b7918351e0aa1fd`, 구현 `321fa4cd8db90ccdabed07d34772f692aecc6ac1`, 검증한 트리 `1d73f8d1537190abbb1d8ae265bd5936f4f4cb85`. 일반 위험도, 증거 수준 1·2. 교차개발 병렬모델구현으로 CAT 다음 UI를 수행했다. 인계서 3차 보완과 설계 차이 없음.

- CAT은 기존 정확 일치 조건이 직원별 제공자를 제외하던 문제를 고쳤다. ModelCatalog는 a90530c의 계열 규칙을 복구하고 같은 제공자의 최신 버전을 우선해 별칭을 표시한다. 후보가 없으면 전체 목록을 찾고 그래도 없으면 별칭만 보인다. 숫자 꼬리 단위를 표시하고 별칭 행에 자동 최신을 붙인다. 모델 목록과 버전은 하드코딩하지 않았다.
- UI는 AgentSelectionDisplay, AgentModelChoiceText, AgentTabViews, StudioOptionLabel, StudioComposerView에서 각 화면의 목록을 사용한다. 설정 태그는 AgentTabViews.swift 408행의 entry.agentRef, 개발실 태그는 StudioComposerView.swift 162행의 원래 문자열이다.
- ModelCatalogTests는 직원 제공자 선택, 버전 숫자 비교, 변형·날짜·검색·꼬리 처리를 검증한다. 1차의 직원 제공자 제외 기대값은 개정 AC-1로 교체했다. DefaultNameDisplayTests와 ComposerPickerTests는 Claude 기호·기본 표시·팝오버와 별칭 및 고정 버전 양방향 PUT을 확인한다. ModelChoiceTests와 StudioOptionLabelTests는 설정 태그와 개발실 표시를 확인한다.

로그는 구현 worktree의 `apps/macos/HejoApp/.build/evidence-24643271/third/`에 있다. Swift 시험은 각 사본의 apps/macos/HejoApp에서 임시 HERMES_HOME으로 실행했다.

| 명령 | 종료 코드와 결과 | 로그 |
|---|---|---|
| swift test --no-parallel | 0, 162개 모음 1,092개 통과 | serial.log |
| swift test | 1, StudioDividerTests 44행과 StudioKeyboardTests 48·49·62행에서 총 4건 | parallel.log |
| swift test --filter 'StudioKeyboardTests\|StudioDividerTests\|StudioOptionLabelTests\|ModelCatalogTests\|ComposerPickerTests\|DefaultNameDisplayTests\|ModelChoiceTests' | 1, 키보드 3건. 기준 사본에서도 종료 1, 동일한 세 줄 | focus.log, control-focus.log |
| swift test --filter StudioKeyboardTests | 0, 단독 통과 | keyboard.log |
| 기준 커밋 사본 swift test --skip-build | 1, 너비 조절 1건과 StudioConsentWireTests 4건 | control.log |
| CAT 임시 사본 swift test --filter ModelCatalogTests | 1, 직원별 Claude 조건을 제거한 변이를 familyRuleUsesSlug 등이 탐지 | mutation.log |
| bash scripts/check-private.sh | 0, 948파일 | private.log |
| bash scripts/check-private.sh --self-test | 0 | self.log |
| python3 -I scripts/check-examples.py | 0, 232개 | examples.log |

병렬 실패는 너비 조절과 키보드 모두 변경 전에도 재현됐다. 키보드 실패는 동일 필터로 재현했고 기준 전체 병렬 실행에서는 발생하지 않았다. 정확한 원인은 미확정이다. 시험 제한 시간과 수락 기준은 유지했다. 비교·변이 사본은 정리했다. 실제 직원 제공자와 구독 인증 방식은 확인하지 않았으며 릴리스·설치·푸시는 실행하지 않았다.
