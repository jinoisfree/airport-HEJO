# 헤드 위임 메일 점검 계획 검토

2026-12-17 1차 판정 **APPROVED**. 계획 해시 `4611f4b41e51ffbb78957b6fb075d78c9477c1ff126a06ba27800d61292248e0`. 기준 커밋 `a6cf92bb248d56583ba1734305d8d01ea166310c`. 기존 세 갈래의 책임과 파일, 공개 계약, 완료 조건을 유지한다.

## 권고별 결정

- **R1 수용.** 발송 차단 문구는 Hermes `approval/gate.py`의 단발 실행 거절 사유와 일치한다. `approval/context.py`는 게이트웨이의 유한 턴 또는 단발 실행 표지를 검사한다. HEJO의 `adapter._submit`은 `prompt.submit`을 사용하며 실제 문제 턴에서 누가 어떤 명령을 실행했는지는 미확인이다. A는 헤드 안내와 도구 설명에서 `connect`를 사용하고 터미널에서 `hermes -q` 또는 `--profile`을 붙인 단발 실행으로 위임하지 않도록 명시한다. 안내 시험은 문구의 회귀를 검출한다. 모델이 안내를 따르도록 강제할 수 없다는 위험을 결과에 남긴다.
- **R2 수용.** 승인 요청 표시, 응답 전달, 실제 부작용을 구분하기 위해 아래 표에 각 조건의 관찰 지점을 고정한다.
- **R3 수용.** 회사 메일은 본인 대화 검사에서 막히면 읽기 자체가 호출되지 않는다. B의 게이트웨이 대역은 서버가 확인한 로컬 연결의 사용자 UID가 실행 사용자와 같고 대화 ID가 있으며 무인 실행 표지가 없는 경우를 정상 입력으로 삼는다. 다른 UID, 빈 대화 ID, 단발·예약·작업 큐·진단 실행은 각각 분리한다. 유한 턴의 승인 차단도 따로 확인한다. 사용자 글이나 위임 정보로 본인 증명을 만들지 않고 실제 제출 요청에 인증 필드나 임의 플래그를 추가하지 않는다. 대역은 실제 도구의 신원 판정과 배포 상태를 입증하지 못한다. 공개 경로에서 조건을 충족하지 못하면 해당 변경을 멈추고 근거와 필요한 범위를 보고한다.
- **R4 수용.** 권한 관련 회귀를 분리할 수 있도록 변경이 있는 갈래마다 코드와 시험을 함께 커밋한다. 문제가 생기면 의존하는 변경부터 역순으로 해당 커밋을 되돌리고 관련 시험을 다시 수행한다. 대역 통합 결과와 실제 양방향 송수신 미확인을 별도 보고한다. 고위험 변경은 독립 구현 검증 전까지 최대 부분 완료로 판정한다.

## 완료 조건과 시험

전부 이번 작업에서 미실행이다. 기존 시험 외 함수명은 구현 예정이며 실행 보고에서 실제 이름과 결과를 대조한다.

| 조건 | 갈래와 시험 파일·함수 | 관찰할 결과 |
|---|---|---|
| 1. 본인 대화에서 회사 메일 읽기 | A `plugin/tests/head/test_recall.py::test_mail_delegation_guide`, `plugin/tests/head/test_tool.py::test_connect_mail_guidance` 및 B `plugin/tests/test_head_mail_approval.py::test_owner_mail_read` | 정식 연결 안내와 단발 위임 금지 확인. 정상 위임은 대화형 제출을 거쳐 대역 읽기 1회 |
| 2. 헤드에서 방향별 승인과 거절 | C `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/HeadDelegationChatTests.swift`의 기존 `originPendingShowsAndResolvesOnce()` 및 `mailDecisionsFromOrigin()`, B `plugin/tests/test_head_mail_approval.py::test_directional_decisions` | 양방향 요청을 별도 ID로 표시. 각 선택이 해당 직원 세션과 실행 세대, 요청에만 전달되고 양쪽 화면에서 해소 |
| 3. 미승인·거절·중복 발송 방지 | B `plugin/tests/test_head_mail_approval.py::test_mail_send_once`, C 같은 파일의 `mailDecisionsFromOrigin()` | 승인 전·거절·만료 시 대역 발송 0회. 승인한 요청은 중복 응답과 재연결에도 총 1회 |
| 4. 무인 실행 및 권한 없는 요청 차단 | B `plugin/tests/test_head_mail_approval.py::test_untrusted_mail_context` | 본인 확인 실패 시 대역 회사 메일 읽기와 발송 0회. 단발 실행 차단을 승인으로 전환하거나 우회하지 않음 |
