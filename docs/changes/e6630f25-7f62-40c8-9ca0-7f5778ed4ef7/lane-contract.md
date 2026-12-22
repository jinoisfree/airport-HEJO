# 갈래 사이 고정 약속(뼈대 커밋 기준)

`handoff.md` 9.2절을 코드로 옮기면서 정한 이름과 값이다. 계획의 뜻은 바꾸지 않았고, 비어 있던 이름만 채웠다. Swift 쪽 원본은 `apps/macos/HejoApp/Sources/HejoApp/Voice/VoiceContracts.swift`와 HejoCore의 `VoiceModels.swift`·`VoiceClient.swift`다. 부족하면 고치지 말고 멈추고 알린다.

## 1. 웹 보기 연결(ENG ↔ CTRL)

- 주소: `hejo-voice://app/<파일>`. 시작 문서는 `hejo-voice://app/call.html`. 읽을 수 있는 파일은 `Resources/Voice/` 아래의 `call.html`, `*.js`, `hermes/*.js`, `shim/*.js`뿐이다. JS의 MIME은 `text/javascript`다.
- `call.html`은 `<script type="module" src="bridge.js"></script>` 하나만 둔다. 인라인 스크립트·스타일은 없다. CSP는 ENG가 응답 헤더로도 붙인다.
- 앱 → 웹 보기: `globalThis.hejoVoice.receive(message)`. `bridge.js`가 모듈을 다 읽은 뒤 `globalThis.hejoVoice`를 만든다. ENG는 문서 로드가 끝난 뒤 이 함수가 있는지 확인하고 부른다. 호출은 `callAsyncJavaScript`의 인자로 값을 넘긴다(문자열을 이어 붙이지 않는다).
- 웹 보기 → 앱: `window.webkit.messageHandlers.hejoVoice.postMessage(message)`가 돌려주는 Promise(`WKScriptMessageHandlerWithReply`).
- 모든 메시지는 `{type: <이름>, …}` 객체다.

`receive`(앱 → 웹 보기):

| type | 값 |
| --- | --- |
| `start` | `greeting: bool`, `history: [{role: "user"\|"assistant", text}]` |
| `mute` | `on: bool` |
| `stopSpeaking`, `cancelTurn`, `end` | 없음 |
| `deepNext` | `on: bool` |
| `turn` | `id`, `state: queued\|running\|done\|failed\|cancelled`, `text`(누적 전체), `activity?: "tool"\|"skill"\|"thinking"` |
| `attention` | `open: bool` |

`post`(웹 보기 → 앱, 괄호는 답):

| type | 값 | 답 |
| --- | --- | --- |
| `session` | `sdp`, `history: [{role, text}]` | `{ok: true, transport: {type: "answer", sdp}, protocol}` 또는 `{ok: false, code}` |
| `delegate` | `prompt`, `context`, `route: "fast"\|"deep"`, `action: "new"\|"replace"\|"append"` | `{turnId}` 또는 `{error: code}` |
| `cancel` | `turnId` | `{}` |
| `phase` | `name: "connecting"\|"listening"\|"thinking"\|"speaking"\|"asking"`, `deep: bool` | `{}` |
| `muted` | `on: bool` | `{}` |
| `caption` | `role: "user"\|"assistant"`, `text`, `final: bool` | `{}` |
| `ended` | `reason: "user"\|"voice"\|"error"`, `code?` | `{}` |

- `ended`의 `code`: `microphone_denied`, `microphone_timeout`, `connection_lost`, `start_failed`. 앱이 `session`을 거절해 끝났으면 받은 `code`를 그대로 돌려준다.
- `ended`는 통화마다 한 번만 보낸다. 앱이 보낸 `end`로 끝나면 `reason: "user"`다.
- 다른 종류의 메시지나 필드는 보내지 않는다. 받는 쪽은 모르는 모양을 버린다.
- 자막 `text`는 그 말의 지금까지 전체 글이다.

## 2. JS 모듈(CTRL ↔ KO ↔ 옮겨 온 코드)

- `controller.js`: `createController({transport, bridge, korean, clock})` → `{receive(message)}`.
  - `transport(handlers)` → `VoiceLiveTransport`(제품에서는 `new VoiceLiveSession(handlers)`). 시험은 가짜를 넣는다.
  - `bridge.post(message)` → Promise(위 표의 답).
  - `clock`: `{now(), setTimeout(fn, ms), clearTimeout(id), setInterval(fn, ms), clearInterval(id)}`. 옮겨 온 코드 안의 타이머는 `window`를 쓴다.
- `bridge.js`가 제품 조립을 맡는다: `shim/client.js`의 `setSessionOpener`에 `session` 메시지를 잇고(옮겨 온 코드의 `LiveHistoryMessage`를 `{role, text}`로 바꾼다), `shim/language.js`의 `useLanguage`에 `korean`의 판정을 넣고, 제어기를 만들고, `globalThis.hejoVoice`를 둔다.
- `korean.js`(모두 순수 함수, 이름 있는 export):
  - `isStop(text)` 통화를 끊으라는 말인가 · `isStatusQuestion(text)` 진행을 묻는 말인가 · `wantsDeep(text)` 고급 모델을 원하는 말인가 · `stripDeepRequest(text)` 그 말을 뺀 요청(남는 것이 없으면 빈 문자열)
  - `greeting(hour)` 0~23시의 인사 한 문장 · `progressLine(kind, deep)` 진행 안내 한 문장(`kind`: `tool`·`skill`·`thinking`·`null`) · `attentionLine()` 화면에서 확인하라는 안내 · `speakable(markdown)` 소리 내 읽을 글
  - 뼈대에서 더한 세 가지(옮겨 온 코드의 영어 판정에 더하는 한국어 판정): `isCancel(text)` 지금 하는 일을 멈추라는 말인가(통화는 계속) · `isRequest(text)` 짧아도 일을 시키는 말인가("날씨 알려줘") · `promisesWork(text)` 음성 모델이 확인해 보겠다고만 한 말인가("확인해 볼게요")

## 3. Swift 이름

- ENG: `final class WebVoiceEngine: VoiceEngine`(인자 없는 `init()`이 제품 기본값).
- CALL: `@Observable final class VoiceCallModel: VoiceCalling`, `struct LiveVoiceCallServer: VoiceCallServer`(`init(plugin: PluginClient, hermes: HermesClient)`), 억제 규칙 `VoiceQuietRules`. 프로토콜 밖의 연결용 표면(통합 담당이 부른다):
  - `init(preferences: VoicePreferences, makeEngine: @escaping () -> any VoiceEngine, …)`. 나머지 인자는 기본값이 있어야 한다(시계, 알림 센터 등).
  - `func update(context: VoiceCallContext?)`: 연결·헤드가 바뀔 때마다 부른다. 같은 값이면 아무 일도 하지 않는다. `nil`은 연결이 없다는 뜻이다.
  - `func eventsRestarted()`: 이벤트 흐름이 끊겼다 이어져 놓친 것이 있을 수 있을 때.
  - `func terminalClosed()`: 터미널 창이 닫혔을 때(이어가기 설정을 따른다).
  - `func voiceTurnedOff()`: 설정에서 음성대화를 껐을 때.
  - `func shutDown()`: 앱 종료 직전. 곧바로 마이크를 닫는다.
  - `var onOpenTopic: (String) -> Void`: 음성 주제를 화면에 연다.
  - 화면 잠금(`com.apple.screenIsLocked` 분산 알림)과 잠자기(`NSWorkspace.willSleepNotification`)는 CALL이 직접 듣는다.
- BAR: `VoiceCallButton(calling: any VoiceCalling, compact: Bool)`, `VoiceCallBar(calling: any VoiceCalling)`(통화 중·설정 필요·실패일 때 보일 줄, 그 밖에는 빈 화면), `VoiceEndedRow(record: VoiceEndedRecord, calling: any VoiceCalling)`.
- PET: `PetController.voiceCalling: (any VoiceCalling)?`(기본 `nil`).
- SET: `SettingsEnvironment.voicePreferences: VoicePreferences`(기본 `VoicePreferences()`), `SettingsContext.voice: VoiceSettingsModel`, `VoiceSettingsModel.onTurnedOff: () -> Void`. `SettingsServerAPI`의 새 메서드는 `headVoice()`·`setHeadVoice(_:)`·`resetHeadVoice()`이고 기본 구현이 있어야 한다. HejoCore 타입 `HeadVoice`·`HeadVoiceChange`·`HeadVoiceReset`을 그대로 쓴다.

## 4. 플러그인

- 계약은 `docs/api-contract.md` 5·6(**헤드 음성대화**)·9.8·10절이다.
- 뼈대가 준 것: `constants.py`의 `VOICE_*`·`HEAD_VOICE*`, `runner.py`의 `VOICE_CONFIG_PATHS`, `HermesAdmin.read_voice_config(profile)`(적힌 값만, 읽기 전용)와 가짜 구현. `update_config`에서 `None`은 실제로는 빈 문자열로 저장되지만 가짜는 `None`을 그대로 담는다. 되돌릴 때 없던 값은 `""`를 써서 둘이 같게 한다.
- `runner.TurnRequest`에 음성 필드를 더하는 것은 SEND가 한다(기본값이 있어 다른 곳은 그대로여야 한다).
