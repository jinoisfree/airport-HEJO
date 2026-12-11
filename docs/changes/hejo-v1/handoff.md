[설계 인계: HEJO-V1 / HEJO. v1 — 터미널 UI 앱, Hermes 플러그인, 펫]

## 0. 기준

- base_commit: `189297eb24a9615a4bfe9afd8a98546721e660db` (main). 이 위에 계획 문서 변경(이 파일, `brainstorm.md`, `design-drafts/hejo-mockup-v23.html` 추가, `run-guide.md` 삭제)이 커밋되지 않은 상태로 있다.
- 작성일: 2026-12-10 · 보완: 2026-12-10(계획 검증 BLOCKED 지적 R1–R5 반영, [plan-review.md](plan-review.md)) · 상태: 승인 대기(계획 검증 켬) · 운영 모드: 병렬개발(연합개발 + 갈래별 하위 에이전트)
- 결정 요약: [brainstorm.md](brainstorm.md). 이전 판(순차 계획과 run-guide)은 이 판으로 대체됐다.
- 시작 절차(구현 담당):
  1. `git switch -c hejo/v1 main`
  2. 계획 문서 5건을 경로 지정으로 먼저 커밋한다: `git add docs/changes/hejo-v1/handoff.md docs/changes/hejo-v1/brainstorm.md docs/changes/hejo-v1/plan-review.md design-drafts/hejo-mockup-v23.html && git rm docs/changes/hejo-v1/run-guide.md && git commit -m "docs: HEJO v1 terminal plan"`. 이 커밋 해시를 BASE로 보고한다.
  3. 구현과 검토가 끝날 때까지 `main`에 커밋하지 않는다.
  4. 실행은 **두 단계**다(9절). 1단계(갈래 A·S)만 하고 커밋한 뒤 멈춰 `result`로 보고한다. 2단계(갈래 B·C·D·E)는 계획 담당의 계약 검토 통과 뒤 새 plan으로 받는다.

## 1. 공식 문서

| 문서 | 상태 | 만드는 갈래 |
| --- | --- | --- |
| `docs/ARCHITECTURE.md` | 신설. 전역 구조·칸(공용/개인) 경계 원본 | A |
| `docs/api-contract.md` | 신설. Hermes 웹 API 사용 범위와 `hejo_app` 플러그인 HTTP·이벤트·페이지 계약 원본 | A |
| `docs/api-examples/` | 신설. 계약의 요청·응답·오류·이벤트 예시. B와 C 시험이 같은 파일을 읽는다 | A |
| `design-drafts/hejo-mockup-v23.html` | **확정 시안.** D·E 화면의 기준 | 변경 금지 |
| `docs/changes/hejo-v1/plan-review.md` | 계획 검증 지적별 처분 기록 | 계획 담당 작성, 구현 담당은 시작 절차 2번에서 커밋만 |
| `docs/changes/hejo-v1/contract-review.md` | 1단계 결과의 계약 검토 기록(9절 관문) | 계획 담당 작성, 구현 담당은 2단계 시작 때 커밋만 |
| `design-drafts/hejo-mockup-v0~v6.html` | 과거 시안(참고 안 함) | 변경 금지 |
| 기존 펫 원본 | 사용자 GitHub 계정의 공개 저장소 `hejo`(`gh repo view hejo`로 찾는다) @ `79eb75a04e664c893ca496bd0453e2d5f1881890`의 `app/Sources/Pet*.swift`, `GenieView.swift`, `BubbleReveal.swift`, `BubbleReply.swift`, `ThreeTap*.swift`, `SpriteAtlas.swift`, `app/Resources/Pet/` | E가 이식 |

계약 원본은 `docs/api-contract.md` 하나이고, `docs/api-examples/`는 그 일부다(둘이 다르면 계약 오류). 계약 수정은 10절 절차를 따른다.

## 2. 요구와 수락 기준

구조: **프로젝트(직원 1~다수) → 주제 → 채팅.** 주제가 대화 단위이며 메시지에 따로 다는 답글은 없다.

| AC | 수락 기준 (정상·실패·경계) | 갈래 · 확인 |
| --- | --- | --- |
| AC1 | `docs/ARCHITECTURE.md`에 완성 상태 한 문장, 공항 비유↔실제 위치 대응표, 칸 표(칸/원본 위치/둘 것/두지 않을 것/쓰기 주체/수명), 설치·갱신·제거 때 보존·삭제 주체, 공용·개인 경계와 기계 검사 방법이 있다. 최소 칸: 앱 코드, 플러그인 코드, 문서·시안, 펫 그림(공용, 기존 LICENSE 동봉), 앱 인증 정보(개인·키체인), 앱 화면 페이지 캐시(개인·메모리만), 펫 설정(개인·UserDefaults, 인증 정보 금지), 플러그인 DB(개인·`$HERMES_HOME/hejo_app/`), Hermes 세션·프로필(개인·Hermes 소유). `AGENTS.md` 맨 위에 요약·링크가 있다. | A · 문서 대조 |
| AC2 | `scripts/check-private.sh`가 추적 파일과 추적 전 파일(무시 파일 제외) 전체를 검사해 종료 0이고, `--self-test`가 홈 경로·사설/CGNAT IP·토큰 형태·이메일 픽스처를 모두 잡는다. 로컬 개인 패턴은 무시되는 `.private-patterns`로만 추가한다(작업 폴더 최상위 → 주 저장소 최상위 순, 없으면 경고 한 줄). 걸린 곳은 `파일:줄: 종류`만 출력한다. 검사 대상은 두 묶음으로 나눈다. (1) **일반 검사**: 대상 파일 전체에서 픽스처 파일 `scripts/fixtures/private-samples.txt` 한 경로를 스크립트 안 상수로 뺀다(허용 목록과 무관). (2) **`--self-test`**: 그 픽스처만 읽고, 빈 줄·`#` 줄을 뺀 모든 줄이 줄마다 적힌 기대 종류로 잡혀야 하며, 픽스처 안 `# clean` 구역의 정상 줄(`127.0.0.1`, `localhost`, `user@example.com`, 허용 noreply 주소)은 하나도 잡히면 안 된다. 이것과 별개로 저장소의 `scripts/private-allow.txt`에 **파일 경로 단위** 예외를 둘 수 있으며, 허용 대상은 펫 그림의 `LICENSE` 한 파일뿐이다. 그 밖의 경로가 적혀 있거나 와일드카드가 있으면 일반 검사가 실패한다. (3) **`--history`**: `git log --all -p`의 추가 줄 전체를 같은 패턴(`.private-patterns` 포함, 픽스처 경로·허용 경로 제외 규칙 동일)으로 검사하고 걸린 곳은 `커밋 앞 12자리:파일: 종류`만 출력한다. 패턴 설명 문구(예: 대역 표기 `192.168/16`)는 주소로 보지 않는다. 시험 시나리오: 픽스처를 지운 사본에서 일반 검사 0, 픽스처 줄 하나를 정상 파일에 복사하면 일반 검사 1, 허용 목록에 다른 경로를 넣으면 1, 지난 커밋에만 개인 줄이 있으면 `--history`가 1(`--self-test`가 임시 git 저장소에서 이 넷을 확인한다). | A·S · C5 |
| AC3 | 플러그인 id `hejo_app`은 기존 `hejo`·`conduit_push`와 겹치지 않고, 모든 테스트가 임시 `HERMES_HOME`에서만 돌며 실제 `~/.hermes`를 읽거나 쓰지 않는다(접근 시 실패하는 방어 테스트 포함). | B · C4 |
| AC4 | 프로젝트(직원 1~다수) 생성·수정·삭제, 직원 배치·해제, 담당 지정, 주제 생성·보관이 저장되고 다시 불러와도 유지된다. 주제마다 프로젝트 안 일련번호가 붙는다: API에는 정수 `flight_no`(1부터, 프로젝트 안에서 유일, 보관·삭제 뒤에도 재사용 안 함)와 전체 편명 `flight_code` = `HJ` + 최소 3자리 0채움(`HJ001`, `HJ999`, `HJ1000`, `HJ123456`)을 준다. 글자판 5칸 표시 규칙은 AC11. 담당 직원을 해제하면 담당은 비게 된다(묵시적 대체 금지). | B · C4 |
| AC5 | 받는 직원 결정: @멘션이 있으면 멘션된 직원들(중복 제거, 멘션 순서), 없으면 그 주제에서 **마지막으로 답을 끝낸 직원**(`message.completed`가 가장 늦은 직원 메시지의 작성자, 실패·취소 답은 제외), 그것도 없으면 프로젝트 담당. 멘션한 직원이 프로젝트 멤버가 아니거나 받을 직원이 없으면 아무것도 저장·전달하지 않고 오류를 반환한다. 저장 관계는 4절: 사용자 메시지는 한 줄, 수신자마다 전달(delivery) 한 줄, 직원 답은 자기 전달을 가리키는 메시지 한 줄. 직원마다 (주제, 직원) Hermes 세션 하나로 고정되고, 답변은 스트림 이벤트(전달 id·작성 직원 포함)로 돌아온다. 다른 직원의 지난 발화를 맥락으로 붙일 때 최대 글자 수는 이름 있는 상수 하나로 둔다. 필수 시험: 두 직원 멘션 → 사용자 메시지 1·전달 2·서로 다른 세션 2, 가짜 Hermes가 두 답을 엇갈린 순서로 스트림해도 각 답의 작성 직원·전달이 맞음, 저장소를 새로 열어 다시 조회해도 같음, 다음 멘션 없는 메시지는 나중에 끝낸 직원에게 감, 같은 직원을 다시 부르면 같은 세션. | B · C4(가짜 Hermes) |
| AC6 | 허락 요청이 대기 목록·이벤트로 노출되고, 응답 `allow_once` / `allow_always_topic` / `deny`가 Hermes로 전달된다. 이미 응답된 요청에 다시 응답하면 충돌 오류. `allow_always_topic`은 같은 주제의 같은 종류 요청을 다시 묻지 않는다. 직원의 질문(Hermes `clarify` 도구, 형식 [미확인])도 대기 항목으로 노출되고 답이 전달된다. | B · C4 |
| AC7 | 역할 템플릿(리서처·작가·개발자·비서·분석가)으로 Hermes 프로필을 만들어 기본 도구·스킬을 지급하고 지정 프로젝트에 배치한다. 연결이 필요한 도구는 목록으로만 표시한다. | B · C4 |
| AC8 | 입력창 설정: (주제, 직원)마다 AI 모델·추론 능력(Low/Medium/High/Max)·허용 정도(Ask/Accept edits/Plan/Bypass, 기본 Ask)를 저장하고 다음 턴에 Hermes 실행기에 전달한다. 고를 수 있는 모델 목록과 컨텍스트 사용량(사용 토큰/한도, 알 수 없으면 `null`)을 API로 준다. Hermes가 지원하지 않는 항목은 계약에 `[미확인]`, 응답에 `"applied": false`로 표시한다. | A·B·C · C4, C2 |
| AC9 | 점진 로딩: 프로젝트 목록, 프로젝트별 주제 목록, 주제별 메시지 목록이 모두 `limit`와 불투명 커서(`before`/`after`)로 페이지를 준다. 정렬은 안정적이고 페이지 경계에서 중복·누락이 없다. 페이지 상한(항목 수·바이트)은 계약의 상수이며, 만료된 커서는 `cursor_expired` 오류를 준다. | A·B · C4 |
| AC10 | HejoCore: Hermes 주소 자동 감지(`127.0.0.1:9119`), 로그인과 키체인 저장, 상태·프로필·플러그인 API 호출, SSE 해석, 그리고 **페이지 로더**(처음 한 페이지, 끝에서 정해진 거리 안에 들어오면 다음 페이지를 미리 요청, 같은 페이지 중복 요청 없음, 메모리 보관 상한을 넘으면 화면에서 먼 페이지부터 내림, 커서 만료 시 다시 시작)를 제공한다. Swift Testing과 모의 URLProtocol로 검증한다. UI 코드 금지. | C · C1, C2 |
| AC11 | 터미널 화면이 v23과 같은 영역·순서로 만들어진다: 위쪽 막대(경로 프로젝트›주제, 시각, 연결 상태, '내 답 필요 N' — 누르면 HOLDING·PAGING 주제로 차례로 이동), 왼쪽 GATES(프로젝트 박스 2줄, 스크롤, 새 프로젝트), 무빙워크, 가운데(직원 카드: 작업 중이면 테두리 회전 빛·허락 대기면 호박 테두리, ＋ 고용 / 출발 안내판: 편명 5칸·상태 8칸 고정 글자판(편명 5칸 표시: `flight_no` 1–999는 `HJ001`–`HJ999`, 1000–9999는 `H1000`–`H9999`, 10000–99999는 `10000`–`99999`, 100000 이상은 `*` + 끝 4자리. 탑승권 머리와 도움말에는 항상 전체 `flight_code`), ALL·ACTIVE·DONE 필터, BOARDING 줄 초록 진행선, 스크롤, 새 주제), 아래 활주로(주제가 DEPARTED로 바뀔 때마다 그 편명을 단 비행기가 한 번 이륙, 유도로 대기 비행기, TODAY 이륙 수), 오른쪽 채팅(탑승권 머리, 허락 카드, 허락한 일은 말풍선 위 반투명 원형 CLEARED 도장, 입력창: ＋·모델·추론·허용·컨텍스트·음성 버튼 자리, 마이크 없음). 상태 단어는 HOLDING·PAGING·BOARDING·DEPARTED·DELAYED·STANDBY·OPEN. 세 목록은 AC10 로더로 스크롤에 맞춰 이어 불러온다. 라이트·다크와 '동작 줄이기'를 지원한다. 화면 로직은 HejoApp에만 있다. | D · C3, C6, 코드·시안 대조 |
| AC12 | 창 동작: 앱은 Dock 아이콘 없는 상주 앱(실행 중 `NSApp.setActivationPolicy(.accessory)`)이고 메뉴 막대 아이콘이 있다. 터미널 창은 테두리 없는 `NSPanel`(포커스 빼앗지 않음), 높이 `.floating`(메뉴 막대 영역에 닿으면 그 위), `collectionBehavior`에 `.canJoinAllSpaces`·`.fullScreenAuxiliary`를 포함해 다른 앱의 전체화면 위에도 뜬다. | D · C3, 코드 대조, 실제 화면 [미검증] |
| AC13 | 펫: 기존 `hejo` 저장소 펫을 이식한다. 그림(spritesheet·approval-phone·doze·wave)과 기존 LICENSE를 그대로 넣는다. 자세는 HejoCore 상태에서 정해진다(쉬기, 좌우 이동, 손 흔들기(보낸 직후), 점프(마우스 진입), 오류, 폰 흔들기(허락·질문 대기), 작업 중, 컴퓨터(답 대기), 8방향 따라보기(10초), 졸기(180초 무활동)). 말풍선(허락·오류·작성 중·답장 알림, 버튼으로 바로 허락·답하기). 펫 클릭과 세 손가락 탭으로 **터미널 창 전체**가 펫에서 펼쳐지고, 닫으면 펫으로 빨려 들어간다(기존 GenieView 방식). 펫 창도 AC12와 같이 전체화면 위에 뜬다. 세 손가락 탭은 설정에서 끌 수 있고, 비공개 프레임워크를 열지 못하면 조용히 꺼지며 다른 기능은 그대로 동작한다. 펫 설정 창이 있다. '동작 줄이기'에서는 움직임이 멈춘다. | E · C3, C6, 실제 화면·트랙패드 [미검증] |

핵심 실패 동작:

- 인증 실패(401/403)와 연결 실패(거부·시간 초과)를 구별해 드러낸다. 조용한 재시도·빈 화면 금지.
- 받을 직원이 없거나 멤버가 아니면 보내지 않고 오류. 허락 중복 응답은 충돌 오류.
- 페이지 요청 실패는 이미 보인 내용을 지우지 않고 그 자리에 재시도 표시를 둔다.
- 모든 테스트는 실제 `~/.hermes`, 실제 키체인, 실제 트랙패드에 의존하지 않는다.

## 3. 반드시 유지할 기존 계약

- Hermes 본체 코드는 수정하지 않는다. Hermes 웹 API는 소비만 한다. 기존 플러그인은 1·2단계에서 건드리지 않고, 3단계에서 기존 `hejo`만 **비활성화**한다(삭제 안 함, 사용자 결정 2026-12-11). `conduit_push`는 건드리지 않는다.
- 이 저장소의 `design-drafts/`, `docs/changes/hejo-v1/brainstorm.md`, `docs/changes/hejo-v1/handoff.md`는 구현 담당이 고치지 않는다.
- 기존 `hejo` 저장소 저장소는 읽기만 한다(내려받기는 저장소 밖 임시 폴더, 작업 뒤 삭제).

## 4. 변경 후 책임 소유와 흐름

```
펫(HejoApp/Pet) ──클릭·세 손가락 탭──▶ 터미널 창(HejoApp/Terminal, NSPanel)
        └──────── 상태·말풍선 ◀──────┐
HejoApp(SwiftUI·AppKit, 화면 로직) ─▶ HejoCore(모델·감지·인증·HTTP·SSE·페이지 로더)
        │  Hermes 웹앱 인증 공유
        ▼
Hermes 웹앱 ─ 표준 API(/api/status, /api/profiles …)
        └─ /api/plugins/hejo_app/… ─▶ hejo_app(Python)
              store: $HERMES_HOME/hejo_app/hejo.db (SQLite, 스키마 버전 테이블)
              routing · sessions((주제,직원)당 1) · approvals/questions · settings(모델·추론·허용)
              pages(커서) · events(SSE since 커서) · hire(역할 템플릿)
```

- 대화 원본: 주제의 메시지 목록은 플러그인 DB, 직원의 추론 맥락은 그 직원의 Hermes 세션. 저장 관계(이름은 A가 계약에서 확정, 관계는 이대로):
  - `topic_sessions(topic_id, profile, hermes_session_id)`: (주제, 직원)마다 한 줄, 유일 제약.
  - `messages(id, topic_id, seq, author_kind user|agent, author_profile, delivery_id, text, state, created_at, completed_at)`: 사용자 메시지는 수신자 수와 관계없이 한 줄(`delivery_id` 없음). 직원 답은 자기 전달을 가리킨다.
  - `deliveries(id, message_id, recipient_profile, topic_session, state queued|running|done|failed, reply_message_id)`: 사용자 메시지의 수신자마다 한 줄. Hermes 세션과의 연결은 전달 → `topic_sessions`로만 한다.
  - 전송 응답은 사용자 메시지와 `deliveries[]`(수신자·상태)를 함께 준다. 메시지 목록 페이지의 직원 답에는 `author_profile`·`delivery_id`가 있다.
- 화면 캐시: HejoCore 페이지 로더가 메모리에만 들고, 디스크에 쓰지 않는다.
- 인증 정보: 키체인에만 저장. UserDefaults·파일·로그 금지. 펫 설정은 UserDefaults 가능(인증 정보 금지).
- 펫과 터미널 연결: 앱 진입점(공유 파일)이 펫 컨트롤러와 터미널 창 컨트롤러를 만들고 서로 연결한다. 펫은 터미널 창의 공개 메서드(보이기·숨기기·화면 캡처·프레임)만 쓴다.

## 5. 기존 경로 판정

신규 저장소라 이 저장소 안의 대체 경로는 없다. 이전 판 계획 문서 `run-guide.md`는 **제거**(병렬개발 호스트 흐름으로 대체). 기존 `hejo` 저장소의 펫은 **이식**(원본 저장소는 그대로 유지). 그 밖의 기존 hejo 앱 기능은 이식하지 않는다.

## 6. 위험도와 증거 수준

- 위험도: **고위험 요소 포함 일반 작업.** 고위험 기준 검증 대상: 인증 정보 저장, 개인정보 경계, 저장 구조 신설, 비공개 프레임워크(`MultitouchSupport`) 사용, 다른 앱 전체화면 위 창 표시.
- 필요한 증거 수준:
  - A·S: 1 + C5·C7·C8(C8은 결과 커밋 뒤 실행), 그리고 계획 담당의 계약 검토 관문(9절 K1–K7).
  - B·C: 2(가짜 Hermes, 모의 URLProtocol, 공용 예시 JSON). 예시 시험은 8절의 관측값 기준(실제 HTTP 처리·잡은 요청·실제 방출 SSE)을 만족해야 2로 인정한다.
  - D·E: 1(빌드) + 순수 로직 시험(C6)과 코드·시안 대조. 화면 모양·애니메이션·전체화면 위 표시·트랙패드 세 손가락 탭은 실제 화면이 필요하므로 이번 범위에서 `[미검증]`으로 보고하고, 사용자가 실행할 수동 확인 목록(AC11·AC12·AC13 항목별)을 impl-report에 남긴다.
  - 실제 Hermes 대상 실행(3)은 범위 밖. 2를 3으로 보고하지 않는다.
- 롤백: 신규 저장소이므로 갈래별 커밋 되돌리기. 1·2단계는 실제 Hermes에 설치하지 않는다. 3단계의 실제 설치는 9절 3단계의 백업·되돌리기 절차를 따른다.
  - 3단계 증거 수준: 3(실제 Hermes 대상 실행)은 3단계 항목에만 쓴다. 화면 모양·트랙패드는 계속 `[미검증]`(사용자 수동 확인).

## 7. 변경 성격

신규 구현. 펫은 기존 동작을 보존하는 이식이며, 비교 방법은 원본과 같은 자세·시간표(`PetAnimationTimeline` 프레임 길이), 말풍선 종류, 여닫기 단계가 같은지 코드 대조와 로직 시험으로 확인한다.

## 8. 수락 시험

수락 시험 파일은 따로 두지 않는다(코드 미작성). 각 AC는 구현 범위 시험과 아래 검사로 확인하고, 계획 담당이 검토 때 AC별로 직접 대조한다. 기대값 출처는 이 인계서, `docs/api-contract.md`, v23 시안, 기존 `hejo` 저장소 원본.

| 검사 | 명령(저장소 최상위에서 실행) |
| --- | --- |
| C1 | `swift build --package-path apps/macos/HejoCore` |
| C2 | `swift test --package-path apps/macos/HejoCore` |
| C3 | `swift build --package-path apps/macos/HejoApp` |
| C4 | `uv run --directory plugin --with pytest python -m pytest -q tests` |
| C5 | `bash scripts/check-private.sh --self-test && bash scripts/check-private.sh` |
| C6 | `swift test --package-path apps/macos/HejoApp` |
| C7 | `python3 -I scripts/check-examples.py` (표준 라이브러리만) |
| C8 | `bash scripts/check-private.sh --history` (공개 푸시 전 필수) |

- 테스트는 Swift Testing(`import Testing`, XCTest 없음)과 uv + pytest. 임시 폴더는 실행 끝에 지운다.
- 검사 로그는 저장소 밖 `../hejo-logs/<갈래 또는 integrate>/<검사>.log`. 보고에는 경로와 종료 코드만 적는다.
- C7(예시 정합 검사)은 `docs/api-examples/`의 모든 `.json`이 파싱되고 형식(HTTP: `method`·`path`·`request`·`status`·`response`, 이벤트: `event`·`id`·`data`)을 갖추는지, 계약의 "예시 파일 목록" 표와 실제 파일이 **양방향으로** 일치하는지, 계약의 경로 표의 경로마다 성공 예시와 오류 예시가 하나 이상인지, `plugin/events.sse`에 이벤트 9종이 계약 순서대로 있고 여러 줄 `data:`가 하나 이상인지 확인한다.
- 공용 예시 시험은 **예시를 읽는 것만으로 통과하면 안 된다.** 공통: 확인한 예시 수가 해당 폴더의 예시 파일 수와 같지 않으면 실패(조용한 건너뜀 금지).
  - B `plugin/tests/test_contract_examples.py`: 라우터에 실제 등록된 (메서드, 경로) 집합과 계약 4절 경로 표의 집합이 **양방향으로 같은지** 먼저 확인한다(C7이 못 잡는 행 삭제 보완). 이어서 플러그인이 Hermes에 등록하는 **공개 라우터**를 테스트용 앱에 붙여 ASGI 테스트 클라이언트로 HTTP 요청을 실제로 보낸다(핸들러 함수 직접 호출 금지). 성공 예시마다 필요한 앞 상태를 픽스처로 만든 뒤 요청 예시를 그대로 보내 (1) 상태 코드가 같고 (2) 응답 JSON의 키 집합과 값 종류가 재귀적으로 같으며(배열은 원소마다), (3) 오류 예시는 상태 코드와 오류 `code`가 같다. 이벤트는 가짜 Hermes로 시나리오(전송·두 직원 응답·허락·질문·주제 상태 전환)를 실제로 돌려 events 경로의 SSE 출력을 받아, 9종이 모두 나오고 각 `data`의 키·종류가 예시와 같으며 `since` 커서로 다시 받으면 그 뒤 이벤트만 나오는지 확인한다.
  - C `ContractExampleTests.swift`: 요청 예시마다 해당 클라이언트 메서드를 호출해 `MockURLProtocol`이 **잡은 실제 요청**의 메서드·경로·쿼리·JSON 본문(키 순서 무시)이 예시와 같은지 확인한다. 모의 응답으로 예시 응답을 돌려주고, 디코드된 모델을 다시 인코드한 JSON의 키·종류가 예시와 같은지 확인한다. 오류 예시는 401→자격 문제, 403→권한 문제, 409→충돌, `cursor_expired`, 받는 직원 없음, 멤버 아님, 미지원 설정이 각각 정해진 타입 오류로 던져지는지 확인한다. `events.sse`는 여러 바이트 경계(1·7·64바이트 조각, 한 번에 전체)로 나눠 `SSEParser`에 넣어도 9종이 같은 순서·같은 `id`로 나오고 여러 줄 `data:`가 `\n`으로 이어 붙는지, 타입 있는 이벤트로 디코드되는지 확인한다.
- D·E 로직 시험 최소 항목: 상태→글자판 문자열(고정 칸 수·공백 채움), 편명 5칸 표시 경계값(`flight_no` 1, 999, 1000, 9999, 10000, 99999, 100000, 123456), 받는 직원 표시, '내 답 필요' 이동 순서, DEPARTED 전환 때 이륙 한 번, 펫 자세 결정(`PetActivity`·`PetAnimationTimeline` 원본과 같은 표), 세 손가락 탭 실패 시 꺼짐 상태.
- B 시험 최소 항목에 `flight_code` 경계값(1→`HJ001`, 999, 1000→`HJ1000`, 보관·삭제 뒤 재사용 안 함)과 AC5 필수 시험을 포함한다.

## 9. 작업 범위와 순서

병렬 갈래: **있음.** 각 갈래는 담당 파일이 겹치지 않고 따로 검사할 수 있다. 공식 원본은 각 단계 plan 상태 블록의 `branches`다. 호스트는 plan에 있는 갈래마다 하위 에이전트 실행 기록을 요구하므로, 계약 검토 관문을 두기 위해 **두 단계 plan**으로 나눈다.

**1단계 (지금 plan): 계약과 검사 도구**

| 갈래 | 내용 | 담당 파일 | 선행 | 난이도 | 완료 조건 |
| --- | --- | --- | --- | --- | --- |
| A | 문서·계약·예시 | `.gitignore`, `README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`, `docs/api-examples/` | 없음 | 어려움 | AC1, 계약에 AC4–AC9 전 경로·이벤트 9종·페이지·설정·오류·저장 관계(4절)·편명 규칙 |
| S | 개인정보 검사·예시 정합 검사 | `scripts/` | A | 보통 | AC2, C5·C7·C8 통과(A의 결과물 대상) |

1단계 공유 파일: 계획 문서 5건(시작 절차 2번, 내용 수정 금지), `docs/changes/hejo-v1/impl-report.md`(1단계 절), `docs/changes/hejo-v1/contract-review.md`(계획 담당 작성, 구현 담당은 커밋만).

1단계 끝(순서 고정): (1) 구현 담당이 C5·C7을 실행해 종료 0을 확인하고, impl-report.md에 1단계 절(BASE, 커밋 전 C5·C7 결과, `[미확인]` 목록, `subagentRuns`, "커밋 뒤 검사 결과는 result와 로그 참조" 한 줄)을 쓴다. (2) 담당 파일과 공유 파일을 경로 지정으로 한 번에 커밋한다. 이 커밋이 관문 대상이다. (3) 커밋 직후 작업 트리가 깨끗한 상태(`git status --porcelain` 출력 없음)에서 C5·C7·C8을 **다시** 실행한다. 각 로그 첫 줄에는 `git rev-parse HEAD` 전체 해시를 적는다. 커밋 전 C8 결과는 K7 증거로 쓰지 않는다. (4) `result`에 대상 커밋 전체 해시와, 그 커밋에서 실행한 C5·C7·C8의 종료 코드·로그 경로를 적고 멈춘다. 커밋 뒤 검사가 실패하면 기록을 다시 쓰거나(amend·rebase·reset) 수정 커밋을 만들지 않는다. 실패 내용을 적어 `result`(보류)로 보고한다. B·C·D·E 파일은 만들지 않는다.

**계약 검토 관문 (계획 담당)**

- 대상: 1단계 마지막 커밋(구현 담당이 전체 해시로 보고). 담당: 이 계획 대화(계획 담당). 기록: `docs/changes/hejo-v1/contract-review.md`.
- 통과 기준(모두 충족):
  - K1 대상 커밋에서 C5·C7 종료 코드 0. 근거는 커밋 뒤 재실행 로그다(첫 줄 해시가 대상 커밋과 같음). 계획 담당이 로그와 코드를 확인하고, 필요하면 다시 실행한다.
  - K2 9절 A-2의 경로 전부에 메서드·경로·요청·응답·오류 코드가 있고, 예시 파일 목록 표에서 성공·오류 예시로 이어진다.
  - K3 이벤트 9종의 `data` 구조와 순서, `since` 커서 의미가 정해져 있다.
  - K4 페이지 상수(`limit` 기본·최대, 바이트 상한)·커서·`cursor_expired`, 상태 판정 규칙, 받는 직원 규칙(마지막으로 답을 끝낸 직원 정의 포함), 저장 관계(4절)와 전송 응답의 `deliveries[]`, 편명 `flight_no`·`flight_code` 규칙이 계약에 있다.
  - K5 `[미확인]` 항목마다 예시 `"unverified": true`와 B·C가 둘 대역 이름이 있다.
  - K6 실제 경로·주소·계정이 없다(C5)와 별개로, 계약이 Hermes 수정본 전용 동작을 표시했다.
  - K7 대상 커밋을 HEAD로 둔 상태에서 `bash scripts/check-private.sh --history`가 종료 0(공개 저장소 대비, AC2). 커밋 전 실행 결과는 인정하지 않는다. 계획 담당이 같은 커밋에서 다시 실행해 확인한다.
- 결과: 통과면 2단계 plan(아래 갈래)을 낸다. 미달이면 A·S 수정 항목을 적은 plan을 다시 낸다(같은 갈래 A·S).

관문 결과: 2026-12-11 **통과**(대상 `bb722e88152927416f649df9092e7b9977c775c0`, [contract-review.md](contract-review.md)).

**2단계 (관문 통과 뒤 plan): 구현**

2단계 시작 절차(구현 담당): (1) 계획 담당 폴더의 `docs/changes/hejo-v1/handoff.md`·`contract-review.md`·`verdict.md`를 구현 worktree의 같은 경로로 복사해 `docs: stage 1 contract review` 커밋. (2) `contract-review.md` N1 보정을 `docs/api-contract.md` 1.5절 한 곳에만 반영한 `contract:` 커밋(사용자 위임 승인), C5·C7 통과. (3) 갈래 실행.

| 갈래 | 내용 | 담당 파일 | 선행 | 난이도 | 완료 조건 |
| --- | --- | --- | --- | --- | --- |
| B | `hejo_app` 플러그인 | `plugin/` | 없음(1단계 완료) | 어려움 | AC3–AC9, C4·C5·C7 |
| C | HejoCore | `apps/macos/HejoCore/` | 없음(1단계 완료) | 보통 | AC8(모델)·AC10, C1·C2·C5 |
| D | 터미널 화면과 창 | `apps/macos/HejoApp/Sources/HejoApp/Terminal/`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal/` | C | 어려움 | AC11·AC12, C1·C3·C6·C5 |
| E | 펫 | `apps/macos/HejoApp/Sources/HejoApp/Pet/`, `apps/macos/HejoApp/Sources/HejoApp/Resources/`, `apps/macos/HejoApp/Tests/HejoAppTests/Pet/` | D | 어려움 | AC13, C3·C6·C5 |

2단계 공유 파일(구현 담당만 수정): `apps/macos/HejoApp/Package.swift`, `apps/macos/HejoApp/Sources/HejoApp/App/`(앱 진입점·메뉴 막대·펫↔터미널 연결), `docs/changes/hejo-v1/impl-report.md`, `contract-review.md`(커밋만), `docs/api-contract.md`·`docs/api-examples/`(10절 계약 변경 절차로 사용자 승인이 난 `contract:` 커밋에서만).

### A·S — 문서·계약·예시와 검사 도구 (1단계)

1. ARCHITECTURE·AGENTS·README·.gitignore(`.build/`, `.swiftpm/`, `.venv/`, `__pycache__/`, `.pytest_cache/`, `.DS_Store`, `.private-patterns`). README에는 `## 라이선스` 절에 "All rights reserved. 이 저장소의 코드·문서·그림은 공개되어 있지만 저작권자의 허락 없이 사용·복제·수정·배포할 수 없다. 펫 그림은 `Resources/Pet/LICENSE`를 따른다."를 적는다(저작권자 이름·계정은 쓰지 않는다). 저장소 최상위 LICENSE 파일은 만들지 않는다.
2. `docs/api-contract.md`: 읽기 허용은 `~/.hermes/hermes-agent/` 소스뿐(그 밖의 `~/.hermes` 접근, `hermes` 명령·웹앱 실행 금지). 로컬 소스는 수정본(v0.21.5)이므로 수정본에만 있는 동작은 그렇게 표시한다. 확정할 것:
   - Hermes: 인증(로그인·세션·`/api/auth/me`), 상태, 프로필 목록·생성, 세션 생성·메시지·스트림 형식, 허락 요청 조회·응답, `clarify` 질문 형식, 툴셋·스킬 이름 출처, 모델 목록·세션별 모델/추론/권한 지정, 토큰 사용량. 플러그인 경로 마운트(`/api/plugins/<name>/`, 사용자 플러그인은 `plugins.enabled` 필요)와 인증 공유, `?profile=` 범위가 `$HERMES_HOME`에 주는 영향(플러그인 DB 위치는 시작 프로필 기준으로 고정).
   - 플러그인이 특정 프로필로 한 턴을 실행하는 방법(`HermesRunner` 인터페이스 뒤).
   - `hejo_app` HTTP: projects(목록 페이지·생성·수정·삭제·members·lead), topics(프로젝트별 페이지·생성·보관, 편명, 상태), messages(주제별 페이지, 전송 `{text, to?:[profile]}`, 받는 직원 결과), pending(허락·질문 대기 목록, 응답), settings((주제,직원) 모델·추론·허용 조회·저장), models(목록), context((주제,직원) 사용량), hire(템플릿, 고용), summary(오늘 DEPARTED 수), events(SSE `since`).
   - 페이지 계약: `limit` 기본·최대, 페이지 바이트 상한, 커서 형식(불투명), 정렬 키, `cursor_expired`.
   - 상태 계약: 주제 상태 HOLDING·PAGING·BOARDING·DEPARTED·DELAYED, 직원 상태 BOARDING·HOLDING·PAGING·STANDBY·DELAYED, 프로젝트 요약 상태(OPEN 포함)와 각각의 판정 규칙.
   - 이벤트: `message.created`, `message.delta`, `message.completed`, `agent.status`, `approval.requested`, `approval.resolved`, `question.requested`, `question.resolved`, `topic.updated`(상태 전환 포함).
   - 오류 코드 표(401/403 구별, 연결 실패, 받는 직원 없음, 멤버 아님, 중복 응답 충돌, cursor_expired, 미지원 설정).
   - "예시 파일 목록" 표. 확인 못 한 항목은 `[미확인]`과 예시 `"unverified": true`, 그리고 B·C가 어떤 대역 뒤에 둘지 적는다.
3. `docs/api-examples/hermes/`, `docs/api-examples/plugin/`: 모든 요청·성공 응답·경로별 대표 오류·이벤트 9종을 파일 하나에 하나씩, `plugin/events.sse`(9종 모두, 여러 줄 `data:` 포함). 값은 가상(`$HERMES_HOME`, `127.0.0.1`, `example.com`).
   - 4절 저장 관계, AC5 받는 직원 규칙, AC4 편명 규칙을 계약 문장과 예시(`deliveries[]`가 두 개인 전송 응답 예시 포함)로 옮긴다.
   - 경로 표와 "예시 파일 목록" 표는 C7이 읽을 수 있는 고정 형식(마크다운 표, 첫 열이 백틱으로 감싼 경로)으로 쓰고, 그 형식을 계약 머리에 적는다.
4. 갈래 S: `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt`, `scripts/private-allow.txt`(AC2), `scripts/check-examples.py`(C7, 8절). 펫 LICENSE 경로는 `apps/macos/HejoApp/Sources/HejoApp/Resources/Pet/LICENSE`(2단계 E가 넣으므로 1단계에서는 파일이 없어도 허용 목록 항목은 유효로 본다).

### B — 플러그인 (2단계)

`plugin/pyproject.toml`, `uv.lock`, `README.md`, `hejo_app/`(plugin.yaml, store, api, routing, sessions, approvals, questions, settings, pages, events, hire, templates.yaml, 어댑터), `tests/`(conftest·fake_hermes·각 기능·test_contract_examples). 저장은 `$HERMES_HOME/hejo_app/hejo.db`, 스키마 버전 테이블. Hermes 모듈은 얇은 어댑터에서만 지연 import. 가짜 Hermes 응답은 `docs/api-examples/hermes/`에서 읽는다. 실제 Hermes 설치·실행 금지.

### C — HejoCore (2단계, B와 독립)

`apps/macos/HejoCore/`: Package.swift(tools 6.0, macOS 14+, 외부 의존 없음), Models, HermesDiscovery, CredentialStore(키체인, 서비스 이름은 개인 식별자 없는 상수, 테스트는 프로토콜 대역), HermesClient, PluginClient(설정·모델·컨텍스트 포함), SSEParser, PageLoader(AC10), Tests(MockURLProtocol, ContractExampleTests 등). SwiftUI import 금지. D가 공개 API만으로 화면을 만들 수 있게 한다.

### D — 터미널 화면과 창 (2단계, C 다음)

- `Terminal/`: v23 영역별 SwiftUI 뷰와 화면 상태 모델, 글자판·회전 테두리·진행선·활주로 이륙·무빙워크·원형 도장·입력창 메뉴, 터미널 `NSPanel` 창 컨트롤러(AC12). 공개 메서드: 보이기·숨기기·프레임·화면 캡처(E의 여닫기 효과용).
- 공유 파일(구현 담당): `Package.swift`(executable 타깃 HejoApp, `../HejoCore` 경로 의존, 테스트 타깃 HejoAppTests, E 단계에서 Resources 선언 추가), `App/`(진입점, `.accessory` 정책, 메뉴 막대 아이콘, 연결 화면 흐름).
- 파일 머리에 "v23 기준, 최종 UI 확정본"과 시안 경로를 한 줄로 적는다. HejoCore를 고쳐야 하면 멈추고 보고한다.

### E — 펫 (2단계, D 다음)

- 원본을 저장소 밖 임시 폴더에 받아(`mktemp -d`, 작업 뒤 삭제) `Pet*.swift`, `GenieView`, `BubbleReveal`, `BubbleReply`, `ThreeTap*`, `SpriteAtlas` 등 펫에 필요한 부분만 `Pet/`로 옮겨 HejoCore 상태에 맞게 연결한다. 원본의 대화 화면·Gate·History 등 펫 밖 의존은 가져오지 않고 D의 터미널 창 공개 메서드로 바꾼다.
- 그림과 LICENSE는 `Resources/Pet/`에 그대로 복사한다. 내용은 바꾸지 않는다.
- 진단용 계측 코드(`ThreeTapDiagnostics`, `HEJO_PERF_TESTING`)는 가져오지 않는다.

### 3단계 — 실제 Hermes 연결과 실사용 확인 (사용자 결정 2026-12-11, 2단계 판정 통과 뒤)

범위: 이 컴퓨터 관리자 계정의 Hermes(기본 프로필)에 Hermes 웹앱(대시보드)을 `127.0.0.1:9119`로 띄운다. 거기에 `hejo_app`을 설치·활성화하고 기존 `hejo` 플러그인을 비활성화한다(삭제 안 함). 실제 API로 계약을 실측하고 어긋난 곳을 고친다. 사용자가 사전 승인했으며(취침 중 위임), 계획 담당이 단계 plan을 승인한다. Hermes 본체 코드 수정 금지, `conduit_push` 건드리지 않음.

[확인 2026-12-11, 계획 담당 읽기 전용] 지금 `127.0.0.1:9119`에서 듣는 프로세스가 없다(Hermes 웹앱이 떠 있지 않음). Hermes 게이트웨이(`ai.hermes.gateway`)와 기존 hejo 쪽 서비스(launchd `io.github.hermes-hejo.hub`·`io.github.hermes-hejo.admin`)는 떠 있다. 기존 hejo의 launchd 서비스는 **이번에 건드리지 않고** 최종 보고에서 사용자 결정으로 넘긴다.

갈래(3단계 plan의 branches가 원본):

| 갈래 | 내용 | 담당 파일 | 선행 |
| --- | --- | --- | --- |
| K | verdict.md S1–S9 계약 정리, `AGENTS.md` 기존 플러그인 문구(3절 결정) | `docs/api-contract.md`, `docs/api-examples`, `AGENTS.md` | 없음 |
| P | 플러그인: S6 반영, 실측으로 드러난 어댑터·계약 어긋남 수정 | `plugin` | K |
| Q | HejoCore: S6(명시적 `null` 인코드) 반영 | `apps/macos/HejoCore` | K |
| R | 설치·제거 스크립트와 실측 도구 | `scripts/hermes` | P |

실제 설치 절차(구현 담당이 R의 스크립트로 실행):
1. 백업: 저장소 밖 `../hejo-logs/stage3/backup/`(권한 700)에 `$HERMES_HOME/config.yaml` 사본과 `$HERMES_HOME/plugins/` 이름 목록을 두고 sha256을 적는다. 비밀값 파일(`.env`, 키, 토큰)은 복사·출력하지 않는다.
[사용자 확인 2026-12-11] 연결 방식은 Conduit(`cogwheel0/conduit`, 이 호스트의 기존 `conduit` 플러그인)과 같게 한다. 공개 저장소 미러에서 확인한 Conduit 방식은 다음과 같다. 플러그인 `dashboard/manifest.json`의 `api`(FastAPI `router`)가 대시보드(`hermes serve`)에 `/api/plugins/<name>/`로 마운트되고, 대시보드 세션 인증으로 보호된다. 설치는 `hermes plugins install <원본> --ref <40자 커밋> --enable`, 그 뒤 Hermes를 한 번 재시작한다. 제거는 `hermes plugins remove <name>`. HEJO도 같은 경로·인증·설치 명령을 쓴다. 차이는 둘이다. (a) Conduit 앱은 게이트웨이 API 서버(`API_SERVER_KEY`) 연결도 지원하지만 HEJO v1은 대시보드 연결만 쓴다. (b) 대화 실행은 HEJO 플러그인이 Hermes 프로세스 안에서 `tui_gateway`를 부른다(U3, 실측 대상).

2. 웹앱 실행 방식: Conduit 데스크톱이 붙는 것과 같은 `hermes serve`(헤드리스 대시보드)를 `127.0.0.1:9119`로 띄운다. `hermes-agent` 소스에서 공식 서비스 등록·재시작 방법을 찾아 쓴다(`main_dashboard.py`의 관리형 서비스 처리 참고). 공식 등록이 macOS에 없으면 사용자 LaunchAgent 하나를 만든다(`127.0.0.1`만 바인드, 외부 주소 금지). 등록 파일 경로와 해제 명령을 기록한다.
3. 설치: Conduit과 같은 공식 명령을 쓴다. `hermes plugins install file://<구현 저장소 경로> --ref <대상 커밋 40자> --enable`. 저장소 최상위가 아니라 `plugin/` 하위에 플러그인이 있어 이 명령이 하위 경로를 받지 않으면, 소스(`hermes_cli/plugins_cmd.py`)가 허용하는 다른 공식 경로를 쓴다. 공식 경로가 없을 때만 대상 커밋의 `plugin/`을 `git archive`로 `$HERMES_HOME/plugins/hejo_app/`에 복사하고 `hermes plugins enable hejo_app`으로 켠다. 이 경우 사유를 기록한다. 심볼릭 링크 금지. 설치 스캔 경고는 기록한다. 필요한 의존이 Hermes 환경에 없으면 멈춘다(패키지 설치 금지).
4. 설정: 기존 플러그인은 `hermes plugins disable hejo`로 끈다(삭제 안 함). `config.yaml` 직접 편집은 공식 명령이 없을 때만 한다. 끝나면 `hermes plugins list`로 `hejo_app` 켜짐과 `hejo` 꺼짐을 확인한다.
5. 웹앱 시작·재시작. `/api/status`, `GET /api/plugins/hejo_app/health`(루프백 토큰은 웹앱 HTML에서 읽는다) 확인. 게이트 모드라 비밀번호가 필요하면 그 지점에서 HTTP 실측을 멈추고 사용자 목록에 넣는다.
6. 실측(`scripts/hermes`의 실측 도구, 결과는 `../hejo-logs/stage3/measure/`): U1–U3, 프로필 지정 세션 생성·턴·스트림·허락·질문(`multi_select` 포함)·설정 적용·컨텍스트. 임시 프로젝트 하나와 `hejo-test-` 접두 프로필 하나만 쓰고(고용 실측), 관리자 계정의 기존 프로필·세션은 바꾸지 않는다. 실측에서 모델 호출 비용이 드는 턴은 최소(짧은 프롬프트 몇 번)로 한다. 어긋나면 계약(K)·플러그인(P)을 고치고 설치본을 다시 복사한다.
7. 되돌리기 스크립트: `hermes plugins remove hejo_app`, `hermes plugins enable hejo`, 필요 시 백업 `config.yaml` 복원, 등록한 웹앱 서비스 해제, 재시작. 플러그인 DB(`$HERMES_HOME/hejo_app/`)와 실측용 프로필은 사용자 결정 전 지우지 않는다. 되돌리기는 **실행하지 않고** 작성·검토만 한다(설치 상태로 사용자에게 넘김).
8. 앱 빌드: `swift build -c release --package-path apps/macos/HejoApp`과 실행 방법을 보고서에 적는다. 로그인·키체인·화면 확인은 사용자 몫.

멈춤: 비밀번호 입력, Hermes 환경에 패키지 설치가 필요할 때, Hermes 본체 수정이 필요할 때, 기존 서비스(게이트웨이·기존 hejo 서비스)를 멈춰야 할 때, 계획에 없던 되돌리기 어려운 동작. 공개 저장소 생성·푸시는 3단계 뒤 사용자 승인.

3단계 끝: C1–C7 → impl-report 3단계 절(설치 상태, 백업·되돌리기 경로, 실측 결과와 계약 변경, 남은 `[미확인]`, 사용자 대기 목록) → 커밋 → 커밋 뒤 C1–C8과 설치본 health 재확인 → result.

### 4단계 — 다른 Mac에서 원격 접속 (사용자 결정 2026-12-11, 3단계 통과 뒤)

목표: 다른 Mac의 HEJO 앱이 Tailscale 안에서 아이디·비밀번호(Hermes 게이트 모드, Conduit과 같은 방식)로 이 호스트의 HEJO에 접속한다. 폰은 범위 밖이다(이후 Slack·Discord).

원칙:
- 대시보드는 **하나**만 둔다(플러그인 DB·턴 실행 중복 금지). 비루프백 경로로 들어오는 요청은 전부 게이트 인증을 거친다. 인터넷 공개(Tailscale Funnel 등)는 금지한다.
- 노출 방식은 `hermes-agent` 소스로 정한다. 후보 둘: (a) `tailscale serve`로 HTTPS를 받아 `127.0.0.1:9119`로 넘기고 `dashboard.public_url`을 그 주소로 둬서 게이트를 켠다, (b) Tailscale 주소에 바인드한다. **(a)에서 게이트가 꺼진 채 프록시되는 경로가 하나라도 있으면 (a)를 쓰지 않는다.** 게이트를 켜면 같은 Mac의 앱도 로그인한다(키체인에 한 번).
- `HERMES_DASHBOARD_BASIC_AUTH_SECRET`은 Hermes가 정한 위치에 고정한다(저장소·로그·보고서에 값 금지, 파일 600).
- 로그인 계정은 사용자의 기존 Hermes 대시보드 계정이다. 계정이 없거나 비밀번호 설정이 필요하면 그 지점에서 멈추고 사용자 몫으로 넘긴다(비밀번호 입력·생성 금지).

갈래(4단계 plan의 branches가 원본): K 계약(원격·게이트 모드 연결, 앱 주소 규칙) → P 플러그인(관리 호출이 루프백 토큰 없이 게이트 모드에서도 동작: 프로세스 안 호출 등) · C HejoCore(원격 기준 주소·HTTPS·Host, 게이트 로그인 흐름 시험) → D 앱 연결 화면(원격 주소 입력, 주소는 UserDefaults·자격은 키체인) · G 설치 스크립트(게이트 모드 서비스, 3단계 판정 R1 되돌리기 수정, R2 의존성 전후 기록).

검증:
- 게이트 모드 E2E는 **임시 `HERMES_HOME`의 별도 시험 대시보드**(다른 루프백 포트, 시험 전용 계정, 게이트 강제)에서 한다. 범위: 앱 HejoCore 로그인 → 플러그인 고용·전송·이벤트. 실제 관리자 계정·비밀번호는 쓰지 않는다. 끝나면 임시 폴더와 프로세스를 지운다.
- 실제 호스트 확인: 루프백 health, Tailscale 경로에서 비인증 401·로그인 화면 응답. 실제 원격 로그인은 사용자 확인 목록에 넣는다.

### 5단계 — 맥북 설치용 앱 패키징 (사용자 결정 2026-12-11, 4단계와 동시 진행)

속도 우선(사용자 지시): 4단계 갈래와 파일이 겹치지 않으므로 4단계 실행 중에 바로 시작한다. 선행 없음.

| 갈래 | 내용 | 담당 파일 |
| --- | --- | --- |
| Z | `HEJO.app` 번들 생성·zip 스크립트와 설치 안내 | `scripts/package` |

- `scripts/package/build-app.sh`: `swift build -c release --package-path apps/macos/HejoApp` → `HEJO.app/Contents/{MacOS/HejoApp, Info.plist, Resources/}`. 실행 파일 옆의 SwiftPM 리소스 번들(`HejoApp_HejoApp.bundle`)을 앱이 실제로 찾는 위치에 둔다(`Bundle.module` 탐색 경로를 코드로 확인). Info.plist에 `LSUIElement=true`, 번들 id는 개인 식별자 없는 상수, 최소 macOS 14. ad-hoc 서명(`codesign -s -`). 출력은 저장소 밖 또는 무시되는 `dist/`(`.gitignore`는 구현 담당이 공유 파일로 추가).
- `scripts/package/make-zip.sh`: `ditto -c -k --keepParent`로 zip을 만들고 sha256을 적는다.
- `scripts/package/README.md`: 맥북 설치 순서(Tailscale 로그인 → zip 받기 또는 소스 빌드 → 첫 실행 우클릭 → 열기 → 서버 주소와 Hermes 아이디·비밀번호 → 키체인 허용). 공증은 Apple 개발자 계정이 있을 때의 선택 단계로만 적는다.
- 검증: 스크립트 실행 → `HEJO.app` 생성, `codesign --verify`, `plutil -lint`, 앱을 실행해 프로세스가 뜨고 리소스 번들을 찾는지(로그 또는 `--self-check` 같은 비화면 확인) 확인한 뒤 종료. C5 통과.
- GitHub Release 업로드·공증은 사용자 결정. 하지 않는다.

### 6단계 — 버튼 동작 검증과 입력창 개선 (사용자 요구 2026-12-11, 4·5단계 판정 뒤)

요구: (1) 화면의 모든 버튼·메뉴가 의도대로 동작하는지 확인한다. (2) 입력창은 Conduit(`cogwheel0/conduit`)과 Paseo(`getpaseo/paseo`)의 입력창 중 HEJO에 맞는 기능만 적용한다. 마이크·음성은 제외하고, 마이크 자리 표시도 없앤다. 수락 기준 원본은 [controls.md](controls.md)다.

조사 근거(계획 담당, 2026-12-11): 두 저장소를 읽기 전용으로 조사했다. 이 호스트 Hermes(`tui_gateway`)에 있는 것: `session.interrupt`, `prompt.submit`(진행 중이면 steer, `queued: true`면 다음 차례), `image.attach_bytes`, `file.attach`, `image.detach`, `complete.slash`, `complete.path`, `session.compress`. 없는 것: `session.steer`, `prompt.cancel`, 큐 조회·편집, `session.context_breakdown`.

입력창 기능 결정:

| 채택 | 출처 | 비고 |
| --- | --- | --- |
| Enter 보내기 · Shift+Enter 줄바꿈 · ⌘↩ 항상 보내기 · **한글 IME 조합 중 보내지 않음** | 둘 다 | I1 |
| @ 멤버 자동완성(팝오버 키보드 선택, 이메일 모양 제외, 토큰) | Paseo·Conduit 패턴, 대상은 직원 | I2. `to`의 유일한 출처는 그대로 |
| 보내기↔정지 한 자리, Esc 정지, 초안 유지 | 둘 다 | I4. `session.interrupt` |
| 진행 중 보내기: 기본 대기(다음 차례), ⌥↩ 끼워 넣기 | Conduit(Send next·Steer), Paseo(정책) | I5. 대기열 편집·취소는 Hermes에 없어 제외 |
| `client_message_id`(UUID) 멱등 전송 | Conduit `submission_id` | 재시도 중복 방지 |
| 첨부: ＋ 파일 선택·이미지 붙여넣기·끌어 놓기, 업로드 칩, 한도(개당 16MB, 메시지당 이미지 10), 업로드 중 보내기 비활성 | 둘 다 | I7 |
| 칩 단축키 ⌘/ 모델 · ⌘⇧/ 추론 순환 · ⇧Tab 허용 순환, 진행 중 변경은 다음 턴 | Paseo | I6 |
| 빈 입력 ↑ 지난 메시지 불러오기, 주제별 초안 | Paseo·Conduit | I8·I10. **메모리만**(ARCHITECTURE: 본문 디스크 금지) |
| 컨텍스트 팝오버 | 둘 다 | I9. 압축은 제외 |

제외: 음성·받아쓰기·마이크, `/` 명령(직원별 명령 체계는 다음 작업), `@` 경로 멘션(@는 직원 지정에 씀), redirect·`/btw`·백그라운드, 큐 편집, 초안 디스크 저장, 모바일·Open WebUI 전용 기능.

계약 추가(K가 `docs/api-contract.md`에 쓰고, P·C는 이 문단을 기준으로 동시에 구현한다):
- `POST /topics/{topic_id}/messages` 본문에 `client_message_id: str`(선택, 24시간 안에 같은 값이면 처음 응답을 그대로 돌려줌), `attachments: [attachment_id]`(선택), `mode: "queue" | "steer"`(기본 `queue`)를 더한다. `queue`는 그 직원의 진행 중 전달이 끝난 뒤 시작한다(`deliveries[].state = queued`). `steer`는 진행 중이면 Hermes `prompt.submit`으로 끼워 넣고, 진행 중이 아니면 `queue`와 같다.
- `POST /topics/{topic_id}/attachments` `{name, mime, data_base64}` → `201 {id, name, mime, size, kind: "image"|"file"}`. 저장은 `$HERMES_HOME/hejo_app/attachments/`(개인 칸, 7일 뒤 정리). 오류: `413 attachment_too_large`, `400 too_many_attachments`(전송 시 이미지 10 초과), `404 attachment_not_found`. 전달 시작 때 플러그인이 수신자 세션에 `image.attach_bytes`·`file.attach`로 붙인다.
- `POST /topics/{topic_id}/interrupt` `{profiles?: [profile]}` → `{interrupted: [delivery_id]}`. 없으면 그 주제의 진행 중 전달 전부. 끝난 전달은 `failed`(`interrupted`), 답 메시지는 `cancelled`.
- HejoCore 공개 API 이름(D·E가 미리 씀): `PluginClient.sendMessage(topicID:text:to:clientMessageID:attachments:mode:)`, `PluginClient.uploadAttachment(topicID:name:mime:data:) -> Attachment`, `PluginClient.interrupt(topicID:profiles:)`, `enum SendMode { queue, steer }`.

버튼 검증:
1. 화면의 버튼·메뉴는 화면 모델의 이름 있는 동작(`TerminalAction`, `PetAction`)을 부르도록 정리한다.
2. `ControlInventoryTests`(HejoApp 시험): [controls.md](controls.md)의 모든 ID마다 동작 시험이 있는지 단정한다. 각 시험은 모의 전송으로 **실제로 나간 요청**(메서드·경로·본문)과 화면 모델 상태를 확인한다. ID가 하나라도 빠지면 실패한다.
3. AX 스모크(`scripts/ui-smoke`): 4단계의 게이트 모드 시험 대시보드(임시 `HERMES_HOME`)에 앱을 연결해 띄운다. 손쉬운 사용 API로 controls.md 중 화면에서 누를 수 있는 항목(T1, G1, G3, C1–C4, H1, I1–I4, I6, M1)을 실제로 누르고, 플러그인 DB·이벤트로 결과를 확인한다. 손쉬운 사용 권한은 사용자 몫이다. 권한이 없으면 실행하지 않고 `[미검증]`과 사용자 수동 확인 목록으로 남긴다.
4. 빠진 조작 C5–C7(직원 담당 지정·해제·빼기, 프로젝트 이름 수정·삭제, 주제 보관)은 v23 요소 안의 문맥 메뉴로 추가한다.
5. 펫 P3: 말풍선 바로 답하기는 그 말풍선의 주제로 보낸다(2단계 E 보고의 제한 해소).

도구·스킬 사용 표시(사용자 요구 2026-12-11, 기존 `hejo` 저장소 방식 참고):
- 참고한 원본(계획 담당이 임시 폴더로 읽고 삭제): 기존 앱 `app/Sources/TypingRow.swift`의 `WorkingControlRow`, `ConversationView.swift`의 작업 줄 구성. 방식은 이렇다. 진행 중인 직원 답 아래 한 줄에 최신 활동 문구(도구 진행 글의 둘째 줄, 없으면 "답변을 준비하고 있습니다" 또는 "답변을 작성하고 있습니다")를 반짝임으로 보여 준다. 옆에 경과 초와 원형 중지 버튼을 둔다. 중지하면 "중지를 요청했어요"로 바뀐다. 기존 앱은 게이트웨이 `display.tool_progress` 진행 글을 받아 썼다.
- HEJO의 출처: 이 호스트의 `tui_gateway`가 세션 이벤트 `tool.start {tool_id, name, context, args?}`, `tool.complete`, `tool.generating {name}`, `thinking.delta`·`reasoning.available`을 낸다. 세션 기본 `tool_progress_mode`는 `all`이다. 전역 설정을 바꾸는 `config.set tool_progress`는 쓰지 않는다. 스킬은 이름이 `skill`로 시작하는 도구(`skill_view` 등)로 구분한다.
- 계약 추가(K): 이벤트 `message.activity`(10번째) `{topic_id, message_id, delivery_id, author_profile, activity: {id, kind: "tool"|"skill"|"thinking", name, label, context(최대 120자) | null, state: "running"|"done"|"failed", started_at, ended_at | null}}`. 보관·재생 대상이다(delta와 다름). Message(직원 답)에 `activities: Activity[]`(최대 50개, 넘으면 오래된 것부터 버리고 `activities_truncated: true`)를 더한다. 저장은 `message_activities` 표다. `args` 원문은 저장하지 않는다. `scripts/check-examples.py`의 이벤트 수·순서 상수와 `events.sse`를 10종으로 바꾼다.
- 어댑터(P): `tool.start`→`activity running`, `tool.complete`→`done`(오류면 `failed`), `tool.generating`→`running`(이름만), `thinking.delta`·`reasoning.available`→`thinking running`(내용은 저장하지 않음). `FakeHermes`에 도구·스킬 시나리오를 더한다.
- 화면(D): 진행 중 직원 답 아래 작업 줄(아바타, 최신 활동 문구 "도구 · 이름 · 요약" 또는 "스킬 · 이름", 경과 초, 그 직원만 중지, 동작 줄이기면 반짝임 없음)과, 끝난 답 아래 접힌 "도구 N개 · 스킬 M개 사용" 목록. controls.md H4·H5.
- 펫(E): 작업 중 자세와 말풍선 "작성 중"에 최신 활동 이름을 붙인다(기존 펫 말풍선 종류 안에서).

프로젝트 작업 폴더(사용자 결정 2026-12-11):
- 배경: 지금은 플러그인이 `session.create`에 `cwd`를 넘기지 않아 Hermes가 "작업 공간 없음"으로 대시보드 프로세스의 시작 폴더를 쓴다. LaunchAgent `app.hejo.hermes-web`에는 `WorkingDirectory`가 없어 그 폴더는 launchd 기본값(`/`)으로 보인다([추정], plist 확인). 프로젝트 데이터(이름·멤버·주제·메시지)는 원래 플러그인 DB에 저장되므로 폴더가 없어도 프로젝트는 만들어진다.
- 결정: 모든 프로젝트는 서버 Mac의 작업 폴더를 하나 가진다. 기본은 `~/HEJO/<프로젝트 이름>`(이름을 파일 이름에 안전하게 바꾸고, 이미 있으면 ` 2`, ` 3`을 붙임)이고 플러그인이 만든다. 사용자가 다른 기존 폴더를 지정할 수 있다(존재해야 함, 홈 아래만 허용). 폴더 없는 프로젝트는 허용하지 않는다.
- 계약(K): `Project.workspace_path str`(서버 절대 경로, `~` 펼침). `POST /projects`에 `workspace_path?`를 더한다(없으면 기본 생성). `PATCH /projects/{id}`에 `workspace_path?`를 더한다(진행 중인 직원 세션이 있으면 `409 project_busy`). **새 경로** `GET /fs/complete?path=`(서버 경로 자동완성, 홈 아래 폴더만, Hermes `complete.path` 또는 직접 나열). 오류: `400 invalid_workspace`(홈 밖·없음·폴더 아님), `409 workspace_in_use`(다른 HEJO 프로젝트가 같은 폴더 사용). 기존 프로젝트 이행: 스키마 이행 때 `workspace_path`가 없으면 기본 폴더를 만든다.
- 플러그인(P): 모든 (주제, 직원) 세션을 `session.create {cwd: workspace_path}`로 연다. 폴더가 바뀌면 쉬고 있는 세션은 `session.cwd.set`으로 옮기고, 진행 중이면 막는다. 같은 폴더를 Hermes 프로젝트(`hermes_cli.projects_db`, 그 프로필 범위)에 이름 있는 프로젝트로 등록한다. 등록 실패는 경고만 하고 진행한다.
- 앱(D): 새 프로젝트 창에 "작업 폴더" 칸(기본값 미리보기, 서버 자동완성)을 둔다. 프로젝트 박스 문맥 메뉴에 **Finder에서 보기**·**경로 복사**·폴더 바꾸기를 둔다. Finder에서 보기는 앱이 같은 Mac의 서버(루프백 주소)에 붙어 있을 때만 켜지고 `NSWorkspace.activateFileViewerSelecting`을 쓴다. 다른 Mac에서는 비활성과 함께 경로 복사만 안내한다. 직원 정보 팝오버(C8)에 폴더 경로를 표시한다.
- controls.md: G6(Finder에서 보기), G7(경로 복사), G8(폴더 바꾸기), G3 확장(작업 폴더 칸).

갈래(속도 우선, 선행 없음. 6단계 plan의 branches가 원본): K 계약(`docs/api-contract.md`, `docs/api-examples`, `scripts/check-examples.py`), P 플러그인(`plugin`), C HejoCore(`apps/macos/HejoCore`), D 터미널·입력창·동작 시험(`Terminal` 소스·시험), E 펫 동작 시험·P3(`Pet` 소스·시험), U AX 스모크(`scripts/ui-smoke`). 공유 파일(구현 담당만): `App/`, `Package.swift`, impl-report, handoff·verdict·controls.md(복사만). D·E는 위 HejoCore API 이름으로 먼저 작성하고, 구현 담당이 C와 합친 뒤 빌드한다.

### 7단계 — 설정 창 (사용자 결정 2026-12-11, 6단계 판정 뒤)

요구: Conduit 설정 창을 참고해 HEJO 설정 창을 만든다. 범위는 필수 탭(일반·연결·알림·채팅·펫·정보)과 권장 탭(직원·안전·프로젝트) 전부다. **모든 설정은 실제로 동작해야 한다**(목업 금지). 수락 기준 원본은 [controls.md](controls.md) '설정 창' 표(S*)다. 설정마다 "바꾸면 무엇이 실제로 달라지는지"를 시험으로 확인한다.

근거(계획 담당, 소스 읽기): Conduit `desktop/crates/app/src/views/settings/*`(일반·알림·계정·Hermes·채팅·데이터). Hermes: `PUT /api/config?profile=`(디스크 설정에 깊게 합쳐 저장, `hermes_cli/web_routers/config_env.py`), `GET /api/config`, `POST /api/model/set {scope:"main", provider, model}`(새 세션부터 적용, `web_routers/models.py`), `approvals.mode`(기본 `smart`, `manual`·`smart`·`off`)·`approvals.timeout`(기본 300초, `config_defaults.py`), 툴셋·스킬 켜기(계약 1.4).

저장 위치 원칙:
- 앱 설정은 UserDefaults에 둔다. 비밀값 금지.
- 직원·안전 설정은 그 Hermes 프로필 설정에 둔다. 플러그인이 프로세스 안 관리 호출로 바꾸고, Slack·Discord 같은 다른 경로에도 적용된다는 점을 화면에 적는다.
- 프로젝트 기본 폴더는 플러그인 DB `meta`에 둔다.

탭별 실제 동작:
- **일반**:
  - 로그인 시 열기: `SMAppService.mainApp` 등록·해제와 시스템 상태 표시. `HEJO.app`으로 실행할 때만 켜지고, 아니면 사유를 표시한다.
  - 메뉴 막대 아이콘 보이기: 숨기면 펫 우클릭 메뉴에 설정 열기를 둔다.
  - 터미널 열기 전역 단축키: Carbon `RegisterEventHotKey`로 등록한다. 등록에 실패하면 충돌 문구를 띄운다.
  - 테마: `NSApp.appearance`를 시스템·라이트·다크로 바꾼다.
  - 동작 줄이기: 시스템 따름·항상 켬.
- **연결**:
  - 서버 목록(이 Mac·원격 주소)과 사용 중 서버 전환. 전환하면 실제로 다시 연결한다.
  - 상태 표시: `/api/status`, `/health`의 계약 버전, 로그인 모드, 지연.
  - 다시 로그인, 로그아웃(그 서버의 키체인 항목 삭제), 서버 추가·삭제.
- **알림**:
  - `UNUserNotificationCenter` 권한을 요청하고 시스템 설정 열기를 둔다.
  - 종류별 켜기: 허락 대기·질문·답 완료·실패. 이벤트가 오면 실제로 알림을 보낸다.
  - 펫 말풍선과 시스템 알림 중 고르기, 소리. 앱이 앞에 있을 때는 시스템 알림 대신 앱 안 표시.
- **채팅**:
  - Enter로 보내기 또는 ⌘↩로 보내기. 입력창 키 처리가 실제로 바뀐다.
  - 답하는 중 보내기 기본값: 대기·끼워 넣기.
  - 도구·스킬 표시: 자세히·요약·끔. 작업 줄과 사용 목록 표시가 바뀐다.
  - 메시지 버튼(복사·다시 시도) 표시.
- **펫**: 기존 `PetSettingsWindow`의 항목을 이 탭으로 옮기고, 기존 창과 메뉴 항목 "펫 설정…"은 설정 창의 펫 탭을 연다(덧대기 금지, 옛 창 제거).
- **직원**:
  - 직원 목록, 직원별 기본 모델(`POST /api/model/set`), 기본 추론(프로필 설정).
  - 툴셋·스킬 켜기·끄기, 연결이 필요한 도구 표시.
  - 비싼 모델은 Hermes가 확인을 요구하면 확인 질문을 띄운다.
- **안전**:
  - 직원별 승인 모드(`approvals.mode`)와 시간 제한(`approvals.timeout`).
  - `off`로 바꿀 때는 확인 질문을 띄우고, 다른 경로에도 적용된다는 경고를 보인다.
- **프로젝트**:
  - 새 프로젝트 기본 폴더 위치(기본 `~/HEJO`, 홈 아래만).
  - 보관한 주제 보기·복원. **새 경로** `POST /topics/{id}/unarchive`.
- **정보**:
  - 앱·Hermes·계약 버전.
  - 로그 폴더 열기(같은 Mac일 때만).
  - 진단 정보 복사: 주소·계정·토큰·경로는 지운다.

계약 추가(K):
- `GET /agents/{profile}/config` → `{model:{provider,id}|null, reasoning|null, approvals:{mode, timeout}, toolsets:[{name,enabled,configured}], skills:[{name,enabled}]}`
- `PUT /agents/{profile}/config` 부분 저장 → 같은 모양
  - 모델은 `/api/model/set`으로, 승인·추론은 `/api/config?profile=`로 바꾼다.
  - Hermes 확인 요구는 `409 confirmation_required {message}`로 돌려주고, 같은 본문에 `confirm: true`를 붙여 다시 보내면 적용한다.
- `PUT /agents/{profile}/toolsets/{name} {enabled}`, `PUT /agents/{profile}/skills/{name} {enabled}`
- `GET|PUT /settings {workspace_root}`
- `POST /topics/{id}/unarchive`
- 오류: `400 invalid_value`, `404 profile_not_found`, `409 confirmation_required`.

검증:
1. `SettingsEffectTests`(HejoApp 시험): controls.md S* 각 행마다 값을 바꾼 뒤 실제 효과를 단정한다. 예: 키 처리, `NSApp.appearance`, 등록 호출, 알림 게시 호출, 다시 연결 요청, 키체인 삭제. 시스템 API(SMAppService·핫키·알림 센터)는 얇은 프로토콜 뒤에 두고, 시험에서 호출 기록을 확인한다.
2. 직원·안전·프로젝트 탭은 시험 대시보드(임시 `HERMES_HOME`) E2E로 확인한다. 바꾼 뒤 Hermes `GET /api/config?profile=`과 모델 할당을 다시 읽어 값이 실제로 바뀌었는지 단정한다. 실제 관리자 프로필은 건드리지 않는다.
3. `scripts/ui-smoke`에 설정 창 항목을 추가한다(권한이 있을 때).
4. 실제 Mac에서만 되는 항목은 사용자 확인 목록에 남긴다: 로그인 항목, 알림 권한 창, 전역 단축키 충돌.

갈래(속도 우선, 선행 없음):
- K 계약: `docs/api-contract.md`, `docs/api-examples`
- P 플러그인: `plugin`
- C HejoCore: `apps/macos/HejoCore/Sources`, `apps/macos/HejoCore/Tests`
- S 설정 창과 앱 서비스: `apps/macos/HejoApp/Sources/HejoApp/Settings`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings`
- D 터미널 반영(채팅·알림 설정을 읽어 동작): `Terminal` 소스·시험
- E 펫 탭 이전: `Pet` 소스·시험
- U 스모크: `scripts/ui-smoke`

공유 파일: `App/`(메뉴 항목·설정 창 열기·알림 연결), `Package.swift`, impl-report, handoff·verdict·controls.md(복사만).

### 8단계 — 7단계 결함 수정과 마무리 보완 (2026-12-11, 7단계 부분 완료 판정 뒤)

원본: [verdict.md](verdict.md) '7단계 판정'의 B1·F2·F3·F4·G1·R7.

| 갈래 | 내용 | 담당 파일 |
| --- | --- | --- |
| K | 계약: `PUT /agents/{p}/config`의 `model: null` 금지(`400 invalid_value`), 추론 되돌림 규칙(Hermes가 받는 값만, 없으면 금지), `steer`의 실제 의미(F3 실측 결과에 맞춤). 예시 갱신 | `docs/api-contract.md`, `docs/api-examples` |
| P | B1 플러그인 쪽(`model: null` 거절, 추론 규칙), F3 실측 결과 반영, F4 `projects_db` 등록 실패 기록 | `plugin` |
| S | B1 직원 탭에서 모델 되돌리기 제거, 추론 규칙 반영, 효과 시험 갱신 | `apps/macos/HejoApp/Sources/HejoApp/Settings`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings` |
| D | F2 프로젝트 박스·주제 행 접근성 누르기, F3 ⌥↩ 문구 또는 숨김 | `apps/macos/HejoApp/Sources/HejoApp/Terminal`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal` |
| G | G1 `service.sh` 재등록 경합, R7 실제 호스트 쓰기 E2E 스크립트(`hejo-test-1`만, 쓰기 → 다시 읽기 → 원래 값 복원), F3 실측 스크립트(짧은 턴 2번), F4 확인 | `scripts/hermes` |
| U | AX 스모크가 F2로 `AXPress`를 쓰게 변경 | `scripts/ui-smoke` |

F3 실측 규칙:
- 시험 대시보드에서 하거나, 실제 호스트에서는 `hejo-test-1`만 쓴다. 모델 호출은 짧게 2번까지 한다.
- `display.busy_input_mode`는 읽기만 하고 바꾸지 않는다.
- 결과가 "끼워 넣기 보장"이 아니면 화면은 실제 동작을 말하는 문구로 바꾸거나 ⌥↩를 숨긴다.

R7 규칙:
- 시작 전에 `hejo-test-1`의 원래 값(모델·추론·승인 모드·시간 제한·툴셋 하나·스킬 하나)을 기록한다.
- 각 쓰기 뒤 Hermes를 다시 읽어 단정하고, 끝나면 원래 값으로 복원했는지 단정한다.
- 다른 프로필의 설정 파일은 실행 전후 sha256이 같아야 한다. 값은 로그에 쓰지 않고 해시만 쓴다.

### 9단계 — F4 등록 보충과 공개 준비 (사용자 지시 2026-12-11)

1. **F4 등록 보충(P):** 플러그인이 시작할 때와 스키마 이행 직후 한 번, 작업 폴더가 있는 모든 프로젝트를 확인한다. 그 프로젝트 멤버 프로필마다 Hermes `projects_db`에 이 폴더가 이름 있는 프로젝트로 등록돼 있는지 보고, 없으면 등록한다.
   - 멱등이어야 하고, 이미 있으면 아무것도 하지 않는다.
   - 실패하면 프로필 이름과 사유 코드만 로그에 남기고 계속한다.
   - 실제 호스트에서는 설치 → 서비스 재시작 → `scripts/hermes/check-projects-db.sh`로 확인한다. 등록 수를 보고하고, 실패가 있으면 사유를 적는다.
   - 이 쓰기는 멤버 프로필들의 Hermes 프로젝트 목록(`projects.db`)에만 하는 의도된 기능 쓰기다. 프로필 설정 파일(`config.yaml`)은 전후 sha256이 같아야 한다.
2. **공개 준비(구현 담당):**
   - 계획 담당 폴더의 최신 `handoff.md`·`verdict.md`·`controls.md`·`plan-review.md`·`contract-review.md`를 worktree로 복사해 커밋한다.
   - impl-report에 9단계 절을 쓴다. 저장소 이름이 바뀐 사실(`airport-HEJO`)도 적는다.
   - 브레인스토밍·이전 보고의 `project-HEJO` 표기는 기록이므로 고치지 않는다.
3. **공개 전 검사:** 커밋 뒤 깨끗한 작업 트리에서 C1–C8을 실행하고, 로그 첫 줄에 해시를 남긴다. `.private-patterns`는 없으므로 기본 패턴으로만 검사하며, 이 사실을 보고한다.
4. 푸시는 하지 않는다. 계획 담당이 검토한 뒤 푸시 대상 `origin`(`airport-HEJO`) `main` ← 최종 커밋을 사용자 승인 화면에 올린다.

### 10단계 — 고객 채널: flowave에 고객 DM 주제 연결 (사용자 결정 2026-12-11, 9단계 통과 뒤)

목표: 흑우(`black-cow`)가 인스타그램 DM·네이버 톡톡으로 받은 고객 문의가 HEJO 프로젝트 **flowave**에 **고객 1명당 주제 1개**로 나타난다. 사장은 그 주제에서 흑우의 카드(답장 초안 등)를 보고, 버튼(승인·거절·의견·종결)이나 글로 답한다. 그 고객 일은 그 주제에서만 다룬다. 기존 hejo의 대화·주제는 가져오지 않는다(사용자 결정). 새 DM부터 주제가 생긴다.

**조사 결과(계획 담당, 사용자 허용 범위 읽기 전용, 2026-12-11).**
- 흑우의 고객 흐름은 `~/.hermes/profiles/black-cow/plugins/instagram-dm/`(watch·feed·naver_talk)과 공용 라이브러리 `~/.hermes/plugin-store/team-kit/lib/hermes_team_services/`(`delivery.py`·`conduit_chat.py`·`learning.py`)에 있다.
- 보내는 곳은 두 방식이다.
  - **기존 hejo 방식**(`delivery.platform == "hejo"`): 기존 hejo 게이트의 Unix 소켓 `/local/v1/*`에 글을 쓴다. 사장 답은 기존 hejo가 Hermes **게이트웨이 플랫폼**으로 흑우에게 넘기며, 승인 검사(`hejo_source`, `pre_gateway_dispatch`)가 게이트웨이 세션 정보(`platform=hejo`, `chat_id=room:…`, `user_id=owner`)에 의존한다. 새 HEJO의 주제(tui_gateway 세션)는 이 정보를 줄 수 없어 **이 방식은 옮기지 않는다**.
  - **Conduit 방식**(`customer_chat.delivery == "conduit"`): 흑우가 **고객마다 Hermes 세션 하나**를 자기 `state.db`에 만든다(`conduit_chat.ensure_session`: id `<source>_<sha256(source\nkey)[:32]>`, `source`는 `instagram`·`naver_talk`, `cwd`는 소유자 설정의 고객 채널 폴더, 제목은 고객 표지). 카드는 그 세션에 `conduit_show` 도구 호출과 결과 한 쌍으로 붙인다(`append_card`: 보드 `{cards, next, markdown}`, 어시스턴트 행 `display_metadata.customer_delivery_id`로 중복 방지, 세션 턴 임대를 잡고 바쁘면 `TurnBusy` 뒤 180초 재시도). 사장의 답은 **그 세션의 평범한 사용자 턴**이다. 흑우의 `pre_llm_call` 훅이 세션을 고객에 대응시키고(`watch.conduit_customer`, 압축 계보의 뿌리 세션 기준) 흑우가 `instagram_dm_decide`로 처리한다. 버튼 글자는 `DRAFT_ACTIONS = 승인·거절·의견·종결`, `DECISION_ACTIONS = 의견·종결`.
- **결정: 새 HEJO는 Conduit 방식에 붙는다.** Conduit 앱이 하는 일을 HEJO가 한다. 흑우 코드·team-kit은 바꾸지 않는다. Hermes 본체도 바꾸지 않는다.
- 실제 호스트 준비(계획 담당 완료): 시험 프로젝트·`~/HEJO/hejo-measure`·프로필 `hejo-test-1` 삭제. HEJO 프로젝트 `flowave`(`proj_e2b2118f7e2d`, 작업 폴더 `~/flowave`, 멤버·담당 `black-cow`) 생성. **흑우의 실제 전환(`customer_chat.delivery`를 `conduit`으로, 소유자 설정의 고객 채널 프로젝트 `flowave`·폴더 `~/flowave`)은 사용자 승인 뒤 계획 담당이 한다.** 구현 담당은 실제 흑우·전역 설정·소유자 설정을 쓰지 않는다.

**동작 설계.**
1. **고객 채널 연결(프로젝트 설정).** 프로젝트에 `customer_channel = {profile, sources}`(또는 `null`)을 둔다. `profile`은 그 프로젝트 멤버여야 하고(`422 not_a_member`), `sources`는 `instagram`·`naver_talk`의 비지 않은 부분집합이다. 한 프로필은 한 프로젝트에만 연결된다(`409 customer_channel_in_use`). 연결을 끊어도 만들어진 주제는 그대로 둔다.
2. **발견(플러그인, 주기 5초 + 시작 때).** 연결된 프로필의 Hermes `state.db`를 **읽기 전용**으로 연다(Hermes 라이브러리 `hermes_state.SessionDB(read_only=True)`. 프로필 홈은 플러그인이 이미 프로필 경로를 찾는 방식과 같게). `source`가 `sources`에 있고 압축 계보의 **뿌리 세션**이며 `cwd`의 실제 경로가 프로젝트 `workspace_path`와 같은 세션마다, 아직 주제가 없으면 주제를 만든다.
   - 주제 제목 = Hermes 세션 제목(없으면 `고객 <source> <id 앞 6자>`), 앞뒤 공백 정리 뒤 120자 제한. 주제의 (주제, 직원) 세션은 그 프로필로, `hermes_session_id` = 그 뿌리 세션 id로 미리 묶는다. **HEJO가 새 Hermes 세션을 만들지 않는다.**
   - 주제에 `origin = {kind: "customer", source, hermes_session_id}`을 저장한다. 같은 Hermes 세션에 주제는 하나뿐이다(UNIQUE). 사용자가 보관한 주제는 다시 만들지 않는다. 고객이 다시 문의하면 그 보관 주제를 되살린다(보관 해제 + `topic.updated`).
   - 이미 있던 고객 세션(전환 직후 첫 발견)도 위 규칙대로 주제를 만든다. 기존 hejo의 대화는 가져오지 않는다.
3. **카드·글 가져오기.** 묶인 주제마다 Hermes 기록(압축 계보 전체, `conduit_chat.history`와 같은 읽기 규칙)에서 **`display_metadata.customer_delivery_id`가 있는 어시스턴트 행만** 가져온다. 이 행들이 흑우가 턴 밖에서 붙인 고객 카드·알림이다. HEJO 턴의 답은 이미 스트리밍으로 저장되므로 가져오지 않는다.
   - `conduit_show` 도구 호출 행 → 직원 메시지(`author_profile` = 연결 프로필, `state: completed`)에 `card = {cards, next, markdown}`를 싣고 `text` = `markdown`.
   - 도구 호출이 없는 행 → 같은 직원 메시지(`card: null`, `text` = 본문).
   - 중복 방지 키는 Hermes `message_uid`다(UNIQUE). 가져온 메시지는 `message.created`를 낸다. 주제의 마지막 메시지 시각·안 읽음·알림은 직원 답과 같다.
   - 보드를 읽지 못하면(`arguments` JSON 오류 등) `card: null`, `text` = 원문 대신 "카드를 읽지 못했어요"로 저장하고 로그에 행 id와 사유 코드만 남긴다.
4. **사장의 답.** 주제의 글 보내기·버튼은 기존 전달 흐름 그대로다(받는 직원 = 담당 = 연결 프로필, `prompt.submit`은 묶인 세션을 `session.resume`해서 한다). 카드의 `next` 버튼은 그 글자를 **그대로 사용자 메시지로 보낸다**(`POST /topics/{id}/messages {text: 버튼 글자}`). 마지막 카드의 버튼만 누를 수 있고, 그 뒤 메시지가 생기면 이전 카드의 버튼은 꺼진다.
   - 흑우의 카드 붙이기와 HEJO 턴이 겹치면 흑우 쪽이 `TurnBusy`로 기다린다(흑우 코드의 기존 재시도). HEJO는 따로 처리하지 않는다.
   - 압축으로 세션 끝(tip)이 바뀌어도 HEJO는 뿌리 id를 저장하고 이어 간다. `session.resume`에 뿌리 id를 줘도 tip에서 이어지는지 Hermes 소스로 확인해 계약에 등급을 적는다. 안 되면 어댑터가 `get_compression_tip`으로 tip을 구해 넘긴다.
5. **화면(앱).** 카드 메시지는 카드 모양으로 그린다(제목·섹션·항목 글, 넘치면 접기). 그리지 못하는 모양이면 `markdown`을 글로 보여 준다. `next` 버튼을 카드 아래에 둔다. 고객 주제 행에는 출처 표시(인스타·톡톡)를 붙인다. 프로젝트 화면에 "고객 채널" 연결 상태와 켜기·끄기(직원·출처 선택)를 둔다. 모든 버튼은 controls.md 규칙대로 효과 시험과 AX 이름을 갖는다.
6. **권한·안전.** 플러그인은 연결 프로필의 `state.db`를 **읽기만** 한다(쓰기는 기존 턴 경로로 Hermes가 한다). 흑우의 설정·소유자 설정·다른 프로필 데이터를 읽지 않는다. 로그에 고객 이름·글을 쓰지 않는다(세션 id 앞 8자·개수만).

| 갈래 | 내용 | 담당 파일 | 선행 |
| --- | --- | --- | --- |
| K | 계약: `Project.customer_channel`, `PUT·DELETE /projects/{id}/customer-channel`, `Topic.origin`, `Message.card`, 오류 `customer_channel_in_use`, 발견·가져오기·버튼 규칙(위 1–4), 스키마 3 이행, 이벤트, 예시. `session.resume`과 압축 tip 확인 결과의 등급 | `docs/api-contract.md`, `docs/api-examples` | 없음 |
| P | 플러그인: 스키마 3(데이터 보존 이행), 연결 API, 발견·가져오기 작업(시작 때 + 5초), 묶인 세션 이어 쓰기, 시험(실제 `hermes_state.SessionDB`와 team-kit `conduit_chat.append_card`로 임시 홈에 만든 고객 세션 사용) | `plugin` | K |
| C | HejoCore: `CustomerChannel`·`TopicOrigin`·`CustomerCard` 모델과 디코드·리듀서, 연결 API 클라이언트, 시험 | `apps/macos/HejoCore` | K |
| D | 앱: 카드 그리기·`next` 버튼·마지막 카드만 활성, 주제 행 출처 표시, 프로젝트 화면 고객 채널 켜기·끄기, 효과 시험, AX 이름 | `apps/macos/HejoApp/Sources/HejoApp/Terminal`, `apps/macos/HejoApp/Tests/HejoAppTests/Terminal` | C |
| G | 운영: `scripts/hermes/customer-channel.sh status`(읽기 전용: 흑우 전환 값 `customer_chat.delivery`, 소유자 설정의 고객 채널 키 **존재 여부만**, 고객 세션 수. 값·이름·경로는 출력하지 않음), `enable`·`disable`(백업 → 두 설정 쓰기 → 다시 읽기, `disable`은 백업으로 복원. **실제 호스트에서는 실행하지 않는다**, 임시 홈 시험만), 임시 Hermes E2E(`e2e-customer.sh`: 임시 홈에 흑우 흉내 프로필 → `append_card`로 고객 2명 카드 → HEJO 주제 2개·카드 가져오기 → 버튼 글 전송이 그 세션의 사용자 턴으로 들어감 확인) | `scripts/hermes` | P |
| U | AX 스모크에 고객 주제·카드 버튼 시나리오 추가(시험 대시보드) | `scripts/ui-smoke` | D |

규칙:
- 읽기 허용(사용자 승인 2026-12-11): `~/.hermes/profiles/black-cow/plugins/instagram-dm/*.py`·`tests`, `~/.hermes/plugin-store/team-kit/lib/`(소스만), `~/.hermes/bin/hermes-naver-talk`. 그 밖의 `~/.hermes` 아래(설정·`.env`·소유자 설정·`state.db`·로그)는 열거나 목록을 보지 않는다. `customer-channel.sh status`가 실행 중에 읽는 것만 허용한다.
- 시험은 임시 홈에서만 한다. 실제 흑우 `state.db`에 쓰지 않고, 실제 고객에게 아무것도 보내지 않는다. 실제 호스트에서는 설치 → 재시작 → health 200 → `customer-channel.sh status`(읽기 전용)까지만 한다.
- 실제 `~/HEJO`에 시험 폴더를 만들지 않는다. 실제 flowave 프로젝트의 고객 채널 연결은 계획 담당이 검토 뒤에 켠다.
- 커밋 뒤 깨끗한 트리에서 C1–C8, 로그 `../hejo-logs/stage10/post-commit/`(첫 줄 해시). `.private-patterns`는 계획 담당 폴더(주 작업 트리) 최상위에 있고 `scripts/check-private.sh`가 주 작업 트리에서 자동으로 찾는다(9단계 뒤 계획 담당이 C5 466파일·C8 통과 확인). 구현 담당은 그 파일을 열거나 복사하지 않는다.

### 마무리(구현 담당) · 검토(계획 담당)

2단계 모든 갈래를 같은 작업 폴더에서 합친 뒤 C1–C7을 실행하고 `docs/changes/hejo-v1/impl-report.md`를 작성해 커밋한다. 커밋 직후 깨끗한 작업 트리에서 C1–C8을 다시 실행해(로그 첫 줄에 `git rev-parse HEAD`) `result`에 그 해시·종료 코드·로그 경로를 적는다. 1단계 끝과 같은 규칙이다: 커밋 전 C8은 증거로 쓰지 않고, 실패하면 기록을 고쳐 쓰지 않은 채 보고한다. 포함할 것: BASE와 브랜치, 갈래별 변경 파일과 커밋, 계약 변경 커밋, C1–C8 결과(명령·종료 코드·로그 경로), AC1–AC13별 근거 시험·파일, 도달 증거 수준, `[미확인]` 계약 항목, `[미검증]` 범위와 사용자 수동 확인 목록, `subagentRuns`. 계획 담당이 AC별로 대조해 `verdict.md`를 쓴다. 판정이 완료면 `main`에 fast-forward로 반영하고 푸시는 사용자가 화면에서 승인한다.

## 10. 가정·미확정 사항과 착수 차단

- [가정·에이전트 제안] 상태 단어 대응(HOLDING·PAGING·BOARDING·DEPARTED·DELAYED·STANDBY·OPEN), 편명 형식, 다크 테마 채팅 카드. 사용자가 바꾸면 계약부터 고친다.
- [미확인] Hermes의 세션별 모델·추론·권한 지정, 토큰 사용량, `clarify` 질문 형식. 확인 못 하면 A가 `[미확인]`으로 표시하고 B·C·D는 대역 뒤에서 구현하며 실제 동작으로 보고하지 않는다. 착수는 막지 않는다.
- [사용자 결정 2026-12-10] 저장소 전체 라이선스: **모든 권리 보유(All rights reserved).** 최상위 LICENSE 파일은 만들지 않고 README 라이선스 절로 밝힌다. 펫 그림의 기존 LICENSE는 그 폴더에 그대로 둔다.
- [사용자 결정 2026-12-11] 범위에 3단계(관리자 계정 실제 Hermes 연결·실사용 확인)를 넣는다. 기존 플러그인 수정 허용, 3단계에서 기존 `hejo`는 비활성화. 3단계까지 사용자 대신 계획 담당이 승인하며 멈추지 않는다. 남는 사용자 몫: 공개 저장소 생성·푸시 승인, 앱 로그인·키체인 허용, 실제 화면 확인, `.private-patterns` 배치 후 C8 재실행. 순서: 3단계를 공개 푸시보다 먼저 한다. 2단계는 기존 갈래 구조(B·C 동시 → D → E) 유지.
- [사용자 결정 2026-12-11] 공개 저장소 이름을 `airport-HEJO`로 바꿨다(저장소 생성 완료, 원격 `origin`). 아래 2026-12-10 결정의 `project-HEJO`를 대신한다.
- [사용자 결정 2026-12-10] 최종 결과물은 GitHub 공개 저장소 `project-HEJO`에 올린다. 저장소 생성은 실행 직전 사용자 확인, 푸시는 사용자 승인(플러그인). 첫 공개 푸시 전 git 기록 전체 개인정보 검사(AC2 `--history`)가 종료 0이어야 한다.
- 범위 밖 파일 변경, 계약 변경, 허용 범위 밖 `~/.hermes` 접근이 필요하면 멈추고 보고한다.

### 계약 변경 절차 (B·C·D·E 진행 중 계약 문제를 찾았을 때)

1. 계약에 걸린 작업을 멈추고, 진행 중 변경은 커밋하지 않은 채 보고한다: 계약 위치, 문제, 제안 수정.
2. 구현 담당이 `result`(판단 상태: 보류)로 계획 담당에게 올리고, 계획 담당이 사용자 승인을 받는다.
3. 승인되면 구현 담당이 `docs/api-contract.md`·`docs/api-examples/`만 고친 `contract:` 커밋을 만들고 C5·C7을 통과시킨 뒤, 영향 갈래의 시험을 다시 통과시킨다.

## 11. 사용자 확인

- 2026-12-10 1단계 첫 실행이 하위 에이전트 0건으로 보류됨. 원인: 구현 담당이 자동화 규칙의 "다른 에이전트를 직접 실행하지 않는다"를 갈래 하위 에이전트 금지로 해석. 병렬개발 규칙상 갈래 하위 에이전트 생성은 구현 담당의 의무이며 그 금지 대상(호스트가 관리하는 별도 대화에 지시·메시지 보내기)과 다르다고 재지시함.
- 2026-12-10 브레인스토밍에서 v23 디자인, 멘션 규칙, 답글 제거, 허용 기본값 Ask, '내 답 필요' 이동 방식, 펫 원본·권리·세 손가락 탭 처리·별도 단계, 점진 로딩, 터미널 창 전체 여닫기, Dock 아이콘 없음을 사용자가 결정했다([brainstorm.md](brainstorm.md)).
- 진행 방식 병렬개발, 계획 검증 켬(2026-12-10).
- 계획 검증 1차 BLOCKED(R1–R5) 처분은 [plan-review.md](plan-review.md). 모두 수용해 계약 검토 관문·두 단계 plan, 픽스처 분리, 관측값 시험, 복수 수신자 저장 관계, 편명 표시 규칙을 반영했다(2026-12-10).
- 커밋 작성자: 이 저장소 로컬 설정의 GitHub noreply 작성자를 그대로 쓴다.

[인계 전 점검]
- base_commit 위에 제품 코드가 없어 호환 문제 없음. 계획 문서 변경은 시작 절차 2번에서 먼저 커밋한다.
- G1: 요구·범위·제외·AC·미확정 표시·사용자 결정 기록 있음. G2: 원본 지정(계약·시안·펫 원본 커밋), 책임·흐름 단일, 이전 판 run-guide 제거 판정. G3: AC ↔ 검사·시험(C1–C7) 연결, 관측값 기준 명시, 기대값 출처 명시, 계약 검토 관문(K1–K7, C8은 커밋 뒤 실행), 계획 검증 보완본 재검증 대기. G4: 위험도·증거 수준·롤백·갈래·공유 파일 명시.
