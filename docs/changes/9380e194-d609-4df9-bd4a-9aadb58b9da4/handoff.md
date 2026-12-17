# HEJO 대화 진행 표시 기획 및 인계

0. 기준은 hejo/v1의 c7b499fd7706bfc29157a92c038932ca36c63cc5, 2026-12-17 설계 2판이다. 진행 방식은 병렬개발이다. 사용자 시안과 작업 범위는 승인됐고 [1판 검토](plan-review.md)를 반영했고 2판 검증을 통과했다.
1. 현행 근거는 [구조](../../ARCHITECTURE.md), [계약](../../api-contract.md) 5절 Activity 및 message.activity 순서, S15 ChatPreferences와 터미널 H4·H5다. 이 문서가 변경 명세·설계·시험 계획을 겸한다. 확정한 HEJO-progress-jetstream.html의 표현을 기존 SwiftUI에 한정해 적용하므로 외부 기능 조사는 생략한다.
2. 요구와 수락 기준
   - R1 / AC1. 받은 활동을 메시지별로 시작 순서와 id에 맞춰 표시한다. 도구·스킬은 알려진 동작을 한국어로, 모르는 동작은 일반 한국어 안내로 표시한다. 자세히에서만 허용된 요약을 붙인다. 생각은 현재 안내로만 보이고 단계 수에서 제외한다. 동시 실행을 완료로 오인하지 않는다. 종료된 최근 세 건과 이전 건수, 걸린 시간, 실패 문구를 유지한다. 끔은 단계 정보 없이 기존 일반 안내만 보인다.
   - R2 / AC2. 실행 번호판은 노란색, 번짐 없는 긴 초록 테두리는 꼬리가 투명해지며 순환한다. 동일 id가 running에서 done이 되면 가로축으로 뒤집어 중간에 민트색 OK로 교체한다. 실패는 오류 표시, 중지 요청은 기존 문구를 유지한다. 우측 로딩 장식은 없다.
   - R3 / AC3. 점선 위 노란 비행기는 단계 변경에도 정지·초기화 없이 이동한다. 두 주날개에 곧고 뒤로 가늘어지는 은백색 비행운과 흐르는 빛을 그린다. 꼬리날개 기류는 없다. 작업 중 경과 시간과 접기·펼치기를 제공한다. 실시간 답변의 정상 완료에서만 마지막 플립을 보여 주고 한 번 이륙하며 DEPARTED를 표시한 뒤 접힌 기존 목록으로 전환한다. 개별 실패는 OK로 덮지 않는다. 취소·실패·과거 메시지는 이륙하지 않는다.
   - R4 / AC4. 동작 줄이기에서는 이동·회전·이륙 대기 없이 상태와 초를 표시한다. 명암 테마, 좁은 폭, 읽기 지원, 중지·복구 및 기존 사용 목록을 유지한다.
3. API·DB·설정·플러그인·펫·확정 v23 시안은 변경하지 않는다. 실제 계정, 키체인, 호스트 Hermes를 사용하지 않는다. 개인 경로와 예시 문서 내용은 앱에 넣지 않는다.
4. 기존 message.activity → Message.activities → ChatPreferences → ChatView의 직원 답변 행 → ActivityViews 경로를 쓴다. 데이터 원본은 그대로 두고 전환 상태만 메시지 id에 묶어 뷰 수명 동안 보관한다. 종료·사라짐·id 변경 시 애니메이션과 지연 작업을 정리한다.
5. 기존 WorkLine 반짝임과 완료 아이콘을 교체한다. 같은 활동 행의 id를 유지하여 전환하고, 진행과 종료를 감싸는 뷰를 유지해 마지막 프레임을 보존한다. ActivityListView와 recoveryButtons는 유지한다. 과거 내역에 별도 타이머를 만들지 않는다.
6. 일반 위험도다. 앱 표시 동작만 변한다. 필요한 증거는 1 빌드, 2 가상 메시지 통합, 3 macOS SwiftUI 렌더링이다. 회귀 시 변경 커밋 단위로 되돌릴 수 있고 데이터 이전은 없다.
7. 표시 의미 변경이다. 시안의 시각 요소와 기존 설정·실패·중지 규칙을 각각 비교한다. 시안의 자동 반복 시간은 실제 작업 진행률로 쓰지 않는다.
8. 수락 시험은 HejoApp의 Tests/HejoAppTests/Terminal 아래에 둔다. 계획 검증과 구현 후 자체 점검을 구별한다.
   - T1 → AC1. WorkLineTests와 FlightStepTests에서 실제 계약 형태의 빈 활동·생각·동시 도구·같은 id 갱신·실패·여러 단계·세 표시 설정을 비교한다. 숨긴 요약이 노출되지 않아야 한다.
   - T2 → AC2. FlightGateTests에서 회전 전·중간·후 및 실패·정적 상태를 비교한다. 초기 완료 행에는 플립이 없어야 한다.
   - T3 → AC3. FlightRunwayTests에서 인접 시간과 단계 경계 위치 연속성, 정적·이륙 끝을 확인한다. FlightProgressTests에서 같은 호스팅 뷰에 마지막 활동 완료와 답변 완료를 한 번에 반영한다. 제어 가능한 시각으로 전환 직후 WorkLine 유지, 0.64초에 OK와 이륙 시작, 2.14초에 기존 접힌 목록으로 교체, 재렌더링 시 재이륙 없음을 확인한다. 실패·취소·과거 로드·동작 줄이기에서는 대기 없이 종료하고 다른 메시지로 전환하면 잔여 상태가 없어야 한다.
   - T4 → AC4. 기존 AgentRowTests 및 FlightProgressTests에서 가상 메시지로 SwiftUI를 호스팅하고 좁은 폭과 일반 폭, 두 테마, 동작 줄이기, 접기·완료 목록·복구 경로를 확인한다. 대표 프레임을 렌더링해 시안과 대조한다.
   - 임시 HERMES_HOME을 설정하고 종료 시 trap으로 삭제한다. 앱 패키지에서 swift test, 저장소에서 python3 -I scripts/check-examples.py, bash scripts/check-private.sh --self-test, bash scripts/check-private.sh, git diff --check, 커밋 후 공개 푸시 전 bash scripts/check-private.sh --history를 점검한다.
9. 병렬 갈래 있음. STEP·GATE·JET은 동시 시작하고 최장 선행 사슬은 한 갈래다. 각자 아래 파일과 동명의 시험만 담당한다. 통합은 주 담당이 맡는다.
   - STEP 보통. Terminal/Logic/FlightStep.swift 및 FlightStepTests.swift. FlightStep.rows(message: Message, preferences: ChatPreferences) -> [FlightStep]. 각 행은 Identifiable이며 id는 활동 문자열, number는 실제 수신한 도구·스킬 순번(Int), text와 trailing은 String, state는 ActivityState다. 표시 설정을 적용한 전체 행에서 통합 뷰가 실행 중과 최근 종료 세 건을 선택한다.
   - GATE 보통. Terminal/Views/FlightGate.swift 및 FlightGateTests.swift. FlightGate(number: Int, state: ActivityState, reduceMotion: Bool). 같은 행의 이전 상태를 비교한다. 시안 기준 36×25pt다.
   - JET 어려움. Terminal/Views/FlightRunway.swift 및 FlightRunwayTests.swift. FlightRunway(elapsed: TimeInterval, departureElapsed: TimeInterval?, reduceMotion: Bool). 외부 시계에서 받은 초로 그리는 가변 폭 26pt 높이 뷰다. nil은 진행 중, 이륙은 0~1.5초다. 비율이 아닌 연속 움직임으로 표현한다.
   - STEP은 기존 pastSteps의 종료 목록과 분리해 같은 활동의 running·done·failed를 모두 같은 activity.id로 반환한다. T1에서 순번과 id 보존, 중복 없음, 동시 실행 중 하나만 종료하는 예를 확인한다. 주 담당은 필터 뒤 하나의 ForEach에 activity.id를 키로 사용한다. 실행·종료별 뷰를 나누거나 상태·순번으로 키를 바꾸지 않는다. 같은 위치의 FlightGate에 state만 갱신한다.
   - 주 담당은 Terminal/Views/ChatView.swift의 streaming 조건문을 메시지 id로 고정한 FlightProgressView 하나로 교체한다. recoveryButtons는 밖에 유지한다. ActivityViews.swift의 이 뷰는 첫 표시가 streaming인 경우에만 실시간 전환을 시작할 수 있다. 같은 메시지의 직전 진행 상태를 보관해 completed를 받는 첫 렌더에서도 WorkLine을 유지한다. 진행과 마무리를 같은 분기에 두고 최신 활동을 넘긴다. 종료 시각부터 플립 0.64초와 이륙 1.5초 뒤 ActivityListView로 교체한다. 최초 완료·실패·취소·동작 줄이기 종료는 곧바로 목록으로 보낸다. 사라짐과 id 교체 시 지연 작업을 취소한다. 기존 설정·목록 제한 상수를 재사용한다.
   - 주 담당 시험은 FlightProgressTests.swift, WorkLineTests.swift, AgentRowTests.swift, ControlInventoryMessageTests.swift다. T1·T4에서 끔의 한 줄 높이와 왼쪽 여백, 이전 건수와 최근 세 건, 직원 그림·중지 버튼 없음, 빈 답변 헤더·말풍선 조건과 상대 높이를 유지한다. 기존 하단 10pt 띠의 x 22~28 기대는 활주로가 생겨 대상이 달라진다. 번호판 36pt와 간격 8pt, 좌측 4pt 기준으로 실행·종료 글의 시작점 x 48pt 부근을 각 행에서 별도로 측정한다. 번호판과 활주로 화소는 글 측정에서 제외한다. 기존 한 줄 높이 단정은 한 줄 상태에 유지하고 여러 줄인 경우 표시 행과 하단 26pt를 포함한 높이를 따로 검증한다. 단순 범위 완화나 단정 삭제는 하지 않는다.
   - 주 담당이 ActivityViews.swift H4 및 ChatView.swift의 분기 주석, docs/changes/hejo-v1/controls.md H4 행을 함께 갱신한다. H5와 입력창 정지 I4 동작, 과거 인계서 및 확정 v23은 유지한다.
   - 모든 하위 에이전트 지시에 시안은 읽기 전용이며 개인 절대 경로·계정·로컬 자료를 소스, 시험, 문서, 로그, 커밋에 남기지 말라고 명시한다. 시안 파일을 저장소에 복사하지 않는다.
10. 계약에는 미래 계획과 전체 건수가 없다. 예정 단계·분모·백분율을 추측하지 않고 현재 번호만 표시한다. 계약 변경이 필요해지면 해당 작업을 멈추고 승인 절차를 따른다.
11. 사용자가 최종 시안과 구현 범위를 확정했다. 원격 반영은 별도 화면 승인이 필요하다.

## 구현 기록

- STEP·GATE·JET 세 갈래와 H4·H5 통합을 적용했다. 화면 상태는 앱의 기존 Local 래퍼로 보관한다. 계약과 저장 형식은 유지했다.
- T1~T4와 관련 회귀 시험 48건이 통과했다. AgentRowTests는 기존 상대 높이와 빈 답변 검사를 그대로 통과해 수정하지 않았다. 동작 줄이기, 명암 테마와 180pt·360pt 폭은 가상 메시지로 macOS 호스팅 뷰에서 검사했다. 실제 Hermes 서비스는 사용하지 않았다.
- 작업 폴더의 첫 전체 병렬 시험에서 별도 변경 중인 펫 시험 실패와 화면 시험 시간 초과가 발생했다. 전체 검사 기준은 기준 커밋에 이 작업만 합친 사본에서 임시 HERMES_HOME으로 실행하는 swift test --no-parallel이다. 로컬 로그는 앱 패키지 빌드 폴더의 flight-target.log와 flight-serial.log에 둔다.
