# 72차 계획 · 결제 후 화면 보고와 카드 입력 허용 1시간

기준은 64c40316d0034686f8d0e0b7add713373002be5a이고 진행 방식은 병렬개발이다. 71차 구조([plan-71.md](plan-71.md))는 그대로 둔다.

## 0. 사용자 결정 (2026-12-19)

- 결제 뒤 결과를 스크린샷으로 헤드 창에 보고한다.
- 카드 입력 허용의 만료 시간은 1시간이다.

## 1. 계약 변경 (contract: 커밋, 이 계획 승인에 포함)

- `vault.consent` 항목의 수명은 생성 후 최대 3600초다. 다른 v2 동작은 60초를 유지한다. 서명 필드는 바꾸지 않는다.
- 항목에 서명 밖 필드 `capturedAt`(화면을 찍은 Unix 초)을 더한다.
- **결제 후 화면**
  - 승인된 `vault.consent`가 있었던 직원 전달이 끝나면(done·failed), HEJO가 그 직원 브라우저를 CDP로 한 번 찍는다.
  - 찍은 화면은 헤드의 원래 주제에 `kind: image` 첨부로 보관한다. 보관 기간은 기존 첨부와 같은 7일이다.
  - 헤드 답의 위임 줄 `delegations` 중 `role: "report"` 항목에 선택 필드 `screen_attachment_id`를 붙인다.
  - 앱은 기존 `GET /topics/{topic_id}/attachments/{attachment_id}`로 사진을 읽는다.
  - 이 사진은 헤드 모델에 전달하지 않는다. 찍지 못하면 필드가 없다.

## 2. Hermes 대기 시간

Hermes는 확인 요청을 기본 300초만 기다린다(`approvals.timeout`, `approval/context.py` 430행). 직원 설치(`vault_staff_install`)가 그 직원 설정에 `approvals.timeout: 3600`을 함께 쓰고, 설치 기록으로 원래 값을 되돌린다. 이 값은 그 직원의 모든 승인 요청에 적용된다. 실제 직원 반영은 운영 설치 승인 때 한다.

## 3. 갈래

|ID|내용|담당 파일|
|---|---|---|
|주 담당|계약·예시, vault_requests(수명 3600·capturedAt·승인 기록), 작업 종료 캡처와 보고 사진 연결(engine·head 보고 경로), 직원 설치의 approvals.timeout, 통합 시험|docs/api-contract.md, docs/api-examples, plugin/hejo_app/head/vault_requests.py, plugin/hejo_app/engine.py, plugin/hejo_app/head/__init__.py, plugin/hejo_app/head/relay.py, plugin/hejo_app/head/memory_store.py, plugin/hejo_app/views.py, plugin/hejo_app/vault_staff_install.py, plugin/tests|
|APP|카드에 찍은 시각 표시, 서명기의 consent 3600초 허용, 위임 보고 줄의 결제 후 사진 표시|apps/macos/HejoApp/Sources/HejoApp/Vault, apps/macos/HejoCore/Sources/HejoCore/Models/Vault.swift, apps/macos/HejoCore/Sources/HejoCore/Models/Resources.swift, apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DelegationLinks.swift, 관련 시험|

## 4. 검증과 한계

- **격리 시험**
  - 1시간 안 허용은 성공하고, 만료 뒤에는 거절된다.
  - 찍은 시각이 표시된다.
  - 승인 뒤 작업이 끝나면 사진 1장이 보고 줄에 붙는다.
  - 승인이 없었거나 거절된 작업에는 사진이 붙지 않는다.
  - 다른 주제에서는 사진이 보이지 않는다.
- **한계**
  - 대기 중에는 그 직원 작업이 멈춘다.
  - 쇼핑몰 결제 세션이 먼저 끝날 수 있다.
  - 사진은 작업이 끝난 순간의 화면이므로 결제 완료를 보장하지 않는다.

## 5. 실행 중 변경

- **Hermes 대기 시간은 자동으로 바꾸지 않는다.** `vault_staff_install`은 설치 기록 키를 엄격히 검증하고, 설치된 직원의 설정이 기록과 다르면 "설치 후 도구 설정이 바뀌었습니다"로 막는다. 여기에 `approvals.timeout`을 더하면 이미 설치된 직원이 모두 막힌다.
- **운영 설정으로 맞춘다.** 그래서 그 값은 운영 설정 항목(브라우저 CDP 주소, `browser_vault` 켜기)과 함께 사용자가 승인한 뒤 맞춘다.
- **계약 정정.** 이 내용을 `eab4648`로 계약에 반영했다. HEJO 카드는 1시간을 유지하고, Hermes가 먼저 확인을 닫으면 카드도 사라진다.
- **보고 사진 연결.** 결제 후 화면 첨부는 이름(`vault-screen-<위임 id>.jpg`)으로 위임과 잇는다. 그래서 표 구조를 바꾸지 않는다.
