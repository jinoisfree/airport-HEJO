## 구현 인계: finance-agent-turn / 금융 메뉴 탭 · 금융 총괄 직원과의 일반 대화

1. **받은 설계.** `docs/changes/finance-agent-turn/handoff.md` v5(이 브랜치의 사본), base_commit `e9da871`(실제 시작점은 그 뒤 세 커밋이 더해진 `e637af6`. 세 커밋은 금융·채팅 파일을 바꾸지 않았다). 위험도 고위험, 필요한 증거 수준 2와 앱 빌드·시험. 진행 방식은 병렬개발(이 대화가 계획·하위 에이전트 구현·통합·점검). 계획 검증 기록은 `plan-review.md`(4차 APPROVED).

2. **구현자 판단 상태.** 구현 완료. 고위험이므로 구현에 참여하지 않은 다른 모델의 검증 전까지 최대 "부분 완료"다. 이 문서의 검증은 모두 자체 점검이다.

3. **변경 후 구조.** 금융 대화는 일반 채팅 엔진이 내장 금융 공간(`projects.kind='finance'` 행 하나)의 주제로 처리한다. 금융 총괄 지정의 원본은 금융 DB(`finance_chat`의 `profile`·`revision`)이고 금융 공간의 구성원·담당과 툴셋 `hejo_finance`가 그 값을 따라간다. 도구 `hejo_finance`는 신원 확인 뒤 화면과 같은 `finance.command`로 넘기고, 도구로 장부가 바뀌면 같은 금융 DB 트랜잭션에서 변경 기록 한 건이 남는다. 앱의 금융 창은 `FinanceDesk`(장부·지정·변경 기록)와 일반 채팅의 `TerminalModel`·`ChatView`를 함께 쓴다.

4. **더한 것 / 뺀 것.**
   - 계약(커밋 `a81f8aa`, `10fc441`, `c9f77be`): 1.9.1 도구, 5절 `Project.kind`, 6절 내장 금융 공간·`finance_context`, 9.6절, 10절 열 3개, 17절 금융 총괄 대화 V7.4와 changes·change_undo. 예시 6개 삭제, 8개 추가.
   - 플러그인 추가: `hejo_app/finance_{space,lead,tool,changes,guide}.py`, 시험 `tests/finance_agent_util.py`, `tests/test_finance_{lead,talk,tool,changes}.py`.
   - 플러그인 수정: `finance.py`(`_ledger`, `actor`, changes·change_undo), `finance_store.py`, `finance_ledger.py`(`validate`), `service.py`·`engine.py`·`store.py`·`views.py`·`routing` 주변(금융 공간, `finance_context`, 역할 안내), `runtime.py`, `constants.py`, 루트 `__init__.py`, `plugin.yaml`, `README.md`.
   - 플러그인 삭제: `finance_ai.py`, `finance_ai_provider.py`, `finance_ai_context.py`, `finance_chat.py`, `finance_chat_{commands,context,history,policy,runner,topics}.py`, `finance_store`의 옛 주제 이관·백업 코드, 관련 시험 12개. 결산 보고가 쓰던 함수는 `finance_reports`에 남겼다.
   - 앱 추가: `Terminal/Model/FinanceDesk.swift`, `Terminal/Views/FinanceChanges/FinanceChangesView.swift`, 시험 `FinanceLeadChatTests.swift`.
   - 앱 수정: 금융 화면들, `TerminalModel.swift`, `ChatView.swift`(입력창 위 선택 자리 `ChatComposerSlot`), `TerminalRootView.swift`, `TopicWorkspace.swift`(문구 한 줄), `TopicWorkspaceContracts.swift`(`createTitle` 필드 하나), HejoCore `Finance.swift`·`FinanceChat.swift`·`Resources.swift`·`PluginClient.swift`.
   - 앱 삭제: `FinanceChatModel.swift`, `FinanceChatView.swift`, `FinanceAnalysisPayload.swift`, `FinanceAnalysisReview.swift`, `FinanceChatComposer.swift`, 관련 시험 4개, HejoCore의 옛 `chat_*` 타입.
   - 문서: `docs/finance-agent.md`(새 동작 기준으로 다시 씀), `docs/ARCHITECTURE.md`(금융 행 정리, 금융 흐름 한 줄).

5. **설계와 달라진 점.**
   - 병렬개발 시작 지시 전에 이 대화가 구현을 먼저 시작했다(계약 커밋 `a81f8aa`, DOCS 완료, PLUGIN·APP 중간 변경). 시작 화면 지시를 받고 하위 에이전트를 멈췄고, 계획 검증 통과 뒤 지정 모델의 하위 에이전트가 남은 변경을 이어받아 끝냈다.
   - 작업 위치: 원래 작업 폴더에서 다른 작업이 같은 파일을 고치는 중이라 사용자 선택으로 별도 worktree의 새 브랜치 `finance-agent-turn`에서 했다. `hejo/v1`에 합치는 일이 남는다.
   - 계획에 없어 정한 계약 세부: 금융 공간 변경 경로 거절은 새 오류 코드 없이 `400 invalid_request`, `finance_context`를 주제 시작 경로에도 허용, 스키마 번호 3 유지. 변경 기록 200건 상한은 사용자 승인(2026-12-15).
   - 구현이 정한 세부: `tool` 판정은 `default` 프로필의 툴셋 목록에 `hejo_finance`가 보이는지로 한다(에이전트 프로세스의 등록 성공을 직접 확인하는 것은 아니다). 고용 때 `project_id`로 금융 공간을 지정하는 것도 400으로 막았다. 도구가 만든 `report`도 기록 한 건이고 되돌리면 그 보고 행이 지워진다.
   - 통합 검토에서 더한 것(계획의 T9 밖): 되돌리기가 없애는 행을 그 뒤에 생긴 다른 자료가 가리키거나(취소 거래, 그 계좌의 자금 이동, 수신 건 연결), 되돌린 금액이 뒤에 생긴 취소 합계보다 작아지면 거절한다. 기존 구현은 건드린 행의 지문과 `journal.validate`만 봐서 이 경우 고아 행이 남았다. `finance_changes._mentions`, `finance_ledger.validate`, 시험 3건.
   - 예시 정정: `projects-get-finance.json`의 `status`가 직원 상태 단어(STANDBY)였다. 계약 8절 값(DEPARTED)으로 고쳤다(계약 본문 변경 없음).

6. **6절 형태를 쓴 곳.** 없음. 옛 금융 채팅 경로는 공존 없이 같은 변경에서 지웠다. 임시 코드 없음.

7. **변경 성격.** 의미 변경(계약 V7.3 → V7.4). 장부 명령은 동작 보존이며 기존 금융 장부 시험이 그대로 통과한다.

8. **시험.**
   - T1·T1b `test_finance_lead.py`: 금융 공간 자동 생성 하나·목록 제외, 이름 규칙 세 단계, 지정·교체·해제의 구성원과 툴셋 호출, 변경 경로 9개 400과 불변.
   - T2·T10 `test_finance_talk.py`: 일반 전달, 역할 안내 첫 전달 한 번, 승인 이벤트, `[금융 화면]` 한 줄과 저장 메시지 불포함, 일반 주제 400.
   - T3·T4 `test_finance_tool.py`: 등록된 핸들러 경유, snapshot·장부가 화면 경로와 같음, 제외 명령·신원 거절.
   - T5·T5b `test_finance_changes.py`·`test_finance_store.py`: 없어진 `chat_*` 400, 옛 키 보존, 열 없는 스키마 3 DB 호환, 번호 3 유지.
   - T9·T9b `test_finance_changes.py`: 기록 한 건과 되돌리기, 기록 없는 경우들, 충돌 거절, 20건·200건, 기록 저장 실패 주입 뒤 장부·기록 불변, 뒤에 생긴 의존 자료 거절 3건.
   - T6·T6b·T7·T7b·T10(앱) `FinanceWorkspaceTests.swift`·`FinanceLeadChatTests.swift`, HejoCore `FinanceChatClientTests.swift`·`ContractExampleTests.swift`.
   - mutation check(규칙을 일부러 어겨 실패 확인 뒤 원복): 도구 신원 확인, 되돌리기 충돌 거절, 제외 명령 거절, 기록과 장부의 한 트랜잭션(하위 에이전트 실행), 의존 자료 거절 두 방어(이 대화 실행, 3건 실패 확인). 앱 시험은 mutation check를 하지 않았다(화면 값 시험이라 생략).
   - 지운 시험: 옛 금융 채팅·분석·주제 이관 시험(플러그인 12개 파일과 `test_finance_store`의 2건, 앱 4개 파일). 지운 기능의 시험이다.

9. **실행한 검증(이 대화가 통합 뒤 직접 실행, 2026-12-15).**
   - `bash scripts/check-private.sh`: 종료 0(파일 1237개).
   - `python3 -I scripts/check-examples.py`: 통과(예시 277개).
   - 플러그인 전체 시험 `python -m pytest -q`(원래 작업 폴더의 가상 환경 파이썬, 이 브랜치의 `plugin/`): 2064 passed, 2 skipped(기존의 실제 Hermes 스킬 조회 시험, 환경 변수 없음).
   - HejoCore `swift build` 종료 0, `swift test` 261개 통과.
   - HejoApp `swift build` 종료 0(경고 0), `swift test` 1366개 통과(알려진 이슈 2건). 개발실 시험 4개는 `plugin/.venv`의 파이썬이 필요해, 실행하는 동안만 원래 작업 폴더의 가상 환경을 링크로 걸고 끝난 뒤 지웠다.
   - T11 명령 네 개: 모두 종료 1(일치 없음).
   - 도달한 증거 수준: 2(가짜 Hermes 대역 통합)와 빌드·단위 시험. 갈래 처리: CONTRACT·통합은 이 대화, PLUGIN·APP·DOCS는 하위 에이전트(PLUGIN·APP의 마무리는 claude-opus-5-5, 추론 medium. 시작 지시 전의 중간 변경과 DOCS는 이 대화와 같은 모델의 하위 에이전트).

10. **미검증 범위와 남은 위험.**
    - 실제 Hermes에서의 도구 등록·툴셋 켜기·핸들러에 오는 `session_id` 값, 실제 모델 대화는 실행하지 않았다. 설치 뒤 사용자 확인 필요.
    - M1(좁은 창에서 탭 줄만 스크롤, 금융 브리핑의 실제 위치)과 화면 동작 전반은 앱을 띄워 보지 못했다. 설치 뒤 사용자 확인 필요.
    - 금융 탭 전체가 직원의 모델 제공자로 전달될 수 있고 직원이 장부를 바꾸고 지울 수 있다(사용자가 받아들인 위험).
    - 되돌리기는 명령 전후 장부를 통째로 비교한다. 장부가 아주 크면 도구 호출 한 번이 그만큼 무거워진다.
    - 되돌리기의 `finance_ledger.validate`는 장부 전체를 본다. 이미 규칙에 어긋난 옛 거래 자료가 있으면 무관한 되돌리기도 거절될 수 있다.
    - 금융 창을 연 직후 금융 공간이 선택되기 전 짧은 사이에 일반 프로젝트 선택이 바뀌면 금융 창이 닫힐 수 있다.
    - `hejo/v1`에 합칠 때 `docs/api-contract.md`, `TopicWorkspace.swift`, `TopicWorkspaceContracts.swift`에서 개발실 보관 작업과 충돌할 수 있다.

11. **범위 밖에서 발견한 기술 부채.** `chat_state`는 Hermes 프로필·툴셋 목록을 읽지 못하면 오류로 응답해, Hermes가 응답하지 않을 때 금융 창의 지정 상태가 보이지 않는다. 별도 worktree에는 `plugin/.venv`가 없어 HejoApp의 개발실 시험 4개가 그대로는 실패한다.

12. **검증 역할이 특히 봐 줬으면 하는 곳.** `finance_tool.FinanceOps`의 신원 확인과 `finance._ledger`의 같은 트랜잭션 재확인, `finance_changes`의 전후 비교·되돌리기(`_diff`·`_check`·`_restore`·`_mentions`), `finance_lead._assign`의 툴셋·지정 순서와 실패 복구, `TerminalModel`의 금융 공간 진입·복원과 `finance_context`가 금융 주제에만 실리는지.

13. **검토 대상 코드 상태.** 저장소의 별도 worktree, 브랜치 `finance-agent-turn`. 커밋 해시는 푸시 승인 요청의 푸시 대상에 적는다.
