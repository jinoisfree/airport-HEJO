[설계 인계: HEJO-V1 / HEJO. v1 — Hermes에 연결하는 macOS 앱과 Hermes 플러그인]

## 0. 기준

- base_commit: `d9b68e79558c475b5f39b9e14e74efc511798aa3` (main, 디자인 시안과 결정 요약만 있음. 제품 코드 없음)
- 작성일: 2026-12-10 · 승인: 사용자가 순차 구현 계획 작성을 지시함 · 운영 모드: 연합개발(구현 담당 1명, 순차), 계획·검증은 계획 담당
- 결정 요약: `docs/changes/hejo-v1/brainstorm.md`

## 1. 공식 문서

| 문서 | 상태 | 만드는 단계 |
| --- | --- | --- |
| `docs/ARCHITECTURE.md` | 단계 A에서 신설. 전역 구조·칸(공용/개인) 경계의 원본 | A |
| `docs/api-contract.md` | 단계 A에서 신설. Hermes 웹 API 사용 범위와 HEJO. 플러그인 HTTP·이벤트 계약의 원본 | A |
| `design-drafts/hejo-mockup-v3.html`, `-v6.html` | 임시 UI 참고용(최종 아님) | 변경 금지 |

계약 원본은 `docs/api-contract.md` 하나다. B와 C는 이 문서를 그대로 구현하며, 계약을 고쳐야 하면 구현을 멈추고 보고한다(10절).

## 2. 요구와 수락 기준

구조: **프로젝트(직원 1~다수) → 주제별 채팅 → 채팅창.** 수락 기준 AC1–AC9 전문은 상태 블록 `requirements`와 같다. 핵심 실패 동작:

- 인증 실패·연결 실패는 이유를 구별해 드러낸다(401/403 = 자격 문제, 연결 거부·시간 초과 = 주소/서버 문제). 조용한 재시도나 빈 화면 금지.
- 받는 직원이 프로젝트에 없거나 담당이 없으면 메시지를 보내지 않고 오류를 반환한다(묵시적 대체 금지).
- 허락 요청은 한 번만 응답된다. 이미 응답된 요청에 다시 응답하면 충돌 오류.
- 모든 테스트는 실제 `~/.hermes`와 실제 키체인 항목을 건드리지 않는다.

## 3. 반드시 유지할 기존 계약

- Hermes 본체와 이 호스트의 기존 플러그인(`hejo`, `conduit_push` 등)은 수정하지 않는다. 새 플러그인 id는 `hejo_app`.
- Hermes 웹 API는 소비만 한다. Hermes 쪽 동작을 바꾸는 패치는 범위 밖.
- `design-drafts/`와 `docs/changes/hejo-v1/brainstorm.md`는 수정하지 않는다.

## 4. 변경 후 책임 소유와 흐름

```
HejoApp(SwiftUI, 임시 UI) ─▶ HejoCore(Swift: 모델·감지·인증·HTTP·SSE)
        │ HTTPS/HTTP, Hermes 웹앱 인증 공유
        ▼
Hermes 웹앱 ─ 표준 API(/api/status, /api/profiles, /api/sessions …)
        └─ /api/plugins/hejo_app/… ─▶ 플러그인 hejo_app(Python)
                                        ├─ store: $HERMES_HOME/hejo_app/hejo.db (SQLite)
                                        ├─ routing: @멘션 → 해당 직원, 없으면 프로젝트 담당
                                        ├─ sessions: (주제, 직원)마다 Hermes 세션 1개 고정
                                        ├─ approvals: Hermes 허락 요청 중계
                                        ├─ events: SSE로 앱에 전달
                                        └─ hire: 역할 템플릿 → Hermes 프로필 생성
```

- **대화 원본**: 주제 채팅의 메시지 목록(사용자·직원 발화, 스레드 부모)은 플러그인 DB가 원본. 각 직원의 실제 추론 맥락은 그 직원의 Hermes 세션이 원본. 둘을 `messages.session_id`로 연결한다.
- **여러 직원 맥락**: 직원 X에게 보낼 때 X의 마지막 턴 이후 그 주제에 올라온 다른 참여자 발화를 앞에 붙여 보낸다. 붙이는 최대 글자 수는 이름 있는 상수 하나로 둔다.
- **스레드**: 메시지에 `parent_id`를 둔다. 스레드 답글은 부모 메시지를 쓴 직원(사용자 메시지가 부모면 그 메시지를 받은 직원)에게 같은 (주제, 직원) 세션으로 전달한다.
- **인증 정보**: 앱은 Hermes 주소·계정을 macOS 키체인에만 저장한다. UserDefaults·파일·로그에 쓰지 않는다.

## 5. 기존 경로 판정

신규 저장소라 대체 경로 없음. 기존 `hejo` 플러그인·`hejo.app`은 무관하며 손대지 않는다.

## 6. 위험도와 증거 수준

- 위험도: **고위험 요소 포함 일반 작업.** 인증 정보 저장, 개인정보 경계, 저장 구조 신설은 고위험 기준으로 검증한다(공통 4절). 근거: 공개 배포를 전제로 한 자격 증명·개인정보 처리.
- 필요한 증거 수준: 단계 A·C·D는 **1**(빌드)과 시험 통과, 단계 B·C의 통신 동작은 **2**(가짜 Hermes·모의 URLProtocol 대역 통합). 실제 Hermes 대상 실행(**3**)은 이번 범위가 아니며 사용자 승인 뒤 별도로 한다. 2를 3으로 보고하지 않는다.
- 롤백: 신규 저장소이므로 단계별 커밋 되돌리기로 충분. 실제 Hermes에 설치하지 않으므로 호스트 롤백 없음.

## 7. 변경 성격

신규 구현(의미 변경 해당 없음).

## 8. 수락 시험

수락 시험 파일은 따로 두지 않는다. 각 AC는 구현 담당이 쓰는 구현 범위 시험과 필수 검사 C1–C5로 확인하고, 계획 담당이 검토 때 AC별로 직접 대조한다. 기대값 출처는 이 인계서와 `docs/api-contract.md`.

| 검사 | 명령(저장소 최상위에서 실행) |
| --- | --- |
| C1 | `swift build --package-path apps/macos/HejoCore` |
| C2 | `swift test --package-path apps/macos/HejoCore` |
| C3 | `swift build --package-path apps/macos/HejoApp` |
| C4 | `uv run --directory plugin --with pytest python -m pytest -q tests` |
| C5 | `bash scripts/check-private.sh --self-test && bash scripts/check-private.sh` |

모든 단계의 커밋은 C5를 통과해야 한다(추가한 파일에 개인정보가 없어야 함). 테스트가 만든 임시 폴더는 실행 끝에 지운다.

## 9. 작업 범위와 순서 (병렬 갈래 없음)

구현 담당 1명이 아래 단계 A → B → C → D를 이 순서로 수행한다. 앞 단계의 산출물(특히 A의 `docs/api-contract.md`)이 뒤 단계의 기준이라 순서를 바꾸지 않는다. 단계마다 해당 검사를 통과시킨 뒤 커밋을 하나 이상 남기고 다음으로 넘어간다. 단계별 파일 목록 밖의 파일이 필요하면 만들지 말고 보고한다.

| 단계 | 내용 | 통과할 검사 |
| --- | --- | --- |
| A | 기본 문서·API 계약·개인정보 검사 | C5 |
| B | HEJO. Hermes 플러그인 | C4, C5 |
| C | HejoCore Swift 패키지 | C1, C2, C5 |
| D | HejoApp 임시 UI | C1, C3, C5 |

### A — 기본 문서·API 계약·개인정보 검사 (난이도 중)

파일: `.gitignore`, `README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`, `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt`

1. `docs/ARCHITECTURE.md`(15-design-guide 2절 형식): 완성 상태 한 문장, 공항 비유↔실제 위치 표, 칸 표(칸/원본 위치/둘 것/두지 않을 것/쓰기 주체/수명). 최소 칸: 앱 코드(공용), 플러그인 코드(공용), 문서·시안(공용), 앱 인증 정보(개인·키체인), 플러그인 DB(개인·`$HERMES_HOME/hejo_app/`), Hermes 세션·프로필(개인·Hermes 소유). 설치·갱신·제거 때 무엇을 누가 보존·삭제하는지, 공용/개인 경계를 `scripts/check-private.sh`로 기계 검사한다는 문장.
2. `AGENTS.md` 맨 위: 3–5줄 요약(개인정보 금지, 계약 원본 위치, 검사 명령)과 ARCHITECTURE 링크.
3. `docs/api-contract.md`: 로컬 Hermes 소스(읽기 전용)와 Conduit 저장소(패턴만)를 확인해 다음을 확정한다. 확인하지 못한 항목은 `[미확인]`으로 표시하고 상태 블록에서 보고한다.
   - Hermes 웹앱 인증 방식(로그인 요청·세션 쿠키/토큰·`/api/auth/me`), 상태 확인, 프로필 목록·생성, 세션 생성·메시지 전송·스트림(SSE 이벤트 형식), 허락 요청 조회·응답 경로, 툴셋·스킬 이름 목록의 출처.
   - 플러그인이 Hermes 웹앱 아래에 HTTP 경로를 붙이는 방법과 인증 공유 방식(`/api/plugins/hejo_app/...`).
   - 플러그인이 특정 프로필로 한 턴을 실행하는 방법(Hermes HTTP 호출 또는 내부 모듈). B는 이것을 `HermesRunner` 인터페이스 뒤에 둔다.
   - HEJO. 플러그인 HTTP API: projects(목록·생성·수정·삭제, members 배치·해제, lead 지정), topics(프로젝트별 목록·생성·보관), messages(목록, 전송 `{text, to?: [profile], parent_id?}`), approvals(대기 목록, 응답 `{decision: allow_once|allow_always_topic|deny}`), hire(템플릿 목록, 고용), events(SSE `since` 커서). 요청·응답 JSON 예시와 오류 코드 표.
   - 이벤트 종류와 JSON: `message.created`, `message.delta`, `message.completed`, `agent.status`, `approval.requested`, `approval.resolved`, `topic.updated`.
4. `scripts/check-private.sh`: `git ls-files` 대상만 검사. 잡을 것: 실제 홈 경로(`/Users/<이름>`, `/home/<이름>`), 사설 IPv4(10/8, 172.16/12, 192.168/16), CGNAT 100.64/10, 토큰 형태(`sk-`, `ghp_`, `xox[abp]-`, `AKIA`, 긴 `Bearer` 값), 이메일(허용: `users.noreply.github.com`, `example.com`/`.org`/`.net`, `noreply@anthropic.com`). 허용: `127.0.0.1`, `localhost`. 픽스처 파일은 일반 검사에서 제외하고 `--self-test`에서만 쓰며, 픽스처의 모든 줄이 잡혀야 통과. gitignore된 로컬 파일 `.private-patterns`가 있으면 그 줄들도 패턴으로 추가(개인 단어는 저장소에 쓰지 않는다).
5. `.gitignore`: `.build/`, `.swiftpm/`, `.venv/`, `__pycache__/`, `.pytest_cache/`, `.DS_Store`, `.private-patterns`.
6. `README.md`: 짧은 진입점(무엇인지, 구성, 검사 명령, 문서 링크). 라이선스는 미정이라고만 적는다.

### B — HEJO. Hermes 플러그인 (A 다음, 난이도 상)

파일: `plugin/pyproject.toml`, `plugin/uv.lock`, `plugin/README.md`, `plugin/hejo_app/` 아래 `plugin.yaml`, `__init__.py`, `store.py`, `api.py`, `routing.py`, `sessions.py`, `threads.py`, `approvals.py`, `events.py`, `hire.py`, `templates.yaml`, `plugin/tests/` 아래 `conftest.py`, `fake_hermes.py`, `test_store.py`, `test_api.py`, `test_routing.py`, `test_threads_approvals.py`, `test_hire.py`

- `docs/api-contract.md`를 그대로 구현한다. Hermes 모듈은 테스트 실행 시 import되지 않게 얇은 어댑터에서만 지연 import한다.
- 저장: `$HERMES_HOME/hejo_app/hejo.db`. 스키마 버전 테이블을 두고 첫 실행 때 생성한다.
- 테스트: `conftest.py`가 임시 HERMES_HOME을 만들고 끝나면 지운다. 실제 `~/.hermes` 접근 시 실패하도록 방어 테스트 하나.
- `templates.yaml`: 리서처·작가·개발자·비서·분석가 → 기본 toolset·skill 목록, 연결 필요 항목. 이름은 계약 문서의 출처와 일치.
- 증거 수준 2(가짜 Hermes). 실제 Hermes 설치·실행 금지.

### C — HejoCore Swift 패키지 (B 다음, 난이도 중)

파일: `apps/macos/HejoCore/Package.swift`, `Sources/HejoCore/` 아래 `Models.swift`, `HermesDiscovery.swift`, `CredentialStore.swift`, `HermesClient.swift`, `PluginClient.swift`, `SSEParser.swift`, `Tests/HejoCoreTests/` 아래 `MockURLProtocol.swift`, `DiscoveryTests.swift`, `ClientTests.swift`, `SSEParserTests.swift`

- swift-tools-version 6.0, macOS 14+, 외부 의존 없음. 테스트는 Swift Testing(`import Testing`)만 사용(XCTest 불가).
- `CredentialStore`: Security 프레임워크 키체인. 서비스 이름은 개인 식별자 없는 상수. 테스트는 프로토콜 대역으로 하고 실제 키체인에 쓰지 않는다.
- `HermesDiscovery`: `http://127.0.0.1:9119` 상태 확인을 짧은 제한 시간으로 시도.
- 클라이언트는 `URLSession`을 주입받는다. 모델은 계약 문서의 JSON과 일치.
- UI 코드 금지(SwiftUI import 금지).

### D — HejoApp 임시 UI (C 다음, 난이도 중)

파일: `apps/macos/HejoApp/Package.swift`, `Sources/HejoApp/` 아래 `HejoApp.swift`, `AppModel.swift`, `ConnectView.swift`, `SidebarView.swift`, `ChatView.swift`, `ThreadView.swift`, `ApprovalCard.swift`, `HireView.swift`, `InboxView.swift`

- 실행 파일 패키지. `../HejoCore`를 경로 의존으로 사용.
- 화면: 연결(자동 감지·로그인) → 사이드바(프로젝트 › 주제) → 채팅창(실시간 답변, 허락 카드) → 스레드 패널 → 직원 고용 → 할 일 목록. 배치는 `design-drafts/hejo-mockup-v3.html`을 느슨히 따르되 최종 UI가 아님을 파일 머리에 한 줄로 적는다.
- 상태·화면 로직은 HejoApp에만. HejoCore를 수정해야 하면 멈추고 보고.

### 마무리(구현 담당) · 검토(계획 담당)

D까지 끝나면 구현 담당이 최종 커밋에서 C1–C5를 모두 실행해 결과를 보고한다. 계획 담당은 그 커밋과 증거를 읽고 AC별로 대조한다.

## 10. 가정·미확정 사항과 착수 차단

- [가정] 채팅방 정보는 플러그인 저장, `@멘션` 없으면 프로젝트 담당이 답함, 스레드 포함(사용자 미응답 추천안). 바뀌면 계약 문서부터 고친다.
- [미확정] 라이선스: LICENSE 파일을 만들지 않는다.
- [미확정] 최종 UI: D는 임시 UI만.
- 단계 A에서 `docs/api-contract.md`에 Hermes 쪽 핵심 경로(인증, 턴 실행, 허락)를 확인하지 못하면 해당 항목을 `[미확인]`으로 표시하고 결과 보고에 적는다. B·C는 `[미확인]` 항목을 대역 뒤에 두고 구현하되 실제 동작으로 보고하지 않는다.
- 범위 밖 파일 변경, 계약 변경, 실제 `~/.hermes` 접근이 필요하면 멈추고 보고한다.

## 11. 사용자 확인

- 사용자가 브레인스토밍 뒤 병렬개발을 빼고 순차 구현 계획만 작성하도록 지시함. 구현은 사용자가 다른 세션에서 진행(2026-12-10).
- 커밋 작성자: 사용자 지시로 기존 공개 저장소와 같은 GitHub noreply 작성자를 이 저장소 로컬 설정에 적용.

[인계 전 점검]
- base_commit에 제품 코드가 없어 호환 문제 없음.
- 사용자 결정 사항과 추천안 구분 완료. 미확정 2건은 착수를 막지 않는 범위로 제한함.
