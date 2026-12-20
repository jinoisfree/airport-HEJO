# 74차 계획 · 미리보기를 끄기 전까지 유지

기준 커밋은 8e96361이고, 계약 커밋은 4a81029다. 진행 방식은 병렬개발이다.

## 0. 사용자 결정 (2026-12-20)

- 헤드 창 브라우저 미리보기는 사용자가 끄기 전까지 떠 있다.
- 헤드가 답을 기다리는 동안에도 누르기와 숫자 입력을 쓸 수 있다. 결제 비밀번호를 넣는 순간이 바로 그때다.
- OTP는 채팅으로 헤드에게 보내도 된다. 이를 위한 개발은 없다.

## 1. 계약 (4a81029)

- 지정한 전달이 그 주제의 가장 최근 헤드 전달이면, 상태(`queued` 제외)와 관계없이 헤드 화면을 준다.
- 위임받은 직원 전달이 수행 중이면 그 직원 화면이 우선한다.
- 누르기와 키패드는 "같은 주인이 여전히 화면 주인"일 때 허용한다.

## 2. 갈래

| ID | 내용 | 담당 파일 |
|---|---|---|
| SRV | `_owner`의 헤드 분기를 "그 주제의 가장 최근 헤드 전달(queued 제외)"로 바꾼다. 위임 직원 분기는 그대로 수행 중일 때만이다. 시험을 포함한다. | plugin/hejo_app/head/browser_preview.py, plugin/hejo_app/head/memory_store.py, plugin/tests/test_browser_preview.py |
| APP | 헤드 주제에서 가장 최근 헤드 답의 미리보기를 상태와 관계없이 보이고 폴링을 계속한다. 닫기 버튼으로 숨기고, 새 헤드 전달이 시작되면 다시 보인다. 시험을 포함한다. | apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BrowserPreviewView.swift, apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift, apps/macos/HejoApp/Tests/HejoAppTests/BrowserPreviewTests.swift |
