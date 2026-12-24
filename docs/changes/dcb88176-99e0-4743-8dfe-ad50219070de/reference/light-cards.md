# light-cards

기준 162eb785. 충돌하면 light-corrections.md → design.md → 실제 코드 순으로 확인한다. M/=apps/macos/HejoApp/Sources/HejoApp/, W/=plugin/dashboard/webapp/

## 공통 버튼 반응·카드 색 토큰
- behavior: Shared press/hover response for every custom button in these cards, plus the palette that all cards use. Reduce Motion removes the scale effect.
- visual: Rest opacity .92, hover opacity 1 and brightness +.06 (.12s ease-out), press scale .97 and brightness -.06 (.10s). Row style: no scale, ink fill .06 hover / .12 press. Dark/light tokens: cardBackground 1F2126/F7F8FA, cardInk E4E6EB/171717, cardSubtle 8B8D94/8A8A8F, agentBubble 2B2D34/white, agentBubbleBorder 3A3D45/171717 at .08, ticketNumber FFC53D/8A5C00, composerBackground 2B2D34/white, composerBorder 474A52/171717 at .16, accent F2B01E/C98A00. Card amber is the literal F2A900 with amberInk 1A1400. Error is FF7B72 in both themes.
- webappNow: partial
- carryOver: adapted
- note: The web has similar tokens but some values differ: dim 8e9bb0/5c677a, card-dim 9b9da4/6b6b71, light error c5372c. It has no ticketNumber or F2A900 token. Hover does not exist on touch, so use :active for the press effect. Keep touch targets around 44 px although the Mac buttons are 24-28 high.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift:6-92", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:50-105", "plugin/dashboard/webapp/css/base.css:2-31"]

## 새 주제 버튼 (+ / 빈 목록의 새 주제)
- behavior: Opens the new topic card. Works only when the light window is ready (lightReady) and no other overlay is open. Appears in the light header and in the empty topic list.
- visual: Header: 36x36 button, plus icon 14 semibold, room box radius 10.
- webappNow: missing
- carryOver: same
- note: The web app has no create-topic code; the original web app plan explicitly left it out.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightHeader.swift:134-138", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightHeader/LightTopicList.swift:112", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:65-68", "docs/changes/a2014760-50d3-4790-8816-3bec324791f2/plan.md:16"]

## 새 주제 카드 틀과 바깥 누르기
- behavior: Modal card over the light window. Tapping the scrim closes it only when the card is empty; with text or attachments it stays open. Esc cancels.
- visual: Scrim black .6; card max width 460, padding 16, radius 16, cardBackground/cardInk, outer padding 12, 56 from the top. Title '무엇을 할까요?' 17 bold.
- webappNow: missing
- carryOver: adapted
- note: On iPhone use a near-full-width card or sheet at the top so that the keyboard does not cover it, with safe-area insets. Esc has no phone equivalent; 취소 covers it. The LightTopicList.swift folder in the previous item is inferred from its sibling.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:28-45", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1771-1775", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:28"]

## 새 주제 입력칸
- behavior: Autofocused multi-line field. The first message becomes the topic; there is no title field, and the server derives a temporary title from the first non-empty line (40 characters). Text must be 1-20,000 code points after trimming. Locked while sending or when the result is unknown. There is no model, reasoning or permission picker and no stop button in this card.
- visual: 14 pt, min height 88, max 8 lines, padding 10/6, radius 10, composerBackground, 1 pt composerBorder; opacity .75 when locked. Placeholder '{받는 직원}에게 맡길 일이나 질문 · @직원' in composerDim.
- endpoints: ["POST /projects/{project_id}/topics/start"]
- webappNow: missing
- carryOver: adapted
- note: Use a 16 px font on iPhone to stop Safari from zooming. Reuse the web composer's Korean IME handling and code point counting.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:66-112", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TopicStartCard.swift:20-25", "docs/api-contract.md:1008-1016"]

## 새 주제 @직원 고르기
- behavior: Typing @ opens a member popup. Arrows move, Enter chooses, Esc closes. A mention decides the recipient (to); otherwise the project lead receives the message.
- visual: Popup width 240, padding 6, radius 10, shadow black .25 r8 y3. Rows 26 high: avatar 18, name 12 medium, @profile mono 11, hover background radius 6.
- endpoints: ["GET /head", "POST /projects/{project_id}/topics/start"]
- webappNow: missing
- carryOver: adapted
- note: Make rows taller for touch. The web message composer has a separate recipient picker, not an @ popup. The head space has one member, so this mainly matters elsewhere.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:114-152", "plugin/dashboard/webapp/js/views/composer.js:15-24"]

## 받는 직원 오류 줄
- behavior: Shown only when nobody can receive the message or a mentioned name is not a member: '받는 직원 없음' or '멤버가 아님'. Sending is blocked.
- visual: 11 pt, error colour, under the title.
- webappNow: missing
- carryOver: same
- note: Server equivalents are 422 no_recipient and 422 not_a_member.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:30-33", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecipientDisplay.swift:29-37"]

## 새 주제 첨부 (붙여넣기·끌어놓기)
- behavior: Images and files are added only by paste or drag and drop over the whole card; the card has no attach button. Limits: 10 images, 20 in total, 16 MiB for the whole request. Bytes stay in memory until sending.
- visual: Drop highlight: F2A900 2 pt border, card corner radius 18. Rejection messages appear in the notice line, for example '이미지는 한 메시지에 10개까지 붙일 수 있어요.' and '{이름}: 한 번에 보내는 첨부는 모두 합쳐 16MB까지예요.'
- endpoints: ["POST /projects/{project_id}/topics/start"]
- webappNow: missing
- carryOver: adapted
- note: iPhone needs a visible attach button opening the system picker (photos, camera, files), plus paste where Safari supports it. Attachments travel as data_base64 inside the start request, so no server change is needed.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:54-56", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:77-78", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatDropZone.swift:180-181", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttachmentRules.swift:36-72", "docs/api-contract.md:1008-1012"]

## 첨부 칩과 첨부 빼기
- behavior: Shows each chosen attachment; the x removes it.
- visual: Horizontally scrolling row; capsule height 24, photo or doc icon 11, name 11 medium max width 140, size 10, xmark 9 bold with label '첨부 빼기'.
- webappNow: missing
- carryOver: same
- note: Enlarge the x hit area for touch.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:156-178"]

## 새 주제 버튼 줄 (취소·보내기·다시 보내기·닫기)
- behavior: Buttons depend on the phase. Editing: 취소, 보내기. Sending: 취소 with 보내기 or 다시 보내기. Unknown result: 취소, 다시 보내기. Expired: 닫기. The send key is Enter or Cmd+Enter according to a setting. On success the card closes and the new topic is inserted and selected.
- visual: A small spinner is shown while sending.
- endpoints: ["POST /projects/{project_id}/topics/start", "GET /topics/{topic_id}"]
- webappNow: missing
- carryOver: adapted
- note: On iPhone the return key should insert a new line, as the web composer does now, with sending by button only.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TopicStartCard.swift:109-116", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:49", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1669-1769", "plugin/dashboard/webapp/js/views/composer.js:86-89"]

## 새 주제 결과 불명·만료 상태
- behavior: If the answer is lost, the fields lock and '결과를 확인하지 못했어요' appears; 다시 보내기 reuses the same client_message_id so no duplicate topic is made. After one hour: '시간이 지나 다시 보낼 수 없어요. 안내판에서 주제가 만들어졌는지 확인해 주세요'. After a definite rejection the content is kept and a new id is used. If the made topic was already deleted: '이 요청으로 만든 주제가 이미 삭제되어 목록을 다시 불러왔어요.'
- visual: Notice line 12 pt error colour.
- endpoints: ["POST /projects/{project_id}/topics/start", "GET /topics/{topic_id}"]
- webappNow: missing
- carryOver: same
- note: The server keeps the idempotency record for 24 hours; the one-hour window is a Mac rule. iOS can discard a background page, so a memory-only draft can be lost.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TopicStartCard.swift:109-116", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicStartCardView.swift:43-47", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1722-1729", "docs/api-contract.md:1015"]

## 작성 중 헤드 변경 경고
- behavior: If the head employee changes while a draft is open, the card warns '헤드가 바뀌었어요. 이 초안을 보내려면 @… 받는 직원을 지정하세요.' If the earlier send result is unknown: '헤드가 바뀌어 재전송할 수 없어요. 이전 요청 결과를 확인하세요.'
- visual: 12 pt error colour inside the card.
- endpoints: ["GET /head"]
- webappNow: missing
- carryOver: same
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1893-1903", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:28-45"]

## 연결이 끊긴 동안의 초안 보호·작성 화면 닫기
- behavior: If the connection or head check is lost while writing, the card is hidden and the connection card says '관제실을 다시 확인하면 작성 중이던 화면으로 돌아갑니다.' with '작성 화면 닫기'. That button asks '작성 중인 새 주제를 닫을까요?' with 계속 작성 / 초안 삭제 and '새 주제에 작성한 글과 첨부가 사라집니다.'
- visual: Text and button inside the light connection card; native alert for the confirmation.
- endpoints: ["GET /head"]
- webappNow: missing
- carryOver: adapted
- note: Use an in-page dialog. Keep the draft in memory only, in line with contract 1.13.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:69-85", "docs/api-contract.md:288-298"]

## 대화 기억 불러오기 (Recall chat) 카드
- behavior: In the head space, attaching exactly one JSON or ZIP file (max 32 MiB) opens a flow for importing Claude app conversations: file name and guide, clarify, analyze, review with a source picker ('직접 참여 확인 및 전송 승인' / 취소), busy '처리 중이에요' with 중지, then result or failure with 닫기. Other buttons: 기억 설정 확인, 일반 첨부로 올리기, 취소. With other attachments present: '다른 첨부를 지우고 원본 JSON 또는 ZIP 하나만 선택하세요. 최대 32 MiB입니다.'
- visual: Callout font, small controls, padding 10, room box. Sits in the new topic card or above the composer.
- endpoints: ["POST /head/recall", "GET /head"]
- webappNow: missing
- carryOver: unknown
- note: The Mac infers intent and parses the file locally, so a browser version needs its own parser. Whether the route accepts browser calls is unverified. A simple first step is to treat JSON/ZIP as an ordinary attachment.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/RecallChat/RecallChatControls.swift:8-35", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/RecallChat/RecallChatView.swift:4-115", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:96-98", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:3294-3467"]

## Claude 앱 대화 기억 연결 (첫 동의)
- behavior: First-time consent block in the recall flow: a toggle '헤드가 관련 발췌와 요청한 상세를 모델 제공자에게 전송하도록 허용' and buttons '저장·검색에 동의하고 연결' / 취소.
- visual: Same block style as the recall card.
- endpoints: ["POST /head/recall"]
- webappNow: missing
- carryOver: unknown
- note: Same open points as the recall card. This is a privacy consent, so the wording must not be shortened.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/RecallChat/RecallChatView.swift:4-115"]

## 주제 관리 메뉴
- behavior: Menu in the chat header: '제목 바꾸기…', '주제 보관', divider, '주제 삭제…'. The first two are disabled for an archived topic.
- visual: ellipsis.circle icon in a 24x24 button, tooltip '주제 관리'; delete uses the destructive style.
- webappNow: missing
- carryOver: adapted
- note: Use a popover menu or bottom action sheet with rows about 44 px high.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:360-374", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift:65-99"]

## 주제 제목 바꾸기 카드
- behavior: Prefilled, focused field with a counter. 취소 (Esc) and 바꾸기 (Return); 바꾸기 is disabled when empty, over 120 characters or busy. Stays open and shows the error on failure.
- visual: OverlayHost: scrim 060A12 .6, card width 380, padding 24, radius 18, shadow black .5 r30 y16, top 56. Title '주제 제목 바꾸기' 17 bold, field '주제 제목', counter 'n / 120' 11 secondary, error 12.
- endpoints: ["PATCH /topics/{topic_id}"]
- webappNow: missing
- carryOver: adapted
- note: Fit the card to the phone width and use a 16 px input. The server answers 409 topic_archived for archived topics.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/OverlayHost.swift:11-66", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/OverlayHost.swift:70-114", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2534-2551", "docs/api-contract.md:1002"]

## 주제 보관
- behavior: Runs immediately with no confirmation. The topic leaves the list, the selection clears if it was open, and the list reloads. Failures appear in the notice line.
- visual: Menu item only.
- endpoints: ["POST /topics/{topic_id}/archive"]
- webappNow: missing
- carryOver: same
- note: 409 topic_busy while work is running. The exact error wording comes from a shared describe(error) and was not checked. The route is idempotent.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2418-2433", "docs/api-contract.md:1003"]

## 주제 삭제 확인창
- behavior: Alert '이 주제를 삭제할까요?' with 취소 (default) and 삭제. It names '{편명} · {제목}', says that the HEJO conversation, attachments and linked AI 개발실 record are permanently deleted, and that Hermes·Paseo originals and the work folder remain. It may add '고정한 아티팩트 N개는 남아요.' or '고정한 아티팩트는 남아요. 개수는 확인하지 못했어요.' (2 s limit on the count).
- visual: Native macOS alert; 삭제 is destructive.
- endpoints: ["DELETE /topics/{topic_id}", "GET /artifacts"]
- webappNow: missing
- carryOver: adapted
- note: Use an in-page alert dialog with 취소 focused.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TopicDeleteConfirmation.swift:5-63", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Artifacts/ArtifactDesk.swift:55-99", "docs/api-contract.md:1004"]

## 주제 삭제 결과·오류 문구
- behavior: Busy: '진행 중이거나 응답을 기다리는 주제는 삭제할 수 없어요.' Target changed: '연결이나 주제가 바뀌었어요. 삭제할 주제를 다시 확인하세요.' 404/405: '이 서버에서는 주제 삭제를 지원하지 않아요. 서버의 HEJO 플러그인을 확인하세요.' On an unclear result the app never resends; it re-reads the topic and shows '삭제되지 않았어요. …', '주제가 이미 삭제되어 목록을 갱신했어요.' or '삭제 결과를 확인하지 못했어요. 연결을 확인하고 다시 불러오세요.'
- visual: Chat notice line, 12 pt error colour.
- endpoints: ["DELETE /topics/{topic_id}", "GET /topics/{topic_id}"]
- webappNow: missing
- carryOver: same
- note: Keep the no-resend rule. The ArtifactDesk.swift path in the previous item is inferred; the file was read but its folder was not rechecked.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:3065-3132"]

## 라이트 모드에서 열리지 않는 덮개 카드
- behavior: New project, change workspace, customer channel, rename project, delete project, bulk delete topics and remove member are OverlayHost cases whose callers are full-mode views only.
- visual: Not applicable in light mode.
- webappNow: missing
- carryOver: mac_only
- note: Not part of light mode, so not needed for parity. Of the OverlayHost cases, light mode reaches only topic rename; the new topic card has its own container.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/OverlayHost.swift:11-66", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/GatesView.swift:50-65", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/CenterView.swift:17"]

## 허락·질문 카드의 위치와 이동
- behavior: Cards sit inside the message list after the last message. A new card scrolls the list to the bottom even if the user had scrolled up. Choosing a topic from the '확인 필요' list focuses its card.
- visual: Card: padding 12, agentBubble background, radius 12, F2A900 1.5 border, inner spacing 6, same width as an answer bubble.
- endpoints: ["GET /pending"]
- webappNow: partial
- carryOver: same
- note: The web shows cards in a docked panel above the composer (max 45% of app height). Matching the Mac means moving them into the list; keep the web's 400 ms arming delay, because an auto-scrolled card can appear under a finger.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:582-586", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:661-666", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1299-1472", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightTopicSummary.swift:61", "plugin/dashboard/webapp/index.html:35", "plugin/dashboard/webapp/css/approvals.css"]

## 허락 요청 카드 (CLEARANCE REQUEST)
- behavior: Shows who asks, what for (default '명령을 실행해도 될까요?') and the selectable command. Buttons: '한 번 허락', '이 주제에서 항상' or '{편명}에서 항상', '거절'. All are disabled while the answer is in flight.
- visual: Label 'CLEARANCE REQUEST · {이름}' mono 10 semibold, tracking 1, ticketNumber. Description 13 bold. Command mono 12, padding 8/6, radius 6, background 1B1D22 dark / F2F2F3 light. Buttons 12 medium, horizontal padding 10, min height 28, radius 6; primary F2A900 with amberInk, 거절 in error colour. The row turns vertical when it does not fit.
- endpoints: ["GET /pending", "POST /pending/{pending_id}/respond"]
- webappNow: partial
- carryOver: adapted
- note: The function exists. Design and texts differ: web uses '허락 요청 · 이름', '이번만 허락', '이 주제에서 계속 허락', '거절'. When restyling, keep the web safety features: 400 ms arming delay, hidden-character escaping, command length hint. Use taller buttons.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1299-1472", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1409-1419", "plugin/dashboard/webapp/js/contract.js:39-43", "plugin/dashboard/webapp/js/views/approvals.js:6", "plugin/dashboard/webapp/js/views/approvals.js:8-26", "plugin/dashboard/webapp/js/views/approvals.js:198-202"]

## 질문 카드 (PAGING)
- behavior: Shows one or more questions with choice buttons; multi-select answers are joined with ', '. A text field '답' appears only when there are no choices. '답하기' sends; unanswered questions go as null. Partial answers are kept in memory per request.
- visual: Label 'PAGING · {이름}의 질문'; question 13 semibold; choices 12, min height 26, radius 6, selected F2A900; 답하기 height 28, F2A900.
- endpoints: ["GET /pending", "POST /pending/{pending_id}/respond"]
- webappNow: partial
- carryOver: adapted
- note: The web has the function with '질문 · 이름', '답 보내기' and '건너뛰기', and also allows free text next to choices. Decide whether to keep these extras; they do not conflict with the Mac. Text inputs need 16 px.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1299-1472", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageActionsLogic.swift:72-109", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:655-663", "plugin/dashboard/webapp/js/views/approvals.js"]

## 다른 주제에서 온 요청 줄·그 대화 보기
- behavior: When the request came from another topic, the card shows '{이름} · {편명}에서 요청', the button '그 대화 보기' and a hint: '아래 작업을 여기서 허락하거나 거절할 수 있어요.' or '작업에 필요한 질문에 여기서 답할 수 있어요.' In light mode the button opens a head-space topic in place; a topic of another project switches the Mac to full mode.
- visual: Line 12 medium, button 11 medium accent, below the label.
- endpoints: ["GET /topics/{topic_id}"]
- webappNow: partial
- carryOver: adapted
- note: The web lacks the button and the hint. It has no full mode, so other-project topics should open in the web chat itself.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1325-1371", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1282-1300"]

## 허락·질문 응답 오류 문구
- behavior: Already answered: '이미 응답된 요청이에요.' Other failure: '응답하지 못했어요: …'.
- visual: Chat notice line, 12 pt error colour.
- endpoints: ["POST /pending/{pending_id}/respond"]
- webappNow: has
- carryOver: same
- note: The web goes further: closable notices, a count line '답을 기다리는 요청 N건', and a re-check without resending when the result is unknown. Keep these.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1540-1561", "plugin/dashboard/webapp/js/session.js:478-524"]

## 결제·금고 허락이 일반 카드로 온 경우
- behavior: For the browser_vault tool or the vault-payment pattern, the Mac hides the command, shows '카드 입력 대상이나 거래 내용을 검증할 수 없어 여기서는 거절만 가능합니다.' and offers only 거절.
- visual: Same card with one button.
- endpoints: ["GET /pending", "POST /pending/{pending_id}/respond"]
- webappNow: has
- carryOver: adapted
- note: Contract 1.13 rule 7 forbids approving vault-payment on the web and requires pointing to the Mac app. The web already shows '결제 허락은 맥 앱에서 해 주세요' with 거절 only. Keep this exactly; the server also rejects unsigned payment approvals and accepts denial.
- evidence: ["docs/api-contract.md:298", "docs/api-contract.md:1365-1380", "plugin/dashboard/webapp/js/views/approvals.js:61-69", "apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultApprovalState.swift:5-15"]

## 금고 및 잠금 요청 버튼과 팝오버
- behavior: Lock button in the light chat header, only for a writable head space. The popover offers '금고 열기' (settings, which switches to full mode) and '직원 금고 · 승인 요청' (opens a sheet), plus guide text. In light mode vault requests are not polled; they load only after '기기와 요청 조회' in the sheet.
- visual: lock.shield icon 24x24; popover 360 wide; entries 12 medium, horizontal padding 20.
- endpoints: ["POST /vault", "GET /head/scope"]
- webappNow: missing
- carryOver: mac_only
- note: The server refuses /vault requests that carry Origin or Sec-Fetch-Site, so a browser cannot use it. On the phone, omit the button or show a short 'use the Mac app' message. The guide text wording was not read.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:349-358", "apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultApprovalEntry.swift:31-115", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:119-120", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1062-1066", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Window/TerminalWindowController.swift:229-236", "plugin/hejo_app/vault_api.py:33-38"]

## 직원 금고 · 승인 요청 시트
- behavior: Menu '직원 선택 후 보안 화면 열기', '기기와 요청 조회', '승인 키 만들기', request cards with 거절 / 승인 then a signing step with expiry countdown, unlock password prompt, recent results, per-employee tool status, and device registration with public key and fingerprint copy.
- visual: Sheet 500x480.
- endpoints: ["POST /vault"]
- webappNow: missing
- carryOver: mac_only
- note: Decisions are signed with a P-256 key in the Mac's Secure Enclave that the server owner registered, and the contract limits /vault to the logged-in app.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultApprovalPanel.swift:25-283", "docs/api-contract.md:1344"]

## 카드 입력 허용 카드
- behavior: Consent for filling a stored payment card: '카드 입력 허용 · {요청자}', site, card, payment screenshot with capture time, stale warning after 10 minutes, expiry, 거절 / 허용. 허용 needs Mac authentication.
- visual: Padding 10, radius 8; screenshot max 360x220, radius 6.
- endpoints: ["POST /vault"]
- webappNow: missing
- carryOver: mac_only
- note: This is payment approval, which contract 1.13 rule 7 keeps on the Mac app. In light mode it shows only after a manual load.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Vault/Approval/VaultConsentCard.swift:44-94", "docs/api-contract.md:298"]

## 보안 입력 카드 공통 틀
- behavior: Appears above the composer while the running head topic waits for the user to type something secret. The list is polled every 1.5 s. Shows the label, site origin, remaining time or '만료됨', a '보내는 중' spinner and a privacy note. Closes only after the server answers.
- visual: Padding 12, agentBubble, radius 12, accent border 1.5, lock.fill or hourglass icon in accent. Title '보안 입력 · {label}' or '인증 대기 · {label}' 13 bold; '남은 시간 m:ss' and origin mono 11. Buttons 12 medium, padding 10, min height 26, radius 6, primary F2A900.
- endpoints: ["GET /topics/{topic_id}/secure-inputs", "POST /secure-inputs/{secure_input_id}/cancel"]
- webappNow: missing
- carryOver: adapted
- note: No Origin guard was found on these routes, but real browser acceptance is unverified. Section 1.13 neither allows nor forbids secure input on the web, so it needs a user decision and a contract line. Never store, log or auto-resend values.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:151-204", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:272-289", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/SecureInputCenter.swift:146-202", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:114-120", "plugin/hejo_app/api.py:526-604", "docs/api-contract.md:856-890"]

## 보안 입력: 값·숫자 입력
- behavior: Hidden field '값 입력' (1-64 characters, no control characters) or '숫자 입력' (1-12 digits) with 입력 / 취소 and a format hint.
- visual: Secure text field in the common card.
- endpoints: ["POST /secure-inputs/{secure_input_id}"]
- webappNow: missing
- carryOver: adapted
- note: Use a password-type field with autocomplete off and a numeric keypad for digits. Clear the field at once after sending.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:294-331", "plugin/hejo_app/api.py:518-523"]

## 보안 입력: 그림 숫자판
- behavior: Shows the site's picture keypad; the user taps six keys. 보내기 works only with exactly six; also 한 자리 지우기, 취소, 다시 불러오기.
- visual: 3-column grid of 52x40 keys; six 9 pt dots.
- endpoints: ["GET /secure-inputs/{secure_input_id}/picture", "POST /secure-inputs/{secure_input_id}"]
- webappNow: missing
- carryOver: adapted
- note: Key pictures arrive as base64, but the web CSP allows only img-src 'self'. It needs a CSP change or canvas drawing (canvas route unverified).
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:336-441", "plugin/hejo_app/api.py:855-869", "plugin/dashboard/webapp/index.html:5"]

## 인증 대기 카드
- behavior: Asks the user to finish an authentication elsewhere; may show a QR code or number image that refreshes every 2 s. Buttons 완료 / 취소.
- visual: Hourglass icon; image max 220 on white.
- endpoints: ["GET /secure-inputs/{secure_input_id}/picture", "POST /secure-inputs/{secure_input_id}"]
- webappNow: missing
- carryOver: adapted
- note: Same CSP image limit. A phone cannot scan a QR code on its own screen, so say so or point to the Mac.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:445-493"]

## 브라우저 조작 도움 (도움이 필요해요)
- behavior: Row '도움이 필요해요 · AI 대기 중' with '권한 가져오기' or '크게 보기' and 취소. It opens automatically once per request in a separate window with the live page: click, scroll, keys and text go to the site. A changed address needs '이 주소에서 계속'. Also '화면 다시 확인', 취소 and 'AI에게 권한 넘기기'.
- visual: Row: padding 10, radius 12, accent .6 border. Window 850x590, min 560x420: 40 pt title row with '사용자 조작 중' badge, 28 pt origin row, canvas, 30-high accent button radius 8.
- endpoints: ["GET /secure-inputs/{secure_input_id}/screen", "POST /secure-inputs/{secure_input_id}/screen", "POST /secure-inputs/{secure_input_id}/cancel"]
- webappNow: missing
- carryOver: adapted
- note: On the phone use a full-screen layer: tap = click, drag = scroll, phone keyboard = text. Do not auto-open it, because the first screen request claims control for one device (others get 409) and the phone would compete with the Mac. 15 s without contact drops the request, which matters when iOS suspends the page. Images also hit the CSP limit.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:208-256", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/BrowserControlWindow.swift:66-77", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureScreenView.swift:103-234", "plugin/hejo_app/api.py:683-698", "docs/api-contract.md:856-890"]

## 보안 입력 결과 안내
- behavior: After a card closes, a line tells the result, for example '입력을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다.', '전달되지 않았습니다…' or '결과 불명: … 다시 보내지 마세요.'
- visual: 12 pt cardSubtle above the composer.
- endpoints: ["POST /secure-inputs/{secure_input_id}"]
- webappNow: missing
- carryOver: same
- note: Do not add an automatic retry.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SecureInputCard.swift:135-140", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/SecureInputCenter.swift:146-202"]

## 이 맥 기기 작업 허락 카드
- behavior: An employee asks to run a command, move files or control the screen on this Mac. Buttons 거절, 한 번 허락 and the '범위 허락' menu (이번 전달 / 이 주제 / 폴더 / 이 직원). Shows an overwrite warning when relevant. In light mode it sits in the message list.
- visual: Label 'CLEARANCE REQUEST · {profile}', details box 104 high mono 12, padding 12, radius 12, F2A900 1.5 border.
- endpoints: ["POST /device"]
- webappNow: missing
- carryOver: mac_only
- note: The request belongs to that Mac's own device channel and the Mac performs the work; a phone browser neither owns the channel nor can run it.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/DeviceApprovalView.swift:8-105", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:587-589", "apps/macos/HejoApp/Sources/HejoApp/Device/Integration/DeviceCoordinator.swift:74-180", "docs/api-contract.md:828-834"]

## 이 맥 작업 미리보기
- behavior: While device work runs, shows a live preview with a collapse button and 중단. It has no light-mode exclusion.
- visual: Max width 408, radius 10.
- endpoints: ["POST /device"]
- webappNow: missing
- carryOver: mac_only
- note: The preview data exists only on the Mac doing the work.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/WorkPreview/DeviceWorkPreview.swift:24-60", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1112-1115"]

## 서버 브라우저 미리보기
- behavior: Not shown in light mode; the view is excluded there. The only browser control in light mode is the help request row.
- visual: None in light mode.
- webappNow: missing
- carryOver: mac_only
- note: Classified mac_only because it is a full-mode feature, not because a phone could not show it. Not needed for light-mode parity.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:1101-1111"]

## 아티팩트 칩과 열기
- behavior: An answer with an artifact shows a chip that pulses while it is being made. In light mode a tap switches the Mac to full mode and opens it there; it does nothing while an overlay is open.
- visual: Width 276, padding 7, radius 9, icon tile 54x42 radius 4, title 13 semibold, detail 12.
- endpoints: ["GET /artifacts/{artifact_id}/versions/{version}", "GET /artifacts/{artifact_id}/versions/{version}/file"]
- webappNow: has
- carryOver: adapted
- note: The web has the chip and a full-screen viewer (document, table, '원본 저장', '내 답 필요' button). Contract 1.13 rule 6 requires web pages and images to appear as source text only, so do not render them.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Artifacts/Fence/ArtifactChip.swift", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Artifacts/ArtifactDesk.swift:42-47", "plugin/dashboard/webapp/css/artifact.css:2-17", "plugin/dashboard/webapp/js/views/artifact.js", "docs/api-contract.md:297"]

## 대화 화면 알림 줄
- behavior: One line above the composer for failures of any action (rename, archive, delete, respond, send), plus folder-drop and attachment hints.
- visual: 12 pt error colour, horizontal padding 20, bottom 6.
- webappNow: partial
- carryOver: same
- note: The web shows errors in separate places (chat banner, composer, approval notices). New rename, archive and delete errors need this line.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:99-105", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:130-134"]

## 대화 복사 버튼과 알림 (토스트)
- behavior: Copies the whole conversation after reading all message pages, then shows '대화 N개를 복사했어요' for about 2 s.
- visual: Button 24x24. Toast 12 medium, padding 12/6, agentBubble capsule with border, shadow black .2 r6 y2, 10 from the bottom, fade.
- endpoints: ["GET /topics/{topic_id}/messages"]
- webappNow: missing
- carryOver: adapted
- note: Safari ties clipboard writes to the tap, so a long read before writing may be refused (unverified). Pass a promise to the clipboard call or ask for a second tap.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Header/BoardingPassHeader.swift:295-316", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:431-448", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2600-2652"]

## 시스템 알림 (허락·질문·답 완료·실패)
- behavior: The Mac app, not the light window, alerts on '{직원} · 허락이 필요해요', '질문이 있어요', '답이 끝났어요' and '답하지 못했어요'. User settings choose the kinds, sound, and macOS notification or pet bubble; in-app display is used when the app is in front.
- visual: macOS notification or pet speech bubble; body is the flight code or '대화를 열어 확인하세요', never the conversation text.
- webappNow: missing
- carryOver: needs_server_change
- note: Alerts while the web app is closed need Web Push: a service worker and a server push sender, which contract section 4 does not have. The web app plan put this in a second phase. While the app is open, an in-page banner from the existing event stream works without server changes. What a click on a Mac notification does was not verified.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/NotificationPolicy.swift:23-91", "apps/macos/HejoApp/Sources/HejoApp/Settings/Services/SystemServices.swift:135-192", "docs/changes/a2014760-50d3-4790-8816-3bec324791f2/plan.md:34"]

