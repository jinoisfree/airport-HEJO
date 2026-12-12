## 검증 판정: hejo-v1-3 / 채팅 진행 표시 정리와 직원 이름 강조

1. **판정: 완료.** (2026-12-12)
2. 검증 조건: **자체 점검.** 계획 담당 대화가 하위 에이전트(Opus 5.5, 추론 medium)의 구현을 지휘했으므로 같은 대화의 이 확인은 독립 검증이 아니다. 위험도는 일반이라 독립 최종 검증이 완료 조건은 아니다. 구현 전 계획은 다른 모델의 계획 검증을 3회차에 통과했다([plan-review.md](plan-review.md)). 검토한 코드 상태: 브랜치 `hejo/v1`, 커밋 `482f750fc5ccc72d1c103fea07ffcbade514a971`(기준 `849f587` 뒤 1건, 작업 폴더 깨끗함).
3. 설계 적합성: [handoff.md](handoff.md) 보완 2의 REQ-HV13-01·02·03과 AC-01~09에 대응하는 시험 T-A1~A5, T-B1~B3이 모두 있고 기대값이 명세와 같다(시험 코드를 직접 읽어 대조).
   - 빈 말풍선: `MessageRow.agentRow`가 고객 카드가 아닐 때 `AgentRowRules.showsTextBubble`이 참일 때만 글 말풍선을 그린다. streaming이고 보일 글이 빈 경우만 거짓이다. 실패·중단 문구는 `AgentRowRules.stateLine`으로 옮겼고 글은 그대로다.
   - 작업 줄: `WorkLine`에 직원 그림이 없고, 현재 줄 들여쓰기는 `WorkLineMetrics.currentIndent`(위에 줄이 있으면 20, 없으면 0)를 쓴다.
   - 머리줄: `AgentMessageHeader`가 사진 22pt, 이름 `palette.cardInk` 12pt 세미볼드, 시각 `palette.cardSubtle` 11pt로 그린다.
   - 인계서와 다르게 된 점 두 가지(요구를 낮추지 않는다): 갈래 B가 쓰이지 않게 된 `WorkLine.profile` 속성을 지웠다. 기존 시험 `MarkdownChatWiringTests.swift:136`이 `ChatView.swift`에 `if let line = stateLine` 글을 요구해, `textBubble`이 규칙 값을 지역 값 `stateLine`으로 받아 쓴다(그 시험은 고치지 않았다. 인계서 작성 때 이 시험을 조사하지 못한 설계 누락이다).
4. 직접 확인한 것(증거 수준 2. 모두 커밋 `482f750`에서, 로그는 저장소에 남기지 않았다):
   - `swift test --filter "AgentRowTests|ChatBubbleWidthTests|MarkdownChatBodyTests|WorkLineTests|ControlInventoryMessageTests"`(`apps/macos/HejoApp`): 종료 0, 40개 통과. T-A1~A5, T-B1~B3에 해당하는 시험이 모두 통과 목록에 있다.
   - `swift test`(`apps/macos/HejoApp`): 종료 0, 940개 통과(판정 시점 1회). 구현 통합 때의 반복 실행은 7번에 적는다.
   - `bash scripts/check-private.sh` 종료 0, `--self-test` 종료 0, `--history` 종료 0. `python3 -I scripts/check-examples.py` 종료 0(예시 207개).
   - 변경 범위: `git diff --name-status 849f587 482f750`은 8개 파일이고 갈래 A·B 담당 파일과 같다. 기존 시험 파일은 `WorkLineTests.swift`에 시험 2개와 도우미를 더한 것 말고 바뀌지 않았다. 계약 문서·시안·`handoff.md`는 바뀌지 않았다.
   - 하위 에이전트 실행 기록: 네 실행 모두 모델 `claude-opus-5-5`, 추론 medium으로 사용자가 고른 값과 같다.
5. 지적 목록과 처분:
   - 차단 지적 없음.
   - **비차단 1 (절차)**: 최초 하위 에이전트 둘이 `ChatView.swift`·`ActivityViews.swift`·`ActivityText.swift`·`WorkLineTests.swift`를 Write/Edit 도구가 아닌 셸 명령으로 고쳤다. 지휘가 배정 지시문에 그 규칙을 넣지 않은 탓이다. 사용자 결정으로 새 하위 에이전트가 같은 내용을 Write로 다시 썼으나(내용 차이 0), 같은 배정 표식의 호출이 둘씩 생겨 호스트의 기계 대조는 통과하지 못했다. 코드 내용에는 영향이 없다.
   - **비차단 2 (절차)**: 커밋 `482f750`은 직전 전체 시험이 종료 1(7번의 간헐 실패)인 상태에서 만들어졌다. 그 뒤 같은 커밋에서 전체 시험을 7회(통합 때 6회, 판정 때 1회) 통과시켰다.
6. 기획설계로 넘긴 것: 없음.
7. 미검증 범위와 남은 위험:
   - **간헐 실패**: `MessageListScrollTests.s16_reopeningTopicRepeatedlyAlwaysShowsLastRowsAndRetry`(실제 창에서 3초 안에 화면 요소를 기다리는 시험)가 전체 실행에서 가끔 실패한다. 변경본 전체 실행 10회 중 2회(둘 다 커밋 전), 기준 커밋 `849f587` 전체 실행 6회 중 1회였고 단독 실행은 통과한다. 기준에서도 나므로 기존 불안정으로 보지만, 이번 변경이 직원 행 높이를 4pt 키우므로 빈도에 영향이 없다고 단정할 근거는 없다.
   - 실제 앱 화면에서의 모습(빈 말풍선이 사라졌는지, 이름이 또렷한지)은 설치 뒤 사용자가 눈으로 본다. 자동 시험은 호스팅 뷰의 크기와 화소만 본다.
   - `scripts/ui-smoke`는 실행하지 않았다. H4 단정(작업 줄 글이 보임, 중지 버튼 없음)은 이번 변경과 어긋나지 않게 설계했으나 실제 실행으로 확인하지 않았다.
   - 독립 검증(다른 모델의 구현 결과 검토)은 받지 않았다.
8. 해당 없음(완료).
9. 현재 명세 반영: 조작 목록 [controls.md](../hejo-v1/controls.md)의 H4 행은 직원 그림을 언급하지 않아 고칠 글이 없다. 계약 변경 없음. 이번 작업의 화면 규칙(REQ-HV13-01~03)의 원본은 이 폴더의 `handoff.md` 2절이다.
