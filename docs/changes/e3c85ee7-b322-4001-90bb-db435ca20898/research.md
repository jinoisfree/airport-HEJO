# 선행 사례 조사와 전송 비용 비교

조사일 2026-12-21. 공식 저장소의 기본 분기와 공식 문서를 하위 조사 에이전트가 직접 읽은 결과다. `[확인]`은 해당 파일·문서에서 읽은 내용, `[추정]`은 그로부터의 판단, `[미확인]`은 찾지 못한 것이다. 코드를 가져온 것은 없고 구조만 참고했다.

## 1. 참조 자료

| 프로젝트 | 라이선스 | 읽은 파일·문서 | 확인한 내용 | 채택 |
| --- | --- | --- | --- | --- |
| Chromium (chromium/chromium) | BSD-3-Clause | `content/browser/devtools/protocol/page_handler.cc`, `devtools_video_consumer.cc`, `input_handler.cc` | `[확인]` 기본 품질 80, 인코딩은 스레드 풀. ACK 없는 프레임이 `max_frames_in_flight_`(기본 3) 이상이면 새 프레임을 버린다. 최소 캡처 주기 10ms. 휠은 합성기 최신화와 렌더러 입력 확인 뒤에 응답한다 | 동작 근거 |
| devtools-protocol (ChromeDevTools/devtools-protocol) | BSD-3-Clause | `pdl/domains/Page.pdl`, `pdl/domains/Input.pdl`, v8 `include/js_protocol.pdl` | `[확인]` `startScreencast`의 `format`·`quality`·`maxWidth`·`maxHeight`·`everyNthFrame`·`maxFramesInFlight`·`sendLastFrame`. Input 도메인에 다른 세션의 입력을 알리는 이벤트가 없다. `Runtime.addBinding`은 `executionContextName`으로 격리 월드에만 노출할 수 있다 | 채택(옵션은 지원 여부 실측 뒤) |
| DevTools 프런트엔드 (ChromeDevTools/devtools-frontend) | BSD-3-Clause | `front_end/core/sdk/ScreenCaptureModel.ts`, `front_end/panels/screencast/ScreencastView.ts`, `InputModel.ts` | `[확인]` 프레임을 받으면 콜백보다 먼저 ACK를 기다리지 않고 보낸다. 마우스·키 입력도 응답을 기다리지 않는다 | **채택**: 즉시 ACK, 입력 응답 비대기 |
| Puppeteer (puppeteer/puppeteer) | Apache-2.0 | `packages/puppeteer-core/src/node/ScreenRecorder.ts` | `[확인]` 수신 즉시 ACK | 채택(같은 방식) |
| Playwright (microsoft/playwright) | Apache-2.0 | `packages/playwright-core/src/server/chromium/crPage.ts` | `[확인]` 처리 뒤 ACK, `maxFramesInFlight` 5 | 기각: 녹화용 역압이라 실시간 보기의 프레임률을 깎는다 |
| Steel browser (steel-dev/steel-browser) | Apache-2.0 | `api/src/plugins/browser-socket/page-screencast.ts` | `[확인]` 시청자별 대기 칸 1개(최신 덮어쓰기), 바이너리 전송 선택, 150ms 무프레임 때 스크린캐스트 재시작으로 마지막 화면 보충 | **채택**: 최신 한 칸, 바이너리, 마지막 화면 보충(재시작 대신 단건 캡처 한 번) |
| neko (m1k1o/neko) | Apache-2.0 | 문서 `docs/v3/configuration/capture` | `[확인]` WebRTC가 주 경로, JPEG 스크린캐스트는 지연이 커서 대체 수단. 커서는 좌표를 따로 받아 클라이언트가 그린다 | 전송 기각, **커서 분리 방식 채택** |
| noVNC (novnc/noVNC) | MPL-2.0 | 저장소 설명 | `[확인]` WebSocket + RFB, 로컬 커서 렌더링. 역압 세부는 `[추정]` | 기각(데스크톱 단위) |
| Apache Guacamole (apache/guacamole-server) | Apache-2.0 | 프로토콜 문서 | `[확인]` `sync`로 프레임 경계, 클라이언트 응답이 없으면 갱신 중단, `cursor` 명령 | 기각(별도 서버·데스크톱 단위), 역압 개념만 참고 |
| KasmVNC (kasmtech/KasmVNC) | GPL-2.0 | 저장소 설명 | `[확인]` JPEG/WebP/QOI, 변화율 기반 품질 | 기각(GPL-2.0, 데스크톱 단위) |
| Browserbase Live View, Hyperbeam | 상용 | 공개 문서 | `[미확인]` 내부 구조 비공개 | 판단 근거로 쓰지 않음 |
| browser-use | — | 저장소 코드 검색 | `[미확인]` `startScreencast` 사용처를 찾지 못함 | 판단 근거로 쓰지 않음 |
| Apple ImageIO 문서 | — | `kCGImageSourceShouldCacheImmediately` | `[확인]` 기본 false면 그릴 때 디코딩, true면 생성 때 디코딩 | **채택**: 백그라운드 즉시 디코딩 + `CALayer.contents` |

`[미확인]`: `maxFramesInFlight`·`sendLastFrame`이 들어간 Chromium 버전, VideoToolbox의 JPEG 하드웨어 디코딩. 앞의 것은 구현 첫 단계에서 실측하고, 뒤의 것은 쓰지 않는다(ImageIO로 충분한지는 앱 시험의 디코딩 시간으로 확인).

## 2. HEJO 코드에서 확인한 AI 조작 경로

- `~/.hermes/hermes-agent/tools/browser_use_cli.py`: 기본 브라우저 도구는 `browser_exec`(browser-harness 0.1.13)이며 좌표 클릭 `click_at_xy`와 `js(...click())` 요소 클릭을 모두 안내한다. 하네스 소스는 이 폴더에 없어 `mouseMoved` 전송 여부는 `[미확인]`(plan.md 6.3-1에서 확인).
- `~/.hermes/hermes-agent/tools/browser_cdp_tool.py`: 원시 CDP 도구, `Input.*` 허용.
- `~/.hermes/hermes-agent/tools/calls.py`: 공개 훅 `on_tool_start`·`post_tool_call`.
- `plugin/__init__.py` `_register_tool_guard`: 이미 `pre_tool_call`을 등록해 `browser_` 접두 도구를 프로필 잠금으로 대기시킨다.
- CDP로 보낸 입력은 보낸 쪽과 무관하게 페이지에서 신뢰 이벤트다. 그래서 출처 확인은 페이지가 아니라 탭 세션·도구 구간·제어 세대로 한다(plan.md 5.5).

## 3. NDJSON·Base64 대 바이너리 비용

절차: `/tmp/hejo-baseline/encode_bench.py`(표준 라이브러리, 난수 바이트 그림, 그림당 2000회 평균, 플러그인 venv의 Python). 현재 경로는 "CDP Base64 해제 → 다시 Base64 → JSON 한 줄", 제안 경로는 "해제 한 번 → 길이 접두 레코드"다. 결과 로그 `/tmp/hejo-baseline/encode_bench.log`.

| 그림 크기 | NDJSON 서버 인코딩 | 바이너리 서버 인코딩 | NDJSON 바이트 | 바이너리 바이트 | JSON 해석(수신 측 대용) |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 40KB | 0.19ms | 0.11ms | 54,788 | 41,143 | 0.13ms |
| 120KB | 1.02ms | 0.31ms | 164,012 | 123,063 | 0.36ms |
| 400KB | 4.25ms | 1.48ms | 546,308 | 409,783 | 0.90ms |

- 판단: 그림당 절감은 1ms 안팎이라 60fps 예산(16.7ms)의 수 %다. **버벅임의 주원인은 인코딩이 아니라 당겨 읽기·프레임당 CDP 왕복·늦은 ACK다**(plan.md 2절). 바이너리는 바이트 25% 감소와 수신 측 큰 문자열 해석 제거 때문에 채택하되 효과를 과장하지 않는다.
- 선택 기준: 변경 뒤 측정기에서 같은 서버 코드에 전송 형식만 바꿔 잰 결과(MEAS 갈래가 서버 쪽 CPU 시간과 전송 바이트를 형식별로 기록)가 위 방향과 반대면 형식 교체를 철회하고 NDJSON을 유지한다. Swift 수신 측 비용은 CORE 갈래의 시험에서 같은 그림으로 JSON+Base64 해석과 레코드 해석 시간을 기록한다.
- 담당·시점: 서버 미시 측정은 계획 단계에서 실행함(위 표). 종단 비교는 MEAS, 수신 측 비교는 CORE가 구현 중 수행하고 결과를 이 문서에 추가한다.

## 4. 기준 측정(변경 전)

`tests/acceptance/browser_stream.py`, base_commit `d60c05d`, headless Chromium 800×600, 로그 `/tmp/hejo-baseline/browser_stream_d60c05d.log`.

| 경로 | 변경 화면 | 최대 공백 | POST p50 / p95 | 휠→변화 p50 / p95 |
| --- | ---: | ---: | ---: | ---: |
| 일반 단건 | 3.75fps | 425.9ms | 85.7 / 135.2ms | 266.2 / 375.2ms |
| 일반 연속 | 9.69fps | 231.7ms | 95.5 / 149.2ms | 107.0 / 163.9ms |
| 도움 단건 | 2.71fps | 547.4ms | 170.9 / 279.7ms | 365.5 / 478.7ms |
| 도움 연속 | 8.81fps | 218.4ms | 127.9 / 151.0ms | 143.0 / 169.6ms |

이 수치는 기존 측정기(바이트 차이 기준)의 값이라 참고용이다. 변경 전후 비교표는 plan.md 6.1의 표식 측정기로 base_commit을 다시 재서 만든다.

## 5. 구현 첫 단계의 확인 결과(plan.md 6.3)

확인일 2026-12-22. 시험용 Chromium은 headless shell 145.0.7632.6이다. 확인 스크립트와 로그는 저장소 밖 임시 폴더에 두었다(`/tmp/hejo-probe/`).

| 항목 | 결과 | 근거 |
| --- | --- | --- |
| 하네스의 마우스 이동 전송 | `[확인]` browser-harness 0.1.13의 `click_at_xy`는 `mousePressed`·`mouseReleased`만 보낸다. 이동 이벤트는 없다. 따라서 AI의 좌표 클릭은 클릭 위치만 표시되고, 커서 이동은 AI가 직접 이동 명령을 보낼 때만 나타난다 | 공개 패키지의 `browser_harness/helpers.py` 174~193행(내려받아 읽기만 함) |
| 도구 종료 훅 | `[확인]` `post_tool_call`은 정상·차단·예외 경로 모두에서 발행된다. 다만 바깥 실행기가 발행을 맡는 억제 구간이 있어 `pre_llm_call`·`on_session_end`·`agent_loop_stopped`로도 구간을 닫는다 | Hermes `tools/calls.py`의 `handle_function_call`(차단·정상·예외 세 곳의 `_emit`), `suppress_post_tool_call_hook` |
| `maxFramesInFlight`·`sendLastFrame` | `[확인]` 시험 Chromium은 모르는 옵션을 오류 없이 무시한다. 오류 여부로 지원을 판별할 수 없으므로 멈춘 뒤의 마지막 화면은 항상 단건 캡처로 보충한다 | `Page.startScreencast`에 없는 옵션을 넣어도 성공 응답 |
| CDP 합성 입력의 속성 | `[확인]` CDP로 보낸 누름은 `isTrusted` true, `sourceCapabilities` null, `screenX == clientX`였다. 요소 `click()`은 `isTrusted` false였다. 리스너는 신뢰 이벤트이면서 `sourceCapabilities`가 비어 있을 때만 받는다 | 같은 시험 브라우저에서 이벤트 속성을 읽음 |
| 물리 입력과의 구별 | `[미확인]` 실제 마우스 입력에서 `sourceCapabilities`가 채워지는지는 실물 입력 장치 없이 확인하지 못했다. 채워진다면 위 조건이 물리 입력을 걸러 낸다. 아니라면 plan.md 5.5의 한계가 그대로 남는다 | — |
| 바인딩 알림 | `[확인]` `Runtime.enable`을 하지 않으면 `Runtime.bindingCalled`가 오지 않는다. 설치 때 켜도록 고쳤다 | 실제 브라우저에서 켜기 전 0건, 켠 뒤 이동·클릭 2건 수신 |
| 프레임 메타데이터 | `[확인]` `deviceWidth`·`deviceHeight`는 CSS 보이는 영역과 같았고(800×600) `timestamp`는 서버 시각과 2ms 차이였다 | 같은 확인 |

### 시험 브라우저 자체의 그리기 빈도

| 실행 옵션 | 페이지 `requestAnimationFrame` | 스크린캐스트 수신 |
| --- | ---: | ---: |
| 기본(스크린캐스트 없음) | 11.7회/초 | — |
| 기본 | 약 14회/초 | 13.7장/초 |
| GPU(Metal) 옵션 | 약 25회/초 | 23.7~25.3장/초 |
| GPU + `--disable-frame-rate-limit` | 제한 없음 | 102.7장/초 |

- headless shell은 기본 설정에서 페이지를 초당 12~14번만 그린다. 스크린캐스트는 그려진 프레임을 거의 모두 전달했다. **이 설정에서는 서버를 아무리 고쳐도 초당 14장 안팎이 상한이다.** 0.8.11 기준 측정의 8~10fps도 이 상한 아래에서 나온 값이다.
- 그래서 변경 전후 비교는 두 설정에서 한다. (가) 기본 설정: 0.8.11과 같은 조건, 페이지의 그리기 빈도를 상한으로 함께 적는다. (나) GPU + 프레임 제한 해제: 브라우저 상한을 걷어 내고 전송 경로의 처리 능력을 본다.
- 화면이 있는 실제 브라우저(Ego)는 보통 디스플레이 주사율(60Hz)로 그리지만, 그 환경의 수치는 이번 범위에서 측정하지 않았다.
