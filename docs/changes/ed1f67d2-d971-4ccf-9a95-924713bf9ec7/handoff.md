# 채팅 화면 정리와 말풍선 움직임 — 계획과 인계

상태: 초안 3판(계획 검증 1·2회차 BLOCKED 반영, 처분은 `plan-review.md`) · 작성일 2026-12-22 · 작업 문서 폴더 `docs/changes/ed1f67d2-d971-4ccf-9a95-924713bf9ec7/`(작업 ID)

이 문서 하나에 요구·설계·작업 분할·인계를 함께 적는다(일반 위험도, 문서 통합은 공통 6.4). 표기: `[확인]`은 코드·영상에서 직접 본 것, `[제안]`은 이 계획이 정한 것, `[미확정]`은 구현 중 실측·확인이 필요한 것이다.

## 0. 기준

- base_commit: `0cf482ecc885b4b0641c41f4148b94d774f41317` (`hejo/webapp`, 원격 `main`과 같은 커밋 `[확인]`)
- 작업 브랜치 `[제안]`: `hejo/chat-declutter-motion` (base_commit에서 새로 만든다. `VERSION`은 올리지 않는다)
- 위험도: 일반. 화면 위치 이동과 그리기 효과이며 서버 계약·저장 형식·권한 판정을 바꾸지 않는다. 금고 승인·서명·카드 허용의 **로직과 표시 조건은 한 줄도 바꾸지 않는다**(바꿔야 하면 멈추고 보고).
- 필요한 증거 수준: 2(대역 시험) + 화면 효과는 사용자 실물 확인(8절 수동 항목). 대역 시험을 실물 확인으로 보고하지 않는다.
- 변경 성격: 의미 변경(진입 위치 이동, 새 화면 효과). 스크롤 따라가기·금고 승인 흐름은 동작 보존이며 기존 시험 그대로 통과로 비교한다.

## 1. 공식 문서

- 구조 `docs/ARCHITECTURE.md`, 계약 `docs/api-contract.md`(이번 작업에서 **수정 없음**)
- 프로젝트 규칙 `AGENTS.md`(시험은 `bash scripts/test-app.sh`, 임시 `HERMES_HOME`만, 확정 시안 `design-drafts/hejo-mockup-v23.html` 수정 금지)
- 참고 영상: 사용자가 올린 화면 기록(640×412, 40초). 저장소에 넣지 않는다.

## 2. 요구와 수락 기준

사용자 결정(2026-12-22 대화):

- 금고 버튼 두 개와 안내문은 채팅에서 빼고 설정 > 금고 탭으로. 요청 알림 줄과 카드 입력 허용 카드는 채팅 유지.
- 관제 기록부는 화면째 설정의 새 탭으로. 관제실 머리줄 버튼은 없앤다. 관제실 칸의 우클릭 메뉴와 '누르면 갈 곳'은 유지하고 새 위치로 간다.
- 설정 화면은 ESC로 닫힌다.
- 말풍선이 뜰 때 영상처럼 움직인다. 직원이 읽었을 때 '읽음'이 나타난다.

### REQ-CDM-01 채팅의 금고 줄 정리

| AC | 종류 | 내용 |
|---|---|---|
| 01 | 정상 | 헤드 대화에서 대기 요청·카드 허용·직전 결과가 없으면 탑승권과 글 목록 사이에 금고 요소가 없다(차지하는 높이 0). `chat.vault.open`, `chat.vault.limits`, 안내문 "비밀번호와 카드 정보는…"이 채팅에 없다. |
| 02 | 정상 | 대기 요청이 있으면 지금과 같은 알림 줄(`chat.vault.pending`, 남은 시간, **요청 확인 (n)**)이 보이고, 누르면 지금과 같은 승인 창이 열린다. 승인·거절·서명·잠금 해제 입력·만료 처리가 그대로다. 카드 입력 허용 카드와 결과 줄(`chat.vault.consent.result`)도 그대로다. |
| 03 | 정상 | 설정 > 금고 탭 머리에 안내문과 **승인 요청 · 기기 관리** 버튼(`settings.vault.approvals`)이 있고, 누르면 AC-02와 같은 승인 창이 열린다(기기와 요청 조회, 승인 키 만들기, 최근 처리 결과, 직원별 연결 상태, 기기 등록 정보 포함). |
| 04 | 경계 | AC-03 버튼은 지금 채팅 진입과 같은 조건(플러그인 연결 있음, 헤드 지정됨, 헤드 공간 선택 중, 읽기 전용 아님)일 때만 눌린다. 아니면 비활성이고 이유 한 줄("헤드 대화를 연 상태에서 쓸 수 있어요")을 보인다. 조건을 넓히지 않는다. |
| 05 | 보존 | 라이트 터미널은 바꾸지 않는다. 머리의 자물쇠 버튼이 보이는 조건과 팝오버 내용(금고 열기, 직원 금고 · 승인 요청, 안내문 포함)이 지금과 같다. 라이트에서는 금고 자동 조회가 돌지 않고 수동 조회가 이 팝오버 안에만 있기 때문이다 `[확인: TerminalModel.swift 118·1000·1049~1051줄]`. |
| 06 | 보존 | 메뉴 막대의 금고 항목, `TerminalModel.openVault`·`openEmployeeVault`, 창 위쪽 "헤드에서 금고 승인 요청 n건 확인" 띠, 승인 창을 닫을 때의 정리(`registering = false`, `state.cancel()`, 직원 금고로 이동)는 그대로다. |
| 07 | 경계 | 마지막 남은 요청 한 건을 승인·거절하는 동안 승인 창이 닫히거나 작업이 취소되지 않는다. 처리 중에는 요청이 목록에서 먼저 빠지고 결과가 비워지므로 `[확인: VaultApprovalState.confirm의 items.removeAll, outcome = nil]`, 채팅에 보이는 줄이 없어져도 승인 창을 붙인 뷰는 남아 있어야 한다. 처리가 끝나면 결과가 기록된다. |

### REQ-CDM-02 관제 기록부를 설정 안으로

| AC | 종류 | 내용 |
|---|---|---|
| 01 | 정상 | 설정 왼쪽 "업무 관리" 묶음에서 **관제실** 바로 아래에 **관제 기록부** 항목(`settings.section.headMemory`)이 있다. 고르면 오른쪽에 기록부(`headMemory.panel`)가 보인다. HEJO·클로드·활용과 평가 전환, 거르기, 검색, 상세, 고치기, 지우기, 다시 만들기, 정리 시간 미리 보기, 되돌리기가 그대로 동작한다. |
| 02 | 정상 | 관제실 머리줄에 `controlRoom.memory` 버튼이 없다. 기록부의 **닫기** 버튼(`headMemory.close`)도 없다(닫기는 설정을 닫는 것으로 한다). |
| 03 | 정상 | 기록부로 가는 네 길이 모두 설정의 기록부 탭을 연다: 설정 > 관제실의 **관제 기록부 열기**, 관제실 칸 누르기('누르면 갈 곳'이 기록부일 때), 칸 우클릭 메뉴, 설정 검색 "관제 기록부"(기존 `headMemory` 검색 항목이 새 탭을 가리킨다). |
| 04 | 정상 | 기록부 상세의 출처를 누르면 설정이 닫히고 그 주제 채팅이 보인다. '내 답 필요' 같은 주제 이동도 설정(기록부 탭 포함)을 닫고 그 주제를 보인다. |
| 05 | 경계 | 터미널 창을 최소 크기로 줄여도 기록부의 세 단(거르기 / 목록 / 상세)이 잘리거나 겹치지 않는다. 폭이 모자라면 가운데 목록 단이 줄어든다. 최소 크기에서도 쓸 수 없으면 구현을 멈추고 실측 폭과 함께 보고한다. `[미확정: 최소 창 폭과 설정 페이지에 남는 폭]` |
| 06 | 실패 | 서버 연결이 없거나 헤드가 지정되지 않았으면 기록부 탭이 지금 기록부와 같은 안내를 보이고 오류 없이 유지된다. |
| 07 | 보존 | 기록부 내용을 디스크·UserDefaults에 저장하지 않는다("관제 기록부 저장 금지" 시험 통과). |

### REQ-CDM-03 설정 화면을 ESC로 닫기

| AC | 종류 | 내용 |
|---|---|---|
| 01 | 정상 | 설정이 보이고 그 위에 뜬 것이 없을 때 ESC를 누르면 설정이 닫히고 보던 채팅으로 돌아간다. 왼쪽 메뉴의 채팅 버튼을 누른 것과 같은 길을 탄다(금고 탭 정리 포함). |
| 02 | 경계 | 설정 위에 시트·확인 창·팝오버·직원 고용 양식·기록부의 정리 시간 미리 보기가 떠 있으면 ESC는 그것만 닫고 설정은 남는다. |
| 03 | 경계 | 설정 검색칸에 글자가 있고 검색칸에 커서가 있으면 ESC는 검색어를 지우고 설정은 남는다. 한 번 더 누르면 닫힌다. |
| 04 | 보존 | 질문·허락 카드로 화면이 막힌 동안에는 ESC가 설정을 닫지 않는다(그 카드의 기존 취소 동작 유지). 채팅 화면의 ESC 동작(입력 취소, 선택 목록 닫기)은 그대로다. |
| 05 | 보존 | 설정 안의 입력칸이 ESC를 먼저 처리한다. 설정 > 직원의 AI 개발실 입력창에서 답하는 중의 ESC는 정지, 선택 목록이 열려 있으면 목록 닫기, 한글 조합 중이면 조합 취소이며 `[확인: ComposerKeyPolicy의 escape 분기]`, 이때 설정은 닫히지 않는다. 아무도 처리하지 않은 ESC만 설정을 닫는다. |

가계부 화면의 ESC는 범위 밖이다.

### REQ-CDM-04 말풍선 등장 움직임

영상 실측 `[확인]`: 보낸 말풍선은 입력창 높이에서 제 폭보다 넓은 모양으로 나타나 위로 올라가며 제 크기가 되고, 그동안 위쪽 대화가 함께 밀려 올라간다. 초당 10장 추출에서 2~3장(약 0.2~0.3초)에 끝난다. 답 말풍선은 아래에서 반투명으로 올라오며 선명해진다(초당 7장 추출에서 1~2장).

| AC | 종류 | 내용 |
|---|---|---|
| 01 | 정상 | 내가 보낸 글이 목록 끝에 새로 붙을 때, 말풍선이 아래(입력창 쪽)에서 올라오며 가로로 조금 넓은 모양에서 제 크기로 줄고 흐림에서 선명해진다. 기본 0.3초 `[제안]`. |
| 02 | 정상 | 직원 답의 글 말풍선이 처음 나타날 때 아래에서 조금 올라오며 선명해진다. 기본 0.3초 `[제안]`. |
| 03 | 정상 | 목록이 맨 아래에 붙어 있을 때 새 말풍선이 붙으면 위쪽 글이 한 번에 튀지 않고 같은 시간 동안 밀려 올라간다. AC-06과 함께 지킬 수 없으면 AC-06이 이긴다: 이 항목을 빼고 멈춰 보고한다. |
| 04 | 경계 | 움직임이 없는 경우: 주제를 열거나 바꿔 첫 화면이 그려질 때, 위쪽 이전 글을 더 불러올 때, 목록을 다시 불러올 때, 답 글이 이어 써지며 길어질 때, 이미 화면에 있던 글. |
| 05 | 경계 | '동작 줄이기'(설정 또는 시스템)가 켜져 있으면 모든 말풍선이 움직임 없이 바로 나타난다. |
| 06 | 보존 | 스크롤 따라가기·읽던 위치·'최신 메시지로 이동'의 동작이 그대로다. `MessageFollowScrollTests`, `MessageListScrollTests`, `ChatLayoutHangTests`를 **고치지 않고** 통과한다. |
| 07 | 범위 | 글 목록을 쓰는 모든 화면(전체 터미널, 라이트 터미널, 금융 창의 채팅)에 같게 적용된다. 허락·질문 대기 카드와 고객 카드는 대상이 아니다. |

범위 밖: 답을 문단별 말풍선 여러 개로 쪼개기, 점 세 개 표시 신설, 펫 말풍선.

### REQ-CDM-05 읽음 표시

| AC | 종류 | 내용 |
|---|---|---|
| 01 | 정상 | 내 글의 전달 중 하나라도 '답하는 중'(`running`)이 되면 그 말풍선 아래에 **읽음**(`chat.message.read`)이 0.3초 동안 서서히 나타난다. |
| 02 | 경계 | 그 글의 전달이 한 번도 '답하는 중'이 된 적 없이 모두 대기(`queued`)이거나 실패(`failed`)이면 읽음이 없다. 터미널에서 보낸 글뿐 아니라 이벤트로만 들어오는 내 글(펫 말풍선 답장, 헤드가 연결한 글, 다른 기기에서 보낸 글)도 같다 `[확인: 사용자 글의 message.created는 queued 전달 목록을 싣는다, 계약 9절]`. 이벤트가 전송 응답보다 먼저 와도 잠깐 읽음으로 보이지 않는다. 그 뒤에 새 글을 더 보내거나 다시 시도해도 앞 글의 판정이 바뀌지 않는다(연속 전송). 화면에 전달 줄이 없는 글의 전달이 나중에 '답하는 중'이 되면 그때 읽음이 나타난다. |
| 03 | 정상 | 전달이 끝난(`done`) 글은 읽음이다. 이번 실행에서 보낸 기록이 없는 글(지난 대화)은 움직임 없이 읽음이 보인다. |
| 04 | 정상 | 기존 "○○에게 전달됨" 줄이 있으면 같은 줄에 "○○에게 전달됨 · 읽음"으로, 없으면(직원 1명) "읽음"만 보인다. 기존 전달됨 문구 규칙은 바꾸지 않는다. |
| 05 | 경계 | '동작 줄이기'가 켜져 있으면 읽음이 바로 나타난다. |
| 07 | 경계 | 한 번 읽음이 된 글은 읽음을 유지한다. 답하는 중에 정지하거나 오류가 나서 전달이 실패로 바뀌어도 `[확인: 중단하면 전달은 failed, 계약 6절]` 읽음은 사라지지 않는다. 이번 실행에 기록이 없는 지난 글은, 그 글에 대한 새 전달(위임 보고 전달 등)의 대기·실패가 뒤늦게 들어와도 읽음 그대로다. |
| 06 | 한계 | 글별 전달 상태는 앱 메모리에만 둔다(4절의 읽음 장부). 앱을 다시 켜면 대기·실패였던 글도 읽음으로 보일 수 있다. 이번에는 받아들인다(서버 계약을 바꾸지 않기 위해). |

## 3. 반드시 유지할 것

- `docs/api-contract.md`, `docs/api-examples/`, 플러그인(`plugin/`) 코드: 수정 없음.
- 금고: `VaultApprovalState`의 조회·선택·확정·취소·만료 처리, `VaultConsentCard`, 서명기, `TerminalModel.resumeVaultPollingIfNeeded`와 조회 주기. 접근성 식별자 `chat.vault.pending`, `chat.vault.consent.result`, `chat.vault.employee`, `vault.pending.openHead`, `vault.registration.*`.
- 기록부: `HeadMemoryModel`의 서버 호출과 메모리 전용 보관, 식별자 `headMemory.panel`, `headMemory.source`, `headMemory.preview`.
- 채팅: `MessageScrollPolicy`와 `ChatScrollReading`의 판정, `.defaultScrollAnchor`를 쓰지 않는 결정, "○○에게 전달됨" 규칙(`RecipientResolver.receiptText`).
- 설정: 기존 탭 순서와 검색 결과의 순서. 새 검색 항목(앵커)을 만들지 않는다. 기존 `SettingsAnchor.headMemory`가 가리키는 탭만 관제실에서 새 기록부 탭으로 바뀌고, `allCases` 순서와 각 검색어의 첫 결과는 그대로다. 새 `SettingsTab` 값은 열거형 끝에 둔다.

## 4. 변경 후 책임과 흐름

- **금고 승인 창은 구현 하나, 여는 곳 둘.** `VaultApprovalEntry.swift` 안의 `VaultApprovalPanel`을 같은 폴더의 독립 파일로 옮기고, 채팅의 **요청 확인**과 설정 금고 탭의 **승인 요청 · 기기 관리**가 같은 창을 연다. `VaultApprovalEntry`는 모양이 둘이다: 채팅 안(`requestsOnly`, 기본값)은 요청 알림·카드·결과만 그리고, 라이트 팝오버(`full`)는 지금 내용 그대로다. 채팅 안 모양에서 보일 것이 없으면 여백까지 높이 0이지만, **승인 창(`.sheet`)을 붙인 바탕 뷰는 항상 남는다**(창이 열려 있거나 처리 중일 때 뷰가 사라져 `onDisappear`의 취소가 걸리는 일을 막는다). 설정 금고 탭의 승인 창은 탭이 보이는 동안 항상 있는 `VaultTabView`에 붙인다.
- **기록부를 보이는 상태는 설정 선택 하나.** `TerminalModel.showingHeadMemory`와 `TerminalRootView`의 덮기 분기를 없애고, `SettingsTab`에 기록부 탭을 추가해 `openHeadMemory()`가 그 탭을 연다. 설정 쪽 코드는 지금처럼 `TerminalModel` 타입을 직접 알지 않는다 `[확인: Settings/ 아래에 TerminalModel 참조는 주석 한 곳뿐]`. 기록부 화면은 `SettingsContext`에 연결하는 방식으로 넘긴다(`openHeadMemory` 연결과 같은 자리, `TerminalWindowController.swift` 217줄 부근). 새 탭의 바깥 틀(제목 줄과 `settingsAnchor(.headMemory)` 표식)은 설정 쪽 뷰가 갖고, 연결된 기록부 화면은 그 안에 들어간다. 연결이 없으면 틀과 안내만 보인다.
- **ESC는 왼쪽 메뉴의 채팅 버튼과 같은 함수로.** `TerminalRootView.select(.chat)` 한 길만 쓴다. 닫는 길을 따로 만들지 않는다. 설정 닫기는 응답 사슬의 맨 끝에서 받는다: 포커스가 있는 입력칸·시트·팝오버가 먼저 받고, 남은 ESC만 설정에 온다. 설정 전체에 취소 단축키 버튼을 걸어 입력칸보다 먼저 가로채는 방식은 쓰지 않는다.
- **말풍선 움직임은 그리기 변환만.** 투명도·이동·크기 변환은 행의 배치 높이를 바꾸지 않는다. 스크롤 위치를 애니메이션으로 옮기지 않는다. 변환은 `MessageRow` 안쪽(행에 붙는 측정 배경 `measure`와 목록의 `onGeometryChange`보다 안쪽)에만 건다. 측정이 붙은 뷰나 그 조상(목록 스택, 스크롤 뷰)에는 걸지 않는다: 조상에 건 이동은 배치 높이를 안 바꿔도 자식의 좌표 측정값을 바꿔 맨 아래 고정과 읽던 위치 판정을 흔든다 `[확인: ChatView.swift 303·321·325~330·417~430줄]`. 위쪽 글이 밀려 올라가는 효과도 보이는 각 행의 안쪽 내용에 같은 이동을 걸어 만든다. "새로 붙은 글인가"는 순수 함수 하나가 판정한다(정착한 뒤 목록 끝에 새로 붙은 id만).
- **글별 전달 상태는 읽음 장부 하나가 든다.** `draft.deliveries`는 마지막 전송 결과로 매번 교체되고 끝난 전달은 빠지며 목록에 없는 전달의 변화는 버려지므로 `[확인: TerminalModel.swift 1644·1866·2518·2844·2034~2035줄]` 읽음 판정에 쓸 수 없다. 새 값 타입 `ReadReceiptLedger`(메모리 전용)가 글 id별로 전달 상태를 모은다: `record(messageID:deliveries:)`(전송·다시 시도 응답과 **사용자 글의 `message.created` 이벤트**. 전달이 비어 있어도 그 글의 기록을 만든다), `update(_ delivery:)`(전달 이벤트, draft에 없어도 반영), `advance(deliveryID:to:)`(대기 → 답하는 중), `forget(topicID:)`·`reset()`(주제 삭제, 서버 전환), `isRead(messageID:) -> Bool?`(기록 없음은 `nil`). 규칙 셋: (1) 전달 상태는 뒤로 가지 않는다. 늦게 온 `queued` 응답이 이미 `running`·`done`인 전달을 되돌리지 않는다. (2) 읽음은 한 번 켜지면 유지된다. 그 글의 전달 중 하나라도 `running`·`done`이 된 적이 있으면 이후 `failed`가 와도 `true`다. (3) 기록이 없는 글에 대한 `update`는 `running`·`done`일 때만 기록을 만들고, `queued`·`failed`는 버린다(`nil` 유지). `TerminalModel`은 `private(set) var readReceipts`로 들고 여섯 자리에서 부른다. 사용자 글의 `message.created`에서는 **목록에 반영하기 전에**(`messagesLoader.apply`보다 먼저) 기록하고, 고른 주제가 아니어도 기록한다. 디스크에 쓰지 않는다.
- **읽음 표시 판정은 순수 함수 하나.** 입력은 장부의 `isRead` 결과(`nil`은 지난 글이므로 읽음), 받는 직원 표시 줄, 동작 줄이기다. 서서히 나타남은 화면에 있는 동안 `false`에서 `true`로 바뀔 때만 건다.

검토한 대안과 기각 이유:

- 목록 상태 변경을 `withAnimation`으로 감싸고 행에 `.transition`을 거는 방식: 게으른 목록의 행 높이 어림과 `scrollToBottomUnlessThere`의 정착 보정이 애니메이션 중간 값과 엇갈려 긴 답 끝에서 화면이 튈 위험이 있다(`ChatView.swift` 266~270줄, 506~518줄의 기존 경고). 기각.
- 금고 승인 창의 내용을 설정 금고 탭에 풀어서 넣는 방식: 승인·서명 화면이 둘이 되어 같은 상태를 두 곳에서 그린다. 기각.
- 기록부를 지금처럼 따로 두고 버튼만 줄이는 방식: 사용자가 화면째 넣기를 골랐다. 기각.

## 5. 기존 경로 판정

| 경로 | 판정 | 내용 |
|---|---|---|
| 채팅 상단의 금고 버튼 두 개와 안내문 | 제거(이동) | 설정 금고 탭으로 옮기고 채팅 쪽 코드는 지운다 |
| `VaultApprovalPanel`(승인 창) | 유지 | 파일만 분리, 여는 곳 하나 추가 |
| 라이트 머리의 자물쇠 팝오버 | 유지 | 조건·내용 모두 그대로(REQ-01 AC-05). 호출부만 `style: .full`을 넘긴다 |
| `draft.deliveries`(입력창 위 전달 상태 줄) | 유지 | 손대지 않는다. 읽음은 새 장부가 따로 맡는다 |
| `TerminalModel.showingHeadMemory`, `closeHeadMemory()`, `TerminalRootView`의 `memory` 분기 | 교체 | 설정 탭 선택으로 대체하고 같은 변경에서 지운다 |
| 관제실 머리줄 `controlRoom.memory` 버튼, 기록부 `headMemory.close` 버튼 | 제거 | |
| 설정 > 관제실의 **관제 기록부 열기**, 칸 누르기·우클릭의 기록부 | 유지 | 가는 곳만 새 탭 |
| 채팅의 `proxy.scrollTo` 정착 보정 | 유지 | 손대지 않는다 |

## 6. 수락 시험

기대값의 출처는 2절의 AC다. 상태: 명세만 있음 / 코드 미작성 / 미실행.

| 시험 | AC | 방법 |
|---|---|---|
| T-01 | REQ-01 AC-01·02·05·06 | `VaultApprovalTests.swift` 884줄 부근의 진입 뷰 시험을 새 의미로 고친다: 채팅 안 모양은 요청 없음 → 보이는 줄 없음, 요청 있음 → 알림 줄. `full` 모양은 지금 내용 그대로. 나머지 금고 시험은 고치지 않고 통과. |
| T-01b | REQ-01 AC-07 | 채팅 안 모양의 진입 뷰를 띄운 채 마지막 요청 한 건을 승인: `confirm`이 취소 없이 끝나고 결과가 기록된다. 거절도 같다. |
| T-02 | REQ-01 AC-03·04 | 금고 탭 버튼의 활성 조건을 순수 함수로 두고 네 조건 조합을 시험. |
| T-03 | REQ-02 AC-02·03·04 | `ControlRoomFlowTests.swift` 64~67·144~176줄, `CardHoldingFlowTests.swift` 57~60줄, `ControlRoomSettingsTests.swift` 280~284줄의 `showingHeadMemory` 기대를 "설정이 열려 있고 기록부 탭이 선택됨 / 설정이 닫히고 주제가 보임"으로 바꾼다. 시험의 뜻(기록부가 보이던 중에도 주제 이동이 이긴다)은 유지. 관제실 머리줄과 기록부 화면의 식별자 목록에 `controlRoom.memory`, `headMemory.close`가 없음을 확인한다. |
| T-04 | REQ-02 AC-01·03·06·07 | 설정 묶음 시험에 기록부 탭 추가. `SettingsSearchTests.swift` 57줄의 기대 탭만 `.controlRoom` → 새 기록부 탭으로 바꾼다(86줄의 첫 결과 `.headMemory`는 그대로 통과). 연결 없음·헤드 미지정에서 기록부 탭이 안내 상태를 고르는지 시험. "관제 기록부 저장 금지" 시험 그대로 통과. 관제실 탭의 `settingsAnchor(.headMemory)`(`ControlRoomTabView.swift` 184줄)를 새 기록부 탭으로 옮긴다. 이 표식은 기록부 화면이 연결되지 않은 상태(터미널 없이 설정만 그릴 때)에도 새 탭에 정확히 하나 있어야 하며, `SettingsNavigationTests.swift` 72~86줄을 고치지 않고 통과한다. |
| T-05 | REQ-03 | ESC가 무엇을 할지(입력칸이 처리 / 뜬 것 닫기 / 검색어 지우기 / 설정 닫기 / 아무것도 안 함)를 순수 함수로 두고 조합 시험. 입력칸이 처리한 경우 설정이 닫히지 않음을 포함한다. |
| T-06 | REQ-04 AC-01·02·04·05·07 | 새 시험 `BubbleEntranceTests`: 정착 전·이전 글 불러오기·다시 불러오기·이어 쓰기·동작 줄이기에서 움직임 없음, 정착 뒤 끝에 붙은 글만 움직임. 판정이 화면 종류(전체·라이트·금융)를 입력으로 받지 않음, 대기 카드(`pending-` id)와 고객 카드는 대상이 아님. |
| T-07 | REQ-04 AC-06 | 기존 스크롤 시험 세 묶음을 고치지 않고 통과. |
| T-08 | REQ-05 AC-01~05 | 새 시험 `ReadReceiptLedgerTests`(선행 단계): 대기만, 실패만, 하나라도 답하는 중, 끝남, 기록 없음(`nil`), **앞 글이 대기·실패인 채 새 글 전송**, **다시 시도**, **draft에 없는 전달의 뒤늦은 변화**, **이벤트로만 들어온 사용자 글(전송 응답 없음)의 대기 → 답하는 중**, **이벤트 뒤에 늦게 온 `queued` 응답이 `running`을 되돌리지 않음**, **답하는 중 → 실패에도 읽음 유지**, **기록 없는 글에 실패 전달만 들어오면 `nil` 유지**, 전달이 빈 글, 주제 삭제·초기화. `TerminalModel` 수준 시험 하나: 사용자 글의 `message.created`를 받으면 목록에 붙기 전에 장부에 기록이 있다. 새 시험 `ReadReceiptTests`(CHAT): 표시 줄 글자 조합(전달됨 있음·없음 × 읽음 있음·없음), 동작 줄이기면 서서히 나타남 없음, 처음부터 읽음이면 움직임 없음. |
| T-09 | 전체 | `bash scripts/test-app.sh`, `bash scripts/check-private.sh`, `python3 -I scripts/check-examples.py` 모두 종료 0. |

수동 확인(사용자, 실제 앱): 8절.

## 7. 작업 분할

병렬 갈래: 있음(2갈래). 두 갈래는 동시에 시작하고 갈래끼리 선행 관계가 없다. 그 앞에 통합 담당이 직접 하는 선행 단계가 하나 있다.

### 선행 단계 P0 (통합 담당, 갈래 시작 전에 끝내고 커밋)

두 갈래가 함께 기대는 이름을 먼저 고정해, 갈래가 서로의 미완성 코드에 막히지 않게 한다. 동작은 바꾸지 않는다.

1. 새 파일 `Terminal/Logic/ReadReceiptLedger.swift`와 시험 `Tests/HejoAppTests/Terminal/ReadReceiptLedgerTests.swift`(4절의 인터페이스, T-08 앞부분).
2. `Terminal/Model/TerminalModel.swift`에 `private(set) var readReceipts`와 호출 여섯 자리(전송 응답 1644·1866·2844줄, 다시 시도 2518줄, 사용자 글의 `message.created` 2735줄에서 목록 반영 전, 전달 진행 이벤트 2739·2757줄, 주제 삭제·서버 전환). 전송 응답 자리에서도 글을 목록에 붙이기 전에 기록한다. `draft.deliveries` 처리는 그대로 둔다.
3. `Vault/Approval/VaultApprovalEntry.swift`에 `enum Style { case requestsOnly, full }`와 `init(model:style:)`(기본값 `.requestsOnly`)의 틀만 추가하고, `Terminal/Views/ChatView.swift` 148줄의 팝오버 호출을 `style: .full`로 바꾼다. 이 단계에서는 두 모양이 같은 내용을 그린다(SET이 나눈다).
4. `bash scripts/test-app.sh --filter ReadReceiptLedgerTests`와 `--filter VaultApprovalTests` 통과 후 커밋.

P0가 SET·CHAT의 담당 파일 일부를 먼저 건드리지만 갈래 시작 전이라 동시 수정이 아니다. 갈래가 시작한 뒤에는 통합 담당이 그 파일을 고치지 않는다.

| 갈래 | 내용 | 담당 파일 | 난이도 |
|---|---|---|---|
| SET | REQ-01, 02, 03 (금고 이동, 기록부 이동, ESC) | `Sources/HejoApp/Vault/`, `Sources/HejoApp/Settings/`, `Sources/HejoApp/Terminal/Views/HeadMemory/`, `Terminal/Model/TerminalModel.swift`, `Terminal/Views/TerminalRootView.swift`, `Terminal/Views/CenterView.swift`, `Terminal/Window/TerminalWindowController.swift`, `Terminal/Logic/ControlRoomPreferences.swift`, `Terminal/Views/ControlRoom/`, 시험 `VaultApprovalTests.swift`, `Tests/HejoAppTests/Settings/`, `Terminal/ControlRoomFlowTests.swift`, `Terminal/CardHoldingFlowTests.swift`, `Terminal/ControlRoomRenderTests.swift`, `Terminal/ControlRoomLayoutTests.swift`, `Terminal/HeadMemoryModelTests.swift`, `Terminal/HeadLearningPanelTests.swift` | 어려움 |
| CHAT | REQ-04, 05 (말풍선 움직임, 읽음 표시) | `Terminal/Views/ChatView.swift`, 새 파일 `Terminal/Logic/BubbleEntrance.swift`, `Terminal/Logic/ReadReceipt.swift`, `Terminal/Views/BubbleEntranceEffect.swift`, 새 시험 `Terminal/BubbleEntranceTests.swift`, `Terminal/ReadReceiptTests.swift` | 어려움 |

(경로는 모두 `apps/macos/HejoApp/` 아래다.)

공유 파일(통합 담당만 고친다): `README.md`(43·66·95줄의 "헤드 대화의 직원 금고 · 잠금 요청" 경로 안내를 설정 > 금고 탭으로), `CHANGELOG.md`의 `[Unreleased]`, `docs/ARCHITECTURE.md` 246줄(관제 기록부의 입구를 "관제실 칸·관제실 카드의 버튼"에서 "설정 > 업무 관리 > 관제 기록부, 관제실 칸의 바로가기"로), P0의 새 파일 두 개(`ReadReceiptLedger.swift`, `ReadReceiptLedgerTests.swift`), 이 작업 문서 폴더.

갈래 사이에 미리 맞춘 것:

- 채팅의 `VaultApprovalEntry` 호출부 세 곳(`ChatView.swift` 21~26·65~67·148줄)은 P0 뒤로 **아무도 고치지 않는다**. 채팅 안 모양의 높이 0과 승인 창 바탕 뷰 유지는 SET이 `VaultApprovalEntry` 안에서 처리한다. SET은 `Style`의 두 값 이름과 `init(model:style:)`를 바꾸지 않는다.
- CHAT은 `TerminalModel.swift`와 `ReadReceiptLedger.swift`를 고치지 않는다. 읽음은 `model.readReceipts.isRead(messageID:)`로만 읽는다. 부족하면 멈추고 통합 담당에게 알린다.
- SET은 `TerminalModel.swift`에서 P0가 넣은 `readReceipts`와 그 호출 자리를 지우거나 옮기지 않는다.
- 두 갈래 모두 기존 스크롤 시험 파일(`MessageFollowScrollTests.swift`, `MessageListScrollTests.swift`, `ChatLayoutHangTests.swift`)을 고치지 않는다.

2갈래로만 나눈 이유: 금고 이동·기록부 이동·ESC는 모두 `TerminalModel.swift`, `TerminalRootView.swift`, `SettingsContext.swift`의 연결부를 함께 고쳐야 해서 따로 나누면 같은 파일을 두 갈래가 건드린다. 말풍선 움직임과 읽음은 둘 다 `ChatView.swift`의 `MessageRow`를 고친다.

금지 범위(두 갈래 공통): `plugin/`, `docs/api-contract.md`, `docs/api-examples/`, `design-drafts/`, `VERSION`, `docs/changes/hejo-v1/`, 이 문서의 2절(수락 기준).

## 8. 사용자 실물 확인 항목(구현 뒤)

자동 시험으로 볼 수 없는 것이다. 구현 담당은 실제로 본 것만 본 것으로 보고한다.

1. 헤드 대화에 요청이 없을 때 탑승권 바로 아래에서 글 목록이 시작한다.
2. 설정 > 관제 기록부에서 창을 최소 크기로 줄였을 때 세 단이 모두 보인다.
3. 설정에서 ESC, 고용 양식을 연 채 ESC, 금고 승인 창을 연 채 ESC.
4. 글을 보냈을 때 말풍선이 올라오는 모습, 긴 답이 이어 써지는 동안 화면이 튀지 않는지, 위로 올려 읽는 중에 새 답이 와도 읽던 자리가 그대로인지.
5. 앞의 답이 끝나지 않았을 때 보낸 글에는 읽음이 없다가 차례가 되면 나타나는지. 대기 중에 글을 하나 더 보내도 앞 글에 읽음이 생기지 않는지.
6. 라이트 터미널과 금융 창의 채팅에서도 말풍선이 같게 움직이는지, 허락·질문 카드는 움직임 없이 뜨는지(REQ-04 AC-07).
7. 관제실 머리줄에 기록부 버튼이 없고, 서버 연결을 끊은 채 설정 > 관제 기록부를 열어도 안내만 보이는지(REQ-02 AC-02·06).
8. 설정 > 직원의 AI 개발실 입력창에서 답하는 중 ESC가 정지로 동작하고 설정이 닫히지 않는지, 한글을 조합하던 중의 ESC가 설정을 닫지 않는지(REQ-03 AC-05).
9. 라이트 터미널의 자물쇠 버튼과 팝오버가 전과 같은지(REQ-01 AC-05).

## 9. 가정과 미확정

- `[어림]` 최소 창에서의 기록부 폭: 가운데 열 최소를 360으로 잡으면 창 약 1188, 설정 페이지 약 883(창 − 왼쪽 64 − 오른쪽 24 − 설정 왼쪽 열 216 − 구분선 1), 기록부 안쪽 약 851(바깥 여백 16씩). 거르기 190(820 이상), 상세 약 323(`max(300, 폭 × 0.38)`), 목록 약 336이 남는다 `[확인: TerminalColumnLayout.swift, SettingsRootView.swift, HeadMemoryPanel.swift 282~283줄. 창 최소 폭 1188은 검증 담당 계산]`. 들어갈 것으로 보이며 SET이 실측으로 확인한다. 모자라면 REQ-02 AC-05에 따라 멈춘다.
- `[확인]` 내 글이 목록에 붙는 길은 둘이다: 전송 응답(`TerminalModel.swift` 1642~1644줄)과 `message.created` 이벤트(2735~2737줄, 목록에 없으면 끝에 붙인다). 펫 답장·헤드가 연결한 글·다른 기기의 글은 이벤트로만 오고, 터미널에서 보낸 글도 이벤트가 응답보다 먼저 올 수 있다. 두 길 모두 목록에 붙이기 전에 장부에 기록한다.
- `[가정]` 영상의 읽음 옆 작은 기호는 화질 때문에 확인하지 못했다. 글자 "읽음"만 넣는다.
- `[제안]` 금고 탭 버튼의 활성 조건은 지금 채팅 진입 조건과 같게 둔다(REQ-01 AC-04). 설정 어디서나 열리게 넓히려면 사용자 결정이 따로 필요하다.
- `[제안]` 라이트 터미널의 금고 자물쇠는 이번에 바꾸지 않는다(REQ-01 AC-05). 사용자가 지적한 것은 전체 터미널 채팅 상단에 늘 보이는 줄이고, 라이트에서 자물쇠를 숨기면 수동 조회 길이 없어진다.

## 10. 사용자 확인

2절 머리의 다섯 결정은 대화에서 받았다. REQ-01 AC-04(활성 조건 유지)·AC-05(라이트 그대로), REQ-03 AC-03(검색어 먼저 지우기), REQ-05 AC-06(다시 켠 뒤의 한계)은 이 계획의 제안이며 승인 화면에서 함께 확인받는다.

## 11. 구현 기록 (2026-12-22, 통합 담당)

계획과 달라진 점과 실측 값만 적는다.

- **읽던 자리 복원 보정을 한 곳 고쳤다(3절의 "정착 보정은 손대지 않는다"의 예외).** 두 갈래를 합치자 기존 시험 `MessageListScrollTests.lightRestoresReadingAndFollowsOnlyAfterReturningToBottom`이 매번 실패했다. 원인은 원래 있던 결함이다: 행 중간을 읽던 자리로 돌아갈 때 첫 이동이 먹지 않으면 읽던 자리 표식(`reading-offset`)이 그려지지 않아 다음 이동이 아무 일도 하지 않는다. 변경 전에는 읽던 위치가 늘 행의 맨 위여서 드러나지 않았고, 채팅 배치가 조금 달라지며 드러났다. `ChatView.swift`의 `settle`에서 그 행이 맨 위에 올 때까지 행으로 먼저 다시 가게 했다(횟수 한도 `settleAttempts` 안). 시험 파일은 고치지 않았다.
- **최소 창 폭 실측:** 9절의 어림(창 약 1188)은 틀렸다. 창 최소 폭은 1252이고 설정 페이지 947, 기록부 안쪽 915, 거르기 190, 목록 약 375, 상세 약 348이다. 세 단이 모두 들어간다(REQ-02 AC-05 충족, `HeadMemoryTabTests`).
- **읽음 줄의 자리:** 아직 읽지 않은 글도 '읽음' 글자의 자리를 비워 둔다. 나중에 읽음이 나타나도 행 높이가 변하지 않게 하기 위해서다. 직원이 1명인 프로젝트에서는 내 말풍선 아래에 전에 없던 한 줄 높이가 생긴다.
- **밀려 올라감(REQ-04 AC-03)의 제한:** 글 아래에 허락·질문 대기 카드가 떠 있을 때는 글과 카드가 겹치지 않게 밀어 올리기를 뺀다. 한 번에 미는 거리는 최대 160이다.
- **승인 창에서 직원 금고로 이동(V-14):** 승인 창이 창에서 완전히 떨어진 뒤(최대 3초 대기) 이동한다. 승인 창은 `VaultSession`이 금고의 편집·확인 시트로 세지 않는다.
- **ESC:** 터미널 창의 `cancelOperation`(응답 사슬의 끝)에서 받는다. 누르고 있어 반복된 ESC로는 설정을 닫지 않는다.
- **전체 시험의 흔들림:** `MessageFollowScrollTests.req02_ac02_scrollingBackToBottomResumesFollowing`은 전체 시험을 함께 돌릴 때 가끔 실패한다. 변경 전 커밋(378addbd)에서도 전체 실행 3회 중 2회 같은 줄에서 실패했고, 그 묶음만 따로 돌리면 통과한다. 이번 변경과 무관한 기존 흔들림으로 판단했다.
- **실물 확인은 하지 않았다.** 8절의 항목은 사용자 확인으로 남아 있다.
