# [설계 인계: 565b4e38 / 헤드 브라우저 미리보기 활용]

## 0. 기준
- 기준 커밋: `162eb7858957f62ade003aa921195a0ebeb81680` (origin/main, 0.8.13). 작성 2026-12-24.
- 진행 방식: 병렬개발. 개발 장소는 서버(맥미니)다. 처음에는 맥북을 쓰지 않았고, 같은 날 사용자가 다시 쓰기로 해 플러그인·HejoCore 시험은 맥북에서, 창을 띄우는 앱 시험은 서버에서 돌린다.
- 작업 폴더: 구현은 기준 커밋에서 만든 새 worktree와 새 브랜치 `hejo/preview-actions`에서 한다. 지금 폴더(`hejo/chat-declutter-motion`)의 코드는 고치지 않는다.
- 아래의 줄 번호는 모두 기준 커밋의 것이다.

## 1. 공식 문서
- 계약 `docs/api-contract.md` 836·840·852·879·887·1045·1378행 근처, 1.9.1절 `hejo_head`, 716행(위임 줄).
- 구조 `docs/ARCHITECTURE.md`, 프로젝트 규칙 `AGENTS.md`.

## 2. 요구와 수락 기준

사용자 결정(2026-12-24): 활용안 네 가지와 카드 허용 사진 수정을 한 번에 만든다. 같은 날 8.1의 계약 변경 다섯 가지를 모두 승인했고, 직접 조작한 탭의 결과 사진은 '조작을 끝낸 뒤 새로 열린 페이지부터' 찍기로 정했다.

### REQ-1 화면을 가리켜 말하기
- AC-1.1 확대 창에서 권한이 없을 때 '화면에 표시'를 누르면 그 순간의 그림이 멈추고 그 위에 선을 그릴 수 있다. 되돌리기·모두 지우기·취소가 된다.
- AC-1.2 '입력칸에 붙이기'를 누르면 표시가 합쳐진 PNG 한 장이 그 주제의 입력칸 첨부로 들어가고 채팅 창 입력칸에 초점이 간다. 쓰던 글과 기존 첨부는 그대로다. 메시지는 자동으로 전송되지 않는다.
- AC-1.3 표시 없이도 붙일 수 있다. 보관된 '마지막 화면'에서도 된다.
- AC-1.4 사용자가 조작 중이거나, 도움(보안) 화면이거나, 화면이 없으면 이 버튼이 없다.
- AC-1.5 첨부 한도 초과·보관된 주제·연결 끊김으로 붙이지 못하면 그린 내용을 남기고 창 안에 이유를 보인다. 새 답의 화면이 나와도 그리던 창은 닫히지 않는다. 사용자가 주제를 바꾸면 지금처럼 창이 닫히고 그림은 버린다.
- 보관은 일반 첨부와 같다(첨부 7일, 헤드 저장소 사본은 자동 삭제 없음).

### REQ-2 이어 물어도 화면 유지
- AC-2.1 헤드가 브라우저를 쓴 답 A 뒤에 새 헤드 답 B가 생겨도 B가 브라우저를 쓰기 전까지 A의 화면이 A 아래에 살아 있고 조작도 된다.
- AC-2.2 B(또는 B가 맡긴 직원)의 화면이 처음 나오면 A의 것은 '마지막 화면'으로 보관되고, 살아 있는 화면은 B에만 있다. 이후 A가 다시 살아나지 않는다.
- AC-2.3 사용자가 A의 화면을 조작하는 동안 B나 B의 직원이 브라우저를 시작해도, A의 줄이 목록 밖으로 밀려나도 조작 창과 권한이 끊기지 않는다. 권한을 넘긴 뒤 B가 실제로 브라우저를 시작하면 B로 옮겨 간다. 같은 답의 직원이 화면을 넘겨받거나 헤드가 바뀌거나 인증 화면이 뜨면 지금처럼 끝난다. 사용자가 조작했던 화면은 지금처럼 '마지막 화면'으로 보관하지 않고 상자가 사라진다(AC-2.2의 예외).
- AC-2.4 사용자가 닫은 화면은 다시 열리지 않는다. 브라우저를 쓴 적 없는 답에는 빈 상자가 생기지 않는다.

### REQ-3 직접 조작 다듬기
- AC-3.1 ⌘V와 편집 메뉴의 붙여넣기가 확대 창과 도움 화면에서 된다. 한 번에 1~2000자, 줄바꿈과 탭을 보낸다. CRLF·CR·U+2028·U+2029는 `\n`으로 바꾸고 끝의 줄바꿈은 뗀다. 2000자를 넘거나 다른 제어 문자가 있으면 하나도 보내지 않고 이유를 보인다.
- AC-3.2 인증 카드(`text` 모드)의 64자 제한은 그대로다.
- AC-3.3 확대 창에 지금 화면의 사이트 이름(호스트)이 보인다. 제목·경로·쿼리는 서버가 보내지 않는다. 옛 서버면 표시가 없을 뿐 다른 동작은 같다.
- AC-3.4 `browser_*` 활동은 "브라우저 조작 중 · 설명"으로 보인다. 설명이 코드·주소처럼 보이면 설명을 뺀다.
- AC-3.5 권한을 넘길 때 한마디를 적을 수 있다. 권한 반환이 확인된 뒤에만 헤드에게 보낸다. 비우면 지금과 같다. 반환이나 전송이 실패하면 글이 남고 이유가 보인다. 입력칸의 초안은 바뀌지 않는다. 위임 직원의 화면이면 '헤드에게 남길 말'이라고 표시한다.

### REQ-4 부탁한 결과 사진
- AC-4.1 사용자가 사진을 부탁한 턴에서 헤드가 `hejo_head`의 `photo`를 부르면 헤드가 지정한 탭만 찍고, 답이 완료될 때 답에 사진 한 장(`결과 화면.jpg`)이 붙는다. 예약·주문 완료 화면도 찍는다.
- AC-4.2 다음이면 찍지 않고 도구가 이유를 한 문장으로 돌려준다: 로그인·비밀번호·카드번호·인증번호 입력칸이 보임, 확인하지 못한 하위 프레임이 있음, 인증 카드가 대기 중이거나 떴던 문서, 사용자가 조작 중이거나 조작을 끝내기 전에 열린 문서, 서버 시작 전부터 열려 있던 문서, 촬영 전후 문서가 다름, 탭 지정이 틀림.
- AC-4.3 깨우기 턴·보고 턴에서는 받지 않는다. 답이 실패·중단되면 사진을 버린다. 사진은 저장 뒤 한 번 더 확인해 그 사이 인증 카드가 생겼으면 지운다.
- AC-4.4 `connect`에 `photo: true`를 주면 그 직원 전달이 정상 완료된 뒤 탭이 하나로 확정될 때만 같은 검사로 찍어 헤드 보고의 위임 줄에 붙인다. 위임당 한 장이고 결제 후 화면이 먼저다.
- AC-4.5 7일 보관. 추론 입력이나 헤드 저장소에 복사하지 않는다(기존 답 사진과 같음). 서버를 다시 시작하면 위임의 사진 요청은 사라진다(한계).

### REQ-5 카드 입력 허용 사진
- AC-5.1 결제 사이트와 출처가 같은 탭이 하나로 확정될 때만 그 탭을 찍는다. 촬영 전후의 문서와 출처가 같아야 한다.
- AC-5.2 없거나 여러 개라 확정되지 않으면 화면 없이 카드를 만든다(`screenDigest: none`). 허용·거절은 그대로 할 수 있다.

### 하지 않는 것
AI 탭 자동 추적, 탭 골라 보기, 화면 감시, 과정 녹화, 원격 ⌘A·⌘C, 웹앱 화면.

## 3. 유지할 계약
- 화면·좌표·입력은 메모리에만 둔다. 그림·글자·주소·한마디를 로그에 쓰지 않는다.
- 미리보기 제어권 증명, `frame_id` 한 번 소비, 30초, 문서 대조, 인증 차단은 그대로다.
- 검색 결과 사진과 결제 후 화면의 판정(`screen_allowed`)은 바꾸지 않는다.
- 응답 필드 추가는 `origin` 하나뿐이고 선택 필드다. 카드 허용 항목에는 필드를 더하지 않는다(옛 앱이 목록 전체를 거절한다).
- Hermes 본체를 고치지 않고 새 Hermes 표면을 쓰지 않는다. DB 스키마를 바꾸지 않는다.

## 4. 책임과 흐름
- 화면 주인 판정: 서버 `browser_preview._candidate` + `memory_store`. 앱의 살아 있는 답 판정: `BrowserPreviewHistory` 하나(`showsPreview`·`latestHeadDeliveryID`의 별도 판정은 없앤다).
- 저장 가능한 결과 사진 판정: `head/result_photo.py`(촬영·민감 칸)와 `SecureInputs.result_allowed`(문서 보호). 엔진은 붙이기만 한다.
- 화면 직접 입력 글자 규칙: Core `ScreenText`, 서버 `api._screen_text`.

## 5. 기존 경로 판정
| 경로 | 판정 |
| --- | --- |
| 앱 `showsPreview`의 최신 답 조건, `latestHeadDeliveryID`, `latestLiveDeliveryID` 인자 | 제거. 이력 모델로 통합 |
| 엔진 `_photo_guards`의 `(ticket, document)` | 교체. 인자 없는 확인 함수로 |
| 카드 허용의 `capture_profile`(첫 탭 촬영) | 교체. `capture_origin`으로. 다른 호출자가 없으면 `capture_profile`은 S1이 제거하지 않고 이 대화가 통합 때 판정한다 |
| 검색 결과 사진, 결제 후 화면 | 유지 |

## 6. 위험도: 고위험
- 근거: 개인정보(결과 사진·카드 화면), 권한(조작권 이전), 동시성(도구 스레드·이벤트 루프·잠금).
- 필요한 증거: 단위·통합 시험, 실제 Chromium 시험, 전체 앱 시험, 호환 검사. 구현에 참여하지 않은 다른 모델의 검증 전까지 최대 "부분 완료"다.
- 되돌리기: 스키마 변경이 없어 커밋을 되돌리면 된다. 이미 붙은 사진은 일반 첨부로 남아 7일 뒤 지워진다.

## 7. 변경 성격: 의미 변경
"가장 최근 헤드 답만" 규칙을 단언하던 시험은 새 규칙으로 바꾼다: `plugin/tests/test_browser_preview.py` 377·388·857행 근처, `tests/acceptance/browser_preview_used.py`, 앱 `BrowserPreviewHistoryTests`.
- 조작 중 유지는 권한을 가져온 때부터다. `test_browser_preview.py`의 `test_failed_activation_rolls_back_exclusive_control`(owner 경우)과 주인 표 16행은 새 규칙으로 바꾼다. 같은 답의 직원이 넘겨받는 `test_manual_control_pins_owner_and_tab_and_discards_old_inputs`는 그대로 통과해야 한다.
- `BrowserPreviewTests`의 `latestHeadReplyShowsRegardlessOfState`·`newerHeadReplyMovesPreview`·`closeHidesUntilNewHeadDelivery`는 P1이 지우고, 같은 뜻의 새 규칙 시험은 H1이 `BrowserPreviewHistoryTests`에 쓴다.
- V1은 `head/test_vault_report.py`의 `capture_profile` 대역을 `capture_origin`(프로필, 출처)으로, W1은 `VaultApprovalTests`의 '결제 후 화면' 단언을 새 제목으로 바꾼다. `test_contract_examples.py`의 같은 대역은 이 대화가 바꾼다.

## 8. 갈래 사이에 고정하는 약속

### 8.1 계약(이 대화가 먼저 커밋)
- `browser-preview` 단건과 `verified` 레코드 머리에 선택 필드 `origin`(예 `https://example.com`). `display`·`state`에는 없다.
- `browser-preview/input`과 도움 `screen`의 `text`: 1~2000 유니코드 스칼라, 제어 문자는 `\n`·`\t`만 허용, U+2028·U+2029·대리 코드 금지.
- `hejo_head` `{"action":"photo","tab":"HEJO_TAB <32hex> <32hex>"}` → `rows: [{"photo":"ready"}]`. `connect`에 선택 `photo: bool`.

### 8.2 서버
```python
# head/result_photo.py (R1). 확인 함수는 저장 직전·직후에 부르며 참일 때만 사진을 남긴다.
Check = Callable[[], bool]
class ResultPhotos:
    def __init__(self, screens: SecureInputs): ...
    def take(self, profile: str, delivery_id: str, tab: str) -> str | None   # 도구 스레드에서 동기, 전체 10초. None=성공, 문자열=거절 문장
    def pop(self, delivery_id: str) -> tuple[bytes, Check] | None            # 꺼내면 지운다
    def request(self, delivery_id: str) -> None                              # 위임 전달의 사진 요청(메모리)
    def requested(self, delivery_id: str) -> bool                            # 꺼내면 지운다
    async def capture_only_tab(self, profile: str) -> tuple[bytes, Check] | None
async def capture_origin(profile: str, origin: str) -> bytes | None          # 카드 허용용. 저장하지 않는 사진
# head/secure_input.py (R1)
SecureInputs.manual_touched(target: tuple[str, str], active: bool) -> None   # (cdp_url, target_id). 전용 잠금만 쓴다
SecureInputs.result_allowed(ticket: int | None, document, opened_at: float) -> bool
# head/browser_preview.py (S1)
BrowserPreview(..., touched: Callable[[tuple[str, str], bool], None] = lambda target, active: None)
# head/memory_store.py (S1): preview_latest_head를 대신한다
MemoryStore.preview_superseded(topic_id: str, delivery_id: str, profile: str) -> bool
# 조립 (이 대화, 뼈대 커밋): runtime.py에서 service.result_photos = engine.result_photos = head.ops.photos = ResultPhotos(service.secure_inputs),
#   head/__init__.py에서 BrowserPreview(touched=...)를 service.secure_inputs.manual_touched로 잇는다(부를 때 조회)
# attachments.reply_transaction(store, topic_id, reply_id, photo, name="검색 결과.jpg") (T1)
```
- 뼈대: 이 대화가 위 서명만 가진 `result_photo.py`(`take`는 거절 문장, `pop`·`capture_*`는 None, `requested`는 False), 동작 없는 `manual_touched`, 늘 False인 `result_allowed`, `touched` 인자, 조립을 먼저 커밋한다. 갈래는 본문만 채운다.
- 화면 주인: 답 D보다 뒤의 헤드 전달(같은 주제, `queued`·`steer` 제외) 가운데 하나라도 `browser_used=1`이거나, 그 전달이 맡긴 위임(상태 무관)의 대상 전달이 `browser_used=1`이면 D는 밀려난 것이다. `_candidate`의 두 갈래(직원 화면, 헤드 화면) 앞에서 먼저 본다. 예외는 지금 그 (주제, 전달)을 사용자가 조작 중일 때뿐이다. 시험: B의 직원이 수행 중, B의 직원이 끝남, A의 직원이 아직 수행 중인데 B가 시작.
- 조작 기록: `touched(target, True)`는 전송 직전 또는 권한을 가져올 때, `False`는 끝날 때(실패·만료·회수 포함) 부른다. 제어권 없는 click·input·keypad도 `finally`까지 기록한다. 도움 화면(`mode=screen`) 카드도 R1이 같은 기록에 남긴다. 만들 때 조작 중으로, 어떤 상태로 닫히든 닫힐 때 종료로 적는다(`_close`가 `focus`를 지우므로 대상을 요청에 따로 둔다). `result_allowed`는 `_direct_targets`를 보지 않는다.
- 조작 조건(`opened_at` 비교, 조작 중)은 촬영 직후 한 번만 본다. 저장 때의 `Check`는 대기 카드 없음·발급 세대 같음·카드 문서 아님만 본다. 촬영 뒤 사용자가 화면을 만졌다고 정상 사진을 버리지 않는다.
- 엔진: `_finish` 첫머리(`_photo_guards.pop` 자리)에서 결과와 관계없이 `result_photos.pop`을 한 번 부르고, 완료 상태이고 `Check`가 참일 때만 붙인다. 후속 답(자동 차례)도 같은 길을 지난다. 저장 뒤 재확인은 고정된 파일 이름이 아니라 이번에 붙인 이름으로 지운다.
- 잠금: `touched`는 `BrowserPreview._lock` 안에서 불린다. `SecureInputs._lock`을 잡은 채 `BrowserPreview.revoke`가 불리는 길이 있으므로 `manual_touched`는 `SecureInputs._lock`을 잡으면 교착이 된다. 전용 잠금을 쓰고 그 안에서 다른 잠금을 잡지 않는다.
- `opened_at`은 격리 세계에서 읽은 `performance.timeOrigin`(초)이다. `result_allowed`가 참인 조건: 대기 중인 카드 없음, 발급 세대가 표와 같음, 카드가 떴던 문서가 아님, `opened_at`이 `SecureInputs` 생성 시각과 그 탭의 마지막 조작 종료 시각보다 뒤, 조작 중 아님. 처음 볼 때 열려 있던 문서의 표식(`_marks`)과 카드 문서의 표식은 구별한다. 그러지 않으면 서버를 다시 시작한 뒤 첫 사진이 늘 거절된다.

### 8.3 앱
```swift
// HejoCore (이 대화가 먼저 커밋)
public enum ScreenText { public static let maxLength = 2000; public static func isValid(_ text: String) -> Bool }
BrowserPreviewFrame.origin: String?      // 기본값 nil인 인자로 추가
// BrowserPreviewInput.fields()의 .text 검사를 ScreenText로 바꾼다(도움 화면도 이 길을 쓴다). SecureInputRequest.isValidValue의 64자는 그대로
// BrowserPreview 모델 뼈대(이 대화가 먼저 커밋): var enlarged = false; var drafting = false
// var holding: Bool { control != nil || (enlarged && drafting) }   // 그리는 중이거나 한마디를 쓰는 중
// BrowserMarkupView.swift (M1, 새 파일)
struct BrowserMarkupView: View { init(image: CGImage, onCancel: @escaping @MainActor () -> Void, onAttach: @escaping @MainActor (Data) async -> String?) }   // nil=성공, 문자열=이유. 뷰가 이유를 보인다
// BrowserPreviewWindow.swift (P1, 새 파일). 확대 창과 창이 열린 동안의 연결을 게으른 목록 행 밖에서 소유한다
struct BrowserPreviewWindowHost: View {
    let client: PluginClient; let topicID: String; let deliveryID: String; let preview: BrowserPreview
    var displayName: @MainActor (String) -> String = { $0 }
    var headProfile: String? = nil                                    // preview.profile과 다르면 '헤드에게 남길 말'
    var onAttach: (@MainActor (PendingFile) async -> String?)? = nil  // nil=성공, 문자열=이유
    var onHandOff: (@MainActor (String) async -> String?)? = nil
}
// BrowserPreviewHistory (H1)
func sync(topicID: String, messages: [Message], headProfile: String?)
// 통합 전까지 latestLiveDeliveryID: String? = nil 인자를 받되 쓰지 않는다. 이 대화가 호출부와 함께 지운다
func preview(for message: Message) -> BrowserPreview?   // 살아 있는 답 판정의 유일한 곳
var enlargedEntry: (topicID: String, deliveryID: String, preview: BrowserPreview)?   // 확대 창이 열린 항목
```
- 살아 있는 답: 가장 새 헤드 답, 그보다 앞선 답 가운데 `browser_*`·`hejo_secure_input` 활동이 있거나 이번 실행에서 화면을 보인 가장 새것, 그리고 그것보다 새로운 답 가운데 `sent` 위임이 있는 가장 새것이다(`report` 줄은 세지 않는다). 최대 셋이고, 그중 실제로 화면이 나오는 것은 서버가 정한다. 사용자가 닫은 답과 이미 보관으로 끝난 답은 뺀다. 화면을 낸 적이 없는 답의 모델도 돌려줘야 조회가 시작된다(그동안 상자는 보이지 않는다).
- 앞선 답이 화면을 보인 뒤 화면 없음이 3초 이어지고 `holding`이 아니면 보관한다(맡긴 직원이 끝났거나 탭을 닫은 경우). 잠깐의 화면 없음으로는 보관하지 않는다. 가장 새 답은 지금처럼 상자를 유지한다. 시험: 직원이 끝나고 보고 답이 생긴 뒤 A가 '마지막 화면'으로 보관됨.
- 새 답이 화면을 처음 내면(`hasShownFrame`) 앞선 답을 보관한다. 앞선 답이 `holding`이면 풀릴 때까지 미룬다. `sync` 재호출을 기다리지 않도록 H1이 `withObservationTracking`으로 두 값을 지켜본다. 시험: `sync`를 다시 부르지 않은 채 새 답의 첫 화면만으로, 또 권한 반환만으로 보관됨. 새 이력, 보안 화면 켬·끔 뒤, 주제 재진입 뒤에도 같은 답을 고름.
- 닫음 기록(`BrowserPreviewDismissals`)은 주제마다 여러 전달을 기억한다(P1). 지금은 한 칸이라 둘을 닫으면 먼저 닫은 것이 되살아난다. 함수 이름은 그대로다.
- 확대 창: 행의 `onDisappear`는 `enlarged`가 아닐 때만 정리한다. 창이 열려 있으면 연결은 창이, 닫히면 행이 맡는다(동시에 두 연결을 열지 않는다). 이 대화가 `ChatView`의 스크롤 바깥에 `BrowserPreviewWindowHost`를 붙인다. P1 시험: 행이 사라져도 권한과 그림이 남음.
- 도움 화면의 확대 창에는 `center.notice`가 보이지 않으므로 I1이 `BrowserHelpPreview` 아래쪽에 보인다.
- P1은 M1의 뷰를 쓰므로 M1 다음에 시작한다. 붙여넣기 초과 안내는 새 통로를 만들지 않는다. 입력 뷰는 정리한 글을 그대로 `send(.text)`로 넘기고, `BrowserPreview.enqueue`(P1)와 `SecureInputCenter.directInput`(I1)이 `ScreenText`로 검사해 안내를 남긴다.
- `TerminalModel`·`ChatView`는 이 대화가 통합 때 잇는다(다른 작업 여러 개가 같은 파일을 고치는 중이라 고치는 곳을 줄인다).

## 9. 갈래 (병렬 갈래: 있음)
공통 금지: `git push`, `VERSION`, 실제 `~/.hermes`·키체인·`launchctl`·9119 포트, 담당 밖 파일. 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다.

| 갈래 | 하는 일 | 선행 | 난이도 |
| --- | --- | --- | --- |
| S1 | 서버: 화면 유지 규칙, 조작 중 유지, `origin`, 2000자·줄바꿈, 조작 기록 호출 | 없음 | 어려움 |
| R1 | 서버: `result_photo.py` 본문, `secure_input.py`의 문서 보호, 실제 Chromium 시험 | 없음 | 어려움 |
| T1 | 서버: `photo` 동작과 `connect`의 `photo`, 답에 붙이기, 헤드 안내 | 없음(뼈대 대역) | 보통 |
| V1 | 서버: 카드 허용 사진, 위임 결과 사진(직원 전달이 `done`이고 브라우저를 썼을 때만) | 없음(뼈대 대역) | 보통 |
| M1 | 앱: 화면 표시 그리기와 합성(새 파일) | 없음 | 보통 |
| P1 | 앱: 확대 창 분리, 표시·사이트 이름·한마디·붙여넣기 검사 연결 | M1 | 어려움 |
| H1 | 앱: 살아 있는 화면 규칙 | 없음 | 보통 |
| I1 | 앱: 붙여넣기 입력 뷰와 도움 화면 안내 | 없음 | 보통 |
| W1 | 앱: 진행 문구, 위임 사진 제목('작업 후 화면'), 답 사진 이름표('결과 화면') | 없음 | 단순 |

담당 파일의 원본은 plan 상태 블록의 `branches`·`sharedFiles`다. 뼈대 커밋만 이 대화가 갈래 파일(`result_photo.py`, `secure_input.py`, `browser_preview.py`, `head/__init__.py`, `BrowserPreviewView.swift`)에 서명을 먼저 넣고, 갈래가 시작된 뒤에는 손대지 않는다.

- 동시에 시작: S1·R1·T1·V1·M1·H1·I1·W1. 가장 긴 사슬은 M1 → P1.
- 이 대화: 계약·예시 커밋(`contract:`) → Core와 뼈대 커밋(빌드·기존 시험 통과 확인) → 갈래 시작 → `TerminalModel`·`ChatView`·`runtime` 연결 → 통합·전체 점검 → 커밋.
- 갈래마다 기반 커밋에서 만든 worktree를 쓴다. 서버가 다른 작업의 빌드로 붐비므로 앱 갈래는 `--jobs 3`과 `--filter`로 자기 시험만 돌리고, 전체 시험은 이 대화가 한 번 돌린다.

## 10. 수락 시험
| AC | 시험 |
| --- | --- |
| 1.1~1.4 | M1 `BrowserMarkupTests`(합성 결과의 픽셀 위치·되돌리기), P1 `BrowserPreviewTests`(버튼이 나오는 조건) |
| 1.2·1.5 | 이 대화: `BrowserPreviewRequestTests`에 초안 보존·자동 전송 없음·실패 때 유지 |
| 2.1~2.4 | S1 `test_browser_preview.py`, H1 `BrowserPreviewHistoryTests`, `tests/acceptance/browser_preview_used.py` |
| 3.1·3.2 | S1 api 시험(2000/2001자, `\n`, 카드 65자 거절), I1 `BrowserInputReceiverTests`·`SecureInputCenterTests`, Core 시험 |
| 3.3 | S1 `test_browser_cdp.py`, `check-examples.py`, Core 해석 시험(필드 없음·이상한 값) |
| 3.4 | W1 `FlightStepTests`·`WorkLineTests` |
| 3.5 | P1(반환 실패면 전송 0회, 전송 실패면 글과 이유가 남음), 이 대화(보내기 방식과 초안 보존) |
| 4.1~4.5 | R1 `test_result_photo.py`(대역 + `HEJO_TEST_BROWSER` 실제 Chromium), T1 `test_tool.py`·`test_search_screen.py`, V1 `test_vault_requests.py` |
| 5.1·5.2 | R1 `capture_origin`, V1 `test_vault_consent.py` |

통합 뒤 이 대화가 돌리는 것: 플러그인 전체 pytest, Core 시험, `bash scripts/test-app.sh`, `check-examples.py`, `check-private.sh`(+`--self-test`), `check-compat.sh`. 실패하면 기준 커밋에서도 실패하는지 확인해 구분한다.

## 11. 가정·한계
- 직접 조작한 탭은 조작을 끝낸 뒤 새로 열린 페이지부터 찍는다. 페이지를 새로 열지 않고 내용만 바꾸는 사이트에서는 찍지 못한다.
- 새 답이 브라우저를 시작한 직후 최대 1초 동안 앞선 답의 연결로 같은 화면이 흘러, 앞선 답의 '마지막 화면'이 새 답의 첫 페이지가 될 수 있다(같은 사용자·같은 주제).
- 다른 진행 중 작업이 같은 파일을 고친다: `approval-delivery`(TerminalModel·ChatView·engine·api·memory_store·tool·views), `head-wait-flight`(TerminalModel·ChatView), `smooth-answer-text`(ChatView), `skill-catalog`·`webapp-light`(api·runtime). 먼저 main에 들어간 쪽이 있으면 푸시 승인 요청 전에 최신 main을 합치고 전체 점검을 다시 한다.
- 실제 로그인된 사이트에서의 확인은 사용자의 화면에서만 할 수 있어 자동 시험 범위 밖이다.
