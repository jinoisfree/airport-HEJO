# 웹앱 화면: 설정 창, 날짜·시각, 사진 결과물, 새 글 단추 — 설계 인계 (3판)

줄 번호는 모두 기준 커밋의 것이다. `W/` = `plugin/dashboard/webapp/`, `T/` = `plugin/tests/`.
3판에서 바뀐 것: 계획 검증 1차의 지적을 반영했다(`plan-review.md`). 8절을 AC와 시험의 대응표로 다시 썼다. 갈래와 담당 파일은 2판과 같다.

## 0. 기준
- base_commit: 원격 main `97b0c4f813fc97de801607051869139762fb7987`(0.8.18). 브랜치 `hejo/webapp-screens`.
- 작성 2026-12-27. 상태: 계획. 제품 코드는 바꾸지 않았다. 운영 모드: 병렬개발(이 대화가 갈래를 배정하고 통합·점검·커밋한다).
- 사용자 결정(2026-12-27)
  - 모델·추론·허용 정도를 한 창에 모은 시안 C로 만든다.
  - 새 글 ＋는 서랍 오른쪽 아래의 큰 동그란 단추로 옮긴다. 대화 화면에는 두지 않는다.
  - PNG·JPG 결과물을 웹앱 안에서 보이도록 계약 문장을 바꾼다.
  - 웹앱 화면을 먼저 만든다. 최신 따라가기·백업·알림·연결은 오류 정리(`tool-failures`)가 합쳐진 뒤에 한다.

## 1. 공식 문서와 시안
- `docs/api-contract.md` 1.13절(웹앱 규칙), 6절 `/topics/{topic_id}/agents/{profile}/settings`. 시험 방법은 `plugin/README.md` 108행과 `scripts/webapp/README.md`.
- 시안은 저장소 밖에 있다. 설정 창: `~/hejo-drafts/webapp-reasoning-v1/`의 `c-iphone.png`, `c-settings-sheet.png`, `c-light-chip-small.png`. 새 글 단추: `~/hejo-drafts/webapp-new-button-v1/new-button.png`. 각 폴더의 `code/`에 시안 코드가 있다. 모양의 기준으로만 쓰고, 다른 점은 7절을 따른다.
- 시안의 대화 화면에는 REQ-2가 없다. 날짜 줄과 시각은 시안과 견주지 않는다.

## 2. 요구와 수락 기준

**REQ-1 설정 창**
- AC-1.1 입력창 아래 칩은 `모델 · 추론`이다. 예: `Opus 5.6 · High`. 직원 기본값이면 `(기본)`을 빼고 값만, Hermes 기본이면 `추론 기본`이라고 쓴다. 모델이나 추론이 저장만 되고 적용되지 않았으면(`applied: false`) 추론 자리에 `미적용`이라고 쓴다(`Opus 5.6 · 미적용`). 칩의 `aria-label`에는 모델·추론·허용의 지금 값이 모두 있고, 적용되지 않은 값에는 `(미적용)`이 붙는다.
- AC-1.2 칩을 누르면 아래에서 `<직원 이름> 설정` 창이 올라온다. 위에서부터 모델 줄, 추론 막대, 허용 정도 네 줄, `이 대화에서 이 직원에게만 적용돼요.`가 있다.
- AC-1.3 모델 줄을 누르면 같은 창이 모델 목록(검색 포함)으로 바뀌고, 그때마다 목록을 새로 읽는다. 고르거나 `뒤로`를 누르면 설정으로 돌아온다. 창은 닫히지 않고 높이도 줄지 않는다. 초점은 목록이면 `뒤로`로, 돌아오면 모델 줄로 옮긴다(검색칸에 주면 키보드가 열린다). Esc는 창을 닫는다.
- AC-1.4 추론 막대는 Low·Medium·High·Max 네 단계다. 밀거나 누르면 손을 뗀 자리의 값이 한 번 저장된다. 이미 그 값이면 보내지 않는다. 값이 없을 때 Low를 눌러도, 다른 단계까지 갔다가 Low로 돌아와 떼도 Low가 저장된다. 세로로 밀어 창을 스크롤한 것은 저장하지 않고 막대가 원래 값으로 돌아간다. **누르고 있는 동안에는 서버에서 온 값이 막대를 움직이지 않는다.** 화살표 키는 고른 값에서, 없으면 직원 기본값에서 한 칸 옮긴 값을 저장한다. 더 갈 곳이 없으면 그 끝 값이다(기본이 Low일 때 왼쪽은 Low). 기본값이 네 단계 밖이면 어느 화살표든 Low부터다. Home은 Low, End는 Max다. 이미 고른 값과 같으면 보내지 않는다.
- AC-1.5 고른 값이 없으면 막대는 회색이고 `High (기본)`처럼 직원 기본값을 보인다. 기본값이 네 단계 밖이면 손잡이 없이 글로만 보인다(`Extra High (기본)`, `추론 끔 (기본)`, `Hermes 기본`).
- AC-1.6 고른 값이 있을 때만 `직원 기본값으로`가 보이고, 누르면 `{"reasoning": null}`을 저장하고 초점은 막대로 간다. 누르는 자리는 44px이다.
- AC-1.7 허용 정도를 누르면 창을 닫지 않고 저장한다. Bypass는 지금처럼 `Bypass로 바꿀까요?`에서 `바꾸기`를 눌러야만 저장된다. 허용 값을 아직 모르면 네 줄이 막힌다. **저장됐지만 적용되지 않은 값(`applied: false`, 지금 Accept edits와 Plan)은 고른 줄 이름 뒤에 `(미적용)`을 붙인다.** 추론 값과 모델 줄도 같다.
- AC-1.8 저장에 실패하면 창 안과 입력창 위에 이유가 보이고 막대와 체크가 서버 값으로 돌아간다. 답하는 중에 바꾸면 `다음 답부터 적용돼요`가 두 곳에 보인다. 창의 안내 칸은 글이 없어도 두 줄 높이를 차지하고, 오류가 있으면 오류만 보인다. 안내가 나타나도 막대와 허용 줄의 자리는 바뀌지 않는다.
- AC-1.9 ＋ 목록에는 `파일 첨부`와 `지난 글 불러오기`만 있다. `/추론`과 `/권한`은 이 창을, `/모델`은 이 창의 모델 목록을 연다.
- AC-1.10 폭 320에서 모델 이름이 길고 보내기와 정지 단추가 함께 있어도 가로로 넘치지 않는다. 모델 이름만 줄고 추론 글자는 `Extra High`와 `미적용`까지 잘리지 않는다. 넓은 화면에서 창 내용은 가운데 560px까지만 넓어진다.
- AC-1.11 모델을 직접 골랐거나 이름이 길어도 목록의 줄이 창보다 넓지 않고 체크가 잘리지 않는다. 긴 이름은 말줄임으로 줄어든다. 설정 창의 모델 줄도 같다. 지금은 모델을 직접 고르면 되돌리기 줄이 길어 내용 328px, 보이는 폭 318px이 된다.
- AC-1.12 이 창의 되돌리기 문구는 추론과 모델 목록 모두 `직원 기본값으로`다.

**REQ-2 날짜와 시각**
- AC-2.1 날짜가 바뀌는 첫 글 앞에 `12월 26일 토요일` 줄이 하나 있다. 올해가 아니면 `2025년 12월 26일 금요일`이다. `오늘`·`어제`는 쓰지 않는다.
- AC-2.2 내 글 아래 줄은 `14:02 · ○○에게 전달됨 · 읽음`이다. 받는 직원을 적지 않는 대화(직원이 한 명)는 `14:02 · 읽음`, 아직 읽지 않았으면 `14:02`만 보이고 읽음 자리는 비워 둔다. 음성으로 보낸 글은 `음성` 표시 다음에 온다. 읽음이 나중에 나타나도 높이가 같다. 직원 글의 시각은 그대로다.
- AC-2.3 보이는 글(조용한 답 제외)의 날짜가 **지금까지의 가장 늦은 날짜보다 클 때만** 줄을 넣는다. 끼워 넣은 글 때문에 뒤의 답이 앞 날짜를 가져도 줄이 두 번 나오지 않는다.
- AC-2.4 이전 글을 불러와 같은 날의 글이 위에 붙으면 줄이 그날 첫 글 앞으로 옮겨 간다. 보던 글의 화면 위치는 1px 넘게 움직이지 않는다. 손을 대거나 미끄러지는 중에 이전 글이 와도 `scrollTop`을 고치지 않는다.
- AC-2.5 시각을 읽을 수 없는 글에는 날짜 줄과 시각을 붙이지 않고 글은 지금 모양 그대로 보인다.

**REQ-3 사진 결과물**
- AC-3.1 PNG·JPG 파일 결과물을 열면 `원본 저장` 아래에 사진이 보인다. 두 손가락으로 확대하고 한 손가락으로 옮긴다. 세로로 긴 사진도 화면 안에 모두 들어온다.
- AC-3.2 연결이 끊기면 이유와 `다시 불러오기`가 보인다. 깨진 파일이면 `사진을 열 수 없어요`와 `원본 저장` 안내만 보인다.
- AC-3.3 5,000만 화소를 넘으면 풀지 않고 가로·세로 크기와 `원본 저장`을 안내한다. 크기는 파일 머리에서 먼저 읽는다.
- AC-3.4 불러오는 중에 닫거나 다른 결과물을 열면 늦게 온 사진이 나타나지 않는다. 사진을 연 채 `원본 저장`을 눌러도 사진이 그대로다.
- AC-3.5 SVG·웹페이지·PDF·표·글은 지금과 똑같이 보인다. 사진은 canvas에만 그리고 CSP를 바꾸지 않는다.
- AC-3.6 채팅 사진은 지금과 같다. 같은 사진을 닫았다 다시 열어도 보인다.

**REQ-4 새 글 단추**
- AC-4.1 왼쪽·오른쪽 서랍 모두 오른쪽 아래에 지름 56px의 노란 동그란 ＋가 떠 있다. 두 서랍 모두 단추의 오른쪽 끝은 서랍 오른쪽 끝에서 16px 안쪽이다(오른쪽 서랍은 노치 여백을 더 뺀다). 왼쪽 서랍은 아래 줄(연결·알림·계정)의 14px 위, 오른쪽 서랍은 아래 안전 여백(홈 막대)보다 위다. 위쪽의 작은 ＋는 없어지고 검색칸이 그 폭까지 넓어진다.
- AC-4.2 목록을 끝까지 내리면 마지막 줄이 단추에 가리지 않는다.
- AC-4.3 누르면 지금처럼 보고 있는 프로젝트(처음 화면이면 지금 대화의 프로젝트)에 새 주제 창이 열린다. 창의 `무엇을 할까요?` 아래에 그 프로젝트 이름이 보인다. `/새주제`로 열어도 같다. 프로젝트가 없으면 이름 줄이 없다.
- AC-4.4 검색어를 넣은 동안에는 단추가 없다. 검색은 모든 프로젝트의 결과라 어디에 만들지 알 수 없다.
- AC-4.5 단추 위에서 옆으로 밀면 서랍이 닫히고 새 주제 창은 열리지 않는다. 길게 눌러도 다른 줄의 메뉴가 열리지 않는다.
- AC-4.6 폭 320과 가로로 눕힌 화면에서도 단추가 서랍 안에 있고 아래 줄이나 노치와 겹치지 않는다.

## 3. 유지할 계약
API 경로·필드·오류·예시 파일, 저장 요청의 모양(바꾼 항목 하나만 보냄), CSP(`script-src 'self'`), 브라우저 저장 금지(1.13절 4번), 채팅 사진의 확대·오류·다시 불러오기 문구.

계약 변경은 한 곳이다(사용자 승인됨). 구현 전에 이 계획 문서와 따로 `contract:` 커밋으로 먼저 넣는다.
- 1.13절 6번 마지막 문장. 전: `아티팩트의 웹페이지와 그림도 실행하거나 그리지 않고 원문으로 보인다.`
- 후: `아티팩트의 웹페이지와 SVG 그림도 실행하거나 그리지 않고 원문으로 보인다. PNG·JPG 파일 결과물은 canvas에만 그린다.`
- 같은 커밋에서 15절 끝에 `웹앱의 사진 결과물(2026-12-27 승인)` 한 줄을 더한다. 경로·필드·이벤트·오류 코드·예시 파일은 그대로라고 적는다. 2766행의 옛 기록은 고치지 않는다.

## 4. 책임과 흐름
**설정 창.** `W/js/views/settings.js`의 `buildAgent` 하나가 그린다. 값 해석(`currentChoice`)과 저장(`createSettings().save`, Bypass 확인 포함)은 `W/js/settings.js` 그대로다. 창 이름은 `agent`이고 `arg.page === 'models'`면 모델 목록부터 연다.

**날짜 줄.** `W/js/views/chat.js`의 순수 함수 `dayStarts(messages)`, `dayLabel(date, now)`. `mountChat`이 `deps.now()`를 넘긴다. 계산은 불러온 글 전체가 아니라 **지금 그린 글**(`range`)로 한다.
- 줄은 글 노드 밖의 별도 노드(`.chat-day`, `role="separator"`)다. 글 노드 안에 넣으면 이전 글을 불러올 때 높이가 바뀌어 보던 자리가 밀린다. `shown`·`entries`에 넣지 않는다.
- 노드는 날짜별로 다시 쓴다. 쓰지 않을 것은 글을 맞추기 전에 지우고, 나머지는 그날 첫 글 바로 앞에서 **글과 같은 `cursor`로** 차례로 맞춘다. 나중에 따로 끼우면 답이 갱신될 때마다 모든 글 노드가 다시 끼워진다.
- 그린 글로 계산하므로 받아 두고 아직 붙이지 않은 앞의 글은 날짜 줄을 바꾸지 않는다. 앞의 글을 붙이는 프레임에 줄도 함께 옮겨 간다. 불러온 글 전체로 계산하면 미끄러지는 중에 줄이 먼저 빠져 `scrollTop`이 30px 바뀐다(시제품에서 확인, 175행 주석이 피하려는 일이다).
- 모양: 가운데 정렬, 11.5px/16px, 굵기 600, 색 `var(--dim)`, 양옆 선 없음. 위아래 간격은 목록의 14px 그대로. 첫 날짜 줄에 위 여백을 따로 주지 않는다(머리 아래 13px 유지).
- 내 글의 시각: `chatrow.js`의 `drawReceipt`에 넘기는 글을 `[시각, 전달 글].filter(Boolean).join(' · ')`로 만든다. 이 함수와 그 호출만 고친다. 시각은 직원 글처럼 `shortTime(created_at, new Date(created_at))`로 만든다. 지금 시각을 넘기면 지난 글에 날짜가 겹쳐 붙는다.

**사진.**
- `content.file.mime`이 `image/png`·`image/jpeg`일 때만 사진으로 본다. `createAttach`에 `fileImage({ id, version, mime })`를 더해 그 안에서 `session.request(() => api.artifactFile(id, version))`로 받아 크기를 확인하고 기존 `decodeNext(shrink(…))`로 푼다. 크기를 읽는 함수만 `attach.js`에서 따로 내보낸다. JPEG는 구간의 길이를 따라 건너뛰며 C4·C8·CC를 뺀 C0~CF에서 크기를 읽는다(점진식 JPG와 EXIF 안의 작은 사진 때문이다). 크기를 읽지 못하면 풀지 않고 깨진 파일로 본다. 화소 한도는 `attach.js`의 새 상수 하나다(근거는 7절). `mountArtifact`는 `deps`에서 `attach`만 더 꺼내 쓴다. `session.readArtifactFile`은 저장 단추만 쓴다.
- `attachments.js`에서 `createPhotoStage({ load, label, explain, ownsBitmap })`를 떼어 채팅 사진과 함께 쓴다. `explain`은 오류를 제목과 설명으로 바꾸며 기본값은 지금의 채팅 문구다. 결과물은 깨진 파일과 너무 큰 사진(`kind: invalid`인 새 코드 둘, 뒤의 것은 `width`·`height`를 붙임)만 자기 문구로 바꾼다.
- `ownsBitmap`은 결과물만 켠다. 켜졌을 때만 비트맵을 그린 뒤나 늦게 와서 버릴 때 `close`하고, 정리할 때 canvas를 0으로 한다. 채팅 사진의 비트맵은 캐시 것이라 닫으면 다시 열 때 실패한다.
- `artifact.js`의 `discard()`는 `원본 저장`도 부른다. 저장은 앞의 임시 주소만 버리게 하고, 사진 정리는 보기를 닫거나 바꿀 때만 한다.
- `artifact.css`에서 사진이 있는 `.artifact-body`를 세로 flex로 두고 그 안의 `.attach-stage`는 `flex: 1 1 0`, `min-height: 0`, `height: auto`, `margin: 0 -12px`로 한다. `attachments.css`의 채팅 규칙은 그대로 둔다(그대로 쓰면 아래 40여 px이 화면 밖으로 나간다).

**새 글 단추.** `W/js/views/drawer.js`의 `create` 하나를 옮긴다. 자리는 `.drawer-scroll`과 `.drawer-foot` 사이의 높이 0인 칸(`.drawer-seat`)이다. 아래 줄의 높이가 바뀌면 단추도 함께 올라간다. `target()`은 검색 중에 부를 일이 없어 `inProject ?? state.projectId`로 줄인다. 프로젝트 이름 줄은 `W/js/views/newtopic.js`가 그린다.

## 5. 기존 경로
| 경로 | 처리 |
|---|---|
| 창 `model`·`reasoning`·`permission` | 교체: `agent` 하나(`kind: 'sheet'`). `context` 창은 유지 |
| ＋ 목록의 추론·허용 줄, `mountSettingChips`의 `items`와 `opener` | 제거. `W/js/views/composer.js` 608행의 `append`도 제거 |
| `buildChoices`, `currentText` | 부르는 곳이 없어지면 제거 |
| `buildModels`, `modelRows`, `permissionRows`, `save`, Bypass 확인 | 유지 |
| `reasoningRows`의 되돌리기 줄 | 막대 아래 단추로 교체. 단계 표(값·설명)는 한 곳에 둔다 |
| 사진 파일의 `미리 볼 수 없는 파일이에요` | 교체(사진만). 그 밖의 파일은 유지 |
| `artifact.js` 2행 주석 | 새 계약 문장에 맞춘다 |
| 서랍 위쪽의 작은 ＋, `.drawer-tools` | 제거. 단추는 한 곳에만 둔다 |
| `W/js/settings.js`의 `프로필 기본으로 되돌리기` | `직원 기본값으로`로 교체. 맥 앱의 문구는 그대로 둔다 |
| `views/settings.js`·`settings.css`의 `맥과 같다`는 주석 | 맥과 달라진 설정 창에 맞게 고친다. 여전히 맥과 같은 사용량 원의 설명은 둔다 |

## 6. 위험도
일반. 데이터·서버·저장 형식은 바뀌지 않는다. 허용 정도는 권한 항목이지만 이번에는 줄이 놓이는 화면만 바뀐다. 저장하는 길(`W/js/settings.js`의 `save`·`drain`과 Bypass 확인 글 `BYPASS`)과 서버의 판정은 고치지 않는다. A1이 이 부분을 고쳐야 하면 멈추고 보고하며, 그때는 고위험으로 다시 정한다.

- 가장 조심할 곳: AC-1.4(다른 값 저장), AC-1.7(허용 정도가 더 쉽게 눌리는 자리로 나온다), AC-2.4(읽던 자리).
- 되돌리는 단위는 계약 커밋과 구현 커밋 전체다. 갈래 하나만 되돌리면 시험이 깨진다. A2·A4 때문에 바뀌는 시험 줄과 testids를 A1이 함께 고치기 때문이다. 전체를 되돌리면 이전 화면으로 돌아가고 저장된 값은 그대로다.
- 필요한 증거 수준: 2(대역 서버와 시험용 브라우저). 실제 아이폰 확인은 10절에 따로 둔다.

## 7. 구현할 때 지킬 것
변경 성격은 의미 변경(화면)이다. 시안 코드는 대역 서버와 시험용 Chromium에서 돌렸고 실제 아이폰에서는 확인하지 않았다.

- **막대의 누름은 막대가 직접 받는다.** `input type=range`는 `pointer-events: none`으로 두고 키보드와 화면 읽기에만 쓴다. 손가락과 마우스는 바깥 상자의 `pointerdown`·`move`·`up`·`cancel`(`setPointerCapture`, `touch-action: pan-y`)에서 `clientX`로 단계를 계산한다. 저장은 `pointerup`에서만 한다. 브라우저의 range에 맡기면 같은 값에서 `change`가 오지 않고, 세로로 밀어도 취소 뒤 `change`가 와서 저장된다(Chromium 확인). 이 방식은 시안에서 여덟 상황(네 단계 누름, 갔다가 돌아옴, 미는 중 다른 값 도착, 세로 스크롤, 화살표)을 통과했다(`code/test_mocke.py`). 다만 그 시험의 `online` 이벤트로는 다른 값이 실제로 도착하지 않았다. `server.cut_streams()`로 도착하게 다시 재어, 막대가 Max 그대로이고 Max만 한 번 저장되는 것과 보호(`held`)를 빼면 막대가 Medium으로 튀는 것을 확인했다(`code/test_mockg.py`). 새 시험은 뒤의 방법을 쓴다.
- **화살표·Home·End도 막대가 직접 받는다**(`keydown`에서 `preventDefault`). range에 맡기면 값이 없을 때 이미 서 있는 자리의 값은 고를 수 없다. range의 `change`는 화면 읽기의 값 조절용으로만 남긴다. 시안에서 AC-1.4의 열한 경우를 통과했다(`code/test_mockf.py`).
- 고른 값이 있는지는 화면 상태가 아니라 `store.get()`의 설정 값으로 본다. 화면은 다음 프레임에 그려지므로 그려 둔 값과 견주면 두 번 저장된다.
- 모델 목록으로 바꿀 때 지금 높이를 `flex-basis`로 잡는다. 시안처럼 `min-height`로 잡으면 키보드가 열릴 때 창이 줄지 못해 아래 모델에 닿을 수 없다. `/모델`로 바로 열 때는 잡지 않는다.
- 칩의 이름과 추론을 다른 요소로 나누고 가운뎃점은 이름 쪽에 붙인다. 이름만 줄어든다. 시안은 한 덩어리라 추론이 먼저 잘린다.
- 시안에 없는 것: 날짜 줄과 내 글 시각, `(미적용)`, 두 줄 안내 칸, 초점 옮기기, 44px `직원 기본값으로`, 560px 제한. 2절을 따른다.
- AC-1.11은 두 가지를 함께 고쳐야 풀린다. `.setting-rows`에 `grid-template-columns: minmax(0, 1fr)`, `.setting-row > .setting-name`에 `flex: 0 1 auto; min-width: 0`. 앞의 것만 고치면 이름이 긴 모델에서 체크가 47px 밖으로 나간다(폭 320·393에서 잼).
- 5,000만 화소 한도의 근거: 아이폰의 4,800만 화소 사진(8064×6048, 4,877만)은 열려야 한다. 채팅 사진은 지금도 한도 없이 같은 길(`decodeNext`와 `shrink`)로 푼다. 푸는 동안 약 200MB를 쓰지만 한 번에 한 장이고, 2048로 줄인 뒤 원본은 바로 닫는다. 한도는 16MiB 안에 수억 화소를 담은 파일을 막는 것이다. 같은 파일의 `CANVAS_AREA`(1,678만)는 canvas에 그리는 넓이의 한도라 원본에는 쓰지 않는다. 줄인 그림은 최대 419만 화소로 그 안이다.
- 카드·막대 색은 알림 창(`notify.css`)과 같은 값(`--field`, `--ok`, `--track`)을 쓴다.

## 8. 수락 시험
기대값의 근거는 2절과 시안이고, 구현의 함수로 기대값을 만들지 않는다. 자동으로 볼 수 없는 것은 10절에 있다.

**8.1 AC와 시험.** `설정`=`T/webapp/settings.test.mjs`, `명령`=`T/webapp/commands.test.mjs`, `입력창`=`T/webapp/composer.test.mjs`, `화면`=`T/test_webapp_light.py`, `대화`=`T/webapp/chat.test.mjs`, `말풍선`=`T/webapp/chatrow.test.mjs`, `날짜`=`T/test_webapp_days.py`, `첨부`=`T/webapp/attach.test.mjs`, `사진`=`T/test_webapp_photo.py`, `서랍`=`T/webapp/drawer.test.mjs`, `새 글`=`T/webapp/newtopic.test.mjs`, `단추`=`T/test_webapp_newbutton.py`.

| AC | 시험 | 보는 것 |
|---|---|---|
| 1.1 | 설정, 화면 | 칩 글자 `Opus 5.6 · High`(직접 고른 값과 직원 기본값 모두. `(기본)`이 없음)·`… · 추론 기본`·`… · 미적용`(모델만, 추론만 `applied: false`인 두 경우). Plan을 고르면 칩의 추론 글자는 그대로이고 `aria-label`에 `Plan (미적용)`. `aria-label`에 모델·추론·허용의 값 셋이 모두 있고, 추론이 `applied: false`면 그 값에도 `(미적용)` |
| 1.2 | 화면 | 제목이 `<직원 이름> 설정`. 네 부분의 위아래 순서와 안내 문장. 직원이 둘인 대화에서 저장 경로가 연 직원의 것 |
| 1.3 | 화면 | 모델 줄을 두 번 열면 모델 목록 GET이 한 번씩 더 감. 목록일 때 창 높이가 바꾸기 전보다 줄지 않음(검색으로 한 줄만 남아도). 초점은 목록에서 `agent-back`, 돌아오면 `agent-model`. 모델을 고르면 PUT 한 번이고 창은 열린 채 설정으로 돌아옴. 목록에서도, 되돌아온 뒤에도 Esc 한 번에 닫힘. 보이는 높이 852에서 목록을 연 뒤 480으로 줄이고 `.sheet-body`를 끝까지 내리면 마지막 모델 줄의 아래 끝이 보이는 높이 안에 있음을 먼저 보고, 그 뒤에 누름(`page.tap`은 사람이 닿을 수 없는 줄도 끌어와 누르고, 처음부터 480이면 틀린 구현과 구별되지 않는다). `/모델`로 바로 연 목록에서 `뒤로`가 설정으로 감 |
| 1.4 | 화면 | 7절의 여덟 상황에서 PUT의 본문과 횟수. 다른 값의 도착은 막대를 Max까지 민 채 서버 값을 Medium으로 바꾸고 `server.cut_streams()`로 다시 읽게 해, 칩이 Medium이 된 것을 먼저 보고 막대와 값 글자가 Max 그대로인지 본다. 기본이 High이고 고른 값이 없을 때 High를 누르면 PUT 한 번, High를 고른 상태에서 High를 누르면 0번. 키: 기본이 High일 때 ←는 Medium, →는 Max, Home은 Low, End는 Max. 기본이 Low일 때 ←는 Low, Max일 때 →는 Max. 기본이 네 단계 밖이거나 없으면 ←와 → 모두 Low. Low를 고른 상태의 ←는 PUT 0번. 고른 Low에서 →를 빠르게 세 번 누르면 마지막 PUT이 Max. 세로로 민 뒤 창이 스크롤됐고 막대는 원래 값 |
| 1.5 | 설정, 화면 | 기본 `high`면 `High (기본)`과 회색 막대. `xhigh`·`none`·없음이면 손잡이가 보이지 않고 글자가 2절과 같음. 손잡이는 상태 이름이나 계산된 스타일로 판정하지 않고, 막대를 캡처해 손잡이 자리의 색이 막대 바탕색인지 본다(따로 만든 요소로 그렸으면 그 요소가 보이지 않는지) |
| 1.6 | 화면 | 값이 없으면 단추가 보이지 않고 눌리지 않음. 누르면 PUT 본문이 정확히 `{"reasoning": null}`, 초점은 막대, 누르는 높이 43.5px 이상 |
| 1.7 | 화면 | Ask·Accept edits·Plan은 누르면 한 번 저장되고 창은 열린 채. Bypass는 `취소`면 PUT 0번, `바꾸기`면 한 번. 설정을 읽기 전에는 네 줄이 막힘. Plan을 고르면 그 줄에만 `(미적용)`. 추론·모델이 `applied: false`인 응답에서도 창에 `(미적용)` |
| 1.8 | 화면 | PUT이 실패하면 창 안과 입력창 위에 이유가 있고 막대와 체크가 서버 값. 답하는 중에 바꾸면 두 곳에 `다음 답부터 적용돼요`. 안내와 오류가 나타나기 전후로 막대와 `permission-option` 넷의 `top`이 같음(폭 393·320). 둘 다 있으면 오류만 |
| 1.9 | 입력창, 명령, 화면 | ＋ 목록의 줄이 정확히 두 개. `/추론`·`/권한`은 설정, `/모델`은 목록이 보임 |
| 1.10 | 화면 | 폭 320, 긴 모델 이름, 보내기와 정지가 함께일 때 추론 글자 `High`·`Medium`·`추론 기본`·`Extra High`·`미적용`의 왼쪽·오른쪽 끝(`getBoundingClientRect`)이 칩 안이고 사용량 원의 왼쪽이며, 글자 자신도 `scrollWidth ≤ clientWidth`. 뒤의 것만 보면 글자가 통째로 화면 밖에 있어도 통과한다. 폭 1024에서 설정과 모델 목록 둘 다 내용이 560px 이하이고 좌우 여백이 같음 |
| 1.11 | 화면 | **모델을 직접 고른 상태에서** 이름이 짧을 때와 길 때(줄에 다 들어가지 않는 50자 이상), 폭 320·393에서 `.sheet-body`의 `scrollWidth ≤ clientWidth`, 보이는 모든 체크의 오른쪽 끝이 `.setting-rows`의 오른쪽 끝 안. 고르지 않은 상태로 재면 고치지 않아도 통과하므로 쓰지 않는다. 설정 창의 모델 줄은 카드가 넘침을 가리므로 `agent-model`의 `scrollWidth ≤ clientWidth`와 오른쪽 화살표의 끝이 그 줄 안인지로 잰다 |
| 1.12 | 설정, 화면 | 두 곳의 글자가 `직원 기본값으로` |
| 2.1, 2.3 | 대화(`docs/chat-day-cases.json`) | 순수 함수를 직접 부르지 않고 `mountChat`이 그린 `.chat-list`의 차례(날짜 줄의 글자와 바로 뒤 글)로 견준다. 조용한 답은 그리기 전에 걸러지므로 함수에 바로 넣으면 맞는 구현도 실패한다. 사례: 보통, 오늘과 어제, 끼워 넣은 글, 조용한 답만 있는 날, 해가 바뀜, 서울과 UTC에서 날짜가 갈리는 시각. 줄이 놓이는 글과 글자. 기대값은 달력에서 손으로 정한다(2026-12-26은 토요일). 사례마다 `tz`와 지금 시각을 적고, 시험이 `deps.now`와 `process.env.TZ`를 바꿔 가며 돌린 뒤 되돌린다(Node 26에서 한 프로세스 안에 바뀌는 것을 확인) |
| 2.2 | 말풍선, 날짜 | 파일 머리에서 시간대를 `Asia/Seoul`로 고정하고 `14:02 · …에게 전달됨 · 읽음`을 글자 그대로 견준다. 지금 시각이 글보다 하루 뒤여도 같다. 직원 한 명(`14:02 · 읽음`), 음성. 읽지 않음은 빈자리(`chatrow-unread`)를 뺀 글자가 `14:02`이고 `message-read`가 없음. 읽음이 나타나기 전후 내 글의 높이가 같음(날짜). 직원 글의 시각은 기존 시험이 그대로 통과 |
| 2.4 | 대화, 날짜 | 스크롤 직후 **지금 첫 글과 같은 날의** 이전 글이 와도 `scrollTop`과 날짜 줄이 그대로(다른 날의 글이면 틀린 계산도 통과한다). 내용만 바뀐 갱신에서 목록의 `insertBefore`가 0번. 이전 글을 붙이기 전후 보던 글의 `top` 차이가 1px 이하이고, 붙은 뒤 날짜 줄이 그날 첫 글 앞에 하나. `날짜`는 글의 `created_at`을 DB에서 직접 정하고 시간대를 `Emulation.setTimezoneOverride`로 고정한다. 줄의 수·자리·높이만 보고 글자는 `대화`에서만 견준다(자정이나 해가 바뀐 뒤에 돌려도 같아야 한다) |
| 2.5 | 대화, 말풍선 | 시각이 비었거나 읽을 수 없는 글: 날짜 줄 없음, 내 글 아래는 지금 모양 |
| 3.1 | 사진 | 진짜 PNG·JPG의 canvas 크기와 한가운데 색(JPG는 채널마다 차이 3 이하). 확대와 옮기기는 화면보다 넓은 1200×800으로 한다(칸보다 작으면 옮기지 않는 것이 지금 규칙이다). 두 손가락을 벌리면 `transform`의 배율이 커지고, 이어서 한 손가락으로 옮기면 자리가 바뀜. 세로로 긴 사진에서 `artifact-body`의 `scrollHeight`가 `clientHeight`와 같고 canvas가 그 안. JPG는 시험 브라우저의 `canvas.toDataURL('image/jpeg')`로 만든다(새 의존성 없음) |
| 3.2 | 사진, `T/test_webapp_browser.py` 730행 | 연결이 끊기면 이유와 `다시 불러오기`, 다시 이어 누르면 사진. 크기는 60×40으로 읽히지만 그림 내용이 깨진 PNG와 서명만 맞는 PNG(730행) 모두 `사진을 열 수 없어요`이고 `다시 불러오기`가 없음 |
| 3.3 | 첨부, 사진 | 첨부: PNG와 JPEG 셋(기본형 FFC0, 점진식 FFC2, 앞의 EXIF 안에 다른 크기의 JPEG가 든 것)의 가로·세로, 잘린 파일, 0 크기, 한도 바로 아래와 위. 사진: 머리에 9000×6000이라고 적힌 PNG를 열면 `9000`과 `6000`, `원본 저장` 안내가 보이고, `image/png`·`image/jpeg`인 Blob으로 `createImageBitmap`이 불리지 않음(관제실이 `image/webp`로 같은 함수를 부르므로 횟수로 재지 않는다) |
| 3.4 | 첨부, 사진 | 결과물 사진을 그린 뒤와 늦게 온 사진을 버린 뒤 닫지 않은 비트맵이 0개. 응답을 붙잡고 닫거나 다른 결과물을 연 뒤 풀어도 사진이 나타나지 않음. 사진을 연 채 `원본 저장`을 눌러 파일이 저장되고 canvas가 그대로 보임 |
| 3.5 | `T/test_webapp_browser.py`, `T/test_webapp_static.py` | 기존 결과물 시험(표, 웹페이지, SVG 원문, CSV)이 고치지 않고 통과. 서버가 `image/svg+xml`이라고 한 파일은 canvas 없이 지금 안내 그대로(사진). 화면보다 긴 웹페이지 원문이 스크롤되고 끝까지 내리면 마지막 줄이 보임(사진) |
| 3.6 | 첨부, 화면 | 같은 채팅 사진을 닫았다 다시 열어도 보임. 풀 수 없는 채팅 사진은 지금처럼 `사진을 불러오지 못했어요`와 `이 기기에서 볼 수 없는 그림이에요.`. 기존 채팅 사진 시험이 그대로 통과 |
| 4.1 | 단추 | 두 서랍에서 `drawer-new`가 하나이고 56×56, 오른쪽·아래 자리가 2절과 같음. 검색칸의 오른쪽 끝이 목록과 같음 |
| 4.2 | 단추 | 줄이 화면보다 많을 때 끝까지 내리면 마지막 줄의 아래가 단추 위보다 위. 두 서랍 모두 |
| 4.3 | 새 글, 단추 | 프로젝트 화면에서 누르면 그 이름이 보이고 만들기 요청이 그 프로젝트로 감. 처음 화면이면 지금 대화의 프로젝트. `/새주제`도 같음. 프로젝트가 없으면 이름 줄이 없음 |
| 4.4 | 서랍 | 검색어를 넣으면 단추가 없고 지우면 다시 나옴 |
| 4.5 | 단추 | 두 서랍에서 단추에서 옆으로 밀면 서랍만 닫히고 `newtopic`이 없음. 오른쪽 서랍은 단추에서 화면 끝까지가 60px쯤이라 짧게 튕긴다(`test_webapp_drawer.py`의 `drag(…, 40, ms=64, calm=False)`). `long_press` 하는 동안 주제 메뉴 창이 열리지 않음 |
| 4.6 | 단추 | 폭 320과 가로 화면(노치 여백 있음)에서 단추가 서랍 안에 있고 아래 줄과 겹치지 않음 |

**8.2 고칠 기존 시험.** 아래 줄은 이번 변경으로 기대가 바뀐다. 그 밖의 기존 시험은 고치지 않고 통과해야 한다.

| 갈래 | 줄 |
|---|---|
| A1 | `설정` 125~166행(되돌리기 문구와 줄, 창 목록은 `agent`·`context`). `명령` 173행. `입력창` 351·381~390·419·432행. `화면`: 장면 `plus`·`wide-plus`(681~687)·`model`·`reasoning`·`permission`·`wide-*`(931~960), `NOT_BUTTONS`(1242, `agent-reasoning`·`newtopic-place`), 시험 2640~2705, 명령 표 2776, 창 이름 2807·2900. 새 장면: 설정 창, 모델 목록(`agent-back`), 추론을 미리 고른 설정 창(`agent-reasoning-reset`). `T/test_webapp_drawer.py` 574·1600~1632·1697 |
| A1이 대신 고칠 다른 갈래의 줄 | A2 때문에: `화면` 1330행의 `css("message")`를 `".chat-list > :first-child"`로(기대 13px 그대로). A4 때문에: `화면` 807·820행의 `within=".drawer-scroll"`을 `DRAWER`로, `T/test_webapp_drawer.py` 488~491행의 이름과 단추 견주기를 AC-4.1의 자리로, 1660행 `REACH`의 겹침 검사에서 `.drawer-new`와 `.drawer-scroll` 안 줄의 짝만 뺀다(단추는 목록 위에 뜨므로 맞게 만들어도 폭 320과 가로에서 겹친다. 단추의 44px과 아래 줄과의 겹침은 계속 본다) |
| A2 | `대화` 73·221행 대역에서 날짜 줄에 실제 높이를 주고 `order`는 글만 센다. 379행의 스크롤 자리에는 날짜 줄의 높이와 간격을 더한다. `말풍선` 299·308·316행 |
| A3 | `T/test_webapp_browser.py` 730행(사진 안내), 키보드 시험 한 줄(아래) |
| A4 | 없음. `서랍` 426·473·480·671행은 고치지 않고 통과해야 한다(만들어지는 프로젝트를 지키는 단언이다) |

**시작 전 기준.** `test_webapp_browser.py::test_input_stays_visible_with_keyboard_notch_and_home_bar`는 고치지 않은 기준 커밋에서도 실패했다. 알림 배너가 주제 줄을 10초 넘게 덮는 것을 확인했다. A3이 이 시험의 `open_topic` 바로 앞에 `await page.tap(css("banner-close"))` 한 줄만 넣는다(여덟 번 모두 통과). 배너가 사라지기를 기다리는 방법은 배너가 뜨기 전에 끝나 버려 듣지 않는다. `test_webapp_drawer.py`의 `test_ac2_2_places_and_gestures…`와 `test_ac5_3_tables_fill…`은 기준 커밋이 Chrome 156에서 실패하고 145에서 통과했다. 키보드 시험은 두 버전에서 모두 실패했다. 수락 시험은 Playwright의 Chrome 145.0.7632.6(`chromium_headless_shell-1208`)으로 돌리고, 결과에 브라우저 버전을 함께 적는다. 156.0.8078.47은 이 컴퓨터의 puppeteer 캐시에 있던 것으로 비교에만 썼다. 구현 전에 기준 결과를 한 번 재고, 새로 실패한 것만 이번 변경의 문제로 본다.

**합친 뒤 모두 돌린다.** 건너뜀은 통과가 아니다. 브라우저 경로는 `export`하지 않고 명령마다 앞에 붙인다. 켜 둔 채 `test-plugin.sh`를 돌리면 혼자 돌려야 하는 시험까지 섞인다. 서로 기대지 않는 묶음은 함께 돌리되 컴퓨터가 버티는 만큼만 한다. `every_button_does` 묶음은 10분을 넘길 수 있어 뒤에서 돌린다.
```
node --test plugin/tests/webapp/*.test.mjs
B=$(ls -d "$HOME"/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell | tail -1)
cd plugin
HEJO_TEST_BROWSER="$B" uv run --with pytest python -m pytest -q -rs tests/test_webapp_browser.py tests/test_webapp_office.py tests/test_webapp_static.py tests/test_webapp_days.py tests/test_webapp_photo.py tests/test_webapp_newbutton.py
HEJO_TEST_BROWSER="$B" uv run --with pytest python -m pytest -q -rs tests/test_webapp_drawer.py
HEJO_TEST_BROWSER="$B" uv run --with pytest python -m pytest -q -rs tests/test_webapp_light.py -k "each_screen_fits"
HEJO_TEST_BROWSER="$B" uv run --with pytest python -m pytest -q -rs tests/test_webapp_light.py -k "every_button_does"
HEJO_TEST_BROWSER="$B" uv run --with pytest python -m pytest -q -rs tests/test_webapp_light.py -k "not each_screen_fits and not every_button_does"
cd .. && env -u HEJO_TEST_BROWSER bash scripts/test-plugin.sh
python3 -I scripts/check-examples.py
bash scripts/check-private.sh
```
끊김 측정 `test_webapp_smooth.py`는 다른 일이 없을 때 혼자, 기준 커밋과 견주어 돌린다. 사파리 엔진 확인 `scripts/webapp/check-webkit.sh`도 한 번 돌린다. 화면은 폭 320·393·1024, 어두움·밝음으로 찍어 시안과 견준다.

## 9. 작업 나누기
병렬 갈래: 있음. 네 갈래를 함께 시작하며 서로 기다리는 갈래는 없다. A1을 더 나누면 `settings.js`와 `test_webapp_light.py`를 둘이 고치게 되어 나누지 않는다.

| 갈래 | 담당 파일 | 난이도 |
|---|---|---|
| A1 설정 창 | `W/js/settings.js`, `W/js/commands.js`, `W/js/views/settings.js`, `W/js/views/composer.js`, `W/css/settings.css`, `W/css/composer.css`, `T/webapp/settings.test.mjs`, `T/webapp/commands.test.mjs`, `T/webapp/composer.test.mjs`, `T/webapp/testids.json`, `T/test_webapp_light.py`, `T/test_webapp_drawer.py` | 어려움 |
| A2 날짜·시각 | `W/js/views/chat.js`, `W/js/views/chatrow.js`, `W/css/chat.css`, `W/css/chatrow.css`, `docs/chat-day-cases.json`, `T/webapp/chat.test.mjs`, `T/webapp/chatrow.test.mjs`, `T/test_webapp_days.py` | 보통 |
| A3 사진 결과물 | `W/js/views/artifact.js`, `W/js/views/attachments.js`, `W/js/attach.js`, `W/css/artifact.css`, `W/css/attachments.css`, `T/webapp/attach.test.mjs`, `T/test_webapp_browser.py`, `T/test_webapp_photo.py` | 보통 |
| A4 새 글 단추 | `W/js/views/drawer.js`, `W/js/views/newtopic.js`, `W/css/drawer.css`, `W/css/newtopic.css`, `T/webapp/drawer.test.mjs`, `T/webapp/newtopic.test.mjs`, `T/test_webapp_newbutton.py` | 단순 |

- 공용(이 대화만): `docs/api-contract.md`(3절, 가장 먼저), `CHANGELOG.md`(`[Unreleased]` 네 줄), 이 문서.
- 미리 고정한 이름(testids, A1이 한 번에 넣는다): 빼기 `setting-reasoning`·`setting-permission`·`reasoning-option`. 더하기 `agent-model`·`agent-back`·`agent-reasoning`·`agent-reasoning-reset`·`newtopic-place`. `permission-option`·`model-option`·`drawer-new`는 그대로 쓴다. A2와 A3은 새 이름을 만들지 않는다(`photo-view`·`photo-error`·`photo-retry`를 다시 쓴다).
- 새 js 파일을 만들지 않는다. `index.html`의 `modulepreload` 목록과 어긋나면 정적 시험이 실패하는데 `index.html`은 금지 파일이다.
- A3은 `artifactChip`·`artifactDetail`·`mountStrip`의 이름과 결과를 바꾸지 않는다(A1·A2·A4의 파일이 쓴다).
- 이 문서와 계약 커밋을 먼저 넣은 뒤 갈래를 시작한다.
- 금지: 서버 코드, 맥 앱, `W/index.html`, `W/js/`의 `main`·`session`·`secure`·`outbox`·`push`·`store`·`api`·`contract`·`copytext`·`securescreen`, `W/js/views/`의 `secure`·`securescreen`·`notify`·`sheet`, `W/css/securescreen.css`. 필요해지면 멈추고 보고한다.
- 오류 정리(`tool-failures`)의 웹앱 갈래와 겹치는 파일: `chat.js`, `chatrow.js`, `chatrow.css`, `chatrow.test.mjs`, `testids.json`, `test_webapp_light.py`, 계약 1.13절(5번과 6번이 이웃 줄), `CHANGELOG.md`. 나중에 합치는 쪽이 충돌을 풀고 8절 시험을 다시 돌린다.
- 하지 않는 것: 맥의 날짜 줄, 쓰던 글 이어 쓰기, 알림, 개발 결정 카드, 새 글 창에서 프로젝트 바꾸기, 대화 화면의 새 글 단추.

## 10. 미확정
시작과 푸시를 막지 않는다. 완료 보고에는 통과가 아니라 `미확인`으로 따로 적고, 설치한 뒤 실제 아이폰에서 본다.
- 추론 막대: 값이 없을 때 네 자리를 하나씩 눌러 그 값이 저장되는지, 막대를 밀 때 창이 함께 끌리지 않는지. 다르면 A1의 막대 코드를 고친다.
- 4,800만 화소 사진을 아이폰이 버티는지. 앱이 다시 열리면 한도 상수만 낮춘다.
- VoiceOver로 막대와 날짜 줄을 읽는 모습.

## 11. 사용자 확인
모양, 새 글 단추의 자리, 순서, 계약 문장을 2026-12-27에 확인받았다. 푸시와 배포는 따로 승인받는다.

## 12. 계획 검토 기록
- 2026-12-27, 자체 점검: 같은 제품의 다른 에이전트가 갈래별로 코드와 대조하고 또 다른 에이전트가 반박했다. 독립 검토는 아니다. 막대의 두 결함(미는 중 다른 값 저장, 스쳐도 저장)은 시안을 돌려 재현했다. 맞거나 일부 맞은 지적은 모두 위에 반영했다. 받아들이지 않은 것은 둘이다. JPG 방향 정보 시험(브라우저가 풀 때 적용하고 채팅 사진과 같은 길이다), 시안 그림을 저장소에 넣기(1절에 자리를 적었다).
- 계획 검증(호스트가 연 검증 담당)의 회차별 판정과 처분은 `plan-review.md`에 있다.
