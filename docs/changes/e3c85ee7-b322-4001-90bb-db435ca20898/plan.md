# 브라우저 실시간 화면 전송과 AI 포인터 — 명세·설계·시험·인계

- 상태: 승인(계획 검증 4회차 통과, 구현 중 확인으로 5.5의 종료 훅과 리스너 조건을 보강함. 보강 내용은 승인 범위를 좁히는 방향이다) · 작성일 2026-12-21 · 운영 모드: 병렬개발(계약12)
- base_commit: `d60c05dbb48e177ca31b18ae0e7b69ec56470397` (브랜치 main, 배포 0.8.11)
- 선행 작업 문서: [이전 작업](../7a979e4b-31ed-4de4-bc69-f1caa185e0aa/continuous-scroll.md) · 조사 기록: [research.md](research.md) · 검증 처분: [plan-review.md](plan-review.md)
- 공식 원본: [계약](../../api-contract.md) 6절·9.7절, [구조](../../ARCHITECTURE.md). 이 문서는 목표(Target)이며 현재 기준은 base_commit의 코드다.

표기: `[확인]` 코드·실행으로 확인, `[제안]` 이 계획의 결정, `[미확정]` 구현 첫 단계에서 실측해 확정, `[미실행]` 아직 실행하지 않음.

## 1. 승인 범위와 위험도

- 승인(사용자, 요청문 11절): 채팅 미리보기 연속 전송, 확대 화면 성능 개선, 실제 AI 마우스 이동·클릭 표시, 이를 위한 계약 6절·9.7절과 예시 변경. 같은 범위의 재승인은 묻지 않는다.
- 범위 밖: 인증 방식 추가, 옛 인증 방식(`text`·`keypad`·`picture`·`wait`·`hejo_browser`·미리보기 `/click`·`/keypad`) 삭제, 버전 올림·서버 적용·릴리스, Hermes 본체 수정, WebSocket 경로 신설.
- 위험도: **고위험**. 근거: 입력 권한(일회 검증·제어권)과 동시성(화면 수신·입력·전송의 분리)을 바꾸고, 결제 화면에 닿는 입력 경로다.
- 필요한 증거 수준: 서버 경로 3(실제 Chromium·실제 ASGI 실행), 앱 렌더링 3(실제 AppKit 레이어 실행), Hermes 훅 연결 2(대역) + 3(호환 검사 환경에서 훅 호출 확인). 수준 4(운영 Ego·실사이트)는 이번 범위가 아니며 `[미실행]`으로 보고한다.
- 롤백 조건: 5.4절.

## 2. 현재 상태 `[확인]`

| 근거 | 사실 |
| --- | --- |
| `plugin/hejo_app/head/browser_stream.py` `stream_response.frames` | 수신자가 받을 때 `read()`를 한 번씩 불러 한 장씩 당겨 읽는다 |
| `head/browser_cdp.py` `_view`, `PreviewStream.read` | 한 장마다 `_bound_url`(HTTP `/json`), `_top_document`×2, `_input_state`×2, `conn.frames()`를 부른다 |
| `browser_cdp.py` `_Conn._receive` | 스크린캐스트 ACK를 누군가 응답을 읽는 동안에만 보낸다 |
| `browser_cdp.py` `DirectTab._snapshot`·`_run` | 도움 화면은 PNG 스크린캐스트와 SHA-256 대조, 화면과 휠이 `_serial` 잠금 하나에 묶인다 |
| `browser_cdp.py` `preview_wheel`·`_wheel_event` | 휠마다 `_input_state`를 다시 읽고 `Input.dispatchMouseEvent` 응답을 기다린다 |
| `apps/macos/HejoApp/.../BrowserPreviewView.swift` `pollDelay`·`watch` | 채팅 미리보기는 단건 조회 뒤 650ms 대기, 확대만 스트림 |
| 같은 파일 `BrowserPreview.frame`(@Observable)·`decodeThumbnail` | 프레임마다 관측 값이 바뀌어 도구줄·버튼까지 다시 그리고 최대 1700px 축소본을 만든다 |
| `plugin/__init__.py` `_register_tool_guard` | `pre_tool_call` 훅이 `browser_` 접두 도구를 프로필별 잠금으로 대기시킨다 |
| `~/.hermes/hermes-agent/tools/browser_use_cli.py`, `tools/calls.py` | AI는 `browser_exec`(browser-harness)로 좌표 클릭과 요소 클릭을 모두 쓴다. 공개 훅 `post_tool_call`이 있다 |

기준 측정(base_commit, headless Chromium 800×600, 기존 측정기): 일반 연속 9.69fps·p50 107.0ms, 도움 연속 8.81fps·p50 143.0ms. 기존 측정기의 한계는 6.1절.

## 3. 요구와 수락 기준

| REQ | 내용 | AC (Given / When / Then) | 종류 |
| --- | --- | --- | --- |
| REQ-01 화면 부드러움 | 스크롤 중 실제 변경 화면 30fps 이상, 입력→표시 변화 p50 50ms 이하(일반·도움 모두) | AC-01a: 내용 줄 번호 표식 페이지(6.1)에서 60Hz·24px 휠 120회 → 내용 위치가 직전과 다른 그림이 초당 30장 이상 도착. AC-01b: 휠 i 전송부터 내용 위치가 시험이 계산한 i번째 기대 위치에 도달한 첫 그림 수신까지 p50 ≤ 50ms. 못 미치면 실패로 기록하고 수치를 그대로 보고 | 정상 |
| REQ-02 밀린 화면 없음 | 느린 수신자에게 오래된 그림을 재생하지 않는다 | AC-02: 수신을 500ms 멈췄다 재개 → 재개 뒤 첫 그림의 내용 위치가 그 시점 페이지의 실제 스크롤 위치(CDP로 직접 조회)와 2줄 이하 차이, 한 방향 스크롤 동안 수신한 내용 위치가 뒤로 가지 않음 | 경계 |
| REQ-03 빈 화면·깜박임 없음 | 연결 중 그림이 사라지지 않고 버튼·상태가 프레임마다 다시 그려지지 않는다 | AC-03a: 스트림 120장 동안 레이어 그림이 nil이 되는 횟수 0. AC-03b: 같은 구간 도구줄·조작줄 SwiftUI body 평가 횟수 증가 0 | 정상 |
| REQ-04 입력 독립 | 휠·클릭·키 응답이 화면 전송을 기다리지 않는다 | AC-04: 수신자가 읽기를 멈춘 상태에서도 휠 POST p95 ≤ 50ms로 응답하고 순번대로 DOM에 도착 | 경계 |
| REQ-05 스크롤 안전 | 순번 한 번 소비, 누락·중복·역순 거절, 실패 뒤 재전송 없음 | AC-05a: 중복·역순·건너뛴 순번 → 409, DOM 휠 수 불변. AC-05b: 실패를 세 시점에 주입한다(6.5절 표). 어느 시점이든 ① DOM에 같은 순번의 휠이 두 번 없고 ② DOM 순서가 전송 기록 순서와 같고 ③ 실패 뒤 같은 `scroll_id`는 모두 409이며 ④ 실패 뒤 전송 기록에 새 휠이 없다. 결과 불명 입력에는 확정 횟수를 요구하지 않는다 | 실패 |
| REQ-06 일회 검증 유지 | 마지막 스크롤 이전 그림으로 클릭·키를 받지 않는다 | AC-06a: 휠 직후 이전 `frame_id`로 클릭 → 409, 클릭 미발생. AC-06b: 휠 처리 중 도착한 그림에는 `frame_id`가 없다. AC-06c: 멈춘 뒤 새 `frame_id` 그림의 내용 위치가 마지막 휠까지 더한 기대 위치와 같고 그 `frame_id`로 클릭 한 번만 성공 | 실패·정상 |
| REQ-07 권한 전환 유지 | 가져오기·반환·자동 확대·탭 활성화 한 번(요청문 7절 전부) | AC-07: 기존 `tests/acceptance/browser_control.py`·`browser_direct_control.py`·`browser_help_control.py`·`secure_browser_handoff.py`가 새 전송에서 통과. 스크롤 직후 반환 → 반환 뒤 휠 0건 | 정상 |
| REQ-08 채팅 미리보기 실시간 | 650ms 조회 제거, 확대와 연결 하나 공유, 접기·일시정지 때 중단 | AC-08a: 작은 화면에서 내용 위치가 달라진 그림이 초당 15장 이상(작은 그림에서도 읽히도록 이 시험은 표식 칸을 두 배 크기로 그린 페이지를 쓴다). AC-08b: 확대 전환 중 같은 (주제, 전달)의 서버 스트림 동시 1개 이하. AC-08c: 접기·일시정지 뒤 1초 안에 서버 스트림 0개, CDP 스크린캐스트 중지 | 정상 |
| REQ-09 AI 포인터 정확성 | 출처가 확인된 실제 이벤트만 표시 | AC-09a: 화면 주인 세션의 AI 도구 구간 안에서 CDP로 (x,y) 이동·클릭 → 같은 탭 스트림에 ±1 CSS px 좌표의 포인터 레코드. AC-09b: 구간 밖의 같은 이벤트 → 0건. AC-09c: 합성 클릭(AI의 요소 `click()`이든 페이지 스크립트든) → 0건. AC-09d: 다른 탭·다른 프로필의 이벤트 → 0건. AC-09e: 같은 프로필의 **다른 세션**이 도구 구간일 때의 이벤트 → 0건. AC-09f: ① 구간 전에 CDP로 이벤트를 보내고 페이지 메인 스레드를 막아 리스너가 구간 시작 뒤에 실행되게 함 → 0건(리스너 실행 지연). ② 구간 안에 만들어지고 리스너도 구간 안에 돌았지만 바인딩 전달을 중계가 붙잡아 구간이 닫힌 뒤 도착 → 0건(전달 지연). ③ 같은 전달 지연이라도 구간이 아직 열려 있을 때 도착 → 1건. ④ `skew` 1000ms 이상이거나 `created`가 없거나 미래인 이벤트 → 0건. AC-09g: `post_tool_call`이 불리지 않은 채 다음 `pre_llm_call`이 오면 구간이 닫히고 이후 이벤트 0건. AC-09h: 구간 종료 훅을 등록하지 못한 환경 → 포인터 기능 꺼짐(0건) | 정상·실패 |
| REQ-10 사용자 조작 비노출 | 사용자 제어·도움 화면 중 좌표를 수집·표시·저장하지 않는다 | AC-10a: 제어권 보유 중 사용자 입력 → 레코드 0건, 리스너 미설치 확인. AC-10b: 반환 직전 발생·반환 직후 도착한 이벤트 → 폐기(세대 불일치). AC-10c: 좌표가 로그·DB·디스크에 없음(`check-private.sh` + 로그 캡처 대조) | 실패 |
| REQ-11 호환 | 구 앱↔신 서버, 신 앱↔구 서버가 단건 조회로 동작 | AC-11a: `Accept: application/x-ndjson` → 200 `application/json` 단건, 입력은 `frame_id`로 성공. AC-11b: 신 앱이 `application/json` 응답을 단건으로 처리하고 `scroll_id` 없이 입력 | 경계 |
| REQ-12 전송 견고성 | 잘린 레코드·크기 초과·재접속 | AC-12: 헤더 64KiB 초과, 본문 상한 초과, 레코드 중간 EOF → 앱이 그림·입력 대기를 버리고 같은 증명으로 조회만 다시, 입력 재전송 0건 | 실패 |
| NFR-01 자원 | 정지 화면에서 낭비 없음 | 정지 10초 동안 전송 레코드가 연결 확인용뿐(2초 간격), 서버 CPU·RSS·전송 바이트를 측정해 변경 전후 표로 보고(합격선 없음, 수치 근거 없음) | 측정 |

수치 근거: 30fps·50ms는 사용자 요청문 3절. AC-08a의 15fps는 `[제안]`(작은 화면에 프레임 절반 전송, 사용자 요청문은 작은 화면 수치를 정하지 않음). AC-04의 50ms는 REQ-01의 지연 예산에서 온다. AC-02의 2줄은 60Hz·24px 휠에서 두 프레임(33ms) 분량이다.

## 4. 소유 칸 점검표

| 자료 | 칸 | 원본 | 유일한 쓰기 주체 | 수명·폐기 |
| --- | --- | --- | --- | --- |
| 화면 프레임(JPEG/PNG) | 개인(메모리) | 브라우저 탭 | `head/browser_cast.py`의 수신 작업(최신 한 칸) | 다음 프레임 도착·스트림 종료·탭/문서 변경 때 덮어쓰거나 버림. 디스크·DB·로그 금지 |
| 앱 표시 그림 | 개인(메모리) | 위 프레임 | 앱 `BrowserFramePipeline`(최신 한 칸) | 스트림 종료·권한 변경·화면 닫기 때 버림. 답변 보관은 기존 규칙(조작 중 화면 제외) 유지 |
| 일회 입력 증명 `frame_id` | 개인(메모리) | 서버 발급 | 일반: `BrowserPreview._shots`, 도움: `DirectTab._last` | 한 번 소비·30초(일반)·문서 변경·새 휠 전송 때 폐기 |
| 스크롤 순번 `scroll_id`·`scroll_seq` | 개인(메모리) | 서버 발급 | `browser_control.ScrollGrant` | 연결 종료·대상 변경·전송 실패·권한 반환 때 폐기 |
| 제어권(기기 증명·프로필 잠금) | 개인(메모리 + 빈 잠금 파일) | 서버 | `browser_control.BrowserControl`·`take_browser` | 반환·15초 무응답·프로세스 종료 |
| AI 도구 구간 표시 | 개인(빈 잠금 파일, 내용 없음. 이름은 프로필·세션의 SHA-256, 시작 시각은 파일 수정 시각) | 게이트웨이의 훅 | `head/browser_activity.py`(게이트웨이 프로세스만 잡음) | `post_tool_call`·같은 세션의 다음 `pre_llm_call`·프로세스 종료 때 해제. 웹앱은 읽기만 |
| AI 포인터 좌표 | 개인(메모리, 전송 중 한 칸) | 탭의 실제 DOM 이벤트 | `head/browser_cast.py` 수신 작업 | 전송 즉시 버림. 최근 한 건만. 디스크·DB·로그·대화 금지 |
| CDP 연결 | 개인(메모리) | — | `head/browser_cast.py`(탭당 수신 1 + 입력 1) | 스트림 종료·권한 변경·탭/문서 변경 때 닫음 |
| 계약·예시 | 공용 | `docs/api-contract.md` | 이 대화(`contract:` 커밋) | — |

## 5. 설계

### 5.1 자료 흐름(변경 후)

```
탭 ──CDP screencastFrame──▶ CastSession(수신 작업: 즉시 ACK, 최신 한 칸) ──▶ 전송(레코드 한 칸) ──HTTP 청크──▶ 앱 수신 ──▶ 디코딩(한 칸) ──▶ CALayer
탭 ◀─CDP Input(입력 전용 연결, 순번대로 기록)── 입력 POST(화면 전송과 별도 작업)
탭 ──Runtime.bindingCalled(격리 월드 리스너)──▶ CastSession ──(도구 구간·세대 확인 뒤)──▶ 포인터 레코드
```

- 책임: CDP 연결·수신·ACK·최신 칸·포인터 수집은 `browser_cast.py` 하나. 전송 형식·역압은 `browser_stream.py` 하나. 권한·일회 증명 판정은 기존 `browser_preview.py`(일반)와 `secure_input.py`·`DirectTab`(도움)에 그대로 둔다.
- 의존 방향: `api.py` → `browser_preview.py`/`secure_input.py` → `browser_cdp.py` → `browser_cast.py`. `browser_stream.py`는 레코드 공급자(비동기 반복자)만 받는다.

### 5.2 프레임 수신과 검증 분리

- 수신 작업 하나가 웹소켓을 계속 읽는다. `Page.screencastFrame`을 받으면 **기다리지 않고** ACK를 쓰고 최신 칸을 덮어쓴다. 호출 응답은 id별 대기자에게 넘긴다(`call()`이 수신을 막지 않는다).
- 스크린캐스트는 JPEG(표시 전용)다. `maxFramesInFlight`·`sendLastFrame`은 시작 때 한 번 시도하고 CDP 오류면 빼고 다시 시작한다 `[미확정: Ego 지원 여부]`. 미지원이면 150ms 동안 새 프레임이 없고 마지막 휠 뒤 프레임이 없을 때만 단건 캡처 한 번으로 마지막 화면을 보충한다(스크롤 중 단건 캡처 반복 금지).
- **표시 전용 그림**의 탭·문서 유효성은 프레임마다 다시 묻지 않고 같은 연결의 CDP 이벤트로 유지한다: `Page.frameNavigated`·`Page.frameDetached`·`Page.screencastVisibilityChanged`·`Target.targetInfoChanged`·`Target.detachedFromTarget`·연결 종료. 이벤트가 오면 표시·입력을 즉시 무효화하고 전체 확인(`_top_document`·`_input_state`)을 다시 통과해야 재개한다. 이벤트 구독에 실패하면 지금처럼 매번 확인한다.
- 이벤트는 **추가 신호**일 뿐 입력 검증을 대신하지 않는다. 입력(휠·클릭·키)은 5.3의 전송 직전 직접 확인을 따로 거친다.
- 레코드 종류: `display`(그림, 입력 불가), `verified`(그림 + `frame_id`, 입력 가능), `pointer`(그림 없음), `state`(그림 없음: 대기·확인 필요·연결 확인).

### 5.3 입력 규칙

**휠(연속 스크롤)**

1. 한 연결의 휠은 입력 잠금 하나 안에서 `ScrollGrant.consume(seq)` → **전송 직전 직접 확인**(아래 표) → CDP 쓰기까지 원자적으로 한다. 쓰기 순서가 곧 순번 순서다.

   | 기존 검증 항목(계약 6절 연속 스크롤) | 휠마다 하는 확인 | 추가 무효화 신호 |
   | --- | --- | --- |
   | 기기·권한 | 요청 헤더의 증명과 제어권을 메모리에서 대조(기존과 같음) | 권한 반환·만료 |
   | 연결 | `ScrollGrant`의 연결 동일성(기존과 같음) | 스트림 종료 |
   | 활성 탭 | 입력 연결에서 `document.visibilityState` 직접 조회 | `Page.screencastVisibilityChanged` |
   | 문서 | `Page.getFrameTree`의 최상위 프레임 id·loaderId 직접 대조 | `Page.frameNavigated`·`Target.*` |
   | 출처 | 같은 응답의 최상위 URL 출처 직접 대조(도움 화면은 HTTPS 요구 유지) | 같음 |
   | 뷰포트 크기 | `Page.getLayoutMetrics`의 `cssVisualViewport` 너비·높이 직접 대조 | 프레임 메타데이터의 크기 변화 |
   | 하위 프레임 초점 경로 | **휠마다** 기존과 같은 `_input_state`로 전체 문서 경로를 얻어 `_wheel_target`(경로·뷰포트 크기)을 증명과 대조한다(`browser_cdp.py` `_wheel_event`의 현재 검증을 그대로 유지). 같은 문서 안에서 기존 iframe 사이로 초점만 옮겨도 경로가 달라지므로 거절된다 | `Page.frameNavigated`·`frameDetached`(하위 프레임 포함) |

   검증의 범위와 판정은 기존과 같고 바뀌는 것은 실행 방식뿐이다: 입력 전용 연결에서 화면 수신과 따로 돌고, 프레임 세션은 연결당 한 번만 붙이며(`conn.frames()` 재사용), 서로 의존하지 않는 호출(`getFrameTree`·`getLayoutMetrics`·`visibilityState`)은 한 번에 써서 함께 받는다. 초점 경로 따라가기는 프레임 단계마다 순차 호출이 필요하므로 그대로 둔다. 하나라도 다르거나 응답이 없으면 전송하지 않고 409, 증명 폐기다. 이 확인 때문에 AC-01b·AC-04를 못 맞추면 확인을 줄이지 않고 수치와 확인에 든 시간을 그대로 보고한다.
2. 세 단계를 구분한다. **전송**: CDP에 기록됨(HTTP 200 `{"applied":true}`의 뜻, 계약에 명시). **처리**: 그 명령의 CDP 응답(렌더러 입력 확인)을 받음. **합성**: 처리 시각 이후에 만들어진 프레임이 도착함(프레임 `metadata.timestamp` ≥ 처리 시각).
3. 응답 대기 상한은 4건이다 `[제안: 60Hz 휠 4건 ≈ 67ms, 실측으로 조정]`. 넘으면 그 POST는 가장 오래된 응답을 기다리고(역압), 4초 안에 풀리지 않으면 실패다.
4. CDP 오류·연결 종료·유효성 이벤트 중 하나라도 생기면 `ScrollGrant`를 폐기한다. (구현 중 수정: 처음 계획은 응답 순서 역전도 폐기 사유였다. 실제 Chromium은 `mouseWheel` 처리 응답을 쓴 순서와 다르게 돌려줘 60Hz 휠 120건 중 110건이 폐기됐다. 입력 순서는 한 연결의 쓰기 순서로 정해지므로 역전은 폐기 사유에서 빼고, 반영 순번은 "그 순번까지 빠짐없이 응답받은" 것만 센다. DOM 순서가 전송 순서와 같은지는 AC-05의 수락 시험이 실제 브라우저에서 확인한다.) 이미 200을 준 입력은 되돌리지 않고, 이후 같은 `scroll_id`는 모두 409다. 서버도 앱도 재전송하지 않는다. 전송 여부를 알 수 없게 끊긴 요청은 기존처럼 결과 불명으로 응답한다(도움: `secure_input_unconfirmed`, 일반: `preview_stale`).
5. 표시 그림에 붙는 `scroll_seq`는 **합성까지 끝난** 마지막 순번이다. 전송만 된 순번을 붙이지 않는다. 시각 비교는 브라우저와 서버가 같은 기기(루프백 CDP만 허용)라는 전제에서 프레임 `metadata.timestamp`(에포크 초)와 서버가 처리 응답을 받은 `time.time()`을 비교한다. 타임스탬프가 없거나 숫자가 아니거나 서버 시각 기준 5초 이전·1초 이후 범위를 벗어나면 **비교 불가**로 보고 그 그림의 `scroll_seq`를 올리지 않는다(표시만 한다). 이 순번은 표시용이며 입력 권한을 주지 않는다.

**클릭·키(일회 검증, 변경 없음 + 발급 조건 명시)**

`verified` 레코드(`frame_id`)는 시각 비교에 의존하지 않는다. 다음을 모두 만족할 때만 발급한다: ① 응답 대기 중인 휠 0건, ② 그림은 스크린캐스트 프레임이 아니라 **마지막 휠의 처리 응답을 받은 뒤에 보낸 단건 캡처 명령**의 결과(명령 순서로 "스크롤 뒤"가 보장됨. 일반은 JPEG, 도움은 기존 PNG), ③ 캡처 전후 `_input_state`(문서·초점 경로·뷰포트)가 같음, ④ 유효성 이벤트 없음, ⑤ 도움 화면은 입력 직전 SHA-256 대조를 유지. 단건 캡처는 움직임이 멈춘 뒤 한 번만 하므로 스크롤 중 반복되지 않는다. 새 휠이 전송되면 발급된 `frame_id`를 즉시 폐기한다.

**권한 반환과의 경합**: 반환은 입력 잠금을 잡은 뒤 세대를 올리고 `ScrollGrant`를 폐기한다. 잠금을 기다리던 휠은 세대 불일치로 전송 없이 409다. 응답 대기 중인 휠은 최대 4초까지 기다리고, 그래도 남으면 입력 연결을 닫은 뒤 반환한다.

### 5.4 전송 형식과 기존 경로 판정

- 새 형식: `Accept: application/vnd.hejo.screen-frames` → 200, 같은 Content-Type, `no-store`. 레코드 = `u32be 헤더 길이`(≤ 65536) + UTF-8 JSON 헤더 + `u32be 본문 길이` + 본문(그림 바이트, 없으면 0). 헤더는 기존 GET 성공 객체에서 그림 필드를 뺀 것에 `kind`·`image`(`jpeg`/`png`/없음)를 더한다. 본문 상한은 기존과 같다(일반 512KiB, 도움은 현재 앱 상한).
- 역압: 전송 작업은 "보낼 레코드 한 칸"만 가진다. `send`가 막힌 동안 온 그림은 덮어쓴다. `verified`·`state`·마지막 `pointer`는 덮어쓰이지 않게 종류별 한 칸씩 둔다.
- 화면 크기: 작은 화면은 스트림을 열 때 `X-Hejo-Screen-Size: small` 헤더를 붙인다. 서버는 그 연결에 `maxWidth`·`everyNthFrame=2`를 쓴다. 확대 전환은 앱이 이전 연결을 닫고 새로 열며 그동안 마지막 그림을 유지한다.

| 기존 경로 | 판정 | 내용 |
| --- | --- | --- |
| NDJSON 연속 전송(`application/x-ndjson`) | **교체** | 새 형식으로 바꾸고 서버·앱의 NDJSON 코드를 같은 변경에서 제거 |
| JSON 단건 GET(화면·미리보기) | 유지 | 구/신 조합의 공통 바닥. `frame_id` 발급 규칙 그대로 |
| 입력 POST(`/input`·`/click`·`/screen`·`/control`) | 유지 | 본문·응답·오류 코드 그대로. `applied`의 뜻만 5.3으로 명시 |
| 채팅 미리보기 650ms 조회 루프 | 교체 | 스트림 공유. 단건 조회는 구 서버 대응 분기로만 남김(아래) |
| `text`·`keypad`·`picture`·`wait`·`hejo_browser`·`/keypad` | 유지(범위 밖) | 손대지 않는다. 기존 시험 통과로 확인 |

| 조합 | 협상 결과 | 화면 갱신 | 입력 |
| --- | --- | --- | --- |
| 신 앱 + 신 서버 | 새 형식 | 스트림 | `scroll_id` 휠 + `frame_id` 클릭·키 |
| 신 앱 + 구 서버 | 구 서버는 모르는 Accept를 무시하고 `application/json` 단건 | 앱이 단건으로 인식해 기존 간격(확대 300ms, 작은 화면 650ms)으로 다시 조회 | `frame_id` 단건 입력만 |
| 구 앱 + 신 서버 | 신 서버는 NDJSON을 모르므로 `application/json` 단건 | 구 앱의 기존 "한 장 뒤 정상 종료" 분기(`BrowserStream.swift` 단건 처리) | `frame_id` 단건 입력만 |

- 복구: 커밋을 `contract:` / 서버 / 앱 / 시험·문서로 나눈다. 구현 중 REQ-05·06·07·10 중 하나라도 충족하지 못하면 해당 기능 커밋을 만들지 않고 보고한다. 병합 뒤 문제가 나오면 기능 커밋과 `contract:` 커밋을 함께 되돌린다(한쪽만 되돌려도 위 표의 단건 바닥으로 동작한다). 저장 구조·DB 변경이 없어 자료 이관은 없다.

### 5.5 AI 포인터

출처가 확인된 이벤트만 표시한다. 한 이벤트는 다음을 **모두** 만족해야 레코드가 된다.

| 연결 | 확인 방법 |
| --- | --- |
| 탭·문서 | 리스너와 바인딩을 화면을 보내는 그 CDP 세션에만 설치한다. 이벤트에 문서 표식(설치 때 만든 난수)을 싣고 현재 문서와 대조한다 |
| 직원·작업 | 스트림의 화면 주인 `(프로필, 주제, 전달)`(`BrowserPreview._owner`)에서 그 주제·프로필의 Hermes 세션(`topic_sessions.hermes_session_id`)을 구한다. 도구 구간은 **(프로필, 세션)** 단위라서 같은 프로필의 다른 작업은 다른 구간이다. 세션을 구하지 못하면 표시하지 않는다 |
| AI 조작 구간 | 게이트웨이 훅이 (프로필, 세션)별 빈 잠금 파일을 잡는다(`browser_activity`). 시작: 브라우저 도구(기존 관문과 같은 집합)의 `pre_tool_call`에서 잡고 파일 수정 시각을 지금으로 바꾼다. 종료: `post_tool_call`, **같은 세션의 다음 `pre_api_request`**(모델을 부를 때마다 오므로 도구가 `post_tool_call` 없이 끝나도 다음 모델 호출 전에 닫힘), `pre_llm_call`(턴 시작), `on_session_end`(턴 끝), `agent_loop_stopped`(중단, 그 프로필의 구간 전부), 프로세스 종료. 필수 종료 훅 `post_tool_call`·`pre_api_request` 중 하나라도 등록하지 못하면 구간을 열지 않는다(포인터 꺼짐). 구현 중 확인: `pre_llm_call`은 턴마다 한 번만 불려 계획의 가정과 달랐으므로 모델 호출마다 불리는 `pre_api_request`로 바꿨다(research.md 5절) |
| 발생 시각 | 리스너가 실행된 시각이 아니라 **이벤트가 만들어진 시각**을 쓴다. 리스너는 이벤트마다 `created = performance.timeOrigin + event.timeStamp`(에포크 ms, 브라우저가 입력을 받은 시각)와 시계 어긋남 `skew = |performance.timeOrigin + performance.now() − Date.now()|`를 싣는다. 웹앱은 ① 도착 순간 구간이 열려 있고 ② `created − skew − 2ms ≥ 구간 시작 시각`(파일 수정 시각)일 때만 받는다. 2ms는 `performance` 시각의 정밀도 낮춤(Chromium 최대 0.1ms)과 반올림에 대한 여유 `[제안]`이다. `created`·`skew`가 숫자가 아니거나, `skew`가 1000ms 이상이거나(절전·시계 변경으로 변환을 믿을 수 없음), `created`가 서버 시각보다 미래면 **귀속 불명으로 버린다**. 따라서 구간 전에 만들어진 이벤트는 리스너가 늦게 돌아도(메인 스레드 정체) 버려지고, 구간 뒤에 도착한 것은 ①로 버려진다 |
| 제어 세대 | 설치 때의 제어 세대를 이벤트에 싣는다. 사용자가 권한을 가져오거나 도움 화면이 열리면 세대를 올리고 리스너를 제거한다. 세대가 다른 이벤트는 버린다 |

- 탭 대응: 훅은 하네스가 붙은 탭을 알려 주지 않는다. 대신 이벤트는 화면을 보내는 탭의 세션에서만 온다. AI가 다른 탭을 조작하면 이 탭에는 신뢰 포인터 이벤트가 생기지 않으므로 표시되지 않는다.
- 표시 종류: **신뢰 이벤트(`isTrusted === true`)의 `pointermove`·`pointerdown`만** 좌표(`move`·`click`)로 보낸다. 입력 장치 정보(`sourceCapabilities`)가 있는 이벤트도 받지 않는다(CDP로 보낸 입력은 비어 있음을 시험 브라우저에서 확인. 물리 입력 쪽은 미확인). 합성 클릭은 AI의 요소 `click()`인지 페이지 스크립트인지 페이지에서 구별할 수 없으므로 **표시하지 않는다**(1회차 보완본의 요소 사각형 표시는 철회). 따라서 AI가 요소 `click()`만 쓰는 조작에는 포인터가 나타나지 않으며 이를 한계로 보고한다.
- 하위 프레임: 같은 프로세스 프레임은 프레임 원점(`_owner_origin`)을 더해 보정한다. 원점을 확인하지 못한 프레임과 별도 프로세스 프레임(OOPIF)의 이벤트는 표시하지 않는다.
- 사용자 조작 중: 리스너가 없고 서버가 포인터 레코드를 만들지 않는다. 도움 화면 스트림은 포인터를 싣지 않는다.
- 남는 한계(숨기지 않고 보고): AI 도구 구간 **안에서** 누군가 서버의 Ego 창을 물리적으로 조작하면 CDP에 구별 신호가 없다. 이 경우도 좌표는 표시에만 쓰이고 저장되지 않는다. 구현 첫 단계의 확인(6.3)에서 구별 신호를 찾으면 적용하고, 못 찾으면 한계로 문서화한다.
- 훅 추가: `plugin/hejo_app/hermes_surface.json`의 `optional_hooks`에 `post_tool_call`·`pre_api_request`·`pre_llm_call`·`on_session_end`·`agent_loop_stopped`를 더한다(둘 다 `hermes_cli/plugins.py` `VALID_HOOKS`에 있음 `[확인]`, 훅 인자에 `session_id`·`tool_call_id`가 있음 `tools/context.py` `hook_kwargs` `[확인]`). 이 파일은 계약이 아니므로 HOOK 갈래가 고치고 서버 커밋에 넣는다. 훅이 없거나 등록 실패면 포인터 기능만 꺼지고(레코드 0건) 나머지는 그대로다.

### 5.6 앱

- `BrowserFramePipeline`: 수신 → 백그라운드 직렬 디코딩(`kCGImageSourceShouldCacheImmediately`) → 메인에서 `CALayer.contents` 교체(암시적 애니메이션 끔). 디코딩 대기 한 칸, 순번이 뒤진 결과는 버린다. 새 그림이 준비될 때까지 이전 그림 유지.
- 관측 분리: 그림은 `@Observable` 밖에 둔다. `frame_id`·순번은 입력 순간에 모델에서 읽고 SwiftUI 갱신을 일으키지 않는다. 도구줄·조작줄은 상태(주인·권한·안내)가 바뀔 때만 다시 그린다.
- 포인터 오버레이: 같은 레이어 뷰의 하위 레이어. 보이는 그림 사각형(`SecureScreenLayout.fitted`) 기준 비율 좌표. 노란 커서(작은 화살표), 클릭은 0.3초 원. 권한을 가져오면 즉시 제거.

### 5.7 대안

| 대안 | 판정 | 이유 |
| --- | --- | --- |
| WebRTC/H.264 재인코딩 | 기각 | CDP가 JPEG만 줘서 재인코딩 지연이 생기고 사용자 1명·같은 기기/사설망이라 대역폭 이득이 없다 |
| VNC·Guacamole·KasmVNC | 기각 | 탭이 아닌 데스크톱 단위, 별도 서버, KasmVNC는 GPL-2.0 |
| NDJSON 유지 + ACK만 고침 | 기각 | 실측(research.md 3절)에서 120KB 그림당 서버 인코딩 1.02ms 대 0.31ms, 바이트 33% 증가 |
| WebSocket 양방향 | 기각 | Hermes 플러그인 마운트의 인증·수명 처리를 새로 검증해야 하고 입력 POST의 기존 검증 경로가 이중이 된다 |
| 도구 인자 파싱으로 좌표 얻기 | 기각 | `browser_exec`는 임의 코드라 계산된 좌표·요소 클릭을 알 수 없다 |

## 6. 검증 설계

### 6.1 측정기(변경 전후 같은 기준)

- 기존 측정기의 문제 `[확인]`: `tests/acceptance/browser_stream.py`는 인코딩된 바이트가 다르면 "변경 화면"으로 세고(JPEG 잡음·PNG/JPEG 혼재에 취약), 순번이 앞서면 같은 수신 시각을 여러 입력에 부여한다.
- 새 측정기의 **주 표식은 스크롤되는 내용 자체**다. 스크롤 영역 안의 내용을 24px 높이 줄로 채우고 줄마다 왼쪽에 그 줄 번호를 24px 흑백 칸 16개의 이진수로 그린다(정적 HTML·CSS, 스크립트가 다시 그리지 않음). 측정기는 그림의 고정된 화면 위치 한 줄을 읽어 "지금 화면에 합성된 내용의 위치"를 얻는다. 휠 이동량은 24px 배수로 보낸다.
- 보조 표식: 화면 위쪽 고정 띠에 `requestAnimationFrame` 횟수를 같은 방식으로 그린다. 페이지가 살아 있는지와 캡처 간격 확인에만 쓰고 **FPS·지연 판정에는 쓰지 않는다**.
- 측정기는 받은 그림을 풀어 칸 중심 밝기로 값을 읽는다. PNG는 표준 라이브러리, JPEG는 시험 전용 의존성 Pillow(`plugin/pyproject.toml` dev 그룹)로 푼다. 임계값은 흑(≤64)·백(≥192)이며 사이 값이나 줄 경계에 걸린 그림은 판독 실패로 세어 보고한다.
- 주 지표: **변경 화면 = 내용 위치 값이 직전 그림과 달라진 그림 수**. **입력→변화 = 휠 i POST 전송 시각부터, 내용 위치가 "시험이 자기 이동량을 더해 계산한 i번째 뒤의 기대 위치"에 도달한 첫 그림의 수신 시각까지**(입력마다 따로, 기대 위치는 서버·페이지 스크립트와 무관하게 시험이 계산).
- 그 밖의 지표: 최대 공백, 최초 화면 시간, 빈 화면 수, POST 지연, 전송 바이트, 서버 CPU·RSS(`resource.getrusage`). **캡처 간격**(연속 스크린캐스트 프레임의 `metadata.timestamp` 차이)과 **캡처 처리 시간**(서버가 프레임을 받은 시각부터 전송 칸에 넣기까지, 그리고 단건 캡처 명령의 왕복 시간)은 따로 기록한다.
- 음성 대조(측정기 자체 시험, 통과해야 측정 결과를 인정): ① 휠을 받아 기록하지만 `preventDefault`로 스크롤하지 않는 페이지 → 변경 화면 0, 지연 표본 0(전부 시간 초과로 보고). ② 내용이 멈춘 페이지에서 보조 표식만 매 프레임 바뀜 → 변경 화면 0. ③ 내부 영역만 스크롤 → 바깥 내용 위치 불변.
- 기준 비교: 측정기는 전송 형식만 바꿔 끼우는 구조다. base_commit을 임시 worktree로 꺼내 같은 측정기(NDJSON 어댑터)로 다시 재고, 변경 뒤는 새 어댑터로 잰다. 같은 브라우저 실행 파일·창 크기·휠 궤적.
- 구간 구분: (가) 서버: 플러그인 ASGI 응답까지. (나) 앱 처리: 수신 바이트 → 레이어 교체까지(`BrowserFrameLayerTests`의 시간 기록). (다) 실제 표시: 화면에 보이는 시점. (다)는 자동 측정 수단이 없어 `[미실행]`으로 보고하고 (가)+(나)를 체감 수치로 부르지 않는다.

### 6.2 시나리오와 관측

| # | 시나리오 | 관측 위치 | 기대 | 실패 조건 | AC |
| --- | --- | --- | --- | --- | --- |
| 1 | 같은 탭 위아래 연속 스크롤 | 측정기 표식 | ≥30fps, p50 ≤50ms, 빈 화면 0 | 미달 또는 판독 실패 >1% | 01·02 |
| 2 | 긴 페이지 + 내부 스크롤 영역 | 페이지 `pane.scrollTop`·`scrollY`·좌표 기록 | 내부만 이동, 바깥 0, 좌표 ±1px | 바깥 이동, 좌표 어긋남 | 01·05 |
| 3 | 관성·빠른 방향 전환 | DOM 휠 배열, 앱 `BrowserInputReceiverTests` | 보낸 순서·합계와 일치 | 누락·중복·역순 | 05 |
| 4 | 스크롤 직후 클릭·키 | 서버 응답, DOM | 이전 `frame_id` 409, 새 `frame_id` 한 번 성공 | 이전 그림으로 입력 성공 | 06 |
| 5 | 스크롤 직후 권한 반환 | DOM 휠 수, 응답 | 반환 뒤 휠 0건, 반환 성공 | 반환 뒤 휠 도착 | 07 |
| 6 | 여러 창·다른 탭 활성 | 탭별 DOM 기록 | 작업 탭만 입력·표시, 활성화 한 번 | 다른 탭 입력, 활성화 2회 이상 | 07 |
| 7 | AI 조작 중 권한 가져오기 | 스트림 레코드, 잠금 | 포인터 즉시 0건, AI 도구 대기 | 가져온 뒤 포인터 레코드 | 07·10 |
| 8 | 사용자 조작 뒤 반환 | 스트림 레코드 | 다음 실제 AI 이벤트부터 표시, 늦은 이벤트 폐기 | 사용자 좌표가 레코드로 나옴 | 10 |
| 9 | 확대·축소·크기 변경 | 서버 스트림 수, 앱 레이어 | 동시 1개 이하, 레이어 그림 유지, 포인터 비율 좌표 유지 | 2개 이상, 그림 nil | 03·08 |
| 10 | 네트워크 지연·복구 | 측정기(수신 멈춤), 앱 시험(잘린 레코드) | 재개 뒤 최신 그림, 입력 재전송 0 | 밀린 그림 재생, 재전송 | 02·12 |
| 11 | AI 이동·클릭 좌표 | 포인터 레코드 대 보낸 좌표 | ±1 CSS px, 합성 클릭·구간 밖·늦은 이벤트·훅 누락 뒤는 0건 | 어긋남, 합성 클릭 표시, 구간 밖 표시 | 09 |
| 12 | 권한 가져온 뒤 포인터 숨김 | 레코드, 앱 오버레이 레이어 | 0건, 레이어 제거 | 남아 있음 | 10 |
| 13 | 다른 탭·다른 직원·같은 직원의 다른 작업 혼입 | 두 탭·두 프로필·두 세션 동시 이벤트 | 자기 탭·자기 세션 것만 | 섞임 | 09 |
| 14 | 휠 전송과 대상 변경의 경합 | 60Hz 휠 도중 ① 문서 이동 ② 출처 변경 ③ 다른 탭 활성화 ④ 창 크기 변경을 각각 일으킴. 새 문서·새 크기에서의 DOM 휠 기록, 응답 | 변경 뒤 발생한 휠이 새 대상에 0건, 이후 409, 증명 폐기 | 변경 뒤 대상에 휠 도착 | 05 |
| 15 | 같은 문서의 두 iframe 사이 초점 이동 | 휠 증명을 받은 뒤 문서 이동 없이 초점만 iframe A에서 기존 iframe B로 옮기고(프레임 이벤트 없음) 이전 증명의 다음 순번 휠을 보냄. 두 iframe의 DOM 휠 기록, 응답 | 409, 두 iframe 모두 그 휠 0건, 증명 폐기. 새 그림의 새 증명으로는 성공 | 이전 증명으로 휠 도착 | 05 |

지표별 관측: 최초 화면·FPS·공백·지연·빈 화면·전송량·CPU/메모리·캡처 간격·캡처 처리 시간·휠 직접 확인에 든 시간은 측정기(가), 디코딩·레이어 교체 시간과 깜박임은 앱 시험(나), 입력 누락·중복·순서는 DOM 기록과 전송 기록.

### 6.5 AC-05b 실패 주입

독립 기록 두 가지를 쓴다. **전송 기록**: 시험이 플러그인과 Chromium 사이에 두는 기록용 웹소켓 중계가 `Input.dispatchMouseEvent(mouseWheel)` 쓰기를 순서대로 남긴다(서버 코드 밖). **DOM 기록**: 페이지가 받은 휠 이동량 배열. 순번마다 서로 다른 이동량(24px의 서로 다른 배수)을 써서 중복과 순서를 식별한다.

| 주입 시점 | 방법 | 허용 결과 | 실패 조건 |
| --- | --- | --- | --- |
| 전송 전 | 직접 확인 응답을 중계가 삼킴, 또는 반환과 경합 | 그 요청 409 또는 결과 불명, 전송 기록에 없음, DOM에 없음 | 전송 기록·DOM에 나타남 |
| 전송 후 HTTP 응답 유실 | 중계가 쓰기를 확인한 직후 시험이 HTTP 연결을 끊음 | 전송 기록 1건, DOM에 0건 또는 1건(성공 응답 수보다 많을 수 있음). 앱 시험: 같은 입력을 다시 보내지 않고 대기 입력을 버림 | DOM에 2건 이상, 재전송 |
| 전송 후 CDP 오류·응답 없음 | 중계가 그 명령에 오류를 돌려주거나 응답을 삼킴(이미 200을 준 뒤) | DOM에 0건 또는 1건(성공 응답 수보다 적을 수 있음), 증명 폐기, 이후 409 | 이후 휠이 전송 기록에 나타남 |

세 시점 공통으로 AC-05b의 ①~④를 단언한다. "DOM 휠 수 = 성공 응답 수"는 실패가 없는 정상 구간(시나리오 1~3)에서만 단언한다.

### 6.3 구현 첫 단계의 확인(이 대화가 수행, 갈래 배정 전)

1. 호환 검사 환경(`scripts/hermes/check-compat.sh`가 만드는 임시 설치, 허용된 유일한 Hermes 실행)에서 browser-harness의 `click_at_xy`가 `mouseMoved`를 보내는지 소스와 실행으로 확인한다. 보내지 않으면 `move`는 실제로 발생한 것만 나오므로 설계 변경은 없고 한계로 적는다.
2. 같은 환경에서 도구가 정상·예외·차단으로 끝나는 세 경우에 `post_tool_call`과 다음 `pre_llm_call`이 불리는 순서와 `session_id` 값을 확인한다. 어느 경우든 구간이 닫히는 훅이 하나도 불리지 않는 경로가 있으면 포인터 기능을 넣지 않고 그 사실을 보고한다(구간 종료를 보장할 수 없으면 표시하지 않는다).
3. 시험 Chromium에서 `maxFramesInFlight`·`sendLastFrame` 지원을 확인한다.
4. CDP 합성 입력과 물리 입력의 구별 신호가 있는지 확인한다(없으면 5.5의 한계 유지).

### 6.4 수락 시험 상태

| 시험 | 위치 | 기대값 출처 | 상태 |
| --- | --- | --- | --- |
| 성능·밀림·호환·견고성(AC-01·02·04·05·06·11·12) | `tests/acceptance/browser_stream.py`(측정기 교체) | 요청문 3절, 계약 6절, 페이지가 그린 표식 | 명세 확정 / 코드 미작성 |
| 포인터(AC-09·10) | `tests/acceptance/browser_pointer.py` | 시험이 보낸 CDP 좌표, 이 문서 5.5 | 명세 확정 / 코드 미작성 |
| 권한 전환(AC-07) | 기존 수락 시험 4개 | 기존 계약 | 기존 코드 / base에서 통과 `[미실행: 구현 뒤 재실행]` |
| 앱(AC-03·08·12) | `BrowserFrameLayerTests`·`BrowserPreviewTests`·`BrowserStreamTests` | 이 문서 3절 | 명세 확정 / 코드 미작성 |

수락 시험의 기대값·합격선은 이 문서가 소유한다. 갈래는 합격선을 낮추지 않으며, 맞지 않으면 멈추고 보고한다. 독립 검토는 계획 검증(교차 모델)으로 받는다.

## 7. 갈래와 배정 순서

| 갈래 | REQ | 담당 파일 | 선행 | 완료 조건 |
| --- | --- | --- | --- | --- |
| CAST | 01·02·09·10 | `head/browser_cast.py`, `tests/test_browser_cast.py` | — | 가짜 CDP 서버로 즉시 ACK·최신 칸·다중 호출·이벤트 무효화·포인터 수집 규칙 시험 통과 |
| WIRE | 02·04·12 | `head/browser_stream.py`, `tests/test_browser_stream.py` | — | 레코드 형식·종류별 한 칸·끊김 정리·연결 1개 제한 시험 통과 |
| HOOK | 09·10 | `plugin/__init__.py`, `head/browser_activity.py`, `hermes_surface.json`, `tests/test_browser_activity.py` | — | (프로필, 세션)별 구간 잡기·시작 시각·`post_tool_call`과 `pre_llm_call` 해제·다른 프로세스에서 읽기·훅 미등록 때 구간 미개방 시험 통과 |
| CORE | 11·12 | HejoCore `BrowserStream`·`BrowserPreview`·`SecureScreen`·`HTTPTransport`와 시험 3개 | — | 레코드 해석·상한·잘린 레코드·단건 JSON 바닥 시험 통과 |
| VIEW | 03 | `BrowserFrameLayerView.swift`, `BrowserFramePipeline.swift`, `BrowserFrameLayerTests.swift` | — | 디코딩 한 칸·그림 유지·오버레이 좌표·시간 기록 시험 통과 |
| SRV | 01·04·05·06·07·08·10·11 | `browser_cdp.py`·`browser_preview.py`·`browser_control.py`·`secure_input.py`·`secure_screen_protocol.py`·`api.py`와 시험 5개 | CAST | 5.2~5.5 규칙 구현, 기존 플러그인 시험 통과 |
| APP | 03·07·08·10 | 앱 뷰 5개·`SecureInputCenter.swift`와 시험 6개 | CORE | 단일 스트림·관측 분리·포인터 표시, 기존 앱 시험 통과 |
| MEAS | 전체 AC | `tests/acceptance/browser_stream.py`·`browser_pointer.py`, `plugin/pyproject.toml`·`plugin/uv.lock` | SRV | 6.1 측정기(음성 대조 통과 포함)와 6.2 시나리오·6.5 실패 주입 구현, 변경 전후 표 산출 |

배정 순서(이 대화):

1. 6.3 확인 → `docs/api-contract.md`와 `docs/api-examples/`**만** 고친 `contract:` 커밋(`check-private.sh`, `check-examples.py` 통과). `hermes_surface.json`은 계약 커밋에 넣지 않고 HOOK 갈래의 서버 커밋에 넣는다.
2. 갈래 사이 고정 인터페이스를 이 문서 8절에 맞춰 각 지시에 그대로 넣고 CAST·WIRE·HOOK·CORE·VIEW를 동시에 시작한다.
3. CAST가 끝나고 내가 시험 통과를 확인하면 SRV를 시작한다. WIRE·HOOK 결과를 SRV 지시에 넣는다.
4. **CORE와 VIEW가 둘 다 끝나고 내가 두 시험 통과를 확인한 뒤에만** APP을 시작한다(구조화된 선행은 CORE 하나지만 VIEW 완료 확인을 이 단계에서 강제한다).
5. SRV가 끝나면 MEAS를 시작한다. 그동안 base_commit 임시 worktree의 기준 재측정은 MEAS가 측정기를 만든 직후 수행한다.
6. 통합, 전체 시험(플러그인·HejoCore·HejoApp·수락), 개인정보·계약 검사, 문서(결과·한계) 작성, 커밋 분리.

모든 갈래 지시에 "담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다"를 넣는다. 갈래 밖 파일 보정(다른 시험 파일, `ARCHITECTURE.md`)은 이 대화가 한다.

## 8. 갈래 사이 고정 인터페이스

```python
# head/browser_cast.py (CAST 제공, SRV·WIRE 소비)
@dataclass(frozen=True)
class CastFrame:
    seq: int            # 연결 안에서 1씩 증가
    image: bytes        # 원본 JPEG
    stamp: float        # CDP metadata.timestamp(초)
    width: int; height: int   # CSS 보이는 영역

@dataclass(frozen=True)
class PointerEvent:
    kind: Literal["move", "click"]            # 신뢰 이벤트만
    x: float; y: float                        # 0 이상 1 미만 비율
    created: float                            # 이벤트 생성 시각(에포크 초, timeOrigin + event.timeStamp)
    skew: float                               # 페이지 단조 시계와 벽시계의 어긋남(초)

class CastSession:
    async def start(self, *, small: bool) -> None
    async def call(self, method: str, params: dict | None = None, session: str | None = None) -> dict
    def send(self, method: str, params: dict) -> asyncio.Future   # 쓰기만 하고 응답은 Future
    async def next_frame(self, after_seq: int) -> CastFrame       # 최신 한 칸, 오래된 것은 건너뜀
    @property
    def valid(self) -> bool                                       # 유효성 이벤트가 없었는가
    def revalidate(self) -> None
    async def watch_pointer(self, generation: int, accept: Callable[[PointerEvent], bool]) -> None   # accept: 구간 열림·생성 시각·어긋남 판정(5.5)
    async def unwatch_pointer(self) -> None
    async def next_pointer(self) -> PointerEvent
    async def close(self) -> None

# head/browser_stream.py (WIRE 제공, SRV·api.py 소비)
@dataclass(frozen=True)
class Record:
    kind: Literal["display", "verified", "pointer", "state"]
    header: dict          # 그림 필드를 뺀 기존 성공 객체 + 필요한 선택 필드
    body: bytes = b""
    image: Literal["jpeg", "png"] | None = None

MEDIA_TYPE = "application/vnd.hejo.screen-frames"
def encode(record: Record) -> bytes
async def stream_response(request, key: tuple[str, ...], records: AsyncIterator[Record],
                          close: Callable[[], Awaitable[None]]) -> StreamingResponse
def wake_stream(key)      # 제거: 밀어내기 방식이라 필요 없다

# head/browser_activity.py (HOOK 제공, SRV 소비)
def enter(profile: str, session: str) -> None    # 게이트웨이 pre_tool_call: 구간 시작, 시작 시각 기록(파일 수정 시각)
def leave(profile: str, session: str) -> None    # 게이트웨이 post_tool_call·pre_llm_call: 구간 종료(여러 번 불러도 무해)
def started(profile: str, session: str) -> float | None   # 웹앱: 구간이 열려 있으면 시작 시각, 아니면 None
```

```swift
// HejoCore (CORE 제공, APP 소비)
public struct ScreenRecord: Sendable { kind, header 필드(기존 프레임 타입으로 해석), image: Data?, pointer: ScreenPointer? }
public struct ScreenPointer: Sendable, Equatable { kind: move/click, x, y }
// 기존 browserPreviewStream / secureScreenStream 의 요소 타입에 pointer와 isVerified를 더한다. 그림은 Data(JPEG/PNG 원본).

// HejoApp (VIEW 제공, APP 소비)
@MainActor final class BrowserFramePipeline { func submit(_ image: Data, seq: Int); func setPointer(_ p: ScreenPointer?); func reset(keepImage: Bool); var imageSize: CGSize? { get } }
struct BrowserFrameLayerView: NSViewRepresentable { let pipeline: BrowserFramePipeline }
```

세부 이름은 각 갈래가 맞추되 위 책임 경계와 자료 모양은 바꾸지 않는다. 바꿔야 하면 멈추고 보고한다.

## 9. 가정·미확정과 차단 범위

| 항목 | 상태 | 차단 범위 |
| --- | --- | --- |
| Ego의 `maxFramesInFlight`·`sendLastFrame` | `[미확정]` 6.3-3 | 없음(두 경로 모두 설계됨) |
| 하네스의 `mouseMoved` 전송 | `[미확정]` 6.3-1 | 없음(실제 발생분만 표시) |
| 도구 종료 경로별 훅 호출 | `[미확정]` 6.3-2 | 종료를 보장하지 못하면 포인터 기능 전체(HOOK과 포인터 수집·표시)를 넣지 않음 |
| AI의 요소 `click()` 표시 | 표시하지 않음(출처 구별 불가) | 없음(한계로 보고) |
| 물리 입력 구별 신호 | `[미확정]` 6.3-4 | 없음(없으면 한계로 문서화) |
| 응답 대기 상한 4건 | `[제안]` | 없음(실측으로 조정하고 값과 근거를 문서에 남김) |
| 실제 화면 표시 시점 측정 | `[미실행]` | 없음(보고에 명시) |
| 운영 Ego·실사이트 | 범위 밖 | 수준 4 증거 없음을 보고에 명시 |

## 10. 인계 전 점검

- base_commit과 현재 코드: `git rev-parse HEAD` = `d60c05d…`, 작업 트리 변경은 이 문서 폴더뿐 `[확인]`.
- G1: 3절(REQ·AC·범위·제외·미확정). G2: 2절·4절·5절. G3: 6절(AC ↔ 시험, 기대값 출처, 계획 검증으로 독립 검토). G4: 1절(위험도·증거 수준·롤백)·7절·9절.
- 사용자 확인: 요청문 11절의 사전 승인. 옛 인증 방식 삭제는 범위 밖으로 사용자에게 보고함.
