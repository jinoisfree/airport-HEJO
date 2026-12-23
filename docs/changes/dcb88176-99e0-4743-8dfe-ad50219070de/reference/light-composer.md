# light-composer

기준 162eb785. 충돌하면 light-corrections.md → design.md → 실제 코드 순으로 확인한다. M/=apps/macos/HejoApp/Sources/HejoApp/, W/=plugin/dashboard/webapp/

## 입력창 상자 (composer card)
- behavior: One rounded box at the bottom of the chat holds, top to bottom: header lines (warnings, delivery status, attachments), the text field, the optional next-turn line, then one control row: + / model chip / settings / spacer / context ring / send or stop. Light mode always shows the control room (head) conversation. If the connection or head check is lost, the whole chat including the composer is replaced by the connection card.
- visual: Inner padding top 12, leading 16, bottom 8, trailing 12; vertical spacing 6; corner radius 18; 1px border. Outer margin 0/12/12/12. Row spacing 6. Dark: background 2B2D34, border 474A52, ink D4D6DC, dim 8B8D94. Light: background white, border 171717 at 16%, ink 3F3F46, dim 8A8A90. Light window is 420x800 preferred, 380 minimum width, so phone width is comparable.
- webappNow: partial
- carryOver: adapted
- note: The web app has a flat bar with a top border, a separate bordered textarea and a text '보내기' button; the rounded card layout is missing. Web field tokens already match background, border and ink, but --field-dim differs (9b9da4 dark, 6f6f76 light) and tokens for track, arc and disabled-send are absent. Keep 44px touch areas around the 28pt visuals and keep the existing keyboard and safe-area handling.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:20-71", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:120-121", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:72-75", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalPalette.swift:90-93", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:18-29", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/LightWindowLayout.swift:5-6", "plugin/dashboard/webapp/css/composer.css:1", "plugin/dashboard/webapp/css/composer.css:34-40", "plugin/dashboard/webapp/css/base.css:8"]

## 메시지 입력칸
- behavior: Multi-line plain text field. In light mode it starts at one line, grows to six visible lines, then scrolls. Smart quotes, dashes and text replacement are off. Undo history is per field and is cleared when the topic changes or text is set by code. Korean IME composition is never interrupted. Not editable in an archived topic.
- visual: System font 14; vertical inset 4, no side padding; minimum height one line + 8, maximum six lines + 8; transparent background; caret uses composerInk.
- webappNow: has
- carryOver: adapted
- note: The web textarea already grows to about six 22px lines and handles Korean composition. Font must stay at 16px or Safari zooms on focus, so 14 cannot be copied literally. The web field is never disabled for an archived topic; only sending is blocked with a hint.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift:41-60", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift:90-105", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift:118-141", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:73-81", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:259-271", "plugin/dashboard/webapp/js/views/composer.js:57-72", "plugin/dashboard/webapp/js/views/composer.js:202-210", "plugin/dashboard/webapp/css/composer.css:35-38", "plugin/dashboard/webapp/css/base.css:42-43"]

## 자리표시 문구와 받는 직원 표시
- behavior: The recipient is shown only through the placeholder while the field is empty: '<이름>에게 메시지 · @직원, /commands, /skills'. Other texts: '보관된 주제예요', '받을 직원이 없어요 · @직원으로 지정하세요', '프로젝트 멤버가 아닌 직원: @…'. Resolution order: @mentions in the text, then the topic's default recipient (last responder or lead). There is no separate recipient chip.
- visual: 14pt, composerDim, one line in light mode, top padding 4.
- endpoints: ["GET /head", "GET /projects/{project_id}", "GET /projects/{project_id}/topics"]
- webappNow: partial
- carryOver: same
- note: The web app shows a fixed '메시지 입력' placeholder plus a separate '받는 직원 X' line or pill above the field. The control room has exactly one member (the head), so the Mac look is just the placeholder. The web app also lets the user open other projects, where a visible recipient still helps; that is beyond Mac light mode.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecipientDisplay.swift:39-49", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecipientDisplay.swift:106-116", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:61-63", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:24-32", "docs/api-contract.md:996", "plugin/dashboard/webapp/js/views/composer.js:57-59", "plugin/dashboard/webapp/js/views/composer.js:129-146"]

## /commands · /skills 목록
- behavior: Only the words appear, inside the placeholder. No code opens a command or skill list when '/' is typed: the composer body builds only a mention overlay, and the only slash key handling is ⌘/ and ⌘⇧/. Text starting with '/' is sent as an ordinary message.
- visual: No list exists; only the placeholder text.
- webappNow: missing
- carryOver: same
- note: Parity means copying the placeholder text only. A real list would be a new feature on both apps. Whether the server or Hermes interprets a leading '/' is unverified.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecipientDisplay.swift:39-43", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:112-119", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerKeyPolicy.swift:92-94"]

## @직원 자동완성 목록
- behavior: Typing '@' at the start or after whitespace opens a list above the composer; an email address does not trigger it. Name prefix matches come first, then contains matches. Click, Enter or Tab replaces the fragment with '@profile '. Up and down move and wrap, Esc closes until the text changes. Mentioned profiles are sent in 'to'. In light mode the only candidate is the head.
- visual: Width 240, padding 6, radius 10, 1px composerBorder, shadow black 25% radius 8 y 3, 6 above the composer. Rows 26 high, radius 6, highlight composerHover, avatar 18, name 12 medium, '@profile' mono 11 composerDim.
- endpoints: ["GET /projects/{project_id}", "GET /agents/{profile}/avatar", "POST /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: adapted
- note: The web app picks recipients with toggle chips and does not parse '@' in the text; it never shows avatars here. For the phone: open the list above the field from the textarea caret, use rows of at least 44px, and keep focus on tap. The server reads recipients only from 'to', so the client must convert mentions.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MentionQuery.swift:16-53", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:42-47", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:297-337", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecipientDisplay.swift:84-104", "docs/api-contract.md:996", "plugin/dashboard/webapp/js/views/composer.js:148-159"]

## 받는 직원 오류 줄 (멤버가 아님 · 받는 직원 없음)
- behavior: One red line appears only when sending is impossible because a mentioned name is not a member or there is no recipient. Send is disabled while it shows.
- visual: arrow.turn.down.right icon 10pt in composerDim, text 11pt in error color FF7B72, spacing 6.
- endpoints: ["GET /projects/{project_id}"]
- webappNow: partial
- carryOver: same
- note: The web hint line says '받을 직원을 골라 주세요.' or '이 프로젝트에 받을 직원이 없어요.' in red, but an unknown '@name' is not detected. Web light-theme error color is c5372c rather than FF7B72.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:156-172", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecipientDisplay.swift:29-37", "plugin/dashboard/webapp/js/views/composer.js:162-170", "plugin/dashboard/webapp/css/base.css:24"]

## 헤드가 바뀐 초안 경고
- behavior: If a draft was started while one agent was head and the head then changes, a red text says '헤드가 바뀌었어요. 이 초안을 보내려면 @<프로필>로 받는 직원을 지정하세요.' and send is blocked until the new head is mentioned explicitly.
- visual: 11pt, error color, wraps; takes the place of the recipient line.
- endpoints: ["GET /head"]
- webappNow: missing
- carryOver: adapted
- note: The web app must remember which head owned each draft (memory only) and compare it when head or project data is re-read. The explicit-mention way out also needs '@' parsing or a tap-to-confirm equivalent.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1888-1903", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1918-1922", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2165-2175", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:79-83"]

## ＋ 파일 첨부 버튼
- behavior: There is no + menu. The button directly opens the system file panel (multiple files, no folders, any type). Files are checked, turned into chips and uploaded one after another. Disabled in an archived topic. Tooltip: '파일·이미지 첨부 (한 개 16MB까지, 이미지 10개까지)'.
- visual: SF Symbol plus 13pt, side padding 6, 28x28 minimum hit box, no background.
- endpoints: ["POST /topics/{topic_id}/attachments"]
- webappNow: missing
- carryOver: adapted
- note: Use a hidden file input with multiple selection; iOS supplies its own chooser for photo library, camera and files (exact Safari behavior, including HEIC conversion, unverified). Encode as base64 JSON. The web request timeout is 20s, so uploads need a longer wait such as the existing 120s file value. No server change needed per the contract; any Hermes request-size limit is unverified.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:99-104", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:223-254", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2065-2123", "docs/api-contract.md:567", "plugin/dashboard/webapp/js/contract.js:21-23", "plugin/dashboard/webapp/js/api.js:120-194"]

## 첨부 칩 줄 (attachment strip)
- behavior: Each chip shows a thumbnail, file name, and size or state, plus an x to remove. States: '올리는 중…' with spinner, size such as '1.2MB', or the failure text with a warning triangle. If any non-image file is attached, chips stack vertically and scroll; images only scroll horizontally. Send stays blocked while anything is uploading or failed; a failed chip has only remove, no retry.
- visual: Chip height 68, radius 10, side padding 6, fill composerHover, 1px composerBorder (error color if failed). Thumbnail 56 high, 56 wide for images, 40 for files, radius 4. Name 12 medium, middle truncation; detail 11 composerDim or error. Image chip text max 160 wide; file chip full width. x is 9 bold in 22x22. Chip spacing 6; vertical list caps at 2.5 rows, and may shrink to one row in light mode.
- endpoints: ["POST /topics/{topic_id}/attachments"]
- webappNow: missing
- carryOver: adapted
- note: No attachment state exists in web drafts or api.send. Enlarge the x hit area to 44px. The page CSP allows images only from 'self', so blob or data previews are blocked; draw thumbnails to a canvas or widen the CSP in index.html.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:195-219", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:340-395", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttachmentRules.swift:16-34", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2125-2134", "plugin/dashboard/webapp/index.html:5", "plugin/dashboard/webapp/js/contract.js:130"]

## 첨부 미리보기 그림
- behavior: Images and the first page of a PDF are shrunk to at most 160 pixels on the device. Other document types use a macOS Quick Look thumbnail, falling back to the system file-type icon. The preview never delays uploading.
- visual: Fits inside the 56-high thumbnail box; file icon when no preview exists.
- webappNow: missing
- carryOver: adapted
- note: Image thumbnails can be made in the browser. Quick Look and system file icons are not available to a web page, and there is no PDF renderer in the web app, so use a generic file icon with the extension for those.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttachmentPreview.swift:7-69", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:379-384", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2081-2086"]

## 첨부 한도와 거절 문구
- behavior: Checked before upload: one file up to 16 MiB, not empty, at most 10 images and 20 attachments per message (failed chips are not counted). Messages: '<이름>: 파일 하나는 16MB까지 올릴 수 있어요.', '빈 파일은 올릴 수 없어요.', '이미지는 한 메시지에 10개까지 붙일 수 있어요.', '첨부는 한 메시지에 20개까지 붙일 수 있어요.', '파일을 읽지 못했어요.', '폴더는 올릴 수 없어요.' Upload failures show on the chip and in the notice line.
- visual: Notice line above the composer: 12pt error color, side padding 20, bottom 6.
- endpoints: ["POST /topics/{topic_id}/attachments", "POST /topics/{topic_id}/messages"]
- webappNow: missing
- carryOver: same
- note: The web limits object has no attachment constants and the error table has no text for attachment_too_large or too_many_attachments. Uploaded files are deleted by the server after 7 days.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/AttachmentRules.swift:36-75", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2070-2099", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:129-134", "docs/api-contract.md:419-422", "docs/api-contract.md:1036", "docs/api-contract.md:1042-1043", "plugin/dashboard/webapp/js/contract.js:5-19", "plugin/dashboard/webapp/js/contract.js:64-71"]

## 첨부만 있을 때 안내
- behavior: When all attachments are uploaded but the text is empty, a line says '파일과 함께 보낼 메시지를 입력해 주세요.' A message cannot be sent with attachments alone. It is hidden while another notice is showing.
- visual: 12pt cardSubtle, side padding 20, bottom padding 6, just above the composer.
- webappNow: missing
- carryOver: same
- note: Depends on attachment support.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerDraft.swift:49-53", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:99-105", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1918-1923"]

## 붙여넣기 (글 · 이미지 · 파일)
- behavior: Pasting files attaches them. Pasting text inserts plain text. Pasting an image with no text attaches it as '붙여넣은 이미지.png'. Copy and cut write plain text only.
- visual: No own UI; results appear as chips.
- endpoints: ["POST /topics/{topic_id}/attachments"]
- webappNow: partial
- carryOver: adapted
- note: Text paste works natively in the textarea. Add a paste handler that reads image and file items from the clipboard event; which file types iOS Safari exposes there is unverified.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift:246-278", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift:287-299", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift:315-321", "plugin/dashboard/webapp/js/views/composer.js:202-217"]

## 파일 · 글 끌어다 놓기
- behavior: The whole chat card accepts drops. Files are attached; folders are refused with one line; dropped text is inserted at the drop point or caret. Off while an overlay card is open or the topic is archived.
- visual: While files hover: 2px border in F2A900, radius 16. Text drops are not highlighted.
- endpoints: ["POST /topics/{topic_id}/attachments"]
- webappNow: missing
- carryOver: mac_only
- note: There is no Finder window beside a full-screen home-screen app on an iPhone. The + button and paste cover the same need. Whether iOS cross-app drag reaches a web page on iPhone is unverified.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatDropZone.swift:29-55", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatDropZone.swift:169-191", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:62-64", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerTextView.swift:303-313"]

## 모델 칩
- behavior: Shows provider glyph, current model name and a chevron; tapping toggles the model picker. Name order: topic setting, else agent default with ' (기본)', else the list's current, else '모델'. Adds ' (미적용)' when the server reports applied:false. Disabled until a recipient is known.
- visual: Glyph 13, text 13 one line, chevron.down 8 semibold composerDim, spacing 5, side padding 6, height 28, no background. At phone width the compact form lets the name truncate. Glyphs: Claude starburst, Codex knot (both drawn in code), 'cpu' symbol for others.
- endpoints: ["GET /topics/{topic_id}/agents/{profile}/settings", "GET /models", "GET /agents/{profile}/config"]
- webappNow: missing
- carryOver: same
- note: SF Symbols are not available to web pages, so the symbols need own SVG; the two provider glyphs are plain paths that can be ported. The tooltip text ('AI 모델 (⌘/ 로 순환)') has no touch equivalent; keep it as an accessible label.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:96-106", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:170-192", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:158-185", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageActionsLogic.swift:112-134", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ProviderGlyph.swift:7-119", "docs/api-contract.md:572-574"]

## 모델 선택 창
- behavior: Popover with a search box and sections Claude then Codex: newest models first, then a collapsible '이전 모델 (N)' row. If the current model is outside the list, '현재: …' shows on top and cannot be chosen. Search also finds previous models. Choosing one closes the popover and saves that single setting. Every opening reloads the list while keeping the old one visible. Texts: '모델 목록을 읽는 중…', '맞는 모델이 없습니다', '구독 로그인을 확인할 수 없어요. …', and red '모델 목록을 새로 읽지 못했어요 · 앞 목록을 보여 줘요'.
- visual: Width 300, padding 8, list max height 340, background composerBackground. Search box 28 high, 13pt, radius 7, composerHover fill. Option row 28 high, radius 6, glyph 13 in 16 wide, title 13 medium, subtitle 11 dim, checkmark 11 semibold. Section title 11 dim. Previous row 26 high, 12pt, chevron 9.
- endpoints: ["GET /models", "GET /agents/{profile}/config", "PUT /topics/{topic_id}/agents/{profile}/settings"]
- webappNow: missing
- carryOver: adapted
- note: Show it as a bottom sheet or a popover above the chip with 44px rows. Do not focus the search box automatically (the keyboard would cover the list) and use 16px text in it. The filtering, newest/previous grouping, naming and date rules live in the client (ModelCatalog) and must be ported; the server returns the raw list with subscription_route.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:77-116", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:243-287", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:306-324", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:342-443", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ModelCatalog.swift:5-20", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ModelCatalog.swift:115-206", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ModelCatalog.swift:216-306", "docs/api-contract.md:574"]

## 설정 메뉴 (슬라이더 아이콘)
- behavior: When the three chips do not fit (below about 400pt, so at the default light window width and on a phone), reasoning and permission fold into one icon menu with exactly two items: '추론 능력 · <값>' and '허용 정도 · <값>'. Each opens its picker; the menu itself changes nothing. At wider sizes the two appear as separate chips instead.
- visual: slider.horizontal.3 at 14pt in 28x28, no menu arrow. Separate chips use the same style as the model chip, with a brain glyph and shield glyphs (checkmark.shield for Ask, shield for Accept edits and Plan, shield.slash for Bypass).
- webappNow: missing
- carryOver: adapted
- note: Nothing else is behind this icon. On the phone use the icon form in portrait; a single sheet with both groups would save one tap, but the Mac flow is menu then picker.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:36-41", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:108-138", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ProviderGlyph.swift:18-30", "apps/macos/HejoApp/Tests/HejoAppTests/Terminal/LightComposerTests.swift:17-32"]

## 추론 능력 선택 창
- behavior: Four choices with hints: Low '짧게 생각', Medium '보통', High '깊게 생각', Max '최대한 깊게'. The current topic value has a check. Choosing saves only this setting. When unset, the label shows the agent default plus ' (기본)', or 'Hermes 기본'.
- visual: Same popover as the model picker without search; header '추론 능력 · ⌘⇧/' 11pt dim; rows 28 high with a brain glyph.
- endpoints: ["GET /topics/{topic_id}/agents/{profile}/settings", "GET /agents/{profile}/config", "PUT /topics/{topic_id}/agents/{profile}/settings"]
- webappNow: missing
- carryOver: adapted
- note: Bottom sheet with 44px rows; drop the shortcut from the header. The Mac composer offers no way back to the agent default, although the API accepts null.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:118-143", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/MessageActionsLogic.swift:126-132", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ReasoningName.swift:1-14", "docs/api-contract.md:1067-1069"]

## 허용 정도 선택 창
- behavior: Four choices with hints: Ask '명령·파일 쓰기마다 허락 요청', Accept edits '파일 수정은 자동, 명령은 허락', Plan '계획만 세우고 실행 안 함', Bypass '허락 없이 모두 실행'. In light mode, until settings have been read, the label is '미확인' and the control is disabled so an unknown value is never shown as Ask. No extra confirmation for Bypass.
- visual: Same popover; header '허용 정도 · ⇧Tab'; shield glyph differs by mode.
- endpoints: ["GET /topics/{topic_id}/agents/{profile}/settings", "PUT /topics/{topic_id}/agents/{profile}/settings"]
- webappNow: missing
- carryOver: adapted
- note: Bottom sheet. The server stores Accept edits and Plan but does not apply them (applied:false), which the Mac shows as ' (미적용)'. Keep the '미확인' guard.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:66", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:73", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:127-152", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:166", "docs/api-contract.md:1069"]

## '다음 답부터 적용돼요' 안내
- behavior: Appears after a setting is changed while an answer is running, and disappears when that answer finishes.
- visual: 11pt composerDim, on its own line between the field and the control row in light mode.
- endpoints: ["PUT /topics/{topic_id}/agents/{profile}/settings"]
- webappNow: missing
- carryOver: same
- note: Running state can be derived in the web app from a streaming agent message in the open chat.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:179-182", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:33", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:83-87", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1843-1847", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2910-2913"]

## 입력창 설정 오류 줄과 '다시 읽기'
- behavior: Light mode only: if settings or models could not be read, or saving failed ('설정을 저장하지 못했어요: …'), a one-line red message appears with a '다시 읽기' button that reloads settings, models, context and agent defaults. A context read failure alone is not reported here.
- visual: 11pt; message in error color, one line; button in accent (F2B01E dark, C98A00 light); spacing 6.
- endpoints: ["GET /topics/{topic_id}/agents/{profile}/settings", "GET /models", "GET /topics/{topic_id}/agents/{profile}/context", "GET /agents/{profile}/config"]
- webappNow: missing
- carryOver: same
- note: The Mac shows the full text in a tooltip; on the phone allow the line to wrap or expand on tap.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:84-93", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1779-1815", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1840-1853"]

## 컨텍스트 원 (usage ring)
- behavior: Ring fills clockwise from the top with the share of the context used; empty when unknown. Tap opens the context popover. Read when the topic or recipient changes and updated at the end of each answer from the event data.
- visual: 16x16 plus padding 6; stroke 2.2 with round cap; track composerTrack (3D4047 dark, E4E4E7 light), arc composerArc (A1A3AA dark, 71717A light). No warning color at high usage.
- endpoints: ["GET /topics/{topic_id}/agents/{profile}/context", "GET /events (message.completed.context)"]
- webappNow: missing
- carryOver: same
- note: Draw with inline SVG. The web store currently ignores the context field of message.completed. The hover help '컨텍스트 N%' becomes an accessible label.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:194-220", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ContextSummary.swift:14-26", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2926-2932", "docs/api-contract.md:575", "plugin/dashboard/webapp/js/store.js:105-115"]

## 컨텍스트 팝오버와 '대화 압축'
- behavior: Shows '컨텍스트', a progress bar, '사용' (used / limit 토큰), '남음' (light mode only, when known), '비율', '이 주제 세션' (flight code · agent), and '추정값이에요' if estimated. '대화 압축' compresses the conversation; it reads '압축하는 중…' with a spinner while working and is disabled during an answer. If nothing was compressed, the notice is '압축할 대화가 아직 없어요.' Unknown values read '알 수 없음'.
- visual: Width 240, padding 12, spacing 6; title 11 secondary; rows 12 with medium values; full-width button text 12 medium.
- endpoints: ["GET /topics/{topic_id}/agents/{profile}/context", "POST /topics/{topic_id}/agents/{profile}/compress"]
- webappNow: missing
- carryOver: adapted
- note: Popover above the ring or bottom sheet, 44px button. Handle 409 agent_busy. Compression may take longer than the web app's 20s request timeout (duration unverified), so give it a longer wait.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:105-109", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:397-435", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2687-2700", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/TerminalFormat.swift:29-41", "docs/api-contract.md:1077", "plugin/dashboard/webapp/js/contract.js:22"]

## 보내기 버튼
- behavior: Sends the trimmed text with attachments. Enabled only when: topic not archived, head assigned, no send in progress, recipient resolved, no head-change warning, text not blank, no uploading or failed attachment. On success the sent text and chips clear, but anything typed meanwhile stays. On failure everything stays, a notice '보내지 못했어요: …' appears, and pressing again reuses the same client_message_id.
- visual: Circle 32, arrow.up at 14pt bold (size x 0.44). Enabled: F2A900 fill, icon 1A1400, same in both themes. Disabled: composerVoice fill (4A4C53 dark, E9E9EC light), icon composerDim.
- endpoints: ["POST /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: adapted
- note: The web app has a rectangular '보내기' text button, sends no attachments or mode, and blocks text over 20,000 characters up front, which the Mac composer does not check. It clears the field at once and keeps the text in an outbox with '다시 보내기' and '지우기', reusing the same id; that suits mobile networks and is worth keeping behind the new look.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:142-168", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1917-1923", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1944-2006", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1503-1515", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerDraft.swift:91-99", "plugin/dashboard/webapp/js/views/composer.js:24-40", "plugin/dashboard/webapp/js/views/composer.js:95-107", "plugin/dashboard/webapp/js/outbox.js:64-95", "plugin/dashboard/webapp/js/api.js:179-183"]

## 정지 버튼
- behavior: While any agent answer in the topic is streaming, the send position becomes a stop button that interrupts all running deliveries. The draft is kept. Queued messages are not cancelled and still start afterwards. Failure shows '중지하지 못했어요: …'.
- visual: Circle 32, F2A900 fill, stop.fill 12 bold in 1A1400.
- endpoints: ["POST /topics/{topic_id}/interrupt"]
- webappNow: missing
- carryOver: same
- note: The web app has no way to stop an answer today; its API client has no interrupt call. The server endpoint exists.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:145-153", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1915", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2027-2040", "docs/api-contract.md:1053-1054", "plugin/dashboard/webapp/js/api.js:120-194"]

## 답하는 중 대기 보내기 · 끼워 넣기
- behavior: While an answer runs and there is sendable text, a send button appears to the left of stop. It uses the mode set in Mac settings ('답하는 중에 보내면': 대기 by default, or 끼워 넣기 시도). ⌥Return uses the opposite mode. If a question card from the recipient is open in this topic, the message is always sent as steer and the card is then closed with that text as its answer.
- visual: Both circles are 32 in light mode, row spacing 6.
- endpoints: ["POST /topics/{topic_id}/messages", "POST /pending/{pending_id}/respond"]
- webappNow: partial
- carryOver: adapted
- note: The web app can already send during an answer, but passes no mode; the server default is queue, so the default case matches. Missing: the send-plus-stop pair, steer, and the open-question rule. On touch, offer the opposite mode by long-press on send, or keep queue only; this is a user decision. The mode preference is stored on the Mac only.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:142-157", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerSendHints.swift:5-28", "apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/ChatPreferences.swift:33-55", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1981-1987", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1533-1538", "docs/api-contract.md:1037-1039", "plugin/dashboard/webapp/js/api.js:179-183"]

## 전달 상태 줄
- behavior: After sending, one line per recipient: '<이름> · 앞의 답이 끝나면 시작해요 (대기)', '<이름> · 답하는 중', for steer '<이름> · 끼워 넣기를 시도했어요 (현재 답에 반영되지 않았을 수 있어요)', or '<이름> · 전달하지 못했어요 (이유)'. The line disappears when the delivery is done; a failed line stays until the next send.
- visual: 11pt composerDim, above the attachments inside the composer.
- endpoints: ["POST /topics/{topic_id}/messages", "GET /events (message.created, message.completed)"]
- webappNow: partial
- carryOver: same
- note: The web outbox shows only '보내는 중…', '전달 확인 중' and failures of the request itself; it discards the deliveries returned by the server. Keep both: outbox state before the server accepts, delivery state after.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:184-191", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/DeliveryStatusText.swift:6-21", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/SteerBehavior.swift:15-45", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2177-2187", "plugin/dashboard/webapp/js/views/composer.js:24-40", "plugin/dashboard/webapp/js/outbox.js:36-40"]

## 주제별 초안
- behavior: Text, attachments, delivery state and the retry id are kept per topic, in memory only; never written to disk. Switching topics restores each draft, moves the caret to the end and closes open pickers. Drafts are dropped on disconnect reset or topic deletion.
- visual: No own UI.
- webappNow: partial
- carryOver: same
- note: The web app keeps {text, to} per topic in memory; attachments are missing. The contract forbids storing conversations in browser storage, so a draft is lost if iOS closes the home-screen app. Changing that needs a contract decision.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerDraft.swift:31-56", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:369", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:129-134", "docs/api-contract.md:295", "plugin/dashboard/webapp/js/session.js:443-445", "plugin/dashboard/webapp/js/contract.js:130"]

## 지난 메시지 불러오기 (↑ / ↓)
- behavior: With an empty field, Up loads the user's previous messages of this topic (up to 50, consecutive duplicates removed) and Down returns toward the original draft. Editing the text ends the browsing.
- visual: No own UI.
- webappNow: missing
- carryOver: adapted
- note: The iPhone on-screen keyboard has no arrow keys, so it only works with a hardware keyboard. The Mac source is the loaded message page, which the web app also holds.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerDraft.swift:58-109", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerKeyPolicy.swift:80-87", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:2008-2025"]

## Return 키 동작
- behavior: Default: Return sends, Shift+Return or Ctrl+Return adds a line, ⌘Return always sends. With the Mac setting '보내기 키' = ⌘↩, plain Return adds a line. During Korean composition no key is intercepted.
- visual: The send tooltip shows '보내기 (↩)' or '보내기 (⌘↩)'.
- endpoints: ["POST /topics/{topic_id}/messages"]
- webappNow: partial
- carryOver: adapted
- note: The web app makes Return a new line and sends on ⌘/Ctrl+Return or the button. That suits a touch keyboard, which has no practical Shift+Return. Matching the Mac default would make line breaks hard on the phone; user decision.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerKeyPolicy.swift:67-75", "apps/macos/HejoApp/Sources/HejoApp/Settings/Logic/ChatPreferences.swift:40-55", "apps/macos/HejoApp/Sources/HejoApp/Settings/Views/GeneralTabView.swift:127-137", "plugin/dashboard/webapp/js/views/composer.js:57-60", "plugin/dashboard/webapp/js/views/composer.js:211-216"]

## 기타 단축키 (Esc, ⌘/, ⌘⇧/, ⇧Tab, 선택 창 ↑↓↩Esc)
- behavior: Esc closes the mention list, otherwise stops a running answer. ⌘/ switches to the next newest model (needs at least two), ⌘⇧/ cycles reasoning, ⇧Tab cycles permission (ignored in light mode until settings are read). In a picker, arrows move without wrapping, Return chooses, Esc closes without saving.
- visual: No own UI; shortcuts appear in tooltips and picker headers.
- endpoints: ["POST /topics/{topic_id}/interrupt", "PUT /topics/{topic_id}/agents/{profile}/settings"]
- webappNow: missing
- carryOver: mac_only
- note: No meaning on a touch keyboard; every action has a button. Could be added for a hardware keyboard, but which combinations iOS Safari passes to a page is unverified.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/ComposerKeyPolicy.swift:76-94", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:275-295", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/SettingsCycle.swift:6-34", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerPickers.swift:289-336"]

## 대화창 글로 Mac 설정 바꾸기 (NaturalControl)
- behavior: A one-line message without attachments or mentions that matches a settings phrase (theme, text size, pet, notifications, send key, send mode, tool display, reduce motion, global hotkey, login item) is not sent. The app shows the current value or asks '이 Mac의 HEJO 설정을 바꿀까요?' with 취소 / 변경, then reports the result in the notice line.
- visual: macOS alert; result in the 12pt notice line above the composer.
- webappNow: missing
- carryOver: mac_only
- note: It changes settings of the Mac running the app, which a web page cannot reach. On the phone such text goes to the head as a normal message.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1974-1979", "apps/macos/HejoApp/Sources/HejoApp/App/NaturalControl.swift:4-37", "apps/macos/HejoApp/Sources/HejoApp/App/NaturalControl.swift:68-176"]

## JSON · ZIP 첨부: Claude 앱 대화 기억 가져오기 카드
- behavior: In the control room, attaching a .json or .zip does not upload it. A card asks what to do: type a request and send, or press '기억 설정 확인', '일반 첨부로 올리기' or '취소'. Later stages: first-time consent with a model-permission toggle and '저장·검색에 동의하고 연결', source review with '직접 참여 확인 및 전송 승인', '처리 중이에요' with '중지', and result or failure with '닫기'. Combining it with other files shows '다른 첨부를 지우고 원본 JSON 또는 ZIP 하나만 선택하세요. 최대 32 MiB입니다.'
- visual: Callout font, small controls, padding 10, room box (room fill, radius 12, 1.5px line border), spacing 6, inside the composer above the field.
- endpoints: ["GET /head", "POST /head/recall", "POST /topics/{topic_id}/attachments"]
- webappNow: missing
- carryOver: needs_server_change
- note: POST /head/recall rejects any request carrying Origin, Referer or Sec-Fetch headers, so a browser cannot use it. The Mac also parses the archive and uses an on-device model to read the request. Without a server change the phone can only offer '일반 첨부로 올리기' after the same upload warning, and point to the Mac app for memory import.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:96-98", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/RecallChat/RecallChatControls.swift:8-35", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/RecallChat/RecallChatView.swift:4-115", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:3299-3338", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:3367-3465", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Logic/RecallChatIntent.swift:7-21", "plugin/hejo_app/head/recall_api.py:19-31", "docs/api-contract.md:1150"]

## 음성 입력
- behavior: The composer has no microphone or dictation button. In light mode, voice is a separate call feature: a call button in the top bar and a call bar just above the composer. 'composerVoice' is only the color name of the disabled send button.
- visual: Nothing in the composer. The call bar sits above it with radius 14, composerBackground fill, side margin 12, bottom 8.
- webappNow: missing
- carryOver: unknown
- note: For the composer itself nothing needs building; the iPhone keyboard's own dictation works in a textarea. The call button and bar belong to the top bar and chat areas and were not studied here.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:34-65", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/SharedComposer/SharedComposer.swift:164", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/TerminalRootView.swift:264-266", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:246-254", "apps/macos/HejoApp/Sources/HejoApp/Voice/Views/VoiceCallBar.swift:22-25"]

## 보관된 주제의 입력창
- behavior: Placeholder '보관된 주제예요'; text cannot be edited, + is disabled, send is disabled and drops are refused.
- visual: Disabled send style; no extra banner in the composer.
- webappNow: partial
- carryOver: same
- note: The web app blocks sending with '보관된 주제에는 보낼 수 없어요.' but leaves the field editable. Whether an archived topic can be opened from the light-mode list was not checked here.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:63", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:104", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:261", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:63", "plugin/dashboard/webapp/js/views/composer.js:162-170"]

## 버튼 반응 애니메이션
- behavior: All composer buttons share one press and hover response. Swapping send and stop has no transition defined in the composer code. Uploading and compressing use a small spinner.
- visual: Rest opacity 0.92, hover or press 1. Press: scale 0.97, brightness -0.06, 0.10s ease-out. Hover: brightness +0.06, 0.12s. Rows do not shrink; fill 6% on hover, 12% on press. Scaling is off under reduced motion.
- webappNow: partial
- carryOver: adapted
- note: Use :active for the press response and skip hover. The web app currently brightens on press (1.15) and already shortens animations under prefers-reduced-motion.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift:6-49", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/HejoButtonStyle.swift:74-91", "plugin/dashboard/webapp/css/base.css:65", "plugin/dashboard/webapp/css/base.css:95-97"]

## 라이트 모드에서 나오지 않는 입력창 요소
- behavior: In shared code but not reachable in light mode: the read-only control room line with '관제실 설정' (light mode requires an assigned head, otherwise the connection card replaces the chat), the finance lock and accessory slot (not passed by the light view), the artifact revision context, the browser-preview reopen phrase, and the vault and device approval entries above the composer.
- visual: Not applicable.
- webappNow: missing
- carryOver: mac_only
- note: Listed only to prevent building them by mistake. A web equivalent of 'no head assigned' belongs to the connection or empty state, not the composer.
- evidence: ["apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModeCoordinator.swift:6-10", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:596", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/LightTerminalView.swift:18-24", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ComposerView.swift:143-154", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Model/TerminalModel.swift:1946-1973", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:89-93", "apps/macos/HejoApp/Sources/HejoApp/Terminal/Views/ChatView.swift:106-123"]

