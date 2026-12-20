# 73차 계획 · 헤드 창 미리보기에서 브라우저 직접 누르기

기준은 6aeafa0c3e8d60d24d21bf788446fbfa800f7b60이고 진행 방식은 병렬개발이다.

## 0. 사용자 결정 (2026-12-19)

- 네이버페이 결제 비밀번호는 무작위 키패드라 Hermes 금고로 넣을 수 없다.
- 결제 비밀번호를 채팅 메시지로 보내지 않는다. 숫자가 헤드 AI와 대화 기록에 남기 때문이다.
- 대신 사용자가 헤드 창에서 키패드 화면을 직접 누르고, HEJO가 같은 위치를 브라우저에서 대신 누른다.
- 숫자는 어디에도 전달·저장되지 않고 AI도 모른다. 이 방식은 키패드 전용이 아니라 미리보기 화면 전체에 쓴다. 특정 사이트에 묶지 않는다.

## 1. 계약 변경 (contract: 커밋, 이 계획 승인에 포함)

- **BrowserPreview 필드 추가**
  - 선택 필드 `frame_id str`: 이 화면 한 장의 불투명 식별자다. 서버가 그 화면을 찍은 브라우저 페이지(CDP 대상)와 함께 메모리에 둔다.
  - 선택 필드 `width int`, `height int`: 그 페이지의 보이는 영역 크기(CSS 픽셀)다.
- **`POST /topics/{topic_id}/deliveries/{delivery_id}/browser-preview/click`(인증, 민감 경로)**
  - 본문은 `{"frame_id": str, "x": number, "y": number}`이다. x·y는 화면 왼쪽 위 기준 0 이상 1 이하의 비율이다.
  - 서버는 다음을 모두 확인한다.
    - 같은 주제·전달에 마지막으로 내준 `frame_id`이다.
    - 내준 지 30초 이내다.
    - 화면 주인(헤드 또는 위임받은 직원) 전달이 아직 수행 중이다.
    - 같은 CDP 대상 페이지가 남아 있다.
  - 확인되면 그 페이지에 마우스 왼쪽 단추 누름·뗌 한 번(`Input.dispatchMouseEvent`)을 보낸다. 좌표는 x·width, y·height다.
  - **응답**
    - 성공: `200 {"clicked": true}`.
    - 식별자 불일치·만료·주인 변경·대상 없음: `409 preview_stale`.
    - 본문 형식 오류: `400 invalid_request`.
  - 클릭 한 번이 화면 한 장을 소비하지 않는다. 같은 `frame_id`로 여러 번 누를 수 있다(키패드 6자리). 다만 30초 안이어야 한다.
  - 키 입력·스크롤·끌기는 하지 않는다.
  - 좌표·화면은 메모리에서만 다루고 DB·디스크·로그에 쓰지 않는다.
- **예시 파일 추가**: `plugin/browser-preview-click.json`(200)과 `plugin/browser-preview-click-stale.json`(409).

## 1A. 계획 보완 (2026-12-19, 사용자 확인 뒤)

- **사용자가 본 화면의 정체.** 사용자가 보낸 화면('buy shrimp', 'Agent is in control')은 Ego 앱 자체 AI(Ego Space)의 작업이다. HEJO 헤드가 아니다.
  - 그 Space는 CDP가 없는 사용자 Ego에서 돈다(루프백 포트는 Ego 홈 화면뿐). 그래서 HEJO가 읽을 수 없다.
  - 팝업 차단 알림에서 멈춘 것도 Ego 자체 AI의 동작이다.
- **헤드는 결제 전용 Ego 창(127.0.0.1:9333)을 Hermes 브라우저 도구로 조작한다.**
  - Hermes는 브라우저 알림창을 AI에게 넘기고, AI는 `browser_dialog`로 확인을 누를 수 있다. 기본 정책은 `must_respond`다.
  - 결제 전용 Ego 창은 `--disable-popup-blocking`으로 다시 띄운다. 네이버페이 결제 창이 팝업으로 열리기 때문이다. 운영 프로필은 건드리지 않는다.
- **미리보기 대상 탭.** 지금은 첫 http 탭을 찍는다. 이를 AI가 조작 중인 탭으로 바꾼다.
  - 먼저 CDP `Target.getTargets`에서 다른 클라이언트가 붙어 있는(`attached`) 페이지를 고른다.
  - 없으면 지금처럼 첫 http 탭을 고른다.
- **숫자 입력 추가.** 사용자가 키보드로 숫자를 넣는 방식도 원했다.
  - `POST /topics/{topic_id}/deliveries/{delivery_id}/browser-preview/keypad`, 본문 `{"frame_id": str, "digits": "^[0-9]{1,12}$"}` → `200 {"pressed": n}`.
  - 서버는 같은 대상 페이지에서 보이는 글자가 정확히 그 숫자 한 자리인 누를 수 있는 요소를 찾는다.
  - 각 숫자마다 정확히 하나여야 하며, 이를 모두 확인한 뒤 차례로 누른다.
  - 하나라도 없거나 둘 이상이면 아무것도 누르지 않고 `409 keypad_not_found`를 낸다(숫자가 그림인 키패드). 그때는 화면 누르기로 입력한다.
  - 숫자는 메모리에서 한 번만 쓰고 버린다. 응답·로그·DB에 남기지 않는다.
  - `frame_id`, 30초, 주인 수행 중, 같은 대상 조건은 클릭과 같다.
- **예시 추가**: `plugin/browser-preview-keypad.json`(200), `plugin/browser-preview-keypad-not-found.json`(409).

## 2. 갈래

|ID|내용|담당 파일|
|---|---|---|
|SRV|`browser_cdp`가 찍은 대상과 보이는 영역 크기를 함께 돌려주고 클릭을 보낸다. AI가 붙은 탭을 먼저 고르고, 키패드 숫자 버튼을 찾아 누른다. `BrowserPreview`가 `frame_id`를 기억하고 클릭·키패드를 확인한다. API 경로를 연결하고 시험한다|plugin/hejo_app/head/browser_cdp.py, plugin/hejo_app/head/browser_preview.py, plugin/hejo_app/api.py, plugin/tests/test_browser_cdp.py, plugin/tests/test_browser_preview.py, plugin/tests/test_contract_examples.py|
|APP|HejoCore 미리보기 모델에 `frame_id`·`width`·`height`와 클릭 요청을 넣는다. 채팅 미리보기에 "크게 보기·직접 누르기"와 숨김 숫자 입력 칸(키패드 입력, 409 keypad_not_found면 화면 누르기 안내)을 넣는다(누른 비율을 보내고 곧바로 새 화면을 읽음, 409면 새 화면으로 갱신). 시험한다|apps/macos/HejoCore/Sources/HejoCore/Network/BrowserPreview.swift, apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BrowserPreviewView.swift, apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift, apps/macos/HejoCore/Tests/HejoCoreTests/BrowserPreviewTests.swift, apps/macos/HejoApp/Tests/HejoAppTests/BrowserPreviewTests.swift, apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift|

공유 파일(이 대화만 수정): docs/api-contract.md, docs/api-examples/, docs/changes/.

## 3. 검증과 한계

- **격리 시험**
  - 가짜 CDP 서버에 클릭 좌표가 맞게 간다.
  - 다음 경우는 409가 되고 클릭하지 않는다: 오래된 `frame_id`, 다른 주제의 `frame_id`, 전달이 끝난 뒤, 대상이 바뀐 뒤.
  - 앱에서 누른 비율 계산이 맞고, 409 뒤 화면이 갱신된다.
- **실제 환경**
  - 사용자가 네이버 결제 비밀번호 키패드를 헤드 창에서 누르고 결제가 되는지 확인한다.
  - 네이버가 원격 클릭을 막을 수 있다. 결과에 그대로 기록한다.
- **한계**
  - 화면을 찍은 뒤 누르기 전 사이에 페이지가 바뀌면, 같은 대상 페이지 안에서는 다른 곳이 눌릴 수 있다. 30초 제한과 즉시 갱신으로 줄인다.
  - 미리보기는 요청마다 찍으므로 반응이 1~2초 늦을 수 있다.

## 4. 실행 결과와 일탈

- **계약**: `80c78f5`.
- **구현**
  - SRV: AI가 붙은 탭을 먼저 고르고(`Target.getTargets` attached), `capture_view`·`click`·`press_digits`를 넣었다. 교차 출처 iframe은 `Target.setAutoAttach`로 지원하며 가짜 CDP로만 확인했다. API는 경로 2개다.
  - APP: 크게 보기, 직접 누르기, 숨김 숫자 입력을 넣었다. 입력값은 보내기 직전에 지운다.
- **운영**: 결제 전용 Ego를 `--disable-popup-blocking`으로 다시 띄웠다(포트 9333, 같은 프로필).
- **일탈**: SRV 하위 에이전트가 시험 파일에 빈 셸 리디렉션을 한 번 실행했다. 쓴 바이트가 없어 내용은 바뀌지 않았다.
- **한계**
  - 1.5초 폴링 사이에 누르면 `preview_stale`이 날 수 있다(안내 뒤 새로 읽음).
  - 키패드 입력 도중 화면이 바뀌면 일부 숫자만 눌린 채 멈춘다.
