## 검증 판정: 24643271-f9c2-40f8-b610-ce3082ccc25b / 모델·추론 풀네임 표시와 구독 제공자만 보이기

1. **판정: 부분 완료** (1차 검토)

2. **검증 조건:** 교차 모델. 설계·검증 담당이 같은 대화에서 검토했고, `handoff.md`·`impl-report.md`·실제 diff를 처음부터 다시 읽었다. 검토한 코드는 worktree `role-workflow-19-24643271`, 브랜치 `role-workflow/19-24643271`, 커밋 `7f5759c25f0f14a70e47f32243c0989caac75dac`(부모 `4839201`)이다.

3. **설계 적합성(4.2):** 적합하다.
   - AC-1~11이 사용자 요구 세 가지(구독 로그인 제공자만, 점 버전 이름의 자동 적용, 기본 모델·추론 풀네임)를 모두 덮는다.
   - 계약은 바꾸지 않았다. 앱 안 알림으로 갱신하는 방식은 계획 검토 R1을 받아들인 것이다.
   - 설계의 한계 `[확인]`: Hermes가 `anthropic` 하나로 Claude 로그인과 API 키를 함께 다루므로, API 키로 연결해도 Claude 구독처럼 보인다. 사용자에게 알린 가정이며 결함이 아니다.

4. **직접 확인한 것:**
   - **diff 대조:** 변경 파일 21개가 모두 세 갈래의 담당 파일 안이다. 보고에 없는 파일은 없다.
     - 이름 규칙(`ModelCatalog.baseDisplayName`·`splitDate`·`subtitle`)이 AC-2 표와 맞는다.
     - 제공자 비교는 정확 일치이고, 앞부분 비교는 제거됐다.
     - 칩·팝오버는 `AgentSelectionDisplay` 한 곳에서 우선순위를 정한다(주제 값 → 직원 설정 → 목록의 현재 모델).
     - 알림은 저장 성공 직후 보내고, 받을 때는 같은 직원일 때만 `reloadComposerModels`를 부른다. 그 안에서 세대 번호와 `composerKey`·직원 이름을 확인한다.
     - 설정 창과 개발실은 글자만 바꾸고 태그는 원래 값 그대로다(`StudioDevelopmentView.swift` 124·129행).
   - **시험 실행:** worktree의 `apps/macos/HejoApp`에서 임시 `HERMES_HOME`으로 `swift test --filter 'ModelCatalogTests|ReasoningNameTests|DefaultNameDisplayTests|ComposerPickerTests|ModelChoiceTests|SettingsEffectTests|StudioOptionLabelTests|EmployeeSettingsViewTests|ControlInventoryComposerTests|ControlInventoryTests'`를 돌렸다. 종료 0, 16개 모음 152개 시험 통과(로그 `/tmp/verify-24643271.log`, 검토 뒤 삭제 가능).
   - **수락 시험 대응:** AC-4 변환 사례(`현재: Sonnet 5.5`)가 `ModelCatalogTests:146`·`ComposerPickerTests:160`·`ModelChoiceTests:141`에 있다. AC-11 ①~⑥은 `DefaultNameDisplayTests`(32·53·68·87·106·122행)에, 보내는 쪽은 `SettingsEffectTests:575`에 있다.
   - **증거 수준:** 1·2에 도달했다(대역 통합). 실제 Hermes 실행은 요구 범위 밖이다.
   - **기준 브랜치 대조(읽기 전용):**
     - 로컬 `hejo/v1`의 끝은 `15dfed9`이고, 원격 추적 `origin/hejo/v1`의 끝은 `4839201`이다.
     - 구현 커밋에는 `00e7af7`·`cc28fea`·`26e3648`·`5637ad0`·`15dfed9` 다섯 커밋이 없다.
     - `git merge-tree --write-tree 7f5759c 15dfed9`를 돌리면 `StudioDevelopmentView.swift`에서 내용 충돌이 난다. 같은 파일에 `15dfed9`가 개발 담당 선택기 등을 더했다. 자동 병합되는 겹침 파일은 `AgentSettingsModel.swift`·`AgentTabViews.swift`·`TerminalModel.swift` 세 개다.

5. **지적 목록:**
   - **V-1 (차단, 보낼 곳: 구현):**
     - 위치: 브랜치 `role-workflow/19-24643271` 전체.
     - 위반 기준: 40-paseo-role-workflow 2절(푸시 전에 기준 브랜치의 로컬 HEAD를 대상 커밋에 포함), 인계 기준 `5637ad0`.
     - 근거: 4절의 기준 브랜치 대조. 이 상태로는 푸시 대상이 될 수 없다.
     - 할 일: 로컬 `hejo/v1`(`15dfed9`)을 merge하고 충돌을 정리한 뒤 전체 시험을 다시 돌린다. 충돌 정리의 기준은 두 변경을 모두 살리는 것이다. `15dfed9`의 개발 담당 선택기·`StudioPublishingView(model: assigned, …, baseline:)`·`composer` 변경은 그대로 두고, `StudioOptionLabel` 선언과 두 선택 상자의 `Text(StudioOptionLabel.…($0)).tag($0)`를 그 위에 다시 적용한다. 병합 결과 파일에 `HejoCore` import가 있어도 무해하다.
   - **V-2 (비차단, 보낼 곳: 구현):**
     - 위치: `TerminalModel.swift`의 주제 선택 끝 `composer = ComposerState()`와 `composerTargetChanged`의 `profile == nil` 분기.
     - 위반 기준: 30-verification 4.1(보고되지 않은 동작 변경).
     - 근거: 주제를 바꾸거나 받는 직원이 없을 때 입력창 사본을 비우는 동작이 새로 생겼는데, impl-report에 이 동작 변경이 적혀 있지 않다. AC-11의 격리 취지에 맞으므로 코드 수정은 요구하지 않는다.
     - 할 일: impl-report에 변경 이유와 영향(이전 직원 칩이 잠깐 남던 현상이 없어짐)을 적는다.
   - **V-3 (기술 부채, 기록만):**
     - 기본 병렬 `swift test`에서 Studio UI 시험 5건(StudioDivider·StudioAccountSheet·StudioKeyboard)이 실패하고, 단독으로나 순차(`--no-parallel`)로 돌리면 통과한다(impl-report 9항).
     - 변경 파일과 관련이 없어 보이지만 아직 확정하지 않았다. V-1 뒤의 재실행에서 다음 V-1 보완 절차에 따라 판별한다.

6. **기획설계로 넘긴 것:** 없음.

7. **미검증 범위와 남은 위험:**
   - 병합 뒤 전체 시험이 아직 없다.
   - 실제 Hermes·실제 구독 로그인 화면에서의 표시는 확인하지 않았다(설계 증거 수준 밖).

8. **미완료 원인 분류: 환경·외부 요인.**
   - 구현 worktree가 원격 추적 끝 `4839201`에서 만들어졌다. 계획 기준 `5637ad0`과 그 뒤의 다른 작업 커밋 `15dfed9`가 빠진 채 시작됐다. 구현 오류는 아니다.
   - 완료까지 남은 조건: V-1 병합과 충돌 정리, 병합 커밋에서 전체 시험(아래 보완 절차), `check-private.sh`·`--self-test`·`check-examples.py` 통과, impl-report 갱신(V-2 포함).

9. **현재 명세 반영 요청:** 완료 판정 뒤 처리한다. `hejo-v1-1/handoff.md` REQ-16의 AC-01·03·09가 이 작업의 REQ-MN AC-1~4·11로 대체됐음을 현재 명세에 반영해야 한다.

### V-1 보완 절차 (구현 담당)

1. worktree에서 `git merge hejo/v1`(로컬 브랜치, `15dfed9`)를 실행한다. rebase·force는 쓰지 않는다. 충돌은 V-1 기준으로 정리한다. 두 작업의 의도를 판단해야 하는 충돌이 나오면 멈추고 보고한다.
2. `apps/macos/HejoApp`에서 임시 `HERMES_HOME`으로 `swift test --no-parallel`을 돌린다. 종료 0이어야 한다.
3. 같은 폴더에서 기본 `swift test`를 돌린다. Studio 시험만 실패하면, 이 작업을 넣지 않은 `15dfed9`를 임시 worktree에서 같은 명령으로 한 번 돌려 같은 실패가 나는지 기록한다. 임시 worktree는 정리한다. 이 작업 파일이 걸린 실패가 있으면 고친다.
4. 저장소 최상위에서 `bash scripts/check-private.sh`, `bash scripts/check-private.sh --self-test`, `python3 -I scripts/check-examples.py`를 돌린다.
5. impl-report에 병합 커밋 해시·종료 코드·로그 경로·V-2 설명을 덧붙이고 result로 보고한다. git push는 하지 않는다.

---

## 검증 판정 (2차): 24643271-f9c2-40f8-b610-ce3082ccc25b

1. **판정: 부분 완료**

2. **검증 조건:**
   - 교차 모델이고, 같은 대화에서 검토했다.
   - 검토한 상태: worktree `role-workflow-19-24643271`, `HEAD` `7f5759c`, `MERGE_HEAD` `15dfed96a506819b004c79c69471afb71727c2d7`. 병합은 커밋되지 않았고 스테이징만 된 상태다.
   - 로컬 `hejo/v1`은 여전히 `15dfed9`다(검토 시점 확인).

3. **설계 적합성(4.2):** 1차 판정과 같다.
   - 다만 AC-9의 적용 위치가 기준 브랜치 변경으로 옮겨졌다. 두 선택 상자가 `App:Studio/Composer/StudioComposerView.swift`로 이동했다.
   - 그래서 인계서 AC-9에 새 위치를 적었다(handoff.md 2절 AC-9의 "2차 보완"). 요구·AC 자체는 바뀌지 않는다.

4. **직접 확인한 것:**
   - **충돌 정리:** `StudioDevelopmentView.swift`는 기준 브랜치의 개발 담당 선택기·게시 화면·`StudioComposerView` 호출을 보존했다. 그 위에 `StudioOptionLabel` 선언(4행)만 남았다.
   - **AC-9 누락:** `StudioComposerView.swift` 159~167행의 두 선택 상자는 아직 `Text($0)`로, 원래 값을 그대로 보인다. 지금 병합본은 AC-9를 충족하지 않는다.
   - **구현 담당의 판단:** 구현 담당은 MERGE 갈래의 담당 파일 밖이라 멈추고 보고했다. 규칙대로 한 것이다.
   - **호스트의 범위 경고 12건:** `AgentSettingsModel.swift`, `SettingsContext.swift`, `StudioAssignment.swift` 등이 대상이다. 모두 `hejo/v1`에서 병합으로 들어온 변경이며, `git diff --cached hejo/v1 --stat`으로 보면 기준 대비 차이는 1차 구현 21파일뿐이다.
   - 이 작업의 갈래 밖 수정이 아니므로 지적하지 않는다.

5. **지적:**
   - **V-1:** 진행 중이다. 충돌 정리는 끝났고, 병합 커밋과 전체 시험이 남았다.
   - **V-2:** 수정됐다. impl-report "1차 보완 중간 기록"에 설명이 있다.
   - **V-3:** 기술 부채로 기록만 한다. 1차와 같다.
   - **V-4 (차단, 보낼 곳: 기획설계 → 구현):**
     - 위치: `StudioComposerView.swift` `options`.
     - 위반 기준: AC-9.
     - 근거: 위 4항의 AC-9 누락.
     - 처리: 기획설계가 AC-9 위치를 보완했고, 이 파일을 담당 파일에 넣은 보완 계획을 낸다.

6. **기획설계로 넘긴 것:** V-4(처리함).

7. **미검증:** 병합 커밋, 병합본 전체 시험, 개인정보·계약 검사.

8. **미완료 원인: 환경·외부 요인.** 계획 이후 기준 브랜치가 앞서 나갔고, 그 과정에서 대상 코드가 다른 파일로 옮겨졌다. 완료 조건은 1차의 V-1 보완 절차 2~5에 V-4 적용을 더한 것이다.

---

## 검증 판정 (3차, 최종): 24643271-f9c2-40f8-b610-ce3082ccc25b

1. **판정: 완료**

2. **검증 조건:**
   - 교차 모델이다. 구현은 별도 구현 대화와 그 하위 에이전트가 했다. 설계·검증 담당이 같은 대화에서 handoff·impl-report·실제 diff를 다시 읽고 검토했다.
   - 검토한 코드: worktree `role-workflow-19-24643271`, 브랜치 `role-workflow/19-24643271`, 커밋 `2817836983a85199ea11d9071b7918351e0aa1fd`. 부모는 `7f5759c`와 `15dfed9`이고, 작업 트리는 깨끗하다.

3. **설계 적합성(4.2):** 적합하다.
   - AC-1~11이 요구 세 가지를 덮는다. 병합 뒤 AC-9의 위치는 2차 보완대로 `StudioComposerView.swift`다.
   - 설계와 달라진 구현은 없다.
   - 알려진 한계: Hermes가 Anthropic API 키 연결을 같은 `anthropic` 제공자로 주므로, API 키로 연결해도 Claude 구독으로 보인다. 사용자에게 알린 가정이다.

4. **직접 확인한 것:**
   - **기준 대비 변경 범위:** `git diff hejo/v1 2817836`은 22파일이다. 1차 구현 21파일과 `StudioComposerView.swift`이고, 그 밖의 파일은 없다.
     - 호스트의 범위 경고 12건은 모두 `hejo/v1`에서 병합으로 들어온 다른 작업의 변경이다. 이 작업의 갈래 밖 수정이 아니다.
   - **자동 병합 파일:** `TerminalModel.swift`·`AgentSettingsModel.swift`·`AgentTabViews.swift` 세 파일에서 이 작업이 바꾼 줄이 병합 전(`4839201→7f5759c`)과 병합 뒤(`15dfed9→2817836`)에 같다. 각 파일의 바꾼 줄을 정렬해 해시로 비교했다.
   - **V-4:** `StudioComposerView.swift` 161·166행이 `Text(StudioOptionLabel.model/reasoning($0)).tag($0)`다. 태그는 원래 값이다.
   - **수락 시험 재실행:** 병합 커밋에서, worktree의 `apps/macos/HejoApp`, 임시 `HERMES_HOME`으로 돌렸다.
     - 명령: `swift test --filter 'ModelCatalogTests|ReasoningNameTests|DefaultNameDisplayTests|ComposerPickerTests|ModelChoiceTests|SettingsEffectTests|StudioOptionLabelTests|EmployeeSettingsViewTests|ControlInventoryComposerTests|ControlInventoryTests|StudioComposerTests|StudioDevelopmentTests'`
     - 결과: 종료 0, 18개 모음 162개 통과(로그 `/tmp/verify-24643271-merge.log`).
   - **구현 담당의 전체 시험 로그 확인** (worktree `apps/macos/HejoApp/.build/evidence-24643271/merge/`):
     - `serial.log`: `--no-parallel` 실행, 162개 모음 1088개 통과.
     - `parallel.log`: 기본 병렬 실행, `StudioDividerTests.swift:44` 1건 실패.
     - `control.log`: 이 작업을 넣지 않은 `15dfed9`에서도 같은 줄 1건이 실패한다.
     - 따라서 병렬 실패는 이 작업과 무관한 기존 문제(V-3)다.
   - **검사 직접 실행** (worktree 최상위): `bash scripts/check-private.sh` 종료 0(파일 948개), `bash scripts/check-private.sh --history` 종료 0, `python3 -I scripts/check-examples.py` 종료 0(232개).
   - **증거 수준:** 1·2에 도달했고, 이것이 요구 수준이다.
   - **기준 포함:** 로컬 `hejo/v1` = `15dfed9`, 원격 `origin/hejo/v1` = `4839201`(`ls-remote` 확인). 둘 다 대상 커밋의 조상이다(구현 보고의 `merge-base --is-ancestor` 종료 0, 부모 확인).

5. **지적과 처분:**
   - **V-1:** 수정됐다(병합 커밋 `2817836`).
   - **V-2:** 수정됐다(impl-report에 설명).
   - **V-4:** 수정됐다(`StudioComposerView.swift` 161·166행).
   - **V-3 (기술 부채):** `StudioDividerTests` 병렬 실행 실패는 기준 커밋에서도 재현된다. 별도 작업 후보다.
   - 미해결 차단 지적은 없다.

6. **기획설계로 넘긴 것:** 없음.

7. **미검증 범위와 남은 위험:**
   - 실제 Hermes와 실제 구독 로그인 화면에서 앱이 어떻게 보이는지는 확인하지 않았다(요구 증거 수준 밖).
   - Hermes가 모델 ID 꼴을 크게 바꾸면 이름이 ID 그대로 보일 수 있다. 이름을 지어내지 않도록 의도한 동작이다.

8. **미완료 원인:** 해당 없음.

9. **현재 명세 반영:**
   - 이 작업의 handoff.md(REQ-MN)가 모델 표시·거르기·기본값 표시의 현재 명세다. `hejo-v1-1/handoff.md` REQ-16의 AC-01·03·09는 이 문서의 AC-1~4·11로 대체됐다.
   - 다른 작업의 인계서는 고치지 않고, 대체 관계를 이 문서와 handoff.md 1절에 남긴다.
   - 계약 변경은 없다.

10. **푸시:**
    - 대상: 저장소 `작업 저장소`, 원격 `origin`, 브랜치 `hejo/v1`, 커밋 `2817836983a85199ea11d9071b7918351e0aa1fd`.
    - 이 푸시에는 아직 원격에 없는 기준 브랜치의 다른 작업 커밋 5개(`cc28fea`·`00e7af7`·`26e3648`·`5637ad0`·`15dfed9`)도 함께 올라간다.
    - 완료 판정은 푸시 승인이 아니다.

---

## 검증 판정 (4차, 3차 보완 최종): 24643271-f9c2-40f8-b610-ce3082ccc25b

1. **판정: 완료**

2. **검증 조건:**
   - 교차 모델이고, 같은 대화에서 검토했다. handoff.md "3차 보완"·impl-report "3차 보완"·실제 diff를 다시 읽었다.
   - 검토한 코드: worktree `role-workflow-19-24643271`, 커밋 `321fa4cd8db90ccdabed07d34772f692aecc6ac1`. 부모는 `2817836`이고, 작업 트리는 깨끗하다.

3. **설계 적합성(4.2):** 적합하다.
   - 3차 보완은 릴리스 뒤 사용자 화면에서 드러난 세 결함(Claude 구역 사라짐, 별칭 버전 없음, 숫자 꼬리 미처리)을 각각 AC-1 개정, AC-12, AC-2 보완으로 덮는다.
   - 1차 설계 오류(AC-1의 정확 일치)는 기존 `a90530c` 규칙으로 되돌려 해소했다.
   - "OAuth 모델만"은 Claude·Codex 두 계열로 충족한다고 본 가정이다. 사용자 화면에서 최종 확인이 필요하다.

4. **직접 확인한 것:**
   - **diff 대조:**
     - `family(of:)`가 `a90530c` 규칙과 같다.
     - 별칭 해석(`displayName(for:among:)`)은 `claude-<별칭>-<버전>`이면서 변형이 없는 ID만 대상으로 한다. 같은 제공자를 먼저 보고, 그 안에서 `VersionKey`로 가장 새 것을 고른다.
     - 별칭 줄 보조 글에 `자동 최신`이 붙는다.
     - `gpt-`·`codex` 꼬리 토큰 규칙이 AC-2 보완대로다.
     - 칩·팝오버·설정 `지금:`·설정 선택 상자·개발실이 모두 목록 기반 이름 함수를 쓴다. 선택 태그와 `PUT` 값은 원래 ID다.
     - 바뀐 파일 11개가 모두 CAT·UI 갈래의 담당 파일 안이다.
   - **삭제된 시험:** 1차의 "정확 일치만" 기대 두 줄뿐이며, AC-1 개정에 따른 것이다. 다른 AC 표 행은 유지된다.
   - **수락 시험 재실행:** 커밋 `321fa4c`에서, worktree의 `apps/macos/HejoApp`, 임시 `HERMES_HOME`으로 수락 시험 12개 모음을 `swift test --filter`로 돌렸다. 종료 0, 18개 모음 166개 통과(로그 `/tmp/verify-24643271-third.log`).
     - 들어 있는 사례: `claude-example` 제공자, 칩 `Sonnet 5.5 (기본)`, `Sonnet 5.5 [1m]`, `자동 최신 · 200K`, `GPT-6.1 Terra 900K` 등.
   - **구현 담당의 전체 시험 로그 확인** (worktree `apps/macos/HejoApp/.build/evidence-24643271/third/`):
     - `serial.log`: 순차 실행, 1092개 통과.
     - `parallel.log`: 병렬 실행, 실패 4건(StudioDivider 1건, StudioKeyboard 3건).
     - `control.log`: 이 보완이 없는 기준 `2817836`에서도 병렬 실패 5건이 난다.
     - 해당 Studio 시험은 단독으로 돌리면 통과한다(`keyboard.log`).
     - 변이 시험(`mutation.log`): 직원별 Claude 조건을 빼면 ModelCatalogTests가 실패한다. 시험이 회귀를 잡는다.
   - **검사 직접 실행** (worktree 최상위): `check-private.sh` 종료 0, `check-private.sh --history` 종료 0, `check-examples.py` 종료 0(232개).
   - **기준 포함:** 원격 `hejo/v1`(`ls-remote`)과 로컬 `hejo/v1`이 모두 `2817836`이고, 이는 대상 커밋의 부모다.
   - **증거 수준:** 1·2.

5. **지적:**
   - 새 차단·비차단 지적은 없다.
   - V-3(Studio UI 시험의 병렬 실행 불안정)은 기준에서도 재현되는 기술 부채로 유지한다.

6. **기획설계로 넘긴 것:** 없음.

7. **미검증과 남은 위험:**
   - 사용자의 실제 직원 제공자 slug와 실제 Hermes 목록에서 어떻게 보이는지는 확인하지 않았다. 릴리스 뒤 사용자 화면으로 확인한다.
   - 별칭이 가리키는 실제 모델은 Hermes·Anthropic 쪽이 정한다. 앱은 목록에서 가장 새 같은 이름 모델을 표시할 뿐이다 `[가정]`.

8. **미완료 원인:** 해당 없음. 3차 보완의 발생 원인은 1차 계획의 설계 오류(기존 경로 판정 누락)와 요구 보완이었다.

9. **현재 명세 반영:** handoff.md "3차 보완"이 AC-1·AC-2를 개정하고 AC-12를 더한 현재 명세다.

10. **푸시 대상:** `origin` `hejo/v1` ← `321fa4cd8db90ccdabed07d34772f692aecc6ac1`. 이 커밋 하나만 더 올라간다. 완료 판정은 푸시 승인이 아니다.
