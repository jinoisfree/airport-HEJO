# 인계서: 판 어긋남 안내와 직원 사진 칸 실패 처리

- 진행 방식: 병렬개발 · 브랜치 `hejo/v1` · 기준 커밋 `e9da871`
- 위험도: 보통(앱 오류 문구·게시 스크립트·검사 도구. 계약·저장 구조 변경 없음)
- 승인 범위: 사용자가 확정한 할 일 1~4(작업 요청 원문). 계약 문서(`docs/api-contract.md`, `docs/api-examples/`)는 바꾸지 않는다.

## 1. 확인한 현재 상태 [확인]

- 플러그인이 내는 오류는 항상 `{"error": {"code": …}}` 모양이다(`plugin/hejo_app/api.py`의 `HejoRoute`, `errors.py`).
- 경로가 없으면 플러그인 코드에 닿기 전에 프레임워크 기본 응답 `404 {"detail":"Not Found"}`, 메서드만 다르면 `405 {"detail":"Method Not Allowed"}`가 나온다.
- 플러그인이 꺼져 있으면 Hermes가 `404 {"detail":"Plugin not found"}`를 낸다(계약 1절). 앱은 이것을 `.pluginNotEnabled`로 분류한다.
- `HejoError.classify`는 코드 없는 404·405를 `.http(status:, …)`로 둔다. 설명 문구는 `HTTP 404: Not Found`다.
- `AgentPhotoSession.run`의 `catch`는 `PhotoFailure`가 아닌 오류를 모두 `.connection`으로 바꾸고, `.connection`·`.keychain`이면 "사진 추가"가 꺼진다.
- `scripts/package/publish-app.sh`는 서버 Mac에서 돌며 앱의 `HejoBuildCommit`을 읽는다. `scripts/hermes/install.sh`는 `$HERMES_HOME/plugins/hejo_app/.installed-commit`에 전체 커밋 해시를 적는다.
- `scripts/hermes/check_compat.py`의 `run_scenario`에 사진 단계가 없다.

## 2. 갈래 사이에 먼저 고정하는 것

### 2.1 공통 판정(CORE가 만들고 APP이 쓴다)

`HejoError`에 아래 공개 속성 하나를 더한다. `.http` 케이스는 그대로 두고 새 케이스를 만들지 않는다(다른 화면의 `.http` 패턴 분기를 깨지 않기 위해서다).

```swift
/// 서버가 이 경로·메서드를 모른다(앱보다 옛 판의 서버). 오류 코드가 있는 응답은 해당하지 않는다.
public var isUnsupportedByServer: Bool
```

**기준(사용자 할 일 1 그대로):** 케이스가 `.http(status, m)`이고 `status`가 404 또는 405이며 `m.code == nil`이면 참이다. `detail` 내용은 따지지 않는다(임의의 `detail`, 빈 본문 모두 참).

`m.code`가 채워지는 두 경우는 모두 거짓이다(`parseMessage` 기준).
- 플러그인 고유 코드: 본문의 `error`가 객체이고 그 안에 `code`가 있다. 아는 코드는 이미 `.notFound` 등으로 분류되고, 표에 없는 코드(예: 앞으로 생길 `…_not_found`)는 `.http`로 남지만 `code`가 있으므로 거짓이다.
- Hermes의 문자열 `error`: 본문의 `error`가 문자열이다(게이트의 `unauthenticated` 등). Hermes가 이유를 밝힌 응답이므로 거짓이다.

`404 {"detail":"Plugin not found"}`는 지금처럼 `classify`에서 먼저 `.pluginNotEnabled`가 되므로 이 판정에 오지 않는다(전용 분류 보존).

`description`은 이 조건이 참일 때만 아래 문구를 돌려주고, 그 밖의 `.http`는 지금 문구(`HTTP <상태>: <내용>`) 그대로다. `classify`는 요청 경로를 모르고 Hermes 표준 경로(`/api/status`, `/auth/password-login` 등)의 404·405도 같은 분류를 지나므로, 공통 문구는 플러그인만 지목하지 않는다. 상태 번호는 진단을 위해 남긴다.

> 서버가 이 기능을 아직 지원하지 않아요(HTTP <상태>). 서버의 Hermes와 hejo_app 플러그인을 최신으로 업데이트해 주세요.

### 2.1.1 이 문구 변경이 닿는 화면 [확인]

`HejoError.description`을 화면에 그대로 내보내는 곳은 아래가 전부다(`grep`으로 확인, 기준 커밋 `e9da871`). 모든 곳에서 **바뀌는 것은 코드 없는 404·405일 때의 문구 하나**이고(이전: `HTTP 404: Not Found`, `HTTP 405: Method Not Allowed`, `HTTP 404: 오류`), 그 밖의 오류 문구는 글자 하나 바뀌지 않아야 한다.

| 화면(소비 지점) | 요청 종류 | 코드 없는 404·405 | 그 밖 |
| --- | --- | --- | --- |
| 설정 창 실패 문구(`App/SettingsAdapters.swift` `map`의 `default`) | 플러그인 | 새 안내 | 유지 |
| 앱 업데이트(`Update/AppUpdater.swift` `message(for:)`의 마지막 줄) | 플러그인 `/app/release` | 새 안내(옛 플러그인에 릴리스 경로가 없을 때 맞는 안내다) | 유지. `app_release_not_found`는 "서버에 게시된 빌드가 없어요" 그대로 |
| 터미널 공통(`Terminal/Logic/TerminalErrorText.swift`의 `default`) | 플러그인 | 새 안내 | 유지 |
| 프로젝트·주제·대화 불러오기 실패 줄(`GatesView.swift`, `CenterView.swift`, `ChatView.swift`의 `RetryRow`) | 플러그인 | 앞말("…불러오지 못했어요 · ") 뒤가 새 안내 | 유지 |
| 모델·설정 불러오기 실패(`TerminalModel.swift`의 `failure = error.description`) | 플러그인 | 새 안내 | 유지 |
| 로그인·주소 바꾸기 결과, 연결 끊김 화면 본문(`TerminalModel.swift` `login`·`changeAddress`, `TerminalRootView.swift`) | Hermes 표준 경로 포함 | 새 안내(그래서 문구가 Hermes도 함께 가리킨다) | 유지. `Plugin not found`는 "hejo_app 플러그인이 켜져 있지 않습니다" 그대로 |

문구를 직접 정하는 곳은 영향이 없다: 연결 상태 줄(`ConnectionStatusText`, `.http`는 "연결 실패"), 연결 탭(`HejoErrorText.describe`), 개발실 푸시(`ServerPushReviewClient`의 `.http` 4xx → 거절, `StudioPushReviewView`의 503), `StudioWorkspaceModel`의 `.http(409)`, 주제 시작(`TopicStartFailure.classify`, 본문 없는 404 시험이 이미 있다).

**회귀 시험(CORE 담당, `ErrorMappingTests.swift`)** — 기대값은 위 표와 기준 커밋의 현재 문구에서 온다.

| 입력 | `isUnsupportedByServer` | 분류·문구 |
| --- | --- | --- |
| 404 `{"detail":"Not Found"}` | 참 | `.http(404)`, 새 안내(상태 404 포함) |
| 404 빈 본문 | 참 | 새 안내 |
| 404 `{"detail":"Session not found"}`(임의 detail) | 참 | 새 안내 |
| 405 `{"detail":"Method Not Allowed"}`, 405 빈 본문 | 참 | 새 안내(상태 405 포함) |
| 404 `{"detail":"Plugin not found"}` | 거짓 | `.pluginNotEnabled`, 기존 문구 |
| 404 `profile_not_found`, `avatar_not_found`(고유 코드) | 거짓 | `.notFound(…)`, 서버가 준 문구 그대로 |
| 404 표에 없는 고유 코드 `{"error":{"code":"future_not_found","message":"m"}}` | 거짓 | `.http(404)`, `HTTP 404: m` 그대로 |
| 404 문자열 error `{"error":"x","detail":"d"}` | 거짓 | `.http(404)`, `HTTP 404: d` 그대로 |
| 400·413·500 코드 없음 | 거짓 | `HTTP <상태>: …` 그대로 |
| 401, 403, 409, 410, 503 `no auth providers registered` | 거짓 | 기존 분류 그대로 |

APP 갈래는 여기에 더해 `SettingsAdapters.map`과 `TerminalErrorText.text`, `AppUpdater.message(for:)`에 코드 없는 404를 넣으면 새 안내가, `HTTP 500`을 넣으면 기존 문구가 나오는지 `AgentPhotoEditorTests.swift`에 대표 시험으로 둔다(세 함수 모두 내부 공개 정적 함수라 그대로 부를 수 있다).

### 2.2 사진 칸 실패 종류(APP)

`PhotoFailure`의 기존 세 가지(`keychain`, `image`, `integrity`) 문구는 그대로 둔다. `connection`의 뜻을 실제 연결 끊김으로 좁히고 네 가지를 더한다.

| 종류 | 언제 | 문구 | "사진 추가" |
| --- | --- | --- | --- |
| `keychain` | 키체인 실패(기존) | 기존 문구 | 꺼짐 |
| `connection` | `HejoError.connectionFailed`, `URLError`, 서비스 없음, 도중에 서버가 바뀜 | 서버에 연결하지 못했어요. 연결을 확인하고 다시 불러오세요. | 꺼짐 |
| `unsupported` | `isUnsupportedByServer` | 서버가 직원 사진을 아직 지원하지 않아요. 서버의 hejo_app 플러그인을 업데이트해 주세요. | 켜짐 |
| `missingAgent` | `.notFound(.profile, _)` | 서버에서 이 직원을 찾지 못했어요. 직원 목록을 새로 고쳐 주세요. | 켜짐 |
| `input` | `.invalidValue`, `.invalidRequest` | 서버가 사진 요청을 받아들이지 않았어요. 다른 사진으로 다시 시도해 주세요. | 켜짐 |
| `server` | 그 밖의 모든 오류(5xx, `hermes*`, `db`, `internal`, 응답 해석 실패, 401·403 등) | 서버에서 사진 요청을 처리하지 못했어요. 잠시 뒤 다시 시도해 주세요. | 켜짐 |

오류 → 종류 변환은 한 곳(순수 함수)에 두고 시험한다. 버튼 조건은 지금처럼 `.connection`·`.keychain`만 본다.

### 2.3 게시 전 같은 커밋 확인(PUBLISH)

**자리:** `publish-app.sh`가 압축 파일의 메타 정보를 읽은 뒤, 릴리스 폴더에 잠금을 걸거나 무엇이든 쓰기 **전**. 앱이 사용자에게 나가는 유일한 공식 경로가 이 게시이고, 서버 Mac에서 돌아 설치 기록과 같은 `$HERMES_HOME`을 보기 때문이다.

**기준: 같은 커밋일 때만 통과한다.** 내용이 같다는 이유로 다른 커밋을 통과시키지 않고, 확인을 건너뛰는 옵션도 두지 않는다(필요해지면 사용자 결정 사항이다).

1. 앱 쪽: `HejoBuildCommit`은 `build-app.sh`가 적는 **짧은 해시**다. 저장소(`--source`가 있으면 그 사본, 없으면 이 스크립트의 저장소)에서 `git rev-parse --verify --quiet "<값>^{commit}"`으로 **전체 해시 하나**로 푼다.
2. 서버 쪽: `<홈>/plugins/hejo_app/.installed-commit`의 첫 줄. 40자리 16진수여야 한다(`install.sh`가 `git rev-parse`로 적는다). 읽기만 한다.
3. 두 전체 해시가 글자 그대로 같으면 통과.

| 경우 | 결과 |
| --- | --- |
| 짧은 해시가 설치 기록의 전체 해시로 풀림 | 통과(게시 계속). "설치 뒤 Hermes 웹 서비스를 다시 시작했는지 확인" 한 줄을 알린다 |
| 다른 커밋(두 커밋의 `plugin/` 내용이 같아도) | 거절 |
| `HejoBuildCommit`이 빈 값 | 거절(어느 커밋의 앱인지 모른다) |
| 짧은 해시가 저장소에 없거나 여러 커밋에 걸려 모호함 | 거절 |
| 설치 기록 파일 없음·심볼릭 링크·40자리 16진수가 아님 | 거절 |
| 저장소를 읽을 수 없음(git 아님) | 거절 |

거절은 새 종료 코드 **6**이다. 안내는 "서버 플러그인이 이 앱과 같은 커밋이 아니다. `bash scripts/hermes/install.sh <앱 커밋>` 뒤 서비스를 다시 시작하고 다시 게시"이며, 출력에는 앱 쪽 짧은 해시와 사유 종류만 쓴다(Hermes 홈 아래 경로, 설치 기록의 값은 쓰지 않는다). 거절은 쓰기 전에 일어나므로 **이미 게시된 릴리스(`latest.json`과 압축 파일)는 그대로 남고** 되돌릴 것이 없다. 복구는 안내대로 플러그인을 설치하고 다시 게시하는 것이다.

자체 시험은 임시 홈과 임시 git 저장소만 쓴다(실제 `~/.hermes` 없음). 기존 자체 시험의 게시 성공 경우들은 임시 홈에 맞는 설치 기록을 먼저 두도록 고친다.

## 3. 갈래

병렬 갈래: 있음. 동시에 시작: CORE·COMPAT·PUBLISH. 가장 긴 선행 사슬: CORE → APP.

| 갈래 | 담당 파일 | 선행 | 완료 조건 |
| --- | --- | --- | --- |
| CORE | `apps/macos/HejoCore/Sources/HejoCore/Network/HejoError.swift`, `apps/macos/HejoCore/Tests/HejoCoreTests/ErrorMappingTests.swift`, `apps/macos/HejoCore/Tests/HejoCoreTests/AgentPhotoTests.swift` | 없음 | 2.1대로 구현하고 2.1.1 회귀 시험 표의 모든 줄을 시험으로 둔다. 사진 요청(조회·저장·삭제)이 코드 없는 404를 받으면 던진 오류의 판정이 참인지도 시험한다. `swift test` 통과 |
| APP | `apps/macos/HejoApp/Sources/HejoApp/Settings/Photos/AgentPhotoEditor.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings/AgentPhotoEditorTests.swift` | CORE | 2.2대로 구현. 시험: 종류별 변환, 서버 미지원·입력 오류·없는 직원·서버 오류 뒤 버튼 조건이 켜짐, 연결 끊김·키체인만 꺼짐, 실패 뒤 다시 저장하면 성공, 2.1.1의 대표 화면 시험. 사진·설정 시험 모음 통과 |
| COMPAT | `scripts/hermes/check_compat.py`, `scripts/hermes/README.md` | 없음 | `run_scenario`에 사진 단계 추가: 빈 조회(`sealed: null`) → 저장 → 조회 일치 → 교체 → 조회가 새 값 → 삭제 → 빈 조회, 없는 직원 `404 profile_not_found`, 잘못된 입력 `400 invalid_value`. 접근값·봉인값은 무작위 바이트이고 출력에는 항목 이름과 HTTP 상태만 남긴다. README 4번 목록에 한 줄. `python3 -I -m py_compile` 통과 |
| PUBLISH | `scripts/package/publish-app.sh`, `scripts/package/README.md` | 없음 | 2.3대로 구현. `--self-test`에 2.3 표의 모든 경우를 더하고 기존 자체 시험을 유지한다 |

공통 금지: 계약 문서, 사진 암호화·키체인·DB 구조, Hermes 본체, 실제 `~/.hermes`·키체인·호스트 `hermes` 명령. 각 갈래는 담당 파일만 고친다.

## 4. 통합 뒤 전체 검증(이 대화가 실행)

- `cd apps/macos/HejoCore && swift test`
- `cd apps/macos/HejoApp && swift test`(실패가 있으면 기준 커밋 `e9da871`과 비교해 구분)
- `cd plugin && uv run --frozen pytest`
- `bash scripts/hermes/check-compat.sh --hermes-ref v1.0.2 --report <저장소 밖 파일>`
- `bash scripts/package/publish-app.sh --self-test`, `bash scripts/hermes/test-check-compat.sh`
- `python3 -I scripts/check-examples.py`, `bash scripts/check-private.sh`, `bash scripts/check-private.sh --self-test`
- 공개 푸시 전: `bash scripts/check-private.sh --history`

## 5. 자료와 기존 경로 판정

| 자료 | 칸 | 원본·쓰는 주체 | 수명·폐기 |
| --- | --- | --- | --- |
| 앱·스크립트 코드, 시험, 이 문서 | 공용(저장소) | 이 작업의 커밋 | 저장소 이력 |
| 설치 기록 `.installed-commit` | 개인(`$HERMES_HOME/plugins/hejo_app/`) | `install.sh`만 쓴다. `publish-app.sh`는 읽기만 | 다음 설치 때 폴더째 교체. 저장소에 들어가지 않는다 |
| 호환 검사의 사진 시험 자료(무작위 접근값·봉인값) | 임시 | `check_compat.py`가 메모리에서 만들고 임시 `HERMES_HOME`의 플러그인 DB에만 저장 | 시나리오 끝에 삭제 요청으로 지우고, 임시 폴더는 `check-compat.sh`의 `trap`이 지운다. 출력·보고서에 값 없음 |
| 게시 자체 시험의 임시 홈·임시 저장소 | 임시 | `publish-app.sh --self-test` | 자체 시험의 `trap`이 지운다 |

기존 경로 판정: 오류 분류(`classify`·케이스) **유지**, `description`의 한 갈래만 **교체**. 사진 칸의 "모든 오류 → 연결" 변환은 종류별 변환으로 **교체**(옛 변환은 같은 변경에서 지운다), 사진 암호화·키체인·저장 요청은 **유지**. 게시 경로는 **유지**하고 앞단에 확인 하나를 더한다. 호환 검사 시나리오는 **유지**하고 단계를 더한다.

## 6. 남을 한계 [확인]

- 설치 파일은 최신인데 서비스를 재시작하지 않은 경우는 `.installed-commit`으로 잡히지 않는다(`/health`를 바꾸지 않는 범위에서는 서버가 미리 알릴 방법이 없다). 앱의 서버 미지원 문구가 마지막 안전망이다.
- 게시를 거치지 않고 직접 빌드해 실행한 앱은 게시 단계 확인을 지나지 않는다.

## 7. 2차: 남은 한계 보완 (사용자 지시 "남은 한계도 수정하자")

- 기준 커밋: `304531f`(1차 구현, 미푸시). 진행 방식은 그대로 병렬개발.
- 사용자 결정(질문 도구로 확인): (1) 판 감지는 **서버 기록 파일** 방식으로 한다. `/health`와 계약 문서는 바꾸지 않는다. (2) 게시 전 같은 커밋 조건은 **엄격하게 유지**한다.

### 7.1 무엇을 고치나

| 1차의 한계 | 2차 처리 |
| --- | --- |
| 설치 파일은 최신인데 서비스를 재시작하지 않은 경우를 못 잡음 | 플러그인이 마운트될 때 "지금 도는 커밋"을 서버 개인 폴더에 적고, 게시 스크립트가 앱 커밋과 비교한다(7.2) |
| 게시 자체 시험이 모호한 짧은 해시, `--source` 없는 경로를 다루지 않음 | 자체 시험에 두 경우를 더한다 |
| 사진 칸에서 로그인 만료(401)·권한 없음(403)이 "서버 오류"로 보임 | 실패 종류 `auth`를 더한다(7.3) |
| 게시를 거치지 않은 직접 빌드 앱 | 고치지 않는다(사용자 결정: 계약 변경 없음). 앱의 서버 미지원 문구가 안전망으로 남는다 |
| 문서만 바뀐 커밋도 재설치 필요 | 고치지 않는다(사용자 결정: 엄격 유지) |

### 7.2 실행 기록(RUNREC이 쓰고 PUBRUN이 읽는다) — 갈래 사이 고정

- **파일:** `$HERMES_HOME/hejo_app/running.json`(프로세스 시작 프로필의 홈 기준, DB와 같은 폴더). 권한 600, 임시 파일에 쓴 뒤 원자적 이름 바꾸기. 개인 칸이며 저장소에 들어가지 않는다.
- **모양(정확히 이 세 키):** `{"commit": "<40자리 16진수>" | null, "pid": <정수>, "started_at": "<UTC ISO 8601>"}`.
  - `commit`은 그 순간 플러그인 폴더(`dashboard/plugin_api.py`의 두 단계 위)의 `.installed-commit` 첫 줄이다. 파일이 없거나 40자리 16진수가 아니면 `null`(개발용 복사 설치 등).
- **쓰는 때:** Hermes가 플러그인 API를 마운트할 때(`plugin/dashboard/plugin_api.py`가 읽힐 때) 한 번. 즉 그 프로세스가 올린 코드의 커밋이다. 설치만 하고 재시작하지 않으면 기록은 옛 커밋으로 남는다.
- **실패해도 시작을 막지 않는다:** 홈을 알 수 없거나 쓰기에 실패하면 경고 한 줄(경로·값 없이)만 남긴다. API 응답·DB·`/health`는 바뀌지 않는다.
- **계약 영향 판단 [제안→적용]:** HTTP 응답 모양과 DB는 바뀌지 않으므로 `docs/api-contract.md`는 고치지 않는다. 새 개인 파일은 `docs/ARCHITECTURE.md`의 자료 표에 한 줄로 적는다(통합 담당).
- **게시 쪽 확인(PUBRUN):** 1차의 설치 기록 확인을 통과한 뒤, 같은 "쓰기 전" 자리에서 실행 기록을 읽는다(읽기만, 링크를 따라가지 않음). `commit`이 앱의 전체 해시와 글자 그대로 같을 때만 통과한다. `pid` 생존 여부는 판정에 쓰지 않는다(보조 프로필 호스트 프로세스가 기록을 덮어쓸 수 있어 거짓 거절이 난다).

| 경우 | 결과(종료 6, 사유 종류) |
| --- | --- |
| 실행 기록의 commit이 앱 커밋과 같음 | 통과. 1차의 "다시 시작했는지 확인하라" 안내는 "도는 플러그인도 같은 커밋" 확인 문구로 바꾼다 |
| 실행 기록 없음 | 거절 `running-missing`: 서비스를 다시 시작하라고 안내 |
| commit이 다른 커밋 또는 null | 거절 `running-mismatch`: 설치는 맞지만 도는 코드가 옛 판이다. 서비스를 다시 시작하고 다시 게시 |
| 심볼릭 링크·일반 파일 아님·JSON 아님·키 모양 오류 | 거절 `running-invalid` |

출력에는 앱의 짧은 해시와 사유 종류만 쓴다(기록의 값·경로·pid는 쓰지 않는다). 거절은 쓰기 전이라 기존 릴리스는 그대로다.

- **남는 한계:** 옛 프로세스가 그대로 도는 채 다른 프로세스(보조 프로필 호스트 등)가 새 코드를 올려 기록을 덮어쓰면 통과할 수 있다. 직접 빌드 앱은 여전히 게시 확인을 지나지 않는다.

### 7.3 사진 칸 `auth`(PHOTOAUTH)

`HejoError.unauthorized`·`.forbidden` → `PhotoFailure.auth`, 문구 `로그인이 만료됐거나 권한이 없어요. 다시 로그인한 뒤 시도해 주세요.`, "사진 추가"는 켜짐(`blocksAdding` 거짓). 나머지 변환은 그대로다.

### 7.4 갈래

병렬 갈래: 있음. 세 갈래 모두 동시에 시작, 선행 없음.

| 갈래 | 담당 파일 | 완료 조건 |
| --- | --- | --- |
| RUNREC | `plugin/hejo_app/running_record.py`(새 파일), `plugin/dashboard/plugin_api.py`, `plugin/tests/test_running_record.py`(새 파일) | 7.2대로 구현. 시험(임시 홈만): 설치 기록이 있으면 그 커밋, 없거나 형식이 틀리면 null, 권한 600, 세 키만, 다시 쓰면 교체, 홈을 모르거나 쓰기 실패여도 예외가 새지 않음, `plugin_api`를 읽으면 기록이 생김. `cd plugin && uv run --frozen pytest` 전체 통과(기존 시험이 새 파일 때문에 깨지면 원인을 보고하고 담당 파일 안에서 해결) |
| PUBRUN | `scripts/package/publish-app.sh`, `scripts/package/README.md` | 7.2의 게시 쪽 확인과 표의 모든 경우를 `--self-test`에 더한다. 기존 성공 경우는 임시 홈에 맞는 실행 기록을 먼저 둔다. 추가로 자체 시험에 (a) 짧은 해시가 두 커밋에 걸려 모호한 경우 → `app-commit-unknown`, (b) `--source` 없이 스크립트가 든 저장소에서 커밋을 푸는 경로(임시 저장소에 스크립트 사본을 두고 실행)를 더한다. 머리 주석·usage·README 갱신 |
| PHOTOAUTH | `apps/macos/HejoApp/Sources/HejoApp/Settings/Photos/AgentPhotoEditor.swift`, `apps/macos/HejoApp/Tests/HejoAppTests/Settings/AgentPhotoEditorTests.swift` | 7.3대로 구현. 시험: 401·403 → `auth`, 버튼 켜짐. 기존 시험의 `unauthorized → server` 기대를 `auth`로 고친다. 사진·설정 모음 통과 |

통합 담당만 고치는 공유 파일: `docs/ARCHITECTURE.md`(자료 표에 실행 기록 한 줄), `scripts/hermes/README.md`(업데이트 절차에 "설치 뒤 서비스 재시작, 게시가 실행 기록으로 확인" 한 줄).

### 7.5 통합 뒤 검증

1차 4절 목록 전부. `plugin/`이 바뀌므로 `check-compat.sh --hermes-ref v1.0.2`도 다시 돌린다(`test-check-compat.sh`와 동시에 돌리지 않는다).
