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

**10단계 보완 1 — 연결 시점 기준(10단계 판정 R10-1, 2026-12-11).** 실제 흑우 `state.db`에는 고객 세션이 이미 24개 있다(소유자 설정의 고객 채널 키도 있음). 지금 규칙대로 flowave에 연결하면 `cwd`가 flowave 폴더인 기존 세션마다 옛 카드까지 담긴 주제가 생긴다. 이는 사용자 결정("기존 주제·대화는 가져오지 않음, 새 DM부터")과 어긋난다.
1. 연결(`PUT …/customer-channel`)할 때 `customer_channel.connected_at`(서버 시각, ts)을 저장하고 응답 모양에 넣는다. 같은 프로필·출처로 다시 PUT하면(멱등) 값을 바꾸지 않는다. 프로필이 바뀌거나 끊었다가 다시 연결하면 새로 정한다.
2. 발견: 세션 조건(출처·뿌리·`cwd`)에 맞더라도 **`connected_at` 이후의 고객 행**(`display_metadata.customer_delivery_id`가 있는 어시스턴트 행이고 `timestamp ≥ connected_at`)이 하나 이상 있을 때만 주제를 만든다. 연결 전부터 있던 고객이 다시 문의하면 그때 주제가 생긴다.
3. 가져오기: 그 주제에는 `timestamp ≥ connected_at`인 고객 행만 가져온다. 연결 전 행은 가져오지 않는다.
4. 스키마: `projects`의 고객 채널 저장에 `connected_at`을 더한다(스키마 3 안에서 열을 추가하는 이행, 기존 연결 0개라 기본값 문제 없음. 기존 연결이 있으면 이행 시각으로 채운다).
5. 계약(K): `CustomerChannel.connected_at`, 발견·가져오기 규칙 문구, 예시 갱신. `scripts/check-examples.py`는 이번 단계부터 갈래 K 담당 파일로 인정한다(10단계 대조 반려 처리, R10-3).
6. 시험(P): 연결 전 고객 세션 3개(옛 카드 있음) + 연결 뒤 새 세션 1개 + 연결 뒤 옛 세션 1개에 새 카드 → 주제는 2개, 옛 카드는 0개 가져옴. 재PUT(같은 값)에 `connected_at` 불변, 끊고 다시 연결하면 갱신. `e2e-customer.sh`(G)에도 같은 시나리오를 더한다. HejoCore(C)는 `connectedAt` 디코드만 더한다.

**10단계 추가 — 채팅 화면 보완(사용자 요청 2026-12-11, 서버 설치본 사용 뒤, 갈래 D에 더함).**
1. **보딩패스 줄이기 — 탑승권 모양 유지(사용자 승인 시안 [boarding-mock.html](boarding-mock.html), 2026-12-11 개정).** 앞의 '한 줄 56pt, 절취선·GATE 칸 제거' 지시는 **폐기**한다. 탑승권 디자인이 사라졌다는 사용자 지적에 따라 계획 담당이 고친다. 시안과 같은 크기·여백으로 만든다.
   - 표 높이는 **64pt**다. 머리 전체(바깥 여백 위 12 포함)는 **≤ 80pt**다. 바깥 여백은 위·좌·우 12, 아래 0이고(기존 탑승권과 같음), 표와 메시지 목록 사이 간격은 10이다.
   - 표 본문: 안쪽 여백 좌우 14, 위아래 10, 두 줄 사이 5.
     - 1줄: `BOARDING PASS · HJ001`(고정폭 10, 자간 1.2, 흐린 색)과 출처 배지(인스타·톡톡, 고객 주제만).
     - 2줄: 왼쪽은 `프로젝트 → 주제`(14.5 굵게, 화살표는 호박색, 넘치면 말줄임). 오른쪽 끝에 직원 아바타(18)·이름(12), 상태 글자판(FlapTiles 작은 크기), '대화 복사'(H9, 24×24 테두리 버튼)를 둔다.
   - 오른쪽 GATE 칸: 너비 **64**(기존 84), 호박 바탕(`ticketStub`), `G1`(고정폭 17 굵게, `ticketNumber`), `GATE`(고정폭 9). 왼쪽 경계에 2pt 점선 절취선을 그린다.
   - 펀치 구멍 지름 **12**(기존 16)이고, 표 위·아래 가장자리 절취선 위치에 반쯤 걸친다.
   - 표 둥근 모서리 12, 테두리, 기존 `palette.ticket` 바탕은 그대로 둔다.
   - 좁을 때(채팅 448): 제목은 말줄임, 직원 이름은 숨기고 아바타만 남긴다. 상태·복사·GATE 칸은 유지한다.
   - 머리는 메시지 목록 **위에 따로 놓고**(겹쳐 그리지 않음) 메시지 목록이 남은 높이를 모두 쓴다. 탑승권이 남는 높이를 차지하지 않게 세로 크기를 고정한다(`fixedSize(vertical)` 등).
   - 문맥 메뉴(제목 바꾸기·보관)와 접근성 라벨은 유지한다.
   - 시험: 표 높이 64, 머리 ≤ 80(`ChatHeaderLayout.maxHeight` 56 → 80). GATE 칸 64·절취선·펀치 구멍 존재(ViewProbe). 창 높이 700에서 메시지 목록이 채팅 영역의 70% 이상. 448 폭에서 이름 숨김·제목 말줄임.
2. **메시지별 복사 버튼 없애기.** 모든 메시지 아래에 붙던 '복사' 버튼을 없앤다. '다시 시도'(H7)·'되돌리기 요청'(H8)은 해당 메시지에만 그대로 둔다. 우클릭 메뉴의 복사(H6)는 남겨도 된다. 설정 S16은 이제 '다시 시도' 노출만 정한다(controls.md 갱신됨).
3. **대화 복사(H9, 새 버튼).** 채팅 머리에 '대화 복사' 버튼(아이콘과 도움말 '대화 복사', AX 이름 같음)을 둔다.
   - 누르면 그 주제의 **전체 기록**을 시간순 일반 글로 클립보드에 넣는다. 화면에 올라온 페이지만이 아니라 `GET /topics/{id}/messages`를 앞 페이지까지 모두 읽는다(계약 변경 없음).
   - 형식은 첫 줄 `HJ001 flowave → 제목`, 빈 줄, 그다음 메시지마다 `[YYYY-MM-DD HH:mm] 이름: 본문`이다. 이름은 사용자는 '나', 직원은 표시 이름을 쓴다. 카드 메시지는 `markdown`, 첨부는 `[첨부: 파일이름]`으로 넣고, 활동·스트리밍 중인 조각은 넣지 않는다. 실패·취소된 답은 `(실패)`·`(중지됨)` 표시를 붙인다.
   - 끝나면 '대화 N개를 복사했어요'를 잠깐 보여 준다. 읽기 실패면 오류를 보여 주고 클립보드를 바꾸지 않는다.
   - 시험: 가짜 클립보드로 두 페이지 이상인 주제의 전체 글과 순서·형식을 단정하고, 실패 시 클립보드가 그대로인지 단정한다. ControlInventoryTests에 H9를 더한다.
4. **작업 줄의 중지 버튼 없애기(H4).** 직원 답 진행 중 '생각 중 · N초' 줄 오른쪽의 정지 버튼을 없앤다. 중지는 입력창 보내기 버튼 자리의 정지(I4)로만 한다(I4 동작은 그대로). 시험: 작업 줄에 중지 버튼이 없음을 단정, I4 정지 시험은 유지. ControlInventoryTests의 H4 항목을 바꾼다.
5. AX 스모크(U)에는 보딩패스 높이, H9 누르기, 작업 줄에 정지 버튼 없음을 더한다.

**10단계 추가 2 — 펫에 붙어 다니는 터미널 창 (사용자 요청 2026-12-11, 새 갈래 E).**

원본은 기존 hejo 저장소(`<소유자>/hejo` @ `79eb75a`, 같은 소유자의 모든 권리 보유 코드)의 `app/Sources/PetLayout.swift`(`PetPlacement`, 191행 이후)·`PetController.swift`(`placePet`, 끌기·크기 조절)·`PetView.swift`(끌기 시작·이동)다. 기존 hejo에서는 펫이 위치의 기준(anchor)이다. 대화창은 펫 옆(공간이 있으면 아래, 없으면 위)에 펫 발 중심으로 열리고, 펫이 대화창 머리에 걸터앉는다(`headerPerch` 20pt). 펫을 끌면 대화창이 같이 움직이고, 화면 밖으로 나가지 않으며 펫과 겹치지 않게 제한된다(`constrainedSprite`·`constrainedBubble`). 새 HEJO는 이미 같은 저장소에서 여닫기 변형(genie)을 이식했다(`PetTerminalFlow.swift`). 이번에는 **배치와 함께 움직이기**를 이식한다.

1. **열 때 위치.** 터미널 창을 열면 기존 `PetPlacement(spriteOrigin:…, expanded: true, preferredSize: 터미널 창 크기)` 규칙으로 프레임을 정한다. 아래에 공간이 있으면 아래, 없으면 위에 펫 발 중심으로 열고, 펫이 창 머리에 20pt 걸치게 한다. 펫이 있는 화면의 보이는 영역 안에 두고, 펫 몸과 겹치지 않게 한다. 창이 화면보다 크면 화면에 맞게 줄인다(최소 크기 유지).
2. **펫을 끌면 창이 따라온다.** 끄는 동안 매 이동마다 `dragged(by:)`로 펫과 창 프레임을 함께 계산해 둘 다 옮긴다. 화면 가장자리에서는 둘 다 제한된다. 다른 화면으로 끌면 그 화면 기준으로 제한한다.
3. **창을 끌면 펫이 따라온다.** 터미널 창 머리를 끌어 옮기면 펫도 같은 만큼 움직여 붙은 모양을 유지한다(창 `didMove` → 펫 위치 = 창 기준 상대 위치). 둘이 서로를 다시 움직이는 고리가 생기지 않게 한쪽 이동 중에는 다른 쪽 알림을 무시한다.
4. **창 크기를 바꾸면** 펫이 머리 위 같은 상대 자리(창 가로 위치 비율)에 다시 앉는다. 창 크기는 지금처럼 저장하고, 위치는 펫 위치로 저장한다(다음 실행 때 펫 기준으로 다시 계산).
5. **닫기·열기 변형**은 지금 흐름(`PetTerminalFlow`) 그대로다. 열 때 1번 위치를 목표 프레임으로 쓴다.
6. 동작 줄이기(reduced motion)에서도 붙어 다니기는 그대로 하고 변형만 없앤다. 전체 화면 창은 붙이지 않는다(전체 화면이면 따라 움직이지 않음).
7. 시험(순수 계산 + 가짜 창): 아래·위 선택과 머리 걸치기 20pt, 화면 가장자리 제한, 펫 끌기 시 창 이동량 같음, 창 끌기 시 펫 이동량 같음, 되먹임 고리 없음(이동 알림 1회), 창 크기 변경 뒤 상대 자리 유지, 두 화면 제한. 원본에 있던 해당 시험(`PetWindowTests`·`PetPositionManual`)이 있으면 같은 단정을 옮긴다.
8. 이식한 파일 머리에 `// 기존 hejo 저장소 @ 79eb75a 에서 이식 (원본: …)`와 바꾼 점을 적는다(기존 이식 파일과 같은 형식).

갈래 배정: **E** = `apps/macos/HejoApp/Sources/HejoApp/Pet`, `apps/macos/HejoApp/Tests/HejoAppTests/Pet`, `apps/macos/HejoApp/Sources/HejoApp/Terminal/Window`(터미널 창 프레임 설정·이동 알림을 `PetTerminalHost`에 더하는 부분). 갈래 D의 파일은 `Terminal/Views`·`Terminal/Logic`·`Terminal/Model`과 `Tests/HejoAppTests/Terminal`로 좁힌다(`Terminal/Window`는 E). E는 선행 없이 D와 동시에 한다. AX 스모크(U)에 "펫을 끌면 터미널 창이 같은 만큼 움직임"을 더한다(AX 위치 읽기, 좌표 클릭 대신 AX 위치 설정 또는 CGEvent 끌기를 쓰면 그 사실을 보고).

**10단계 추가 3 — 창 크기 조절과 가운데·채팅 너비 조절 (사용자 요청 2026-12-11).**

지금 터미널 창은 `[.borderless, .nonactivatingPanel, .resizable]` 패널이다. 테두리 없는 창이라 가장자리 크기 조절이 실제로 되지 않는다. 채팅은 `frame(width: 448)`로 고정돼 있고, 활주로(`RunwayView`)의 요소도 고정 폭(유도로 360, 비행기 150 등)이다.

1. **창 크기 조절 — 애플 기본 방식.** 창의 네 변과 네 모서리를 끌면 크기가 바뀌고, 그 자리에서 macOS 크기 조절 커서가 나온다.
   - 방법: 패널을 `[.titled, .fullSizeContentView, .resizable, .nonactivatingPanel]`로 만든다. `titlebarAppearsTransparent = true`, `titleVisibility = .hidden`, 표준 신호등 버튼 3개는 숨긴다(지금의 빨간 닫기 점이 그대로 닫기를 맡는다). 지금 모양(둥근 모서리 12, 그림자, 투명 배경, 떠 있는 패널, 포커스 동작)은 그대로 둔다.
   - 최소 크기 = 아래 2번 최소 너비들의 합(왼쪽 GATES·무빙워크·여백 + 가운데 최소 + 연결선 + 채팅 최소 448)과 지금 최소 높이 680이다. 최대는 화면의 보이는 영역이다.
   - 크기는 저장하고 다음에 열 때 쓴다. 펫 붙이기(추가 2)가 있으면 크기를 바꾼 뒤 펫이 머리 위 같은 자리에 다시 앉는다.
2. **가운데·채팅 너비 끌어서 조절.** 가운데 열(GATES 오른쪽의 가운데 영역과 아래 활주로)과 오른쪽 채팅 사이의 연결선 자리에 세로 끌기 손잡이를 둔다(좌우 크기 조절 커서). 끌면 두 너비가 맞바뀐다.
   - 채팅 최소 너비는 **지금 값 448pt**이고, 최대는 가운데가 최소가 될 때까지다.
   - 가운데 최소 너비 = **내용이 깨지지 않는 너비**다. 출발 안내판의 열(FLIGHT·주제·CREW·STATUS), 프로젝트 머리·직원 줄, '+ 새 주제' 버튼이 잘리거나 겹치거나 줄바꿈으로 무너지지 않아야 한다. 실제 측정으로 정하고 상수로 둔다.
   - 손잡이를 두 번 누르면 기본 너비로 돌아간다. 채팅 너비는 저장한다.
   - 창 크기가 바뀌면 채팅 너비는 유지하고 가운데가 늘고 준다. 가운데가 최소에 닿으면 채팅이 최소까지 준다.
   - AX: 손잡이는 이름 '채팅 너비 조절'의 조절 가능 요소(증가·감소 동작 24pt)다. controls.md에 새 ID **L1**(창 크기 조절)·**L2**(가운데·채팅 너비 손잡이)를 더한다.
3. **활주로도 가운데 너비에 맞춘다.** 유도로 길이, 비행기 크기와 위치, 이륙 궤적, 아래 눈금 줄을 실제 가운데 너비(GeometryReader)로 계산한다. 비행기·글자 배율 = 너비 ÷ 기준 너비(지금 기본 창의 가운데 너비)로 0.75–1.25에서 자른다. 눈금 칸 수는 너비에 맞춰 늘고 준다. 애니메이션 경로도 같은 너비를 쓴다. 동작 줄이기에서는 지금처럼 멈춘 그림이다.
4. 시험:
   - 레이아웃 계산(순수 함수): 최소·기본·넓은 너비에서 각 열의 너비, 최소 제한, 창 크기 변경 시 분배, 두 번 눌러 초기화.
   - ViewProbe(10단계 보완에서 만든 것): 가운데 최소 너비에서 안내판 열과 버튼이 잘리지 않음. 활주로 요소가 세 너비에서 활주로 박스 안에 있음.
   - 창: 스타일 마스크에 `.resizable`·`.titled`·`.fullSizeContentView`가 있고 신호등 버튼이 숨겨짐, `minSize`가 계산값과 같음, 크기 저장과 복원.
   - AX 스모크: 창 크기를 AX로 바꿀 수 있음(`AXSize` 설정), 손잡이 증가·감소로 채팅 너비가 바뀜.
5. 갈래: **D** = 손잡이, 가운데 최소 너비, 활주로 맞춤, `Terminal/Logic/TerminalWindowPolicy.swift`의 `styleMask`·`minimumSize` 계산(새 정적 함수 `minimumContentSize()` 공개). **E** = `Terminal/Window/TerminalWindowController.swift`에서 제목 막대 투명·신호등 숨김, `minSize`를 `TerminalWindowPolicy.minimumContentSize()`로, 크기 저장·복원, 펫 붙이기와 크기 변경 연동. 두 갈래는 위 함수 이름으로만 맞물린다.

**10단계 추가 4 — 직원 칸의 ＋를 '입장·퇴장'으로, 고용은 설정 창으로 (사용자 요청 2026-12-11).**

지금 가운데 직원 줄 오른쪽 끝의 ＋(C1)는 '직원 고용'(템플릿 → 새 Hermes 프로필 만들기)을 연다. 직원 카드는 3칸 `LazyVGrid`이고 ＋는 그 밖의 `HStack` 끝에 있어서 카드와 떨어진 어중간한 자리에 놓인다(`CenterView.crewRow`).

1. **＋ 위치.** ＋를 직원 카드 흐름의 **마지막 칸**으로 옮긴다. 들어와 있는 마지막 직원 카드 바로 오른쪽에 붙고, 직원이 늘면 자동으로 오른쪽으로 밀린다. 줄이 차면 다음 줄로 넘어간다. 크기는 카드 높이와 같고 너비는 44pt다.
2. **＋가 여는 것 = 프로젝트 직원 입장·퇴장(새 C1).** 팝오버 제목은 '직원 입장·퇴장'이다.
   - Hermes에 있는 모든 직원(`GET /agents`)을 한 줄씩 보여 준다. 아바타, 표시 이름, 역할, 지금 이 프로젝트에 있는지를 보여 준다.
   - 들어와 있으면 '퇴장', 아니면 '입장' 버튼을 둔다. 담당에게는 '담당' 표시를 붙인다.
   - 입장 = `POST /projects/{id}/members {profiles:[p]}`. 퇴장 = `DELETE /projects/{id}/members/{p}`이고, 확인을 한 번 거친다. 담당을 빼면 담당이 비게 된다는 안내를 넣는다.
   - `409 member_busy`면 '지금 일하는 중이라 뺄 수 없어요(답이 끝나면 다시)'를 보여 준다.
   - 결과는 직원 줄에 바로 반영한다(이벤트·재조회).
   - 고객 채널이 연결된 직원을 빼면 고객 채널도 비게 된다(10단계 계약). 이때는 확인 문구에 그 사실을 적는다.
   - 팝오버 맨 아래에는 '새 직원 고용은 설정 › 직원에서' 링크를 두고, 누르면 설정 창의 직원 탭을 연다.
   - 직원 카드 문맥 메뉴의 '담당으로 지정·해제·프로젝트에서 빼기'는 그대로 둔다.
3. **고용은 설정 창으로(새 S26).** 설정 창 '직원' 탭 위쪽에 '＋ 새 직원 고용' 버튼을 둔다. 지금의 고용 화면(템플릿 5개, 기본 도구 안내, 이름, 표시 이름, 취소·고용)을 그대로 쓴다. 다만 `project_id`를 넣지 않는다. 고용만 하고 어느 프로젝트에도 넣지 않는다.
   - 고용이 끝나면 직원 목록이 다시 읽히고 새 직원이 선택된다. '프로젝트에 넣으려면 프로젝트의 ＋에서 입장' 안내를 보여 준다.
   - 가운데의 고용 오버레이(`.hire`)는 터미널에서 없앤다.
4. 시험:
   - ＋가 직원 수 1·3·4명일 때 마지막 카드 바로 다음 칸에 있음(배치 계산 또는 ViewProbe)
   - 입장·퇴장 요청 모양
   - 퇴장 확인과 409 안내
   - 담당·고객 채널 직원 퇴장 문구
   - 설정 고용에 `project_id`가 없는 요청과 목록 갱신
   - ControlInventoryTests: C1의 뜻 변경, S26 추가
   - AX 스모크: ＋ → 입장·퇴장 팝오버 → 시험 직원 입장·퇴장(시험 대시보드), 설정 직원 탭의 고용 버튼
5. 갈래:
   - **D**: 직원 줄, ＋, 입장·퇴장 팝오버, 고용 오버레이 제거, 설정 창 열기 요청.
   - **S**(새 갈래, `apps/macos/HejoApp/Sources/HejoApp/Settings`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings`): 직원 탭 고용 버튼과 화면, 설정 창이 직원 탭으로 열리는 진입점. `GeneralTabView.swift`의 S16 문구 변경도 이제 S가 맡는다. 이미 작업 트리에 있으면 그대로 둔다.
   - 터미널이 설정 창 직원 탭을 여는 연결은 `App/` 쪽이며 구현 담당이 직접 잇는다.

**10단계 추가 5 — 1:1 프로젝트에서 '○○에게 전달됨' 숨기기 (사용자 요청 2026-12-11, 갈래 D).**
- 사용자 메시지 아래의 '흑우에게 전달됨'(`RecipientDisplay.receiptText`)은 받는 직원을 고를 수 있을 때만 의미가 있다.
- 그래서 **프로젝트 멤버가 1명이면 표시하지 않는다.**
- 멤버가 2명 이상이면 지금처럼 보인다. 이미 보낸 메시지도 지금 멤버 수를 따른다(나중에 직원이 입장하면 보이기 시작한다).
- 전달 실패·재시도 같은 상태 표시는 이 규칙과 관계없이 그대로 보인다.
- 시험:
  - `receiptText`(또는 그 호출부)가 멤버 1명이면 `nil`, 2명이면 이름 글을 돌려준다.
  - 실패 표시는 멤버 1명이어도 남는다.
- controls.md에는 해당 ID가 없다(표시 규칙). impl-report에만 적는다.

**10단계 추가 6 — 새 프로젝트를 만들 때 참여 직원 고르기 (사용자 요청 2026-12-11, 갈래 D, 새 G3m).**
- '새 프로젝트' 창에서 이름과 작업 폴더 사이에 **'참여 직원'** 목록을 둔다.
  - `GET /agents`의 모든 직원을 한 줄씩 보여 준다. 줄마다 체크, 아바타, 표시 이름, 역할이 있다.
  - 고른 직원 가운데 하나를 **담당**으로 정한다. 줄 오른쪽의 '담당' 단일 선택이고, 기본은 처음 고른 직원이다. 담당을 체크 해제하면 남은 첫 직원으로 옮긴다.
  - **1명 이상 골라야** '만들기'가 켜진다. 0명이면 안내 '참여할 직원을 1명 이상 골라 주세요'를 보여 준다.
  - 직원이 많으면 목록은 최대 6줄 높이로 스크롤한다.
- 만들기 요청은 `POST /projects {name, members:[고른 직원], lead:담당, workspace_path?}`다(계약 변경 없음, 기존 필드). 서버 오류 `404 profile_not_found`·`422 not_a_member`는 문구로 보여 준다.
- 작업 폴더 안내의 미리 보기는 이름을 입력하는 대로 `~/HEJO/<안전한 이름>`으로 바뀐다. 지금은 이름이 비어 있을 때의 `~/HEJO/project`가 고정으로 보인다. 이름이 비어 있을 때만 `project`를 쓴다.
- 만든 뒤 직원 줄에는 고른 직원이 바로 보이고, ＋(추가 4)는 그 옆에 붙는다.
- 시험:
  - 0명이면 만들기 비활성
  - 고른 직원과 담당이 요청에 그대로 들어감
  - 담당 체크 해제 시 담당 이동
  - 폴더 미리 보기가 이름을 따라 바뀜
  - 오류 문구
  - ControlInventoryTests에 G3m 추가
  - AX 스모크: 새 프로젝트 창에서 시험 직원 1명 선택 → 만들기 → 직원 줄에 보임(시험 대시보드)

**10단계 추가 7 — 채팅 서식 렌더링과 공용 서식 스킬 (사용자 결정 2026-12-11).**

시안: [markdown-mock.html](markdown-mock.html)(왼쪽은 지금의 원문, 오른쪽은 시안). 사용자가 승인했다. 직원 답은 마크다운 원문 그대로 보인다(`#`, `**`, `` ` ``, `>`가 글자로 남음).

1. **렌더러(새 갈래 R).** 글자만 쓰는 마크다운 렌더러를 만든다. HTML·스크립트는 실행하지 않고 웹 보기도 쓰지 않는다. 원본은 기존 hejo `app/Sources/MessageFormat.swift`(/tmp/hejo-old-src @79eb75a)이고, 이식한 부분은 머리 주석에 출처를 적는다. 시안 번호대로 지원한다.
   1. 제목 `#`·`##`·`###`(크기 18·15.5·14, 굵게, `#` 아래 가는 줄)
   2. 굵게·기울임·취소선·밑줄 `<u>…</u>`
   3. 인라인 코드(고정폭 글꼴, 옅은 바탕, 호박색)
   4. 글머리·번호 목록(호박색 글머리, 하위 목록은 들여쓰기 2단계까지, 둘째 줄부터는 글머리 오른쪽에 맞춤)
   5. 인용 `>`(왼쪽 파란 막대, 옅은 바탕. 첫 줄이 `누가 · 언제:` 꼴이면 작게)
   6. 체크 `[ ]`·`[x]` → ☐·☑
   7. 표(GFM `|` 표, 테두리, 머리 줄 굵게, 넓으면 가로 스크롤)
   8. 글자 색 `<span color="빨강|주황|초록|파랑|보라">`(기존 hejo 5색과 같은 값, 다크·라이트 대비 확인)
   9. 코드 블록 ```` ``` ````(언어 표시, 가로 스크롤, 고정폭)
   10. 안내 상자 `> [!주의]`·`> [!참고]`·`> [!완료]`(색 상자)
   11. `@직원`·`HJ001` 칩과 링크. 칩은 누르면 그 직원 정보·주제로 가고, 링크는 기본 브라우저로 연다. `http(s)`만 열고, 그 밖의 스킴은 글자로 둔다.
   - 잘못 닫힌 서식은 원문 글자로 둔다(깨진 HTML처럼 사라지지 않음).
   - 스트리밍 중에도 매 조각을 다시 그리되, 닫히지 않은 코드 블록은 끝까지 코드로 본다.
   - 글자 선택과 복사가 된다.
   - 큰 글(20,000자 이상)은 서식 없이 일반 글로 그린다(성능).
   - 적용 범위: 직원 답, 사용자 메시지, 고객 카드의 `markdown`(카드를 그릴 수 없을 때). 대화 복사(H9)는 원문 마크다운 그대로 둔다.
2. **채팅에 연결(갈래 D).** 메시지 본문 보기를 R의 공개 보기 `FormattedMessageText(source:style:onMention:onFlight:)`로 바꾼다. D와 R은 이 이름으로만 맞물린다. 설정의 글자 크기(S 탭 설정이 있으면 그 값)를 본문 크기로 넘긴다.
3. **공용 서식 스킬(갈래 P).** 모든 직원이 같은 서식을 쓰게 한다.
   - `plugin/hejo_app/skills/format/SKILL.md`를 두고 `plugin/__init__.py`의 `register(ctx)`에서 `ctx.register_skill("format", <경로>, description=…)`로 등록한다. 직원은 `hejo_app:format`으로 부른다(Hermes `PluginContext.register_skill`, 소스 `hermes_cli/plugins.py`). 플러그인 단위라 모든 프로필에 같은 스킬이 보이고, `~/.hermes/skills`에 복사하지 않는다.
   - SKILL.md 내용: 위 11개 서식의 쓰는 법과 **쓰는 때**(보고 첫 줄은 `#` 제목 한 줄로 결론, 묶음은 `##`, 아이디·파일·명령은 인라인 코드, 인용은 고객·원문 글, 기한·위험은 주황·빨강, 표는 3열 이상 비교에만, 안내 상자는 주의·완료에만, 색은 한 답에 3곳 이하), 짧은 예시 하나.
   - **금지**: 고객에게 보내는 글, 외부 전송 도구의 인자(톡톡·인스타·메일·슬랙 등), 파일에 쓰는 내용에는 이 서식을 쓰지 않는다. HEJO 채팅 답에만 쓴다.
   - 등록 실패(이름 충돌 등)는 경고만 남기고 플러그인 시작을 막지 않는다.
   - 등록한 스킬이 tui_gateway 세션의 `skill_view`에서 실제로 보이는지 Hermes 소스(`tools/skills_tool.py`의 `find_plugin_skill`)와 임시 홈 실측으로 확인해 계약에 등급을 적는다.
4. **서식 안내 붙이기(갈래 P).** (주제, 직원) 세션의 **첫 전달**에 `context_block` 앞에 짧은 서식 안내(8줄 이내)를 붙인다. 이번 세션에서 쓰는 서식 요약과 "자세한 규칙은 `skill_view('hejo_app:format')`"을 적는다.
   - 같은 세션에는 한 번만 붙인다(`topic_sessions`에 붙였음 표시, 스키마 3 안 열 추가). 압축 뒤 첫 전달에는 다시 붙인다(압축 시 표시를 지움).
   - 고객 채널 주제(`origin.kind == customer`)에도 붙인다. 안내에 "고객에게 보내는 글에는 쓰지 않음"이 들어 있다.
   - 앱 설정에 '직원 답 서식 안내'를 켜고 끄는 항목(S27, 기본 켬)을 둔다(갈래 S, 서버 설정 `GET·PUT /settings {format_guide: bool}`, 계약 K).
5. 계약(K): `/settings`의 `format_guide`, 첫 전달 안내 규칙, 스킬 이름 `hejo_app:format`, 렌더링 지원 목록(앱 규칙), 예시.
6. 시험:
   - R: 11개 서식 각각의 속성 단정(글꼴·크기·색·밑줄·들여쓰기). 잘못 닫힘은 원문 유지, HTML·스크립트 미실행(`<script>`·`<img>`는 글자 그대로), 링크 스킴 제한, 스트리밍 중 닫히지 않은 코드 블록, 큰 글 대체, 다크·라이트 색 대비(4.5:1 이상), 시안 원문의 스냅숏(속성 목록).
   - D: 본문이 렌더러를 쓰고, 칩을 누르면 동작.
   - P: 스킬 등록(가짜 ctx), 첫 전달에만 안내, 압축 뒤 다시, 설정을 끄면 안 붙음, 등록 실패 시 시작 유지.
   - S: S27 토글 효과.
   - AX 스모크: 서식 있는 시험 답의 본문에 제목·코드 칩이 있음.
7. controls.md: S27(서식 안내 켜기)과 R1(본문 칩·링크 누르기)을 더한다(계획 담당 갱신).

**10단계 보완 묶음 — 최종 갈래 배정(속도·안정성 우선, 2026-12-11).** 위 '보완 1'과 '추가'~'추가 7'을 한 묶음으로 끝낸다. 갈래끼리 파일이 겹치지 않게 나눴고, 맞물리는 곳은 아래 **고정 이름**으로만 잇는다.

| 갈래 | 맡는 일 | 파일 | 선행 |
| --- | --- | --- | --- |
| P | 계약(connected_at, `/settings format_guide`, 서식 안내 규칙, 스킬 이름), HejoCore(connectedAt, formatGuide), 플러그인(connected_at 마무리, `hejo_app:format` 스킬 등록, 첫 전달 서식 안내) | `docs/api-contract.md`, `docs/api-examples`, `scripts/check-examples.py`, `apps/macos/HejoCore`, `plugin` | 없음 |
| R | 서식 렌더러(추가 7의 1번) | `Terminal/Markdown`, `Tests/HejoAppTests/Markdown` | 없음 |
| B | 탑승권 머리(추가 1번 개정, 시안 boarding-mock.html) | `Terminal/Header`, `Tests/HejoAppTests/Header` | 없음 |
| D | 나머지 채팅·가운데 화면(추가 2–6, 너비 손잡이, 활주로, 창 정책, 입장·퇴장, 전달됨 숨김, 새 프로젝트 직원 고르기)과 **R·B 연결** | `Terminal/Views`, `Terminal/Logic`, `Terminal/Model`, `Tests/HejoAppTests/Terminal` | R |
| E | 펫 붙이기, 창 크기 조절 | `Pet`, `Tests/HejoAppTests/Pet`, `Terminal/Window`, `Tests/HejoAppTests/Window` | 없음 |
| S | 설정 고용 S26, 서식 안내 S27, S16 문구 | `Settings`, `Tests/HejoAppTests/Settings` | 없음 |

(앱 경로는 `apps/macos/HejoApp/Sources/HejoApp/…`이다.) 구현 담당이 직접 하는 일: `App/` 연결, `scripts/hermes`(e2e), `scripts/ui-smoke`, 문서 복사, 합치기, 커밋.

**고정 이름(갈래 사이 약속).**
- R → D: `FormattedMessageText(source: String, style: MessageTextStyle, onMention: (String) -> Void, onFlight: (String) -> Void)`(SwiftUI View). `MessageTextStyle`은 R 안에 둔다(`bodySize`, `isUser`).
- B → D: `BoardingPassHeader(topic: Topic, project: Project?, gateCode: String, recipient: Member?, status: TopicStatus, originBadge: String?, onCopy: () -> Void, menu: BoardingPassMenu)`와 `BoardingPassMetrics`(`ticketHeight = 64`, `maxHeaderHeight = 80`, `gateWidth = 64`, `punchDiameter = 12`). B는 모델(`TerminalModel`)을 직접 참조하지 않는다. 값과 콜백만 받는다.
- D → E: `TerminalWindowPolicy.styleMask`, `TerminalWindowPolicy.minimumContentSize()`.
- S·D → P: 계약 필드 이름(`connected_at`, `format_guide`)을 그대로 쓴다.

**안정성 규칙.**
1. 모든 갈래는 끝내기 전에 자기 모듈 시험을 통과시킨다(Swift 갈래는 `swift build`와 자기 시험 묶음, P는 C4·C7). 남의 파일은 고치지 않는다. 필요한 변경은 구현 담당에게 요청한다.
2. D는 B·R이 끝나기 전에도 빌드가 깨지지 않게 둔다. 기존 `BoardingPass`와 본문 보기는 연결 순간까지 남겨 두고, 연결할 때 한 번에 바꾼다. 연결 뒤 옛 코드는 지운다.
3. 구현 담당은 끝난 순서대로 합칠 때마다 `swift build`(HejoCore·HejoApp)를 돌린다. 깨지면 그 갈래에 되돌려 보낸다.
4. 이미 작업 트리에 있는 미커밋 변경은 지우거나 되돌리지 않는다. 그 파일의 담당 갈래가 이어서 끝낸다. 지금 `ChatView` 안에 있는 한 줄 머리는 D가 B 연결 때 걷어 낸다.
5. 실제 호스트 쓰기는 지금까지의 금지와 같다. 시험은 임시 홈과 시험 대시보드에서만 한다.
6. 커밋은 하나로 한다(`feat: stage 10 supplement …`). 그 뒤 깨끗한 트리에서 C1–C8을 실행하고 로그를 `../hejo-logs/stage10b/post-commit/`에 둔다(첫 줄 해시). AX 스모크는 합친 트리에서 실행한다.

**10단계 보완 2 — AX 스모크 실패 4건 수정 (10단계 보완 판정, 2026-12-11).** 대상 `2fce36b`의 커밋 뒤 AX 스모크는 PASS 34 / FAIL 4다(`../hejo-logs/stage10b/post-commit/ui-smoke.log`).

1. **PET(갈래 E, 핵심 기능 결함).** 창을 40pt 옮겨도 펫이 0pt 움직인다. 펫을 -27pt 끌면 창은 -60pt 움직인다.
   - 고칠 것: 양방향 이동량을 1:1로 맞춘다. 창 이동(`windowDidMove`·AX 위치 설정·제목 막대 끌기 모두)에 펫이 따라오게 하고, 펫 끌기에서 창 이동이 두 번 적용되지 않게 한다.
   - 원인을 보고에 적는다(예: 이동 알림 억제가 반대쪽까지 막음, 끌기 델타 누적).
   - 시험: 실제 `NSWindow`로 창 `setFrameOrigin`(+40) → 펫 +40, 펫 끌기(-27) → 창 -27. 되먹임 1회.
2. **L2(갈래 D).** 채팅 너비 손잡이의 AX 값이 비어 있고, 증가·감소가 반영되지 않는다.
   - 고칠 것: `accessibilityValue`에 현재 채팅 너비(정수 pt)를 넣는다. `accessibilityAdjustableAction` 증가·감소를 ±24pt로 하고 최소·최대에서 멈춘다. 끌기와 같은 저장 경로를 쓴다.
   - 시험: 값 읽기, 증가 뒤 +24, 감소 뒤 원래 값.
3. **S16(갈래 D).** 실패한 직원 답 아래 '다시 시도'(H7)가 보이지 않는다.
   - 메시지별 복사 버튼을 없애면서 버튼 줄 전체가 사라졌는지, S16 기본값이 바뀌었는지 원인을 찾아 고친다. 기본은 보임이고, 실패·지연 답에만 보인다.
   - 시험: 실패 답에 버튼 있음, S16 끔이면 없음, 정상 답에는 없음.
4. **BP1(계획 담당 기준 수정).** 탑승권 머리는 66pt로 한도(80) 안이다. 실패는 계획 담당이 정한 '메시지 목록 70%' 기준 때문이다. 이 기준을 **창 높이 700에서 메시지 목록 ≥ 채팅 영역의 60%, 머리와 목록이 겹치지 않음**으로 바꾼다.
   - D5가 기준을 맞추려고 바꾼 입력창 여백(위·아래 12→10)은 시안 밖 변경이므로 **12로 되돌린다**.
   - `ChatHeaderLayout.minMessageListRatio`를 0.60으로 바꾸고, AX 스모크 BP1 기준도 같게 고친다.
5. 계획 담당 문서의 소유자 계정명은 계획 담당이 원본에서 `<소유자>`로 가렸다. 이제 복사할 때 따로 가릴 필요가 없다.
6. 커밋 뒤 깨끗한 트리에서 C1–C8과 AX 스모크를 다시 돌린다. 로그는 `../hejo-logs/stage10c/post-commit/`에 두고 첫 줄은 해시다. **FAIL 0**이어야 한다. 실제 호스트에는 install → restart → health까지만 한다(플러그인이 바뀐 경우만).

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
