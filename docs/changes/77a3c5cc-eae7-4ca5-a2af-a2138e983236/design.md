# 통합 인증 (83~89차) · 설계

[명세](spec.md) · [83차 계획](../309d4a14-d056-4874-ac41-bb5554a0eb3b/plan-83.md) · [계약](../../api-contract.md) 4·6·9.7·12·14절 · 기준 774a9473c4f81e0a926a199c3e7ceb09ac108e7d

## 1. 현황 [확인]

- 보안 입력은 두 프로세스다. 도구는 Hermes 게이트웨이, 카드·CDP·HTTP는 웹 UI에 있고 Unix 소켓으로 잇는다. `plugin/hejo_app/head/secure_input_tool.py`, `secure_input.py`(메모리 저장, TTL 300초, 세션당 카드 하나, 한 번만 점유), `secure_input_relay.py`, `secure_input_ipc.py`, `browser_cdp.py`(`Focus`, `focus_snapshot`, `insert_text`, `press_keypad`), `api.py:380-454`.
- 앱은 `HejoCore/Network/SecureInput.swift`와 `HejoApp/Terminal/Views/SecureInputCard.swift`다. 목록을 채팅창이 보일 때만 1.5초마다 읽고, 보내기 전에 카드를 먼저 닫는다(`SecureInputBoard.submit` 88-116). 그래서 카드 교체·404·전송 실패가 무표시이거나 "결과 불명"으로 합쳐진다. 라이트 모드와 펫에는 카드가 없다(`ChatView.swift:53-56`).
- 그림 숫자판 코드는 없다(`picture` 검색 0건). 수락 시험 `tests/acceptance/secure_input_83.py`만 있다.
- 입력 뒤 값을 가리는 코드는 없다. 검색 결과 사진은 카드 대기 중에만 건너뛰고(`engine.py:685`), 결제 화면 사진(`head/vault_requests.py:762-785`)은 확인하지 않는다.
- 연결이 끊기면 실제 결과가 `failed`여도 도구에는 `unconfirmed`가 간다(`secure_input_ipc.py:224-231`).
- Hermes 1.0.6 `tools/browser_vault_tool.py`의 `browser_vault_enter_code`가 저장된 OTP 키로 코드를 만들어 넣는다. HEJO에는 TOTP 코드가 없고 만들지 않는다.
- Hermes 순차 도구 기한 기본값은 420초(`agent/tool_executor.py:144`)로 카드 대기 330초보다 길다.
- 메일 연동은 없다. Ego 전용 코드는 없다(CDP 주소는 프로필 설정, 루프백만).

## 2. 구조

칸: 카드 상태는 기존과 같이 웹 UI 프로세스 메모리(`SecureInputs`)에만 둔다. 새 저장 위치는 없다. 쓰기 주체는 `head/secure_input.py` 하나, 수명은 최대 300초다.

길은 하나다. 헤드가 `hejo_secure_input` 호출 → 서버가 카드 생성 → 앱이 목록에서 읽어 표시 → 사용자가 제출·완료·취소 → 서버가 처리하고 도구에 결과 → 헤드가 사이트에서 결과를 확인.

| 모드 | 요청 주체 | 사용자 응답 | 서버 동작 | 도구 결과 |
|---|---|---|---|---|
| `text` | 헤드 | `{value}` | 고정한 요소(또는 분리 입력칸 묶음)에 입력 후 가림 | `entered` 등 기존 |
| `keypad` | 헤드 | `{value}` | 고정한 숫자 버튼 누름 | 기존 |
| `picture` | 서버가 `keypad` 요청에서 결정 | `{keys}` | 고정한 그림 키 누름 | 기존 |
| `wait` | 헤드 | `{action:"done"}` | 입력 없음. 페이지 변화 감시 | `done` |

`done`은 "대기가 끝났다"만 뜻한다. 인증 성공과 업무 완료는 헤드가 사이트에서 확인한다(계약 9.7 안내문).

### 대안과 기각

- 새 도구 `hejo_auth_wait` + 통합 목록 + DB 표 + SSE 이벤트: 서버 재시작 뒤 구분은 얻지만 경로·저장·검증 범위가 두 배로 늘고 79~82차에서 검증한 고정·점유 구조를 다시 검증해야 한다. 기각.
- QR을 미리보기로만 보여 주기: 전체 화면을 줄인 JPEG라 스캔 가능성이 낮다. 기각하고 요소 그림을 쓴다.
- 앱 구분 헤더: 구버전 앱은 모르는 모드 항목을 버린다(`SecureInput.swift:32-39, 108-118`). 헤더가 주는 것이 없어 제외한다(사용자 승인).

## 3. 계약 변경 (승인됨, contract: 커밋 하나)

1. 도구 인자: `mode`는 `text`|`keypad`|`wait`. `wait`에만 선택 인자 `show`(1~200자 CSS 선택자)를 허용한다.
2. 목록 항목: `mode`는 `text`|`keypad`|`picture`|`wait`. `wait` 항목에 `show`가 있었으면 `image: true`를 싣는다. 클라이언트는 모르는 모드 항목을 버린다.
3. `GET /secure-inputs/{id}/picture`: `picture`는 83차대로 `{keys:[…]}`. `image: true`인 `wait`는 `{image}`(PNG base64, 각 변 1024px 이하, 512KiB 이하)이며 조회 때마다 다시 잡는다. 그 밖은 `404 secure_input_not_found`. `no-store`, 질의 금지.
   서버 확인(제출 경로 `api.py:391-442`와 같은 근거를 쓴다): 세션 인증 → `store.get(id)`가 대기(`waiting`) 상태의 요청을 줌 → `request.profile == head.scope.head()` → 요청에 묶인 `live()`가 참(발급 때의 프로필·개정·주제와 `secure_input_topic(profile, session, delivery_id)`가 가리키는 실행 중인 전달이 그대로). 하나라도 어긋나면 404이고 본문에 그림을 싣지 않는다. 요청 ID는 추측할 수 없는 난수이고 주제는 서버가 요청에 묶어 둔 값으로만 판단한다(클라이언트가 주제를 보내지 않는다).
4. `POST /secure-inputs/{id}` 본문은 모드별 하나뿐이다: `text`·`keypad`는 `{value}`, `picture`는 `{keys}`(83차), `wait`는 `{action:"done"}` → `200 {"state":"done"}`. 맞지 않으면 점유 전 `400 invalid_request`. `404 secure_input_not_found`의 뜻은 기존 계약 그대로다(처리 중·종료·없음). 클라이언트는 404를 "입력되지 않음"으로 단정하지 않는다.
5. 도구 결과 상태에 `done` 추가(`wait` 전용, `length` 없음). 서버는 최상위 문서 교체, 주소 변경, 탭 종료, 발급 뒤 이 탭이 연 팝업의 종료, `show` 요소 소멸 중 하나를 보면 `done`으로 닫는다.
6. `text` 전달: 초점 요소가 `maxlength=1`이고 같은 폼에서 DOM 순서로 이어진 `maxlength=1` 칸이 N개면 값 길이가 N일 때만 한 칸씩 넣는다. 길이가 다르면 `secure_input_rejected`. `type=password`가 아닌 칸은 입력 뒤 `-webkit-text-security: disc`로 가린다.
7. 아무것도 입력하지 않은 것이 확정된 결과는 연결 상태와 무관하게 그대로 도구에 전달한다.
8. 인증 카드가 발급된 문서, 그리고 웹 UI 재시작 때 열려 있던 문서는 다른 문서로 바뀌거나 탭이 닫힐 때까지 검색 결과 사진과 결제 화면 사진으로 저장하지 않는다(4.6절).
9. 9.7 헤드 안내문 추가(아래 6절).
10. 83차 승인분(plan-83.md 2·3항과 12·14절 예시) 반영. 1항의 헤더는 넣지 않는다.

새 오류 코드, 새 경로 행, 새 이벤트는 없다. 경로 표에는 83차의 `GET /secure-inputs/{id}/picture` 한 줄만 추가된다.

## 4. 갈래 사이에 고정하는 인터페이스

### 4.1 CDP (`browser_cdp.py`, 갈래 CDP)

- plan-83.md T83A 그대로: `Focus.picture`(기본 None), `picture.public_keys() -> list[dict]`(id,row,column,png), `async press_picture(focus, keys, *, live=None, timeout=8.0) -> str`, `_picture_origin_allowed(top, receiver) -> bool`.
- `insert_text`의 시그니처는 그대로다. 분리 입력칸과 가림은 그 안에서 처리한다.
- `async capture_profile_document(profile) -> tuple[bytes, tuple[str, str, str]] | None`: 기존 `capture_profile`과 같은 그림에 더해 찍힌 문서 `(cdp_url, target_id, loader_id)`를 준다. 스크린샷 직전과 직후의 문서가 다르면 None. `capture_profile`은 이 함수를 불러 그림만 돌려주도록 바꿔 캡처 경로를 하나로 둔다.

### 4.2 감시 (`head/auth_watch.py`, 갈래 WATCH, 새 파일)

```python
class Watch: ...                       # 불변. cdp_url, target_id, 문서(loaderId), 주소, origin, show 선택자
async def snapshot(cdp_url: str, *, binding: tuple[str, str], show: str | None = None,
                   timeout: float = 10.0) -> Watch | None
    # 탭 증명(frameId, loaderId)이 현재와 다르면 None.
    # show는 최상위 문서에서만 찾는다. '보이는 허용 요소 정확히 하나'가 아니면 None.
    # 허용 요소: img·canvas·svg, 또는 안에 input·textarea·select·iframe이 없고 글자가 16자 이하인 요소.
    # 찾은 요소를 노드(원격 객체)로 고정하고 문서(loaderId)·출처와 함께 Watch에 담는다.
def origin(watch: Watch) -> str        # 카드에 보일 최상위 출처
async def changed(watch: Watch, *, timeout: float = 4.0) -> bool
    # 문서 교체·주소 변경·탭 종료·발급 뒤 열린 팝업 종료·show 요소 소멸이면 True.
    # CDP 일시 오류는 False(계속 대기)
async def open_documents(cdp_url: str, *, timeout: float = 4.0) -> frozenset[tuple[str, str]] | None
    # 그 브라우저에 열려 있는 모든 페이지 탭의 (target_id, 최상위 문서 loaderId). 하나라도 읽지 못하면 None
async def capture(watch: Watch, *, timeout: float = 4.0) -> bytes | None
    # 고정한 노드의 상자만 잘라 PNG로 준다. 각 변 32px 미만이면 None, 1024px·512KiB를 넘으면 줄인다.
    # 캡처 직전 확인: 같은 문서(loaderId)·같은 출처, 고정 노드가 문서에 붙어 있고 보임,
    #   상자 중심의 최상위 요소가 그 노드나 자손(가려지지 않음), 허용 요소 조건 유지.
    # 캡처 직후 문서와 노드 상자를 다시 확인해 달라졌으면 그림을 버린다. 하나라도 어긋나면 None.
    # 선택자를 다시 실행하지 않는다. 같은 노드의 그림이 바뀐 것(QR 갱신)은 정상이고,
    # 노드가 떨어져 나가거나 다른 노드로 교체된 것은 changed()가 True로 본다.
```

`browser_cdp`의 연결·루프백 검사 도우미를 가져다 쓰되 `browser_cdp.py`는 고치지 않는다.

### 4.3 서버 (갈래 SERVER)

- `SecureInputs.create(..., mode, focus=None, watch=None)`: `wait`는 `focus` 없이 `watch`를 받는다. `wait()` 루프가 1초마다 `auth_watch.changed`를 확인해 `finish(DONE)`한다. 상태·결과 표에 `done` 추가.
- `SecureRequest.item()`은 `image`를 `watch`에 `show`가 있을 때만 싣는다.
- 그림 숫자판 결정: `keypad` 요청에서 `focus_snapshot(element=False)`가 `Focus.picture`를 가진 결과를 주면 카드 모드를 `picture`로 만든다.
- 생성과 종료는 `create`·`_close` 두 곳뿐이다(나중의 알림 연결 지점).
- 보호 표식과 `screen_ticket`·`screen_allowed`(4.6절)는 `SecureInputs`가 갖는다. `engine._search_photo`와 `vault_requests._save_payment_screen`은 4.6절의 세 단계를 지킨다. 기존 `secure_input_pending` 확인은 `screen_ticket`으로 대체한다. `search_screen.capture_search`는 그림과 함께 찍힌 문서를 돌려주도록 바꾼다(SERVER 담당 파일).

### 4.4 앱 자료 (갈래 MACDATA)

- `HejoCore` `SecureInputRequest.mode`에 `picture`·`wait`, 선택 필드 `image`. `PluginClient`에 `secureInputPicture(id:) -> SecureInputPicture`(`.keys([PictureKey])` | `.image(Data)`), `submitSecureInput(id:keys:)`, `finishSecureInput(id:)`. 형식·크기 검사는 plan-83.md T83C와 3절 3항을 따른다.
- 새 파일 `HejoApp/Terminal/Logic/SecureInputCenter.swift`: `@MainActor @Observable final class SecureInputCenter`.
  - `items: [SecureInputRequest]`, `notice: String?`, `sending: Set<String>`
  - `start(client:topicID:)`, `stop()`, `refreshNow()`
  - `submit(_ item, value:)`, `submit(_ item, keys:)`, `finish(_ item)`, `cancel(_ item)`
  - 규칙은 AC-UA-12~14다. 기존 `SecureInputBoard`·`ClosedSecureInputs`의 책임을 넘겨받는다.
- `TerminalModel`이 `secureInputs: SecureInputCenter` 하나를 갖고, 헤드 주제에 진행 중인 헤드 전달이 있는 동안 1.5초마다 읽으며 `message.activity` 수신 때 즉시 읽는다. 화면 표시 여부와 무관하다.

### 4.5 앱 화면 (갈래 MACCARD, PET)

- MACCARD: `SecureInputCard.swift`에서 옛 보드를 지우고 `SecureInputCenter`를 읽는다. 모드별 본문은 글자·숫자(기존), 그림 키 격자(plan-83.md T83C), 대기(안내·그림·완료·취소)다. 기존 카드 틀과 `.buttonStyle(.hejo)`를 쓴다. `ChatView.swift`의 장착 조건에서 `!light`를 뺀다.
- PET: `PetBubbleNotice`에 인증 알림을 추가한다. `SecureInputCenter.items`의 첫 항목으로 문구·출처·남은 시간을 만든다. `mode == wait`이고 `image`가 없는 항목에만 완료·취소 동작을 건다. `text`·`keypad`·`picture`와 `image: true`인 `wait`는 헤드 채팅창 열기 동작만 건다. 값·그림은 말풍선에 넣지 않고 말풍선 경로는 그림 조회를 호출하지 않는다.

### 4.6 노출 경로와 보호 조건

| 경로 | HEJO 통제 | 처리 |
|---|---|---|
| 도구 반환값, 활동 이벤트, 중계, 로그, DB, SSE, 첨부 | 예 | 값·그림·키 ID를 싣지 않는다(기존 규칙 유지, AC-UA-19) |
| 화면 캡처 계열: 미리보기, 검색 결과 사진, 결제 화면 사진, 모델의 화면 보기 | 일부 | 입력한 요소에 가림 양식을 걸어 캡처에 값이 보이지 않게 한다. 가림은 그 문서가 살아 있는 동안 유지되고 HEJO가 풀지 않는다 |
| 7일 보관 사진(검색 결과, 결제 화면) | 예 | 보호 대상 문서가 찍힌 사진은 저장하지 않는다(두 저장 경로 `engine._search_photo`, `vault_requests._save_payment_screen`이 아래 세 단계를 똑같이 지킨다) |
| Hermes 브라우저 도구의 DOM 값·접근성 트리 읽기 | 아니오 | 막을 수 없다. 명세 한계에 적고 안내문으로 금지한다 |
| 앱 메모리의 그림·키·선택 순서·QR | 예 | 제출·취소·만료·카드 소멸·연결 끊김·주제 전환 때 지운다(AC-UA-23) |

보호 조건(사진 저장 차단). 차단 단위는 "사진에 찍힌 문서"다.

- 표식: `SecureInputs`가 `(cdp_url, target_id, 최상위 문서 loaderId)`의 집합을 메모리에 둔다. 값·그림은 넣지 않는다.
  - 카드 표식: 카드를 만들 때마다 모드와 무관하게(`text`·`keypad`·`picture`·`wait`) 그 탭의 문서를 넣는다. 카드가 어떤 결과로 닫혀도, 전달이 끝나도 지우지 않는다. 탭마다 따로 쌓여 연속 인증이 서로를 덮지 않는다.
  - 시작 표식: 웹 UI 프로세스가 뜬 뒤 어떤 `cdp_url`을 처음 다룰 때 `auth_watch.open_documents(cdp_url)`로 그 순간 열려 있는 모든 문서를 표식으로 넣는다. 재시작 전에 어느 문서에 인증 카드가 떴는지 알 수 없으므로 열려 있던 문서를 모두 보호 대상으로 본다. 목록을 읽지 못하면 읽을 때까지 그 `cdp_url`의 사진을 전부 막는다. 디스크에는 아무것도 쓰지 않는다.
- 해제 근거: `open_documents`에 더는 없는 표식(탭이 닫혔거나 최상위 문서가 다른 문서로 바뀜)만 지운다. 카드 종료, 전달 종료, 재시작은 해제 근거가 아니다.
  - 구현 정정(2026-12-21, 독립 검토 보완 중): 표식은 지우지 않고 웹 UI 프로세스가 끝날 때까지 메모리에 둔다. 표식을 지우면 보호 문서를 찍기 시작한 직후 탭이 이동했을 때 다른 사진 경로의 목록 갱신이 표식을 먼저 지워 옛 사진이 판정을 통과하는 틈이 생긴다. 탭이 이동하거나 닫히면 새 문서는 새 loaderId를 가져 표식에 없으므로 사진은 그대로 풀린다. 계약의 "확인될 때만 지운다"는 지워도 되는 조건이므로 어긋나지 않는다. 표식 키는 주소 문자열이 아니라 브라우저(루프백 포트) 단위로 정규화한다. 열린 문서 목록은 브라우저마다 처음 다룰 때 한 번만 읽는다.
- 판정 시점(동시성): 두 사진 경로는 같은 순서를 지킨다.
  1. `ticket = SecureInputs.screen_ticket(cdp_url)`. 대기 중인 카드가 있거나 시작 표식을 아직 만들지 못했으면 None이고 사진을 찍지 않는다. ticket은 카드 발급 세대(카드를 만들 때마다 1 증가)다.
  2. 캡처 함수가 그림과 함께 찍힌 문서 `(cdp_url, target_id, loader_id)`를 돌려준다. 캡처 함수는 스크린샷 직전과 직후의 문서가 같을 때만 그림을 준다.
  3. 저장 직전에 `SecureInputs.screen_allowed(ticket, doc)`. 대기 중인 카드가 없고, 카드 발급 세대가 ticket과 같고, doc이 표식에 없을 때만 참이다. 거짓이면 그림을 버리고 첨부를 만들지 않는다.
  캡처 도중 카드가 발급되면(곧바로 닫혀도) 세대가 달라져 버려지고, 캡처 도중 문서가 이동하면 2단계에서 버려진다. `screen_allowed`와 첨부 저장 사이에는 기다림(await)을 두지 않거나, 저장 뒤 세대를 다시 확인해 달라졌으면 방금 만든 첨부를 지운다.
- 한계: 재시작 때 열려 있던 문서는 이동하거나 닫힐 때까지 사진이 찍히지 않는다. 문서 이동 없이 화면만 바뀌는 사이트에서는 그 문서의 차단이 풀리지 않아 사진이 빠진다(안전한 쪽).

## 5. 기존 경로 판정

| 경로 | 판정 |
|---|---|
| `text`·`keypad` 발급·고정·점유·전달 | 유지 |
| `SecureInputs` 저장소, 중계, IPC | 유지·확장(모드와 결과 하나씩 추가) |
| 앱 `SecureInputBoard`, `ClosedSecureInputs` | 교체 → `SecureInputCenter`. 같은 변경에서 삭제 |
| 채팅창 `.task` 폴링 | 제거 → `TerminalModel` 소유 폴링 |
| 미리보기, 질문 카드, Vault 승인 | 유지(변경 없음) |
| 검색 결과 사진의 대기 확인 | 유지, 결제 화면 사진에 같은 확인 추가 |

## 6. 헤드 안내문 추가(계약 9.7에 글자 그대로)

- 인증번호 칸에 저장된 로그인의 OTP 키가 있으면 `browser_vault`의 코드 입력을 쓰고, 없으면 `hejo_secure_input` `text`를 요청한다.
- 휴대폰 승인, PASS, ARS, 메일 링크, QR, 숫자 매칭, CAPTCHA처럼 사용자가 다른 곳에서 해야 하는 인증은 `hejo_secure_input` `wait`를 요청한다. QR·확인 숫자는 `show`에 그 요소의 선택자를 준다.
- `done`은 대기가 끝났다는 뜻일 뿐이다. 페이지를 직접 읽어 인증이 됐는지 확인하고, 안 됐으면 한 번 더 `wait`를 요청하거나 사용자에게 알린다.
- 결제·주문은 인증 확인과 별도로 주문 완료 화면이나 주문 내역에서 완료를 확인한 뒤 보고한다. 확인하지 못하면 완료라고 하지 않는다.
- 인증번호 재발급, 선택 약관·마케팅 동의, 계정 연결, 추가 권한은 사용자에게 질문해 답을 받은 뒤에만 한다.
- 같은 인증이 두 번 실패하면 더 시도하지 말고 멈춘 뒤 사용자에게 알린다.
- CAPTCHA와 사람 확인을 직접 풀지 않는다. 패스키·시스템 인증창·인증서는 다른 로그인 방법을 먼저 고르고, 없으면 서버에서 직접 해야 한다고 알린다.
- 비밀번호 재설정·계정 복구 링크는 로그인 인증과 구분해 사용자에게 먼저 묻는다.

## 7. 위험과 되돌리기

- 오입력: 그림·분리 입력칸은 발급 때 고정한 요소에만 전달하고 미확인이면 중지한다(79~81차 규칙 유지).
- 노출: 그림·키 ID·QR은 웹 UI 메모리와 앱 메모리에만 둔다. 비노출 시험(AC-UA-19)이 통과하지 않으면 통합하지 않는다.
- 되돌리기: 계약 커밋과 구현 커밋을 함께 되돌리면 기준본으로 돌아간다. DB·설정 변경이 없어 이관이 없다.
- 실환경: 실제 사이트·인증정보 검증, 운영 설치, 게이트웨이 재시작, 앱 게시는 각각 별도 승인 전까지 하지 않는다.

## 8. 검증

### 연결 시나리오 (AC-UA-24, `tests/acceptance/secure_input_86.py`, 통합 담당 작성)

79차 하네스의 가짜 게이트웨이와 시험용 Chromium을 쓴다. 헤드는 정해진 대본대로 도구를 부르고 페이지 표식(`data-auth`, `data-order`)을 읽는 시험 코드이며 실제 모델이 아니다.

| 시나리오 | 기대 |
|---|---|
| 정상 재개 | 글자 카드 입력 → `entered` → 페이지가 인증됨 → 대본이 다음 단계로 간다 |
| 완료를 눌렀지만 미인증 | `done` → 페이지는 미인증 → 대본이 진행하지 않고 대기 카드를 다시 요청할 수 있다(연속 발급 성공) |
| 무관한 페이지 변화·팝업 종료 | `done` → 페이지는 미인증 → 위와 같다. 서버는 성공으로 표시하지 않는다 |
| 연속 인증 | 글자 카드 → 대기 카드 → 그림 숫자판이 한 전달 안에서 차례로 발급·종료된다 |
| 오입력 | `entered` → 사이트가 거부 → 새 글자 카드가 발급된다. 이전 값은 어디에도 남지 않는다 |
| 만료 | `expired`, 브라우저 입력 0회. 같은 전달에서 새 카드는 발급되지 않는다 |
| 사용자 취소(재발급 요청의 시작) | `cancelled`, 브라우저 입력 0회. 서버는 사이트의 재발급 버튼을 스스로 누르지 않는다. 같은 전달에서 새 카드는 발급되지 않고 사용자의 새 지시가 있어야 한다 |
| 결과 불명 뒤 | `unconfirmed` 뒤 같은 전달에서 새 카드가 발급되지 않는다(기존 계약 665) |
| 앱 재접속 | 목록을 다시 읽으면 같은 카드가 같은 만료 시각으로 온다 |
| 서버 재시작 | AC-UA-25(프로세스 시험, SERVER 갈래) |
| 인증 성공과 결제 미완료 | 인증 뒤 페이지 표식이 `data-auth=ok`, `data-order=pending` → 도구 결과에는 주문 상태가 없고 대본은 주문 표식을 따로 읽어야만 완료를 안다 |

게이트 경계(AC-UA-26): 플러그인 단위 시험은 인증을 통과한 뒤의 라우터만 관측하므로 404 경우와 그림·키 비노출, 그리고 그림 경로가 기존 플러그인 라우터에 등록돼 있음을 확인한다. 인증이 없거나 만료된 요청의 `401`은 Hermes 게이트 미들웨어가 내며 이 작업이 바꾸지 않는다. 실제 게이트에서의 401과 본문 비노출은 `bash scripts/hermes/check-compat.sh` 격리 실행이 플러그인 경로의 무쿠키 호출을 이미 지원할 때만 그림 경로를 더해 확인하고, 지원하지 않으면 스크립트를 고치지 않고 [미검증]으로 보고한다.

연속 발급 규칙(구현 착수 때 기존 코드로 확인, 2026-12-21): 중계(`secure_input_relay._complete`)는 79차부터 `entered` 뒤에만 같은 전달의 다음 카드를 받고 취소·만료·실패·결과 불명 뒤에는 새 사용자 지시를 요구한다. 이 안전 규칙은 유지하고 `done`만 `entered`와 같이 다음 카드를 허용한다. 계약 6절은 결과 불명 뒤의 금지만 적고 있어 코드가 더 엄격하다(GAP, 계약 문구 보강은 다음 계약 변경 때 제안).

실패 횟수 제한은 사이트가 정한다. HEJO는 제한을 새로 두지 않고 안내문으로 "같은 인증이 두 번 실패하면 멈추고 알린다"만 정한다. 이 행동과 위 표의 "대본" 자리에서 실제 모델이 같은 판단을 하는지는 격리 시험으로 검증하지 못하며 [미검증]으로 보고한다.

- 격리 시험: 임시 HOME·HERMES_HOME, `HEJO_TEST_BROWSER`로 지정한 시험용 Chromium(운영 포트 9119·9333·9334 금지). 건너뜀은 통과로 세지 않는다.
- 독립 검증: 통합 뒤 구현에 참여하지 않은 검토 에이전트가 고위험 경로(그림 전달, 분리 입력, 대기 종료 판정, 비노출, 앱 전달 확정)의 코드와 시험 증거를 읽기 전용으로 검토한다. 독립 검증 전에는 최대 부분 완료다.
