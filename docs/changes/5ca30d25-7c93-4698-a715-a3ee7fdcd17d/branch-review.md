# 미통합 브랜치 검토

기준 해시는 [인계서](handoff.md) 0항에 고정했다. C는 B에 이번 작업의 앱·플러그인·스크립트 차이를 적용한 임시 커밋이다. 원본 브랜치를 수정하지 않고 임시 복제본에서 git merge-tree로 비교했다. 아래 목록은 파일별 검토 분담과 관련 확인 근거를 연결한다. 개별 파일을 모두 실행했다는 뜻은 아니다.

## 충돌과 영향

| 비교 | 종료 코드 | 판정 |
|---|---|---|
| B와 V | 1 | K1 두 파일 |
| B와 L | 0 | 텍스트 충돌 없음 |
| L과 V | 1 | K1 두 파일과 K2 세 파일 |
| C와 V | 1 | K1 두 파일 |
| C와 L | 0 | 텍스트 충돌 없음. 실행 결과는 구현 보고 참조 |
| C와 L의 조합에 V 적용 | 1 | K1 두 파일과 K2 세 파일. 자동 해결하지 않아 최종 동작 미확인 |

첫 후보에서는 V와 같은 위치에 새 펫 시험이 들어가 추가 충돌이 있었다. 같은 시험을 관련 답장 수명 시험 옆으로 옮긴 후 다시 검사했다. 최종 후보의 충돌 집합은 기존과 같다. 텍스트 충돌이 없더라도 호출 순서와 데이터 수명이 맞는지는 별도 검증 대상이다.

- K1. 통합 담당과 CORE가 확인한 두 계약 시험에서 HTTP 예시·이벤트·경로 수가 서로 다르다. 한쪽 숫자만 남기면 누락을 숨길 수 있다. 주제 삭제와 V의 추가 경로를 모두 보존한 뒤 예시 목록을 재계수하고 check-examples와 양쪽 계약 시험을 함께 실행해야 한다.
- K2. TERM과 통합 담당이 확인한 TerminalModel, ChatView, MessageAttachmentsView의 창 전환 상태와 보안 입력·사진 표시가 같은 영역을 바꾼다. 양쪽 동작을 함께 유지해야 한다. 보안 입력 중 전환·닫기, 주제 삭제 후 지연 응답, 사진 미리보기와 스크롤 복원 조합은 미실행이다.
- L1. APP·TERM은 AppDelegate, PetController, PetTerminalFlow, TerminalModeCoordinator에서 창 전환 시 모델 유지와 펫 표시, 삭제 뒤 복원 대상 정리를 대조했다. 관련 시험은 LightModePetTests, TerminalModeIntegrationTests, TerminalWindowMinimumTests다. L의 설정 응답 보호와 B 수정의 방향은 일치한다.
- V1. DATA·CORE·APP·DEV·통합 담당은 VaultApprovalState.confirm, VaultSession.disappear, 승인 기기 등록·폐기, VaultClient, API와 저장소를 대조했다. VaultApprovalTests, VaultIntegrationTests, test_vault_devices.py가 관련된다. 주제 삭제 시 invalidate_sessions 호출과 정의는 임시 조합 트리에 모두 남았다. 서명 확인 도중 주제를 삭제했을 때의 실제 응답은 미검증이다.
- V2. SERVER와 HEAD가 찾은 결제 화면 증거의 위험 두 건은 V 전용이다. 높은 우선순위로 vault_requests.py의 _save_payment_screen이 별도 스레드에서 파일 생성 후 행을 쓰기 전에 upload_attachment의 sweep가 파일을 지울 수 있다. 두 작업을 직렬화하고 파일 작성 직후 멈춘 상태에서 정리해 행과 파일이 모두 유지되는지 시험할 것을 권한다. 또한 views.py의 _payment_screen은 같은 주제에서 파일 이름만으로 최신 항목을 고른다. 동명 업로드가 보고 사진을 바꾸지 않도록 위임과 실제 첨부 ID를 연결하고 같은 이름으로 재업로드해 확인해야 한다.
- V3. CORE가 확인한 BrowserPreview.pressBrowserPreviewKeypad의 일반 POST는 HTTPTransport의 금고 전용 리디렉션 거부 경로를 거치지 않는다. 숫자 재전송 가능성이 있어 전용 정책 적용과 307·308 대역에서 두 번째 요청이 없는지 확인을 권한다. 실제 재전송은 관측하지 않았다.
- V4. TERM이 확인한 AttachmentPhotoStore의 연결 단위 폐기가 주제 삭제 이후 늦은 사진 응답까지 막는지는 미확인이다. 삭제 중 응답을 지연해 메모리 재등록 여부를 시험하고 필요하면 주제별 로딩 취소와 완료 시점 검사를 추가한다.
- V5. TOOLS는 호환 검사·등록·복구 도구와 이전 브라우저 연동 파일 제거를 비교했다. test_vault_route.py의 승인·재연결·중복 전달이 관련된다. 호스트 설치나 실제 외부 서비스 시험은 하지 않았다.
- V6. HEAD는 _current의 세션·직원 범위 재확인, secure_input_topic의 실행 세션 제한, relay의 결과 판단을 검토했다. test_vault_report, test_secure_input_dispatch, test_secure_input_guidance가 관련된다. 관리 해제 및 주제 삭제와 결합한 동작은 미확인이다.
- D. 관련 계약·예시·작업 기록·설명서다. 이전 작업 기록은 그 시점의 증거로만 분류했다. 실제 제품 동작은 소스와 시험으로 판정한다.

V 전용 위험은 코드 경로를 통해 찾은 검토 의견이며 재현 완료 또는 수정 완료로 세지 않는다. V와 최종 조합의 실행은 충돌로 보류했다. 겹침 열의 B는 공통 조상 이후 기준 쪽 변경, C는 이번 수정, 숫자 1은 다른 미통합 브랜치에도 같은 경로가 있음을 뜻한다. 0이면 다른 미통합 브랜치의 변경 목록에 없다.

## V 변경 262건

| 변경 | 검토 | 경로 | 겹침 | 대조 항목 |
|---|---|---|---|---|
| M | 통합 | `README.md` | 0 | D |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/App/AppDelegate.swift` | 1 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/App/SettingsAdapters.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetBubbleNotice.swift` | C 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/SettingsAnchor.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/SettingsSearch.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Model/SettingsContext.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Model/SettingsValues.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Services/SettingsServerAPI.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Views/AgentTabViews.swift` | C 0 | V1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Views/SettingsRootView.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Settings/Views/VaultTabView.swift` | 0 | V1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttachmentPhotoStore.swift` | 0 | V4 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalDependencies.swift` | 0 | V1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift` | B C 1 | K2 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BrowserPreviewView.swift` | 0 | V3 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift` | B 1 | K2 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DelegationLinks.swift` | 0 | V1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/MessageAttachmentsView.swift` | 1 | K2 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift` | 0 | V1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift` | 1 | V1 |
| M | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultApprovalEntry.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultApprovalState.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultConsentCard.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultDeviceCopy.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultRegistrationState.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultRegistrationView.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultResponseCopy.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Library/VaultEditor.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Library/VaultLibrary.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Library/VaultSheet.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Security/VaultLockAll.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Security/VaultSecurityView.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Security/VaultUnlockPrompt.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/Signing/VaultDeviceSigner.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/VaultCoordinator.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/VaultSession.swift` | 0 | V1 |
| D | DATA | `apps/macos/HejoApp/Sources/HejoApp/Vault/VaultWindow.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/App/AppAdaptersTests.swift` | 0 | V1 |
| M | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/BrowserPreviewTests.swift` | 0 | V3 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Pet/PetBubbleNoticeTests.swift` | C 0 | V1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/SecureInputCardTests.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Settings/SettingsNavigationTests.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Settings/SettingsSearchTests.swift` | 0 | V1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Settings/SettingsSupportTests.swift` | 0 | V1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/AttachmentPhotoStoreTests.swift` | 0 | V4 |
| M | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/MessageAttachmentTests.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultApprovalTests.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultDeviceCopyTests.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultIntegrationTests.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultLibraryTests.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultRegistrationStateTests.swift` | 0 | V1 |
| A | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultResponseCopyTests.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultSecurityTests.swift` | 0 | V1 |
| M | DATA | `apps/macos/HejoApp/Tests/HejoAppTests/VaultSigningTests.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Sources/HejoCore/Models/AgentModels.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Sources/HejoCore/Models/Resources.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Sources/HejoCore/Models/Vault.swift` | 0 | V1 |
| A | CORE | `apps/macos/HejoCore/Sources/HejoCore/Network/AttachmentImage.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Sources/HejoCore/Network/BrowserPreview.swift` | 0 | V3 |
| M | CORE | `apps/macos/HejoCore/Sources/HejoCore/Network/PluginClient.swift` | B C 0 | V1 |
| A | CORE | `apps/macos/HejoCore/Sources/HejoCore/Network/SecureInput.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Sources/HejoCore/Network/VaultClient.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Tests/HejoCoreTests/ActivityAndAttachmentTests.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Tests/HejoCoreTests/AgentConfigTests.swift` | 0 | V1 |
| A | CORE | `apps/macos/HejoCore/Tests/HejoCoreTests/AttachmentImageTests.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Tests/HejoCoreTests/BrowserPreviewTests.swift` | 0 | V3 |
| M | CORE | `apps/macos/HejoCore/Tests/HejoCoreTests/ContractExampleTests.swift` | B 0 | K1 |
| A | CORE | `apps/macos/HejoCore/Tests/HejoCoreTests/SecureInputTests.swift` | 0 | V1 |
| M | CORE | `apps/macos/HejoCore/Tests/HejoCoreTests/VaultClientTests.swift` | 0 | V1 |
| M | 통합 | `docs/ARCHITECTURE.md` | B 0 | D |
| M | 통합 | `docs/api-contract.md` | B 0 | D |
| M | 통합 | `docs/api-examples/hermes/ws-session-events-since.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agent-config-get-ok.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agent-config-put-format-guide-null.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agent-config-put-format-guide-off.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agent-config-put-ok.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agent-config-put-reasoning-none.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agent-config-put-reasoning-null.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agent-toolset-put-ok.json` | 0 | D |
| M | 통합 | `docs/api-examples/plugin/agents-get-ok.json` | 0 | D |
| A | SERVER | `docs/api-examples/plugin/attachments-get-image-ok.json` | 0 | D |
| A | SERVER | `docs/api-examples/plugin/attachments-get-not-found.json` | 0 | D |
| A | SERVER | `docs/api-examples/plugin/attachments-get-not-image.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/browser-preview-click-stale.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/browser-preview-click.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/browser-preview-keypad-not-found.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/browser-preview-keypad.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/event-message-completed-search.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/messages-list-search.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-input-cancel-not-found.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-input-cancel.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-input-not-found.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-input-rejected.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-input-stale.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-input-submit.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-input-unconfirmed.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-inputs-list-invalid.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/secure-inputs-list.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/vault-consent-head.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/vault-consent.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/vault-staff.json` | 0 | D |
| A | 통합 | `docs/api-examples/plugin/vault-v2-signing.json` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/design.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/handoff.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/impl-report.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/plan-76.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/plan-77.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/plan-78.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/plan-79.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/plan-review.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/spec.md` | 0 | D |
| A | 통합 | `docs/changes/309d4a14-d056-4874-ac41-bb5554a0eb3b/tasks.md` | 0 | D |
| A | 통합 | `docs/changes/576c55ba-2bae-42d8-baf5-1495149d770d/acceptance.md` | 0 | D |
| A | 통합 | `docs/changes/576c55ba-2bae-42d8-baf5-1495149d770d/design.md` | 0 | D |
| A | 통합 | `docs/changes/576c55ba-2bae-42d8-baf5-1495149d770d/handoff.md` | 0 | D |
| A | 통합 | `docs/changes/576c55ba-2bae-42d8-baf5-1495149d770d/observations.md` | 0 | D |
| A | 통합 | `docs/changes/576c55ba-2bae-42d8-baf5-1495149d770d/plan-review.md` | 0 | D |
| A | 통합 | `docs/changes/576c55ba-2bae-42d8-baf5-1495149d770d/status-58.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan-70.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan-71.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan-72.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan-73.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan-74.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan-75.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan-review.md` | 0 | D |
| A | 통합 | `docs/changes/6a66e35b-864c-4be8-b57d-747e481aac06/plan.md` | 0 | D |
| M | 통합 | `docs/changes/b4bd8129-fb6f-479a-b34b-6349ce7462b0/handoff.md` | 0 | D |
| M | 통합 | `docs/changes/b4bd8129-fb6f-479a-b34b-6349ce7462b0/impl-report.md` | 0 | D |
| A | 통합 | `docs/changes/chat-sent-photos/handoff.md` | 0 | D |
| A | 통합 | `docs/changes/chat-sent-photos/plan-review.md` | 0 | D |
| A | 통합 | `docs/changes/release-0.7.1/release-notes-0.7.1.md` | 0 | D |
| M | 통합 | `plugin/__init__.py` | 0 | V1 |
| M | SERVER | `plugin/hejo_app/adapter.py` | 0 | V1 |
| M | 통합 | `plugin/hejo_app/api.py` | B 0 | V1 |
| M | SERVER | `plugin/hejo_app/attachments.py` | 0 | V2 |
| M | SERVER | `plugin/hejo_app/engine.py` | 0 | V1 |
| M | SERVER | `plugin/hejo_app/gateway_frames.py` | 0 | V1 |
| M | HEAD | `plugin/hejo_app/head/__init__.py` | 0 | V6 |
| D | HEAD | `plugin/hejo_app/head/browser_bridge.js` | 0 | V6 |
| D | HEAD | `plugin/hejo_app/head/browser_capture.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/browser_cdp.py` | 0 | V6 |
| M | HEAD | `plugin/hejo_app/head/browser_preview.py` | 0 | V6 |
| M | HEAD | `plugin/hejo_app/head/memory_store.py` | 0 | V6 |
| M | HEAD | `plugin/hejo_app/head/relay.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/search_evidence.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/search_screen.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/secure_input.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/secure_input_ipc.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/secure_input_relay.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/secure_input_tool.py` | 0 | V6 |
| M | HEAD | `plugin/hejo_app/head/types.py` | C 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/vault_payment.py` | 0 | V6 |
| A | HEAD | `plugin/hejo_app/head/vault_relay.py` | 0 | V6 |
| M | HEAD | `plugin/hejo_app/head/vault_request_tool.py` | 0 | V6 |
| M | HEAD | `plugin/hejo_app/head/vault_requests.py` | B 0 | V2 |
| A | HEAD | `plugin/hejo_app/head/vault_wait.py` | 0 | V6 |
| M | SERVER | `plugin/hejo_app/hermes_admin.py` | 0 | V1 |
| M | SERVER | `plugin/hejo_app/hermes_gateway.py` | 0 | V1 |
| M | SERVER | `plugin/hejo_app/hire.py` | 0 | V1 |
| M | 통합 | `plugin/hejo_app/runtime.py` | 0 | V1 |
| M | 통합 | `plugin/hejo_app/service.py` | B C 0 | V1 |
| M | 통합 | `plugin/hejo_app/store.py` | B 0 | V1 |
| A | SERVER | `plugin/hejo_app/toolset_guide.py` | 0 | V1 |
| M | 통합 | `plugin/hejo_app/vault_api.py` | 0 | V1 |
| M | DEV | `plugin/hejo_app/vault_devices.py` | 0 | V1 |
| M | 통합 | `plugin/hejo_app/vault_gateway.py` | 0 | V1 |
| M | 통합 | `plugin/hejo_app/vault_service.py` | 0 | V1 |
| A | 통합 | `plugin/hejo_app/vault_staff_install.py` | 0 | V1 |
| A | 통합 | `plugin/hejo_app/vault_staff_sync.py` | 0 | V1 |
| M | 통합 | `plugin/hejo_app/vault_types.py` | 0 | V1 |
| M | SERVER | `plugin/hejo_app/views.py` | 0 | V2 |
| M | 통합 | `plugin/plugin.yaml` | 0 | V1 |
| M | SERVER | `plugin/tests/fake_gateway.py` | 0 | V1 |
| M | HEAD | `plugin/tests/head/test_relay.py` | 0 | V6 |
| A | HEAD | `plugin/tests/head/test_secure_input_dispatch.py` | 0 | V6 |
| A | HEAD | `plugin/tests/head/test_secure_input_guidance.py` | 0 | V6 |
| A | HEAD | `plugin/tests/head/test_vault_delegated_unlock.py` | 0 | V6 |
| A | HEAD | `plugin/tests/head/test_vault_report.py` | 0 | V6 |
| A | SERVER | `plugin/tests/test_attachment_image_read.py` | 0 | V1 |
| A | HEAD | `plugin/tests/test_browser_cdp.py` | 0 | V1 |
| A | HEAD | `plugin/tests/test_browser_preview.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_contract_examples.py` | B 0 | K1 |
| M | SERVER | `plugin/tests/test_gateway_reconnect.py` | 0 | V1 |
| D | HEAD | `plugin/tests/test_head_browser_capture.py` | 0 | V1 |
| D | HEAD | `plugin/tests/test_head_browser_preview.py` | 0 | V1 |
| M | HEAD | `plugin/tests/test_head_delegation_views.py` | 0 | V2 |
| A | HEAD | `plugin/tests/test_head_home_profile.py` | 0 | V1 |
| M | SERVER | `plugin/tests/test_hermes_admin.py` | 0 | V1 |
| M | SERVER | `plugin/tests/test_hermes_gateway.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_plugin_layout.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_search_attachments.py` | 0 | V2 |
| A | 통합 | `plugin/tests/test_search_evidence.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_search_screen.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_search_screen_browser.py` | 0 | V1 |
| A | HEAD | `plugin/tests/test_secure_input.py` | 0 | V6 |
| A | HEAD | `plugin/tests/test_secure_input_browser.py` | 0 | V6 |
| A | HEAD | `plugin/tests/test_secure_input_frames.py` | 0 | V6 |
| A | HEAD | `plugin/tests/test_secure_input_ipc.py` | 0 | V6 |
| A | HEAD | `plugin/tests/test_secure_input_outcomes.py` | 0 | V6 |
| A | HEAD | `plugin/tests/test_secure_input_processes.py` | 0 | V6 |
| A | HEAD | `plugin/tests/test_secure_input_relay.py` | 0 | V6 |
| M | 통합 | `plugin/tests/test_stage6_extra.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_stage7_settings.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_toolset_guide.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_vault_approval.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_consent.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_device_scope.py` | 0 | V1 |
| M | DEV | `plugin/tests/test_vault_devices.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_vault_gateway.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_history.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_vault_integration.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_payment.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_vault_relay.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_relay_identity.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_vault_requests.py` | 0 | V2 |
| A | 통합 | `plugin/tests/test_vault_resume.py` | 0 | V1 |
| M | 통합 | `plugin/tests/test_vault_service.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_staff_install.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_staff_sync.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_staff_tool.py` | 0 | V1 |
| A | 통합 | `plugin/tests/test_vault_wait.py` | 0 | V1 |
| M | TOOLS | `scripts/check-examples.py` | 0 | V5 |
| M | TOOLS | `scripts/hermes/README.md` | 0 | D |
| M | TOOLS | `scripts/hermes/check-compat.sh` | 0 | V5 |
| M | TOOLS | `scripts/hermes/compat_vault.py` | 0 | V5 |
| A | TOOLS | `scripts/hermes/compat_vault_guard.py` | 0 | V5 |
| M | TOOLS | `scripts/hermes/compat_vault_recovery.py` | 0 | V5 |
| M | TOOLS | `scripts/hermes/compat_vault_route.py` | 0 | V5 |
| A | TOOLS | `scripts/hermes/compat_vault_scope.py` | 0 | V5 |
| A | TOOLS | `scripts/hermes/compat_vault_unlock.py` | 0 | V5 |
| M | TOOLS | `scripts/hermes/fake_model_server.py` | 0 | V5 |
| M | TOOLS | `scripts/hermes/test_vault_compat.py` | 0 | V5 |
| M | TOOLS | `scripts/hermes/test_vault_recovery.py` | 0 | V5 |
| M | TOOLS | `scripts/hermes/test_vault_route.py` | 0 | V5 |
| M | TOOLS | `scripts/vault/device` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/README.md` | 0 | D |
| D | TOOLS | `scripts/vault/ego/bridge/bridge.test.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/bridge/client.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/bridge/frame.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/bridge/mac.swift` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/extension/browser.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/extension/fixture.js` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/extension/fixture.test.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/extension/manifest.json` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/extension/worker.js` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/flow/approval.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/flow/approval.test.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/live/check.mjs` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/live/check_preview.py` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/test_target.py` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/webview/renderer.swift` | 0 | V5 |
| D | TOOLS | `scripts/vault/ego/webview/renderer.test.mjs` | 0 | V5 |
| M | TOOLS | `scripts/vault/managers/README.md` | 0 | D |
| M | TOOLS | `scripts/vault/managers/check_manager.py` | 0 | V5 |
| D | TOOLS | `scripts/vault/proof/Proof.swift` | 0 | V5 |
| D | TOOLS | `scripts/vault/proof/proof.py` | 0 | V5 |
| D | TOOLS | `scripts/vault/proof/run.py` | 0 | V5 |
| D | TOOLS | `scripts/vault/recovery/test_copy.py` | 0 | V5 |
| M | TOOLS | `scripts/vault/relay/detached.py` | 0 | V5 |
| A | TOOLS | `scripts/vault/staff` | 0 | V5 |
| A | 통합 | `tests/acceptance/secure_input_79.py` | 0 | V6 |

## L 변경 51건

| 변경 | 검토 | 경로 | 겹침 | 대조 항목 |
|---|---|---|---|---|
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/App/AppDelegate.swift` | 1 | L1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetActionRunner.swift` | C 0 | L1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetPresence.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetSettings.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetTerminalDocking.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/PetTerminalFlow.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Pet/Logic/TerminalFramePreferences.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Sources/HejoApp/Pet/Window/PetController.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ChatReadingPosition.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightWindowLayout.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageScrollPolicy.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TerminalPresentation.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TerminalWindowPolicy.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalAction.swift` | B 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModeCoordinator.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift` | B C 1 | K2 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift` | B 1 | K2 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/ControlRoomBox.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ControlRoom/LightRoomPointer.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/MessageAttachmentsView.swift` | 1 | K2 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift` | 1 | L1 |
| M | TERM | `apps/macos/HejoApp/Sources/HejoApp/Terminal/Window/TerminalWindowController.swift` | 0 | L1 |
| A | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Pet/LightModePetTests.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Pet/PetSettingsTests.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Pet/PetTerminalDockingTests.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Pet/PetTerminalFlowTests.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Pet/TerminalFramePreferencesTests.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/LightAppearanceTests.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/LightChatTests.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/LightComposerTests.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/LightHeaderTests.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/MessageListScrollTests.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/SharedComposerTests.swift` | 0 | L1 |
| A | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/TerminalModeIntegrationTests.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/TerminalWindowPolicyTests.swift` | 0 | L1 |
| A | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Window/LightWindowLayoutTests.swift` | 0 | L1 |
| M | APP | `apps/macos/HejoApp/Tests/HejoAppTests/Window/PetDockRealWindowTests.swift` | 0 | L1 |
| M | TERM | `apps/macos/HejoApp/Tests/HejoAppTests/Window/TerminalWindowMinimumTests.swift` | 0 | L1 |
| A | 통합 | `docs/changes/9d44830e-d4f8-4f58-a8d9-0570fc8485ed/acceptance.md` | 0 | D |
| A | 통합 | `docs/changes/9d44830e-d4f8-4f58-a8d9-0570fc8485ed/handoff.md` | 0 | D |
| A | 통합 | `docs/changes/9d44830e-d4f8-4f58-a8d9-0570fc8485ed/impl-report.md` | 0 | D |
| A | 통합 | `docs/changes/9d44830e-d4f8-4f58-a8d9-0570fc8485ed/plan-review.md` | 0 | D |
| M | 통합 | `docs/changes/hejo-v1/controls.md` | 0 | D |

## 플러그인 시험 검토 분담

기준본의 시험·대역·픽스처 180개다. 쓰기와 최종 시험은 통합 담당이 맡았다.

- SERVER (34) `app_release_util.py`, `fake_customers.py`, `fake_gateway.py`, `fake_hermes.py`, `test_agent_avatar.py`, `test_agent_format_guide.py`, `test_agent_photo.py`, `test_app_release.py`, `test_attachment_delivery.py`, `test_customer_reader.py`, `test_customer_topic_guide.py`, `test_document_guide.py`, `test_gateway_frames.py`, `test_gateway_reconnect.py`, `test_hermes_admin.py`, `test_hermes_agent_activity.py`, `test_hermes_boundary.py`, `test_hermes_gateway.py`, `test_hire.py`, `test_hire_template.py`, `test_natural_admin.py`, `test_natural_control.py`, `test_natural_hire.py`, `test_natural_integration.py`, `test_natural_schedule.py`, `test_running_record.py`, `test_stage10_channel_api.py`, `test_stage10_connected_at.py`, `test_stage10_format.py`, `test_stage10_guard.py`, `test_stage10_lifecycle.py`, `test_stage10_migration.py`, `test_stage10_resume.py`, `test_stage10_sync.py`
- 통합 (42) `conftest.py`, `harness.py`, `home_guard.py`, `seed.py`, `stage6_util.py`, `test_ac3_isolation.py`, `test_ac4_projects_topics.py`, `test_ac5_delivery.py`, `test_ac6_pending.py`, `test_ac7_hire.py`, `test_ac8_settings.py`, `test_ac9_pages.py`, `test_concurrency.py`, `test_contract_examples.py`, `test_customer_topic_delete.py`, `test_events.py`, `test_http_errors.py`, `test_hv12_topic_start.py`, `test_hv12_topic_title.py`, `test_hv14_card_holding.py`, `test_hv15_one_shot_approval.py`, `test_message_attachment_metadata.py`, `test_plugin_layout.py`, `test_recovery.py`, `test_stage6_activities.py`, `test_stage6_attachments.py`, `test_stage6_extra.py`, `test_stage6_send.py`, `test_stage6_workspace.py`, `test_stage7_settings.py`, `test_stage9_register_backfill.py`, `test_status.py`, `test_store.py`, `test_topic_delete.py`, `test_topic_delete_integration.py`, `test_usage_tokens.py`, `test_vault_approval.py`, `test_vault_gateway.py`, `test_vault_integration.py`, `test_vault_relay.py`, `test_vault_requests.py`, `test_vault_service.py`
- DEV (6) `device/__init__.py`, `device/test_broker.py`, `device_scheduling/test_location.py`, `test_device_integration.py`, `test_device_tool.py`, `test_vault_devices.py`
- FIN (31) `finance_agent_util.py`, `test_finance_accounts.py`, `test_finance_bank.py`, `test_finance_benefits.py`, `test_finance_billing.py`, `test_finance_budget.py`, `test_finance_cashflow.py`, `test_finance_changes.py`, `test_finance_duplicates.py`, `test_finance_import.py`, `test_finance_import_integration.py`, `test_finance_import_review.py`, `test_finance_inbox.py`, `test_finance_income.py`, `test_finance_ingress.py`, `test_finance_integration.py`, `test_finance_journal.py`, `test_finance_lead.py`, `test_finance_ledger.py`, `test_finance_matching.py`, `test_finance_open_banking.py`, `test_finance_parser.py`, `test_finance_pay.py`, `test_finance_questions.py`, `test_finance_reconciliation.py`, `test_finance_reports.py`, `test_finance_store.py`, `test_finance_summary.py`, `test_finance_talk.py`, `test_finance_tool.py`, `test_finance_workspace.py`
- HEAD (37) `head/__init__.py`, `head/conftest.py`, `head/fixtures/routing_cases.json`, `head/test_acceptance_delegation.py`, `head/test_acceptance_head.py`, `head/test_api_ops.py`, `head/test_claude_api.py`, `head/test_claude_memory.py`, `head/test_connect.py`, `head/test_consolidate.py`, `head/test_files.py`, `head/test_head_space.py`, `head/test_memory_store.py`, `head/test_natural.py`, `head/test_recall.py`, `head/test_recall_automation_integration.py`, `head/test_recall_backup.py`, `head/test_recall_export_flow.py`, `head/test_recall_import.py`, `head/test_recall_integration.py`, `head/test_recall_notice.py`, `head/test_recall_privacy.py`, `head/test_recall_storage.py`, `head/test_recall_sync.py`, `head/test_recall_volume.py`, `head/test_relay.py`, `head/test_scope.py`, `head/test_screen.py`, `head/test_search.py`, `head/test_summarizer.py`, `head/test_tool.py`, `head/test_worker.py`, `test_head_browser_capture.py`, `test_head_browser_preview.py`, `test_head_delegation_views.py`, `test_head_document_approval.py`, `test_head_mail_approval.py`
- BACK (29) `studio/paseo/paseo_fake_daemon.py`, `studio/paseo/test_discovery.py`, `studio/paseo/test_paseo_connector.py`, `studio/paseo/test_paseo_native.py`, `studio/paseo/test_paseo_workspace.py`, `studio/paseo/test_paseo_ws.py`, `studio/swift_consent_peer.py`, `studio/swift_relay_peer.py`, `studio/swift_tool_peer.py`, `studio/test_bridge.py`, `studio/test_broker.py`, `studio/test_bundle.py`, `studio/test_conflicts.py`, `studio/test_consent.py`, `studio/test_development.py`, `studio/test_development_archive_tabs.py`, `studio/test_development_flow.py`, `studio/test_development_images.py`, `studio/test_development_lead.py`, `studio/test_development_scope.py`, `studio/test_devroom.py`, `studio/test_evidence.py`, `studio/test_ipc.py`, `studio/test_studio.py`, `studio/test_studio_ticks.py`, `studio/test_tool_relay.py`, `studio/test_tool_wire.py`, `studio/test_trust.py`, `test_studio_integration.py`
- TOOLS (1) `test_publish_script.py`
