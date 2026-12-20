# 71차 계획 · 금고를 "권한 + 카드 입력 허용"으로 단순화

70차 계획([plan-70.md](plan-70.md))은 사용자 지시(2026-12-19)로 중지했다. Ego에 종속되고 너무 복잡하다는 이유다. 이번 계획은 HEJO가 브라우저를 직접 다루지 않고 Hermes에 이미 있는 기능을 쓴다.

## 0. 사용자 결정

- 금고는 직원별로 "권한을 주느냐 마느냐" 수준으로 단순하게 한다.
- Ego는 도구일 뿐이다. 더 좋은 브라우저가 나오면 바꿔 끼울 수 있어야 한다.
- 직원이 브라우저를 조작하는 모습은 헤드 채팅창의 작은 화면으로 보여 준다(기존 미리보기 재사용).
- 결제 화면 스크린샷은 카드 입력 허용 카드에 함께 보여 준다.

## 1. 근거 (Hermes 소스 읽기, 실행 없음)

|확인|위치|
|---|---|
|`browser_vault`는 별도 툴셋이다|`tools/toolsets.py` 41행|
|로그인 입력은 출처가 정확히 같을 때 모델에게 비밀을 보이지 않고 수행한다|`tools/browser_vault_tool.py` 머리말, `browser_vault_fill`|
|카드 입력 전에 `request_elicitation_consent(surface="vault-payment")`로 사용자 확인을 받고, accept일 때만 입력한다|`tools/browser_vault_tool.py` 1279행|
|게이트웨이 세션의 확인은 `approval.request`로 가며 payload에 `surface`가 들어간다. 선택지는 once/deny다|`approval/prompt.py` 336행, `approval/gateway_wait.py` 192행, `tui_gateway/server.py` 644행|
|Hermes 브라우저는 CDP 주소(`browser.cdp_url` 또는 `BROWSER_CDP_URL`)로 외부 브라우저에 붙는다|`browser/session_cdp.py` 103행|

HEJO 쪽에서는 `engine._on_approval`이 이미 결제 확인을 감지해 결제 전용 대기 행을 만든다. 일반 응답 경로의 허용은 막고 있다(`requires_payment_confirmation`, 계약의 "결제 승인은 헤드 대화창에서").

## 2. 흐름

1. 사용자가 헤드에게 "OO 주문해"라고 지시하고, 헤드가 직원에게 맡긴다.
2. 헤드 채팅에 그 직원의 브라우저 작은 화면이 뜬다.
3. 직원이 로그인한다. 금고 권한이 켜져 있으면 Hermes가 자동 입력한다. 관리자가 잠겨 있으면 기존 잠금 해제 카드가 뜬다.
4. 직원이 결제 화면까지 간다.
5. 카드 입력 직전에 헤드 채팅에 카드가 뜬다. HEJO가 그 순간 직접 찍은 결제 화면 스크린샷, 사이트, 카드 이름, [허용]·[거절]이 함께 나온다. 허용은 Touch ID 기기 서명이다.
6. 허용하면 Hermes에 once로 응답하고, Hermes가 카드를 입력한다. 직원이 결제 버튼을 누르고 결과를 보고한다. 거절, 시간 초과, 오류는 deny로 응답한다.

## 3. 브라우저 교체 방법

직원 브라우저는 Hermes 브라우저 설정의 CDP 주소 하나로 정한다. HEJO의 작은 화면과 스크린샷도 같은 CDP 주소에서 `Page.captureScreenshot`로 읽는다. 브라우저를 바꾸려면 그 주소만 바꾸면 된다. 크롬, Ego(CDP를 열어 주는 경우), 이후 도구 모두 같다. Ego 전용 명령(`ego-browser`)과 Ego 작업 공간 지시는 제거한다.

## 4. 계약 변경 (사용자 승인 필요, contract: 커밋)

- **되돌림:** 70차 계약 `dc6a8aa`를 되돌린다. 69차 C1(직원 요청 도구의 payment.use 인자)도 되돌린다. 직원은 HEJO 도구로 결제를 요청하지 않는다.
- **카드 입력 허용 카드:** approval.pending.v2 항목에 새 동작 `vault.consent`를 추가한다. 서명 필드는 origin, label, screenDigest 순이다. 항목에는 서명 밖 필드 `screen`(`{mime:"image/jpeg", data}`, 최대 512 KiB, 메모리만)을 함께 싣는다.
- **결정 처리:** decide.v2 approve는 Hermes 확인에 once로, deny는 deny로 응답한다. 직원 화면의 일반 허용은 지금처럼 400으로 막고 거절은 받는다.
- **브라우저 미리보기:** 헤드 전달 한정이던 미리보기를 헤드가 맡긴 직원의 실행 중 전달까지 넓힌다. 캡처 원본은 CDP다.
- **권한:** 직원별 금고 권한은 기존 툴셋 켬/끔(`browser_vault`)을 그대로 쓴다. 계약 변경은 없다.

## 5. 정리

- **미커밋 변경:** 중지한 70차 갈래의 미커밋 변경(SET 포함)을 버린다.
- **커밋된 결제 경로:** 69차에 만든 HEJO 자체 결제 경로를 제거한다. 대상은 `vault_order.py`, `vault_ego.py`, 결제 분기가 들어간 `vault_requests.py`·`vault_relay.py`·`vault_request_tool.py`, Ego 결제 시험 도구와 이들의 시험이다.
- **유지:** 40b8e08의 헤드 프로필 문맥 수정, 잠금·잠금 해제 카드, 기기 등록은 그대로 둔다.

## 6. 갈래

|ID|내용|담당 파일|
|---|---|---|
|주 담당|계약 되돌림·추가, 결제 경로 제거, vault.consent 대기·서명·결정(engine·vault_requests·vault_types·service), 통합 시험, 임시 서버 종단|계약 문서, plugin/hejo_app/engine.py, head/vault_requests.py, head/vault_relay.py, head/vault_request_tool.py, head/vault_order.py, head/vault_ego.py, vault_types.py, service.py, runtime.py, plugin/__init__.py, 관련 시험, scripts/hermes|
|CAP|CDP 캡처 모듈과 미리보기의 직원 전달 확장. Ego 캡처 제거|plugin/hejo_app/head/browser_cdp.py(신규), head/browser_preview.py, head/browser_capture.py, head/browser_bridge.js, plugin/tests/test_browser_cdp.py, plugin/tests/test_browser_preview.py|
|APP|헤드 채팅의 직원 작은 화면과 카드 입력 허용 카드(스크린샷, Touch ID 서명)|apps/macos/HejoApp/Sources/HejoApp/Vault/Approval, Vault/Signing, HejoCore Models/Vault.swift, Terminal/Views/BrowserPreviewView.swift, HejoCore Network/BrowserPreview.swift, 관련 시험|

## 7. 검증과 판정

- **격리 시험:** 가짜 CDP 서버와 가짜 Hermes 확인 이벤트로 확인한다. 허용은 once 1회, 거절·만료·서명 오류는 입력 0이다. 캡처는 디스크에 쓰지 않는다. 다른 직원·다른 전달의 화면은 보이지 않는다.
- **임시 서버 종단:** `check-compat`에서 가상 상점과 임시 크롬 CDP로 위임 → 작은 화면 → 카드 확인 → 헤드 허용 → 입력 → 직원 클릭 → 보고까지 확인한다.
- **판정 구분:** 실결제, 실제 Touch ID, 운영 설치, 실계정은 하지 않는다. 제품 구현, 격리 시험, 임시 서버, 실기기를 따로 판정한다.

## 8. 한계

- 허용 순간의 스크린샷과 실제 카드 입력 사이에 화면이 바뀔 수 있다. Hermes는 출처만 다시 확인한다.
- 결제 버튼은 직원(모델)이 누르므로 결제 완료는 직원의 보고와 작은 화면으로 확인한다.
- Ego Lite가 CDP를 열어 주는지는 확인하지 않았다. 열어 주지 않으면 Ego 대신 크롬 계열 브라우저를 쓴다.
