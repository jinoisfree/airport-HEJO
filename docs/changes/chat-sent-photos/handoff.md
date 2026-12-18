# 인계서 — 일반 채팅·관제실 보낸 사진 표시

- 작업 ID: 91be342d-54a7-40d0-97ab-b9e86d907c6a · 진행 방식: 병렬개발
- 기준 커밋(base_commit): `ca697dd` · 작업 폴더: worktree `hejo-worktrees/chat-photos-91be`, 브랜치 `hejo/chat-photos-91be`
- 승인: 계약 추가 사용자 승인 2026-12-18. 계획 검증 1차 BLOCKED에 대한 처분은 `plan-review.md`에 있다.
- **위험도: 고위험.** 개인 사진 원본을 HTTP로 내보내는 새 경로라서 공통 4절의 개인정보·권한에 해당한다.

## 1. 문제와 목표
- [확인] 보낸 사진은 `$HERMES_HOME/hejo_app/attachments/<id>`에 7일 동안 보관된다(attachments.py). 하지만 읽는 경로가 없다(api-contract.md:470·560·768-770). 그래서 말풍선은 아이콘과 이름 칩만 그린다(MessageAttachmentsView.swift:7-20).
- [확인] 일반 채팅·관제실·금융 창은 모두 `ChatView` → `MessageRow.userRow` → `MessageAttachmentsView`로 그린다(ChatView.swift:350-351, TerminalRootView.swift:123, FinanceWorkspace.swift:354).
- 목표: 내가 보낸 사진이 말풍선에 축소본으로 보이고, 누르면 크게 보인다. 바이트는 앱 메모리에만 둔다.
- 범위 밖: 직원이 만든 그림(`MEDIA:`)은 다루지 않는다(다른 작업). 헤드 저장소도 바꾸지 않는다.

## 2. 계약(공유 파일, 이 대화가 `contract:` 커밋으로 먼저 고정)
`GET /topics/{topic_id}/attachments/{attachment_id}` — 읽기 전용이다. 쿼리를 받으면 `400 invalid_request`. DB·파일·이벤트를 바꾸지 않는다.
- `200 {id, name, mime, size, data_base64}` — 같은 주제의 `kind: image` 첨부. 보관된 주제도 읽을 수 있다.
- `404 topic_not_found` — 없는 주제.
- `404 attachment_not_found`(`details.attachment_id`) — 없는 id, 다른 주제의 첨부, 만료(`created_at < now - ATTACHMENT_RETENTION_DAYS`, 정리 조건과 같다), 행은 있는데 파일이 없음, 링크이거나 일반 파일이 아님, 읽기 실패. 읽기 때문에 지우지 않는다.
- `400 invalid_request`(`details.field: "attachment_id"`) — `kind: file` 첨부.
- 인증은 다른 플러그인 경로와 같다(Hermes 웹앱 세션, 없으면 401).
- 바이트·경로는 로그·이벤트·다른 응답에 넣지 않는다.
- 문서 편집: 6절 경로 표, 첨부 절(:768 부근), 12절 오류 표 `attachment_not_found` 줄(원인 확장, 앱 처리 "사진을 불러오지 못했어요"), 예시 표.
- 예시 3개: `plugin/attachments-get-image-ok.json`, `attachments-get-not-found.json`, `attachments-get-not-image.json`(`topic_example_1`, `att_example_1`, 쿠키 `hermes_session_at=tok_example_1`).

## 3. 수락 기준(AC)
| AC | 내용 | 시험 |
| --- | --- | --- |
| AC-1 | GET이 계약대로 응답하고 주제 범위를 지킨다 | P1~P12, 예시 재생(플러그인·HejoCore) |
| AC-2 | 일반 주제 말풍선에 사진이 축소본으로 보인다(전송 직후와 다시 읽은 메시지 모두) | A5, A6, 수동 M1·M2 |
| AC-3 | 관제실(`kind: head`) 주제에서도 같다 | A7, 수동 M3 |
| AC-4 | 누르면 크게 보인다 | A8, 수동 M4 |
| AC-5 | 파일 첨부는 기존 칩이고, 읽기 실패는 "사진을 불러오지 못했어요"다 | A6, A9, 수동 M5 |
| AC-6 | 바이트는 앱 메모리에만 두고 디스크·로그에 없다. 연결이 바뀌면 버린다 | A1~A4, 통합 소스 검사 S1 |
| AC-7 | 개인정보 검사와 계약 정합 검사를 통과한다 | check-private(+self-test, --history), check-examples |

## 4. 시험 설계
### 4.1 플러그인(PLUG, `plugin/tests/test_attachment_image_read.py`, 임시 HERMES_HOME)
P1 정상: 200, 본문 바이트가 원본과 같다 · P2 다른 주제의 첨부: 404 attachment_not_found · P3 없는 주제: 404 topic_not_found · P4 `kind: file`: 400 invalid_request(field) · P5 쿼리가 붙으면 400 · P6 보관된 주제: 200 · P7 만료 경계: `created_at`이 cutoff와 같으면 200, 1초 이르면 404(가짜 시계) · P8 행은 있는데 파일이 없음: 404 · P9 파일 자리가 링크(같은 폴더 안 대상이어도): 404 · P10 파일 자리가 폴더: 404 · P11 GET 전후 첨부 파일 바이트·`attachments` 행·이벤트 seq가 모두 그대로다 · P12 인증 경계는 test_agent_avatar.py:283의 401 방식을 따르고, 로그 캡처에 base64·파일 경로·id가 없다.
`test_contract_examples.py`: 예시 수 +3, 경로 표 대조, 재생용 고정 자료(첨부 행·파일)를 넣는다.

### 4.2 HejoCore·앱(APP)
- HejoCore `AttachmentImageTests.swift`: 경로 인코딩·GET·base64 해석, 404·400 오류 매핑, base64가 깨졌으면 해석 오류. `ContractExampleTests.swift`에 예시 3개를 넣는다.
- 앱 `AttachmentPhotoStoreTests.swift`(가짜 `AttachmentPhotoSource`):
  - A1 같은 (topicID, attachmentID)는 한 번만 읽는다.
  - A2 `reset()` 뒤 그 전에 시작한 읽기가 늦게 끝나도 결과를 버리고, 사진이 다시 나타나지 않는다(세대 번호).
  - A3 16 MiB를 넘거나 풀 수 없는 바이트는 실패로 기억한다.
  - A4 개수 상한을 넘으면 오래된 것부터 버린다.
  - A5 일반 주제 `MessageRow`를 `NSHostingView`에 올리면 손쉬운 사용 트리에 `chat.attachment.photo` 요소(라벨 "보낸 사진 <이름>")가 생긴다. 전송 응답 메시지와 목록 메시지 각각으로 확인한다.
  - A6 사진과 파일이 섞이면 파일은 "첨부 파일 <이름>" 칩 그대로다.
  - A7 관제실 프로젝트 주제에서 A5와 같다.
  - A8 축소본을 누르는 동작이 `store.enlarged`를 그 키로 바꾸고, 팝오버가 그 상태에 묶인다.
  - A9 읽기 실패면 "사진을 불러오지 못했어요"가 보인다.
- 통합 소스 검사 S1(이 대화). 기존 기능은 지우지 않고, 파일 전체를 검사에서 빼지도 않는다.
  - (a) **새 파일**(`AttachmentPhotoStore.swift`, `AttachmentImage.swift`, 새로 쓴 `MessageAttachmentsView.swift`)에는 `FileManager`·`write(to:`·`Logger`·`os_log`·`print(`·`NSLog`·`UserDefaults`·`URLCache`가 0건이어야 한다(`rg`).
  - (b) **기존 파일**(`TerminalModel.swift`, `ChatView.swift`, `PluginClient.swift`)은 `git diff ca697dd -- <파일>`의 추가 줄(`^+`)만 같은 패턴으로 검사해 0건이어야 한다. 기존 `UserDefaults`(TerminalModel.swift:255·263 등)는 대상이 아니다.
  - (c) 자료 흐름 대조: `AttachmentImage.data`와 풀어 낸 `NSImage`·`CGImage`가 가는 곳은 `AttachmentPhotoStore`의 메모리 사전과 뷰뿐이어야 한다. `rg 'attachmentImage\(|\.data\b'`로 호출처를 열거해 다른 곳으로 가는지 확인한다.
  - (d) HejoCore 응답 처리는 기존 `HTTPTransport`의 ephemeral·`urlCache=nil`·`reloadIgnoringLocalCacheData`(HTTPTransport.swift:101-104)를 그대로 쓰고, 새 `URLSession`을 만들지 않음을 확인한다.

### 4.3 수동 점검표(증거 4, 사용자 실제 앱)
M1 일반 채팅에서 사진을 보내면 말풍선에 축소본이 보인다 · M2 주제를 다시 열어도 축소본이 보인다 · M3 관제실에서 M1·M2와 같다 · M4 축소본을 누르면 크게 보이고 바깥을 누르면 닫힌다 · M5 PDF는 칩, 7일이 지난 사진은 실패 문구가 보인다 · M6 `~/Library/Caches`와 앱 컨테이너에 사진 파일이 새로 생기지 않는다.

## 5. 롤백
- 조건: 다른 주제 사진이 보이거나, 개인 사진이 디스크·로그에 남거나, 채팅 표시가 깨질 때.
- 절차: `feat:` 커밋을 `git revert`하면 경로가 사라지고 앱은 이전의 칩 표시로 돌아간다. 계약이 필요 없으면 `contract:` 커밋도 되돌린다. 급할 때는 경로만 지워도 앱이 실패 문구로 안전하게 물러난다.
- 데이터: GET은 읽기 전용이고 스키마·파일 변경이 없다. 기존 첨부 원본과 DB는 그대로 남는다(P11로 확인).

## 6. 증거와 독립 검증
- 필요 수준: 플러그인 3(임시 HERMES_HOME, 실제 공개 라우터), 앱 2(가짜 읽기 원본), 실제 화면 4(수동 M1~M6).
- 보고할 때 구분할 것: P1~P11과 P12의 로그 검사는 실제 플러그인 라우터와 임시 첨부 파일로 확인한 증거 3이다. P12의 401은 시험용 gate 미들웨어와 ASGITransport로 확인한 증거 2(대역)다(test_agent_avatar.py:279-294와 같은 방식). Hermes 본체 인증 자체는 이 작업에서 검증하지 않는다[미실행].
- 이 대화가 도달할 예정인 수준은 3과 2다. 4는 사용자 점검이 있어야 한다.
- 고위험이므로 통합 뒤 구현에 참여하지 않은 모델에게 독립 검증을 요청한다. 독립 검증이나 수동 점검이 없으면 판정 상한은 **부분 완료**다.

## 7. 통합·커밋 절차(이 대화)
1. worktree에서 `git status --short`로 시작 상태를 확인한다. 허용하는 것은 미추적 `docs/changes/chat-sent-photos/handoff.md`·`plan-review.md` 두 개뿐이고, HEAD는 `ca697dd`이어야 한다.
2. 계약 파일을 고친다 → `check-private.sh` · `check-examples.py` → `contract:` 커밋. 이 커밋에는 `docs/api-contract.md`·`docs/api-examples/`만 스테이징한다(계획 문서 두 개는 `feat:` 커밋에 넣는다).
3. PLUG·APP 하위 에이전트를 동시에 실행한다.
4. 통합: `pytest plugin/tests`, HejoCore·HejoApp `swift test`, S1, `check-private.sh`(+`--self-test`), `check-examples.py`.
5. `git diff --cached --name-only`를 담당 파일 목록과 대조한 뒤 `feat:` 커밋 → `check-private.sh --history` → 푸시 승인 요청(브랜치 `hejo/chat-photos-91be`).

## 8. 금지
Hermes 본체 수정, 실제 `~/.hermes`·키체인 사용, 다른 작업의 스테이징된 변경 포함, 디스크 캐시, 경로 노출, `design-drafts/` 수정.

## 9. 갈래
병렬 갈래: 있음(2갈래, 선행 없음). PLUG(플러그인)와 APP(HejoCore+앱)는 계약 커밋 뒤 동시에 시작한다. HejoCore를 앱과 묶은 이유는 HejoCore를 따로 떼면 앱 갈래가 그 결과를 기다려야 하고, 같은 worktree에서 Swift 빌드가 엇갈리기 때문이다. 가장 긴 선행 사슬은 `contract → (PLUG ∥ APP) → 통합`이다.

## 10. 구현 결과(통합 기록)
- 커밋: `contract:` f04cb83, 그 위에 `feat:` 하나.
- 플러그인: `attachments.find_live`·`read_bytes`(O_NOFOLLOW, S_ISREG, size 일치, id 형식 제한), `Service.read_attachment_image`, `api.py` 경로(민감 경로 목록에 들어 있어 응답에 no-store가 붙고 예외 스택을 남기지 않음). 시험 15개(P1~P12+α).
- 앱: `AttachmentImage`, `PluginClient.attachmentImage`, `AttachmentPhotoStore`(메모리 전용, 1280px, 64개, 세대 번호), `MessagePhotoTile`(220×160, 팝오버 640, 실패 문구).
- 검사: 플러그인 pytest 3187 통과(2개는 원래부터 건너뜀), HejoCore 303 통과. HejoApp은 직렬 실행(`--no-parallel`) 1723 통과.
  - HejoApp 병렬 실행은 실패한다. 기준 커밋 `ca697dd`도 같은 부하(평균 약 25)에서 병렬 실행이 실패해 이 변경과는 따로인 문제로 보았다.
  - 로그 위치: 이 대화의 임시 폴더 `chatphotos-logs`.
- 남은 것: A8의 실제 클릭(AXPress)은 자기 프로세스 제약으로 자동 시험이 안 된다. 수동 M4에서 확인한다. 수동 M1~M6과 독립 검증은 아직 하지 않았다(판정 상한: 부분 완료).

## 11. 독립 검증과 보완
- 구현에 참여하지 않은 모델(Fable)이 검증했다. 판정은 조건부 통과이고 차단 결함은 없었다.
  - Hermes 인증은 소스로만 확인했다(실행하지 않음): `/api/plugins/hejo_app/...`는 공개 경로가 아니라서 세션 인증이 필요하다.
- 사용자 결정에 따라 지적 셋을 고쳤다.
  - (1) 실패 구분: 없음(404)·사진 아님(400)·풀 수 없음만 실패로 고정한다. 시간 초과 같은 잠시 실패는 그 사진이 다시 보이거나 눌리면 다시 읽는다.
  - (2) 메모리 상한: 그림 바이트 합을 64 MiB까지만 둔다. 풀기 전 원본 한 변 상한도 8192로 낮췄다.
  - (3) 버리는 순서: 가장 오래 안 쓴 것부터 버린다. 버린 사진은 `loadID`가 바뀌어 화면이 다시 읽는다.
  - 시험 A4·A4+·A4++·A10을 추가하거나 바꿨다.
- 남은 것: 수동 점검 M1~M6(실제 클릭 M4, 디스크 M6 포함). 같은 사진의 팝오버가 두 창에서 함께 열릴 수 있다는 지적(하)은 그대로 두었다.
