# 75차 계획 · AI가 보지 못하는 보안 입력 카드

기준 커밋은 0da05548613faf50a5ef4f8fcb015e5457a825d4다. 진행 방식은 병렬개발이다.

## 0. 사용자 결정 (2026-12-20)

- **목표:** 사용자가 AI가 조작 중인 웹에 직접 들어가 입력하는 일을 최대한 없앤다.
- **보안 입력 카드:** OTP·인증번호·결제 비밀번호는 일반 채팅으로 보내지 않는다. AI가 보지 못하는 카드로 받고, 받은 값은 HEJO가 브라우저에 직접 넣는다.
  - 헤드는 이 원칙을 이미 지키고 있다. OTP를 채팅으로 받지 않고 거절했다.
- **74차 미리보기는 보조 수단이다:** 미리보기의 직접 누르기와 숫자 입력은 보조로 남긴다.

## 1. 흐름

1. 헤드(AI)는 입력이 필요한 칸에 커서를 둔다. 예: OTP 칸을 누른다. 그 뒤 도구 `hejo_secure_input`을 부른다.
   - 인자: `mode`는 `"text"`(입력 칸에 글자 넣기) 또는 `"keypad"`(화면 숫자 키패드 누르기)다. `label`은 사용자에게 보일 짧은 설명이다. 예: "네이버 2단계 인증번호".
2. 서버가 헤드 브라우저(CDP)에서 AI가 붙은 탭을 고르고, 다음을 기억한다.
   - **text:** 지금 커서가 있는 입력 요소와 그 페이지 출처를 기억한다. 커서가 있는 입력 칸이 없으면 바로 실패를 돌려준다.
   - **keypad:** 탭과 출처만 기억한다.
3. 헤드 창에 **보안 입력 카드**가 뜬다. 카드에는 설명, 사이트 출처, 숨김 입력 칸, 입력·취소 버튼, 남은 시간(최대 300초)이 있다.
4. 사용자가 카드에 값을 넣는다. 서버는 같은 탭, 같은 출처, 같은 입력 요소인지 확인하고 값을 넣는다.
   - **text:** 같은 요소에 초점을 주고 `Input.insertText`로 넣는다.
   - **keypad:** 73차 키패드와 같은 방식으로 숫자 버튼을 찾아 누른다.
5. 도구는 AI에게 `{"status": "entered" | "cancelled" | "expired" | "failed", "length": n}`만 돌려준다. 값은 돌려주지 않는다.
   - 값은 메모리에서 한 번만 쓰고 버린다.
   - 응답, 로그, DB, SSE, 헤드 모델, 대화 기록 어디에도 남기지 않는다.

## 2. 계약 변경 (contract: 커밋, 사용자 요청으로 승인)

- **도구 `hejo_secure_input`(툴셋 `hejo_secure_input`):** 헤드 프로필에만 작용한다. 300초까지 기다리는 차단형 호출이다.
- **`GET /topics/{topic_id}/secure-inputs`:**
  - 응답은 `{items: [{id, mode, label, origin, expires}]}`이고 `Cache-Control: no-store`다.
  - 헤드 주제에서만 항목이 나온다. 앱은 헤드 주제를 보는 동안 폴링한다.
- **`POST /secure-inputs/{id}`:**
  - 본문은 `{value}`다. text는 줄바꿈이 없는 1~64자이고, keypad는 `^[0-9]{1,12}$`다.
  - 성공하면 `200 {state: "entered"}`다.
  - 실패하면 다음 오류를 낸다.
    - `404 secure_input_not_found`
    - `409 secure_input_stale`: 탭, 출처, 요소가 바뀐 경우다. 아무것도 넣지 않는다.
    - `409 keypad_not_found`
    - `400 invalid_request`
- **`POST /secure-inputs/{id}/cancel`:** 성공하면 `200 {state: "cancelled"}`다.
- **예시 파일:** 각 경로의 성공과 오류 예시를 더한다.

## 3. 갈래

|ID|내용|담당 파일|
|---|---|---|
|SRV|도구 등록과 헤드 툴셋 연결, 요청 저장소(메모리), CDP 초점 요소 기억·글자 넣기, API 3경로, 시험|plugin/__init__.py, plugin/hejo_app/head/secure_input.py(신규), plugin/hejo_app/head/secure_input_tool.py(신규), plugin/hejo_app/head/browser_cdp.py, plugin/hejo_app/api.py, plugin/hejo_app/runtime.py, plugin/hejo_app/hire.py, plugin/tests/test_secure_input.py(신규), plugin/tests/test_contract_examples.py|
|APP|HejoCore 모델·클라이언트, 헤드 주제 폴링, 보안 입력 카드(SecureField, 입력 직후 지움), 시험|apps/macos/HejoCore/Sources/HejoCore/Network/SecureInput.swift(신규), apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift(신규), apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift, apps/macos/HejoCore/Tests/HejoCoreTests/SecureInputTests.swift(신규), apps/macos/HejoApp/Tests/HejoAppTests/SecureInputCardTests.swift(신규), apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift|

## 4. 한계

- 카드를 띄운 뒤 페이지가 바뀌면 `secure_input_stale`로 거절한다. 그러면 AI가 다시 요청한다.
- 사이트가 붙여넣기형 입력(`insertText`)을 막으면 실패할 수 있다. 실제 네이버에서 확인해야 한다.

## 5. 실행 결과

- **커밋:** 계약 `1bc7458`, 구현은 이 커밋에 들어간다.
- **SRV**
  - `focus_snapshot`·`insert_text`·`press_keypad`, 메모리 저장소, 동기 차단형 도구(최대 300초)를 넣었다.
  - API 3경로를 넣었다.
  - 헤드 툴셋 연결은 `runtime.py`에서 `HeadDesk.put`을 감싸 처리하고, 시작 때 한 번 켠다.
  - text 모드는 교차 출처 iframe 안의 입력 칸을 지원하지 않는다.
- **APP:** 헤드 주제 입력창 위에 보안 입력 카드를 둔다. 1.5초 폴링하고, 보내기 직전에 값을 지운다.
- **통합:** `plugin.yaml` provides_tools, `test_plugin_layout`, `toolset_guide`에 `hejo_secure_input`을 넣었다.
- **남은 일**
  - 헤드 안내문에 "OTP는 hejo_secure_input으로 받는다"를 넣는다.
  - `head/__init__.py` 헤드 지정에서 툴셋을 직접 켜고 끄게 하고, runtime 덧대기를 제거한다.
