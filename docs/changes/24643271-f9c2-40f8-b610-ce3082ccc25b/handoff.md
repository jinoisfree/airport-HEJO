# 모델·추론 풀네임 표시와 구독 로그인 제공자만 보이기

## 0. 기준

- base_commit: `5637ad0b772997869dbbc2414d2d6b2b39223cee` (브랜치 `hejo/v1`)
- 작성일: 2026-12-14 · 승인 상태: 사용자가 대화에서 요청·계획 확인(시작 화면 승인) · 운영 모드: 교차개발 · 병렬모델구현
- 위험도: **일반**(공통 4절). 앱 화면 표시와 목록 거르기만 바꾼다. 계약·플러그인·저장 형식·인증은 바꾸지 않는다.
- 필요한 증거 수준: **1(빌드) + 2(대역 통합: `MockHejoServer` 하니스와 순수 로직 시험)**. 실제 Hermes 실행은 요구하지 않는다.

## 1. 공식 문서

- 계약: [docs/api-contract.md](../../api-contract.md). 이번 작업은 기존 경로 `GET /models?agent=`(6절), `GET /agents/{profile}/config`(AgentConfig, 5절)만 소비한다. **계약 변경 없음.**
- 앞선 명세: [hejo-v1-1/handoff.md](../hejo-v1-1/handoff.md) REQ-16. 이 문서가 그중 AC-01(제공자 거르기), AC-03(표시 이름·보조 글), AC-09(목록 밖 현재 모델의 칩·`현재:` 줄 글자)를 아래 REQ-MN으로 **대체**한다. AC-02(최신·이전 분류), AC-04~08, AC-10의 나머지는 그대로다.
- 시안: `design-drafts/hejo-mockup-v23.html`(고치지 않는다). 입력창 모델 칩 예시는 `Opus 5.5`.

## 2. 요구와 수락 기준 (REQ-MN)

사용자 요청: (1) 기본적으로 OAuth(구독 로그인) 모델만 보인다. (2) 모델 이름과 버전을 명확하게 보인다. `sonnet 5-5`가 아니라 `Sonnet 5.5`처럼 점을 쓰고, 새 모델이 나와도 규칙으로 자동 적용된다. (3) 직원의 기본 모델과 추론도 Hejo 앱에서 풀네임으로 보인다.

현황 `[확인]`
- 거르기는 `App:Terminal/Logic/ModelCatalog.swift`의 `Provider.family(of:)`이고 `anthropic`·`claude`·`claude-…`, `openai-codex`·`codex`·`codex-…`를 받는다. 앞부분 비교 때문에 사용자 정의 중개 제공자가 섞일 수 있다.
- Hermes `model.options` 행의 `auth_type`은 설정이 안 된 빈 행에만 붙는다(`~/.hermes/hermes-agent/hermes_cli/inventory.py:849-862`). Claude 로그인과 Anthropic API 키는 같은 `anthropic` slug이고(`hermes_cli/auth.py:205-210`, `models_catalog_static.py:357`), `openai-codex`는 `oauth_external`이다(`hermes_cli/auth.py:182`). **그래서 앱은 slug로만 거른다.** `anthropic`을 API 키로 연결해도 같은 Claude 모델이 보인다 `[확인]`(구분 정보 없음).
- 표시 이름 규칙은 `claude-<계열>-<a>-<b>`와 `gpt-<a.b>[-<꼬리>]`만 처리한다. `claude-opus-5`, `claude-haiku-4-5-20251001`, `gpt-5`, `gpt-6-astra`는 ID 그대로이고, `gpt-6.1-sol-pro`는 `GPT-6.1 Sol-pro`로 보인다(`ModelCatalog.swift:211-244`). Hermes 목록의 실제 ID 예는 `hermes_cli/models_catalog_static.py`의 `claude-*`, `gpt-*`다.
- 모델 ID가 그대로 보이는 곳: 목록 각 줄 아래의 작은 글씨(`ModelCatalog.subtitle`), `현재: <ID>` 줄(`ModelCatalog.swift:176`), 칩 대체 표시(`App:Terminal/Views/ComposerPickers.swift:167`), 설정 창 `지금: provider / id`(`App:Settings/Views/AgentTabViews.swift:380`), 직원 정보 팝오버(`App:Terminal/Logic/MessageActionsLogic.swift:120`), 개발실 `개발 모델` 목록(`App:Studio/Development/StudioDevelopmentView.swift:119`).
- 추론: 입력창 칩·팝오버는 주제 값이 없으면 `기본`만 보인다(`ComposerPickers.swift:172-176`, `MessageActionsLogic.swift:126`). 설정 창 `기본 추론` 목록은 저장값 그대로(`none`, `minimal`, `xhigh` …)다(`AgentTabViews.swift:417-425`, `App:Settings/Logic/SettingsRules.swift:42-44`). 입력창은 직원 설정(`GET /agents/{profile}/config`)을 읽지 않는다(`App:Terminal/Model/TerminalModel.swift:940-953`).

수락 기준
- **AC-1 (제공자):** slug가 정확히 `anthropic`(구역 `Claude`) 또는 `openai-codex`(구역 `Codex`)인 모델만 보인다. `claude`, `claude-x`, `codex`, `codex-x`, `openai`, `openrouter` 같은 slug의 모델은 보이지 않는다. 구역 순서·한 계열에서 제공자 하나 고르기·빈 구역 없음은 그대로다.
- **AC-2 (모델 표시 이름):** `ModelCatalog.displayName(for:)`이 아래 표대로 바꾼다. 버전 숫자는 점으로 잇고, 이름 단어는 첫 글자만 대문자로 하며, 8자리 날짜 꼬리는 이름에서 뺀다. 끝의 `[...]` 변형 표시는 이름 뒤에 한 칸 띄고 그대로 붙인다. 규칙에 맞지 않으면 ID 그대로다(이름을 지어내지 않는다). 버전 숫자 한 마디는 1~3자리만 버전으로 본다.

  | 모델 ID | 표시 |
  |---|---|
  | `claude-sonnet-5-5` | `Sonnet 5.5` |
  | `claude-sonnet-5-10` | `Sonnet 5.10` |
  | `claude-opus-5` | `Opus 5` |
  | `claude-haiku-4-5-20251001` | `Haiku 4.5` |
  | `claude-opus-4-20250514` | `Opus 4` |
  | `claude-3-5-sonnet` / `claude-3-5-sonnet-20241022` | `Sonnet 3.5` |
  | `claude-3-haiku-20240307` | `Haiku 3` |
  | `claude-sonnet-5-5[1m]` | `Sonnet 5.5 [1m]` |
  | `sonnet` / `opus` / `haiku` / `fable` (영문만, 별칭) | `Sonnet` / `Opus` / `Haiku` / `Fable` |
  | `sonnet[1m]` | `Sonnet [1m]` |
  | `gpt-5` | `GPT-5` |
  | `gpt-5.6` | `GPT-5.6` |
  | `gpt-5-codex` | `GPT-5 Codex` |
  | `gpt-5.6-codex` | `GPT-5.6 Codex` |
  | `gpt-5.1-codex-max` | `GPT-5.1 Codex Max` |
  | `gpt-6.1-sol-pro` | `GPT-6.1 Sol Pro` |
  | `gpt-6-astra` | `GPT-6 Astra` |
  | `gpt-4o` / `gpt-4o-mini` | `GPT-4o` / `GPT-4o Mini` |
  | `gpt-5.6-20260101` | `GPT-5.6` |
  | `gpt-5.6-codex[fast]` | `GPT-5.6 Codex [fast]` |
  | `codex-mini` / `codex-mini-latest` | `Codex Mini` / `Codex Mini Latest` |
  | `model-example-1`, `o3`, `x[`, `[1m]`, 빈 글 | ID 그대로 |

- **AC-3 (줄의 보조 글):** 목록 줄 아래 작은 글씨에 모델 ID를 보이지 않는다. 날짜 꼬리가 있으면 `2025.10.01`, 문맥 한도를 알면 `200K`를 ` · `로 이어 보이고(예 `2025.10.01 · 200K`), 둘 다 없으면 빈 글이며 그 줄을 그리지 않는다. 손쉬운 사용 이름은 보조 글이 비면 제목만이다. **검색은 여전히 표시 이름과 ID 둘 다에 걸린다**(`claude-sonnet-5-5`, `5-5`, `5.5`로 모두 찾는다).
- **AC-4 (목록 밖 현재 모델):** `현재: ` 줄과 칩은 `displayName(for:)`를 쓴다(규칙 밖 ID는 그대로이므로 `현재: model-example-1`은 유지).
- **AC-5 (추론 풀네임):** 새 `ReasoningName.display(_:)`가 저장값을 바꾼다. `none`→`추론 끔`, `minimal`→`Minimal`, `low`→`Low`, `medium`→`Medium`, `high`→`High`, `xhigh`→`Extra High`, `max`→`Max`, `ultra`→`Ultra`. 대소문자는 구분하지 않는다(`High`→`High`). 그 밖의 값은 첫 글자만 대문자, 빈 글은 빈 글. 저장·전송 값은 바뀌지 않는다.
- **AC-6 (입력창의 기본값 표시):** 입력창을 열 때 기존 세 읽기와 함께 `GET /agents/{profile}/config`를 한 번 읽어 `ComposerState.profileConfig`에 둔다. 이 읽기의 실패는 `composer.failure`를 바꾸지 않고 `profileConfig`만 `nil`이다. 메모리 사본의 수명과 갱신은 AC-11을 따른다.
  - 기본 모델 = `profileConfig?.model ?? models?.current`. `composerModelCatalog`의 현재 모델 = `settings?.model.value ?? 기본 모델`.
  - 모델 칩: 주제 값이 있으면 그 표시 이름. 없고 기본 모델이 있으면 `<표시 이름> (기본)`(예 `Sonnet 5.5 (기본)`). 둘 다 없으면 `모델`. `(미적용)` 표시는 지금처럼 뒤에 붙는다.
  - 추론 칩: 주제 값이 있으면 지금처럼 `Low`/`Medium`/`High`/`Max`. 없고 `profileConfig.reasoning`이 있으면 `<ReasoningName> (기본)`(예 `Extra High (기본)`, `추론 끔 (기본)`). 둘 다 없으면 `Hermes 기본`.
- **AC-7 (직원 정보 팝오버):** `showAgentInfo`가 `GET /agents/{profile}/config`도 읽어 `AgentInfoPanel.profileConfig`에 둔다(실패는 `nil`, 팝오버 상태는 지금 규칙 그대로). 팝오버의 모델·추론 칸은 AC-6과 같은 규칙과 글자를 쓴다. 모델 칸은 `displayName(for:)`를 쓰며 서버 `label`을 쓰지 않는다.
- **AC-8 (설정 창 직원 탭):** `기본 모델` 카드의 `지금:` 줄은 `지금: <표시 이름> · <제공자 표시>`(예 `지금: Sonnet 5.5 · Claude 구독`)다. 제공자 표시는 `ModelCatalog.providerLabel(for:)`: `anthropic`→`Claude 구독`, `openai-codex`→`ChatGPT 구독`, 그 밖은 slug 그대로. 모델이 없으면 `지금: 프로필 기본`(유지). `기본 추론` 선택 상자의 항목 글자는 `ReasoningName.display`이고 태그(저장값)는 그대로다. 값이 없을 때의 항목 글자는 `Hermes 기본`이다. 되돌리기 버튼 글자는 그대로다.
- **AC-9 (개발실):** `개발 모델` 선택 상자의 항목 글자는 `ModelCatalog.displayName(for:)`, `추론 단계` 선택 상자(`StudioDevelopmentView.swift:122-125`)의 항목 글자는 `ReasoningName.display`이다. 두 상자 모두 태그와 보내는 값(`room.options.model`·`room.options.reasoning`)은 원래 문자열이다. 글자는 순수 함수 `StudioOptionLabel.model(_:)`·`StudioOptionLabel.reasoning(_:)`로 만들어 시험한다. `연동 불가` 항목은 그대로다. **2차 보완(검토 V-4):** 기준 브랜치 `15dfed9`에서 두 선택 상자가 `App:Studio/Composer/StudioComposerView.swift`(`options`, 159·164행 근처)로 옮겨졌다. 병합 뒤에는 그 파일의 `Text($0)` 두 곳에 적용한다. `StudioOptionLabel` 선언은 `StudioDevelopmentView.swift`에 그대로 둔다.
- **AC-10 (회귀):** 최신·이전 분류, ⌘/ 순환(최신만, `PUT` 정확히 한 번 / 0번), 선택 창 키 조작, 직접 입력 칸, `Claude·Codex 모델이 없습니다` 안내는 지금과 같다.
- **AC-11 (직원 기본값의 원본·사본 수명·갱신, 계획 검토 R1):**
  - 원본은 플러그인 `GET /agents/{profile}/config`(계약 6절 직원 기본 설정)다. 앱 사본은 `ComposerState.profileConfig`(입력창 대상 `topicID|profile` 하나의 수명. 대상이 바뀌면 새 `ComposerState`로 버린다)와 `AgentInfoPanel.profileConfig`(팝오버를 열 때마다 새로 읽고 닫으면 버린다) 둘뿐이다. 디스크에 쓰지 않는다.
  - 입력창 사본을 다시 읽는 때: (1) 입력창 대상이 바뀔 때(기존 읽기와 함께), (2) `reloadComposerModels()`(모델 선택 창을 열 때)에서 모델 목록과 함께, (3) 앱 안 알림 `.hejoAgentConfigDidChange`를 받았고 `userInfo[AgentConfigChangeNotice.profileKey]`가 지금 `composer.profile`과 같을 때. (3)에서는 직원 설정과 모델 목록(`/models?agent=`, Hermes 현재 모델이 바뀌므로)을 함께 다시 읽는다. 다른 직원의 알림이면 요청을 보내지 않는다.
  - 알림을 보내는 곳: 설정 창 `AgentSettingsModel`이 `updateAgentConfig` 요청에 성공한 직후(확인 뒤 재요청 성공 포함, 모델·추론·승인·서식 안내 모두). 실패하거나 사용자가 확인을 거절하면 보내지 않는다. 알림 센터는 `AgentSettingsModel` init에 `center: NotificationCenter = .default`로 주입하고, `TerminalModel`은 이미 주입되는 `settingsCenter`로 받는다(시험은 같은 비공개 센터를 쓴다).
  - 응답 적용 조건: 요청을 보낼 때의 `composerKey`와 `composer.profile`이 응답 시점에도 같을 때만 바꾼다(기존 `reloadComposerModels` 규칙과 같음). 다르면 버린다(다른 직원 응답 격리). 다시 읽기가 실패하면 앞 사본을 유지하고 `composer.failure`는 바꾸지 않는다.
  - 다시 읽은 뒤 칩과 `composerModelCatalog.current`가 새 기본값으로 바뀐다. 주제별 지정값(`settings.model.value`·`settings.reasoning.value`)이 있으면 그것이 계속 우선이다.

## 3. 반드시 유지할 기존 계약

- `docs/api-contract.md`, `docs/api-examples/`, 플러그인 코드는 고치지 않는다. 앱은 `PUT`에 `{provider, id}` 원래 값과 추론 저장값을 그대로 보낸다.
- `HejoCore`(`apps/macos/HejoCore`)는 고치지 않는다. 이미 있는 `PluginClient.agentConfig(profile:)`와 `AgentConfig`를 쓴다.
- 시안 파일은 고치지 않는다.

## 4. 변경 후 책임과 흐름

- 이름 규칙의 원본은 하나다: 모델 이름·제공자 표시는 `ModelCatalog`(정적 함수), 추론 이름·`(기본)`·`Hermes 기본` 글자는 새 `App:Terminal/Logic/ReasoningName.swift`. 화면 파일은 이 함수만 부르고 자체 변환을 두지 않는다.
- 흐름: Hermes `model.options` → 플러그인 `/models` → `ModelCatalog`(거르기·이름) → 입력창·설정 창. 직원 기본값: 플러그인 `GET /agents/{profile}/config` → `ComposerState.profileConfig`·`AgentInfoPanel.profileConfig` → 칩·팝오버. 설정 창에서 저장하면 `AgentSettingsModel` → 앱 안 알림 `.hejoAgentConfigDidChange` → `TerminalModel`이 같은 직원일 때만 다시 읽는다(AC-11).

### 갈래 사이에 고정하는 인터페이스 (바꾸지 않는다)

```swift
// App:Terminal/Logic/ModelCatalog.swift (NAME)
static func displayName(for id: String) -> String            // AC-2
static func providerLabel(for slug: String) -> String         // AC-8
static func subtitle(id: String, contextWindow: Int?) -> String // AC-3, 빈 글 가능
var outsideCurrentLine: String?                               // "현재: " + displayName
// App:Terminal/Logic/ReasoningName.swift (NAME, 새 파일)
enum ReasoningName {
    static func display(_ value: String) -> String            // AC-5
    static let defaultSuffix = " (기본)"
    static let hermesDefault = "Hermes 기본"
}
// App:Settings/Logic/AgentConfigChangeNotice.swift (NAME, 새 파일) — AC-11
extension Notification.Name {
    static let hejoAgentConfigDidChange = Notification.Name("hejo.agentConfig.didChange")
}
enum AgentConfigChangeNotice {
    static let profileKey = "profile"   // userInfo 키, 값은 String 프로필 이름
}
```

## 5. 기존 경로 판정

| 경로 | 판정 | 내용 |
|---|---|---|
| `Provider.family(of:)`의 앞부분 비교(`claude-`, `codex-`, `claude`, `codex`) | 제거 | 정확히 같은 slug만 남긴다. 관련 시험 기대값을 바꾼다 |
| `baseDisplayName`의 두 정규식 | 교체 | AC-2 규칙 하나로 바꾸고 옛 분기는 남기지 않는다 |
| `subtitle`의 ID 표시 | 교체 | AC-3 |
| 칩·팝오버의 `"기본"` 글자와 `label ?? id` | 교체 | AC-6·7. 옛 글자는 남기지 않는다 |
| `AgentTabViews`의 `"\($0.provider) / \($0.id)"`, `Text($0)`(기본 추론) | 교체 | AC-8 |
| `StudioDevelopmentView`의 `Text($0)`(개발 모델 119행, 추론 단계 124행) | 교체 | AC-9. `StudioOptionLabel`로 글자만 바꾸고 태그는 유지 |
| 입력창의 직원 기본값 사본(새로 생김) | 신규 | AC-11. 갱신 경로는 대상 변경·선택 창 열기·앱 안 알림 셋뿐이다. 주기적 재조회는 두지 않는다 |
| `AgentSettingsModel.apply`의 저장 성공 경로 | 유지 + 알림 추가 | AC-11. 저장·재조회 동작은 그대로 |
| `ModelOptions`의 `label` 필드 | 유지 | 서버 값은 그대로 받되 표시에 쓰지 않는다 |
| `VersionKey`(최신·이전 계산) | 유지 | AC-10 |

## 6. 위험도·증거

일반. 실패 영향은 잘못된 이름 표시나 모델 누락이고, 저장·전송 값은 바뀌지 않는다. 증거 수준 1·2. 고위험 롤백 계획은 필요 없다(되돌리기는 커밋 revert).

## 7. 변경 성격

의미 변경(표시·거르기). 비교 방법: AC-2 표를 그대로 시험 입력·기대값으로 쓰고, 기존 시험의 바뀐 기대값은 이 문서의 AC 번호를 주석에 적는다.

## 8. 수락 시험 (구현 담당이 작성, 상태: 미작성)

| AC | 시험 위치 | 방법 |
|---|---|---|
| AC-1 | `AppT:Terminal/ModelCatalogTests.swift` | slug `anthropic`·`openai-codex`만 구역이 생기고, `claude`·`claude-x`·`codex-x`·`openai`·`example-provider`는 빠진다 |
| AC-2 | 같은 파일 | 2절 표 전 행을 그대로 `#expect` |
| AC-3 | 같은 파일 + `AppT:Terminal/ComposerPickerTests.swift` | 보조 글 `200K`, `2025.10.01 · 200K`, 빈 글. 빈 글일 때 줄 손쉬운 사용 이름이 제목만. 검색 `5-5`·`5.5`·ID가 모두 걸림 |
| AC-4 | `ModelCatalogTests`, `ComposerPickerTests`, `AppT:Settings/ModelChoiceTests.swift` | 변환이 드러나는 사례 필수(계획 검토 R3): 목록 밖 현재 모델 `{provider: "example-provider", id: "claude-sonnet-5-5"}` → `outsideCurrentLine == "현재: Sonnet 5.5"`, 입력창 칩 `Sonnet 5.5`, 설정 선택 상자 `outsideLine == "현재: Sonnet 5.5"`. 규칙 밖 `model-example-1`은 그대로임도 함께 |
| AC-5 | 새 `AppT:Terminal/ReasoningNameTests.swift` | 8개 값, 대소문자, 모르는 값, 빈 글 |
| AC-6 | 새 `AppT:Terminal/DefaultNameDisplayTests.swift`(가짜 서버 하니스) | 주제 값 없음 + config `{model: anthropic/claude-sonnet-5-5, reasoning: xhigh}` → 칩 `Sonnet 5.5 (기본)`·`Extra High (기본)`. 주제 값 있음 → `(기본)` 없음. config 경로 404 → `composer.failure` 그대로, 모델 칩은 `models.current`로 `(기본)`, 추론 칩 `Hermes 기본` |
| AC-7 | 같은 새 파일 | `showAgentInfo` 뒤 `agentInfoSummary.model == "Sonnet 5.5 (기본)"`, `reasoning == "Extra High (기본)"`, 주제 값이 있으면 `(기본)` 없음 |
| AC-8 | `AppT:Settings/ModelChoiceTests.swift` 또는 `AppT:Settings/EmployeeSettingsViewTests.swift` | `지금:` 글자, 추론 항목 글자·태그(뷰 검사 방식은 기존 파일 관례를 따른다) |
| AC-9 | 새 `AppT:Studio/Development/StudioOptionLabelTests.swift` | `StudioOptionLabel.model("claude-opus-5-5") == "Opus 5.5"`, `StudioOptionLabel.reasoning("xhigh") == "Extra High"`, 모르는 값 처리. 태그가 원래 문자열인지는 소스 점검(구현 보고에 해당 줄 인용)으로 확인 |
| AC-11 | 새 `AppT:Terminal/DefaultNameDisplayTests.swift`(TERM) | ① 같은 주제·직원에서 config가 `claude-sonnet-5-5`/`high`였다가 가짜 서버 응답을 `claude-opus-5-5`/`xhigh`로 바꾸고 `settingsCenter`에 `.hejoAgentConfigDidChange`(profile `atlas`)를 보내면 `GET /agents/atlas/config`와 `GET /models?agent=atlas`가 각각 한 번 나가고 칩이 `Opus 5.5 (기본)`·`Extra High (기본)`, `composerModelCatalog.current`가 `claude-opus-5-5`가 된다 ② `reloadComposerModels()`만으로도 config가 갱신된다 ③ 주제 값이 있으면 알림 뒤에도 주제 값 칩(`(기본)` 없음) ④ 다른 직원(`nova`) 알림은 요청 0번 ⑤ 다시 읽는 도중 입력창 대상이 다른 직원으로 바뀌면 늦게 온 응답이 새 `composer`에 들어가지 않는다 ⑥ 다시 읽기 실패 시 앞 사본·`composer.failure` 유지 |
| AC-11(보내는 쪽) | `AppT:Settings/SettingsEffectTests.swift`(SETUI) | 비공개 `NotificationCenter`를 주입해 `setModel`·`setReasoning`·`clearReasoning` 성공 시 profile 값을 담은 알림 한 번, 서버 오류·확인 거절 시 0번 |
| AC-10 | 기존 `ModelCatalogTests`, `ComposerPickerTests`, `ControlInventoryComposerTests`(i6) | 그대로 통과(요청 수를 세는 시험은 config 읽기 한 번이 늘어난 경우에만 기대값을 고치고 그 이유를 주석에 적는다) |

전체 명령(구현 담당이 실행하고 종료 코드·로그 경로를 impl-report에 남긴다):
- `cd apps/macos/HejoApp && swift test` (임시 폴더는 시험 도구가 정리)
- `bash scripts/check-private.sh`, `bash scripts/check-private.sh --self-test`
- `python3 -I scripts/check-examples.py`

## 9. 작업 범위·금지·갈래

- 범위: 4절 인터페이스와 아래 갈래의 파일. 금지: 계약·예시·플러그인·HejoCore·시안·`docs/changes/hejo-v1*/` 수정, 앱의 모델 이름·버전 하드코딩(규칙만 둔다), 실제 `~/.hermes`·키체인 접근.
- 병렬 갈래: **있음** (3갈래).

| ID | 내용 | 담당 파일 | 선행 | 난이도 | 완료 조건 |
|---|---|---|---|---|---|
| NAME | 거르기·모델 이름·보조 글·제공자 표시·추론 이름·변경 알림 이름 | `App:Terminal/Logic/ModelCatalog.swift`, `App:Terminal/Logic/ReasoningName.swift`(새), `App:Settings/Logic/AgentConfigChangeNotice.swift`(새), `AppT:Terminal/ModelCatalogTests.swift`, `AppT:Terminal/ReasoningNameTests.swift`(새) | 없음 | 보통 | AC-1~5 시험 통과, 4절 인터페이스 그대로 |
| TERM | 입력창·팝오버 기본값 표시, config 읽기와 갱신(받는 쪽) | `App:Terminal/Model/TerminalModel.swift`, `App:Terminal/Views/ComposerPickers.swift`, `App:Terminal/Logic/MessageActionsLogic.swift`, `AppT:Terminal/ComposerPickerTests.swift`, `AppT:Terminal/ControlInventoryComposerTests.swift`, `AppT:Terminal/ControlInventoryTests.swift`, `AppT:Terminal/DefaultNameDisplayTests.swift`(새) | NAME | 보통 | AC-3(뷰 쪽)·4·6·7·10·11(받는 쪽) 시험 통과 |
| SETUI | 설정 창·개발실 표시, 저장 성공 알림(보내는 쪽) | `App:Settings/Views/AgentTabViews.swift`, `App:Settings/Model/AgentModelChoice.swift`, `App:Settings/Model/AgentSettingsModel.swift`, `App:Studio/Development/StudioDevelopmentView.swift`, `AppT:Settings/ModelChoiceTests.swift`, `AppT:Settings/EmployeeSettingsViewTests.swift`, `AppT:Settings/SettingsTestSupport.swift`, `AppT:Settings/SettingsEffectTests.swift`, `AppT:Studio/Development/StudioOptionLabelTests.swift`(새) | NAME | 보통 | AC-4(설정 쪽)·8·9·11(보내는 쪽) 시험 통과 |

- 경로 약어: `App:` = `apps/macos/HejoApp/Sources/HejoApp/`, `AppT:` = `apps/macos/HejoApp/Tests/HejoAppTests/`.
- 동시 시작: NAME이 먼저 끝나면 TERM·SETUI가 동시에 시작한다. 가장 긴 선행 사슬은 2(NAME → TERM). 화면 두 갈래가 NAME의 실제 함수를 컴파일해야 해서 NAME을 선행으로 두었다. 4절 인터페이스를 고정했으므로 TERM·SETUI는 NAME 결과를 기다리는 동안 읽기·설계를 먼저 할 수 있다.
- 담당 밖 파일에서 컴파일 오류나 시험 실패가 나면 고치지 말고 impl-report에 적는다(통합 때 구현 담당이 판단).

## 10. 가정·미확정

- `[가정]` "OAuth 모델" = Claude 구독(`anthropic`)과 ChatGPT·Codex 구독(`openai-codex`). xAI·MiniMax 등 다른 OAuth 제공자는 이번 범위 밖이다(시안 구역이 두 개). 사용자가 넓히라고 하면 새 작업으로 한다.
- `[가정]` 칩의 ` (기본)` 글자는 시안에 없는 데이터 글자이며 사용자 요청(기본값을 풀네임으로)에 따른다.
- 착수 차단 사항 없음.

## 11. 사용자 확인

대화에서 요청과 계획(OAuth 두 제공자, 점 버전 이름, 기본값 `(기본)` 표기, 추론 풀네임 표)을 제시했고, 사용자가 시작 화면에서 승인했다.

## 인계 전 점검

- base_commit `5637ad0` 이후 작업 폴더 변경은 다른 작업의 문서 폴더 `docs/changes/747aa6f6-…/`(추적 안 됨)뿐이며 이 작업과 무관하다 `[확인]`.
- G1~G4: 요구·AC(2절), 현황 근거(2절), 경로 판정(5절), AC↔시험(8절), 위험도(6절), 갈래(9절)를 갖췄다. 수락 시험은 미작성이며 구현 담당이 8절대로 작성한다.

---

# 3차 보완: 릴리스 후 사용자 확인에서 드러난 결함 (2026-12-14)

## 0. 기준

- base_commit: `2817836983a85199ea11d9071b7918351e0aa1fd` (`hejo/v1`, 원격 반영됨, 릴리스 빌드 202612140247)
- 위험도: 일반(표시·거르기). 증거 수준: 1·2. 계약·플러그인·HejoCore 변경 없음.

## 1. 관측 `[확인]` (사용자 화면, 새 빌드)

1. **Claude 구역이 사라졌다.**
   - 모델 선택 창에 Codex 구역만 보인다. 맨 위에는 `현재: Sonnet` 줄이 고를 수 없는 상태로 있고, 칩 기호는 "다른 모델"이다.
   - 이전 빌드(202612140023)에서는 같은 직원에게 Claude 구역이 보였다.
   - 원인: 직원의 Claude 제공자 slug가 `anthropic`이 아니라 `claude`이거나 `claude-`로 시작하는 사용자 제공자다.
     - 근거: 이전 빌드는 `anthropic`·`claude`·`claude-*`를 받았고 Claude 구역이 보였다. 새 빌드는 `anthropic`만 받고 Claude 구역이 없다.
     - 커밋 `a90530c`("model pickers keep the employee's own provider")가 바로 이 직원 고유 제공자를 위해 앞부분 비교를 넣었다.
   - **설계 오류(계획 담당):** 1차 계획 AC-1이 이 기존 경로의 이유를 확인하지 않고 제거 판정을 내렸다(10-planning STEP 1 위반).
2. **별칭에 버전이 없다.** 직원 기본 모델이 별칭 `sonnet`이라 칩이 `Sonnet (기본)`, 줄이 `현재: Sonnet`이다. 사용자는 `Sonnet 5.5`처럼 버전까지 보이기를 요구한다.
3. **숫자로 시작하는 꼬리를 처리하지 못한다.** `gpt-6.1-terra-900k`, `gpt-6-astra-900k`, `gpt-6-sol-900k`, `gpt-6-luna-900k`가 ID 그대로 보인다. 정규식의 꼬리 단어가 영문으로 시작해야 해서다.

## 2. 수정 수락 기준

- **AC-1 (개정):** 제공자 계열 규칙을 `a90530c`의 규칙으로 되돌린다.
  - Claude 계열: `anthropic`·`claude`·`claude-*`.
  - Codex 계열: `openai-codex`·`codex`·`codex-*`.
  - 그 밖(`openai`, `openrouter`, `example-provider` 등)은 보이지 않는다.
  - 한 계열에서 제공자 하나만 보이는 규칙(`chosenSlug`)은 그대로다.
  - `providerLabel`: Claude 계열은 `Claude 구독`, Codex 계열은 `ChatGPT 구독`, 그 밖은 slug 그대로.
  - "OAuth 모델만"이라는 사용자 요구는 이 두 계열로 충족한다고 본다 `[가정]`. 사용자의 Claude 제공자가 구독 로그인용이다.
- **AC-12 (신규, 별칭 버전):** 숫자가 없는 영문 별칭 ID(`sonnet`, `opus`, `haiku`, `fable` 등, 끝의 `[...]` 변형 허용)는 같은 목록 안에서 해석해 버전까지 보인다.
  - 해석: 이름이 `claude-<별칭>-<버전>[-<8자리 날짜>]`이고 변형 표시가 없는 ID 가운데 `VersionKey`로 가장 새로운 것을 고르고, 그 표시 이름을 쓴다.
  - 찾는 순서: (1) 그 별칭과 같은 제공자 slug의 ID, (2) 없으면 목록의 모든 ID.
  - 변형이 있으면 해석한 이름 뒤에 그대로 붙인다(`sonnet[1m]` → `Sonnet 5.5 [1m]`).
  - 해석할 대상이 없으면 지금처럼 `Sonnet`.
  - 예: 목록 `sonnet`, `claude-sonnet-5-5`, `claude-sonnet-4-6`, `opus`, `claude-opus-5-5` → `sonnet` = `Sonnet 5.5`, `opus` = `Opus 5.5`.
  - 목록 줄에서 별칭 줄은 진짜 버전 줄과 구분되도록 보조 글 맨 앞에 `자동 최신`을 붙인다(예 `자동 최신 · 200K`). 검색은 별칭 ID와 해석한 표시 이름 둘 다에 걸린다.
  - 적용 위치는 별칭이 화면에 나오는 모든 곳이다.
    - 목록 줄, `현재:` 줄, 입력창 모델 칩, 직원 정보 팝오버 모델 칸(`AgentSelectionDisplay`): 입력창 `composer.models` 목록으로 해석한다.
    - 설정 창 `지금:` 줄과 선택 상자: `model.modelOptions` 목록으로 해석한다.
    - 개발실 `개발 모델`: 그 선택 상자의 목록(`models`)으로 해석한다.
  - 목록을 아직 읽지 못했으면 `Sonnet`이다.
- **AC-2 (보완, 꼬리 토큰):** `gpt-`와 `codex-` 이름의 꼬리 단어 규칙을 넓힌다.
  - 꼬리는 `-`로 나눈 토큰들이다.
  - 영문으로 시작하는 토큰은 첫 글자만 대문자로 한다.
  - `^\d+(\.\d+)?[kKmM]$` 꼴(예 `900k`, `1m`)은 대문자 단위로 쓴다(`900K`, `1M`).
  - 그 밖의 숫자 토큰은 그대로 둔다.
  - 예: `gpt-6.1-terra-900k` → `GPT-6.1 Terra 900K`, `gpt-6-luna-900k` → `GPT-6 Luna 900K`, `gpt-5.1-codex-max` → `GPT-5.1 Codex Max`(유지).
  - 기존 AC-2 표의 다른 행은 모두 유지한다.

## 3. 고정 인터페이스 (갈래 사이)

```swift
// ModelCatalog.swift (CAT)
static func displayName(for id: String) -> String                 // 별칭은 해석 없이 "Sonnet"(유지)
static func displayName(for ref: ModelRef, among sources: [ModelRef]) -> String   // AC-12 해석 포함, 칩·현재 줄·설정·개발실용
// Entry.displayName, outsideCurrentLine, currentTitle 은 카탈로그의 전체 sources로 해석한 이름을 쓴다
```

- 개발실은 제공자가 없으므로 `ModelRef(provider: "", id:)`로 넘긴다. 이때 (1)의 같은 제공자 단계는 전체 목록 단계와 같아진다.

## 4. 기존 경로 판정

| 경로 | 판정 |
|---|---|
| 1차 AC-1의 정확 일치 `family(of:)` | 교체: `a90530c` 규칙으로 되돌린다. 관련 시험 기대값도 되돌린다 |
| `AgentSelectionDisplay`·`AgentModelChoiceText.currentLine`·`StudioOptionLabel.model`의 단일 인자 이름 | 교체: 목록을 받는 이름 함수로 바꾼다 |

## 5. 수락 시험 (구현 담당 작성)

| AC | 위치 | 내용 |
|---|---|---|
| AC-1 개정 | `ModelCatalogTests` | slug `claude-example`·`claude`·`anthropic` 모두 Claude 구역. 현재 모델 `{claude-example, sonnet}`이면 그 제공자가 구역에 보이고 `outsideCurrent == nil`. `openai`·`example-provider`는 제외 |
| AC-12 | `ModelCatalogTests` | 2절 예 그대로. 같은 제공자 우선. 목록에 없으면 `Sonnet`. `sonnet[1m]` → `Sonnet 5.5 [1m]`. 별칭 줄 보조 글 `자동 최신` |
| AC-12 화면 | `DefaultNameDisplayTests` | 직원 기본 모델 `{claude-example, sonnet}` + 목록에 `claude-sonnet-5-5` → 칩 `Sonnet 5.5 (기본)`, 칩 기호 Claude, 팝오버 모델 `Sonnet 5.5 (기본)` |
| AC-12 설정·개발실 | `ModelChoiceTests`, `StudioOptionLabelTests` | `지금: Sonnet 5.5 · Claude 구독`(제공자 `claude-example`), 개발실 `sonnet` → `Sonnet 5.5`(목록에 `claude-sonnet-5-5`가 있을 때), 태그는 원래 값 |
| AC-2 보완 | `ModelCatalogTests` | 2절 예와 `gpt-6.1-terra-900k`·`gpt-6-sol-900k`. 기존 표 전 행 유지 |

## 6. 갈래

| ID | 담당 파일 | 선행 |
|---|---|---|
| CAT | `App:Terminal/Logic/ModelCatalog.swift`, `AppT:Terminal/ModelCatalogTests.swift` | 없음 |
| UI | `App:Terminal/Logic/MessageActionsLogic.swift`, `App:Settings/Model/AgentModelChoice.swift`, `App:Settings/Views/AgentTabViews.swift`, `App:Studio/Development/StudioDevelopmentView.swift`, `App:Studio/Composer/StudioComposerView.swift`, `AppT:Terminal/DefaultNameDisplayTests.swift`, `AppT:Terminal/ComposerPickerTests.swift`, `AppT:Settings/ModelChoiceTests.swift`, `AppT:Studio/Development/StudioOptionLabelTests.swift` | CAT |

- 두 갈래가 같은 이름 함수를 쓰므로 3절 인터페이스를 먼저 고정했다. 가장 긴 선행 사슬은 2다.
