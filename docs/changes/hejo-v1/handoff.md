[설계 인계: HEJO-V1 / HEJO. v1 — Hermes에 연결하는 macOS 앱과 Hermes 플러그인]

## 0. 기준

- 작성 기준: `d9b68e79558c475b5f39b9e14e74efc511798aa3` (main, 디자인 시안과 결정 요약만 있음. 제품 코드 없음)
- 구현 기준(BASE): 이 인계서 보완을 포함한 `main` 최신 커밋. 구현 세션은 시작할 때 `git rev-parse main`으로 전체 해시를 기록해 보고한다. 구현과 검토가 끝날 때까지 `main`에 다른 커밋을 넣지 않는다.
- 작성일: 2026-12-10 · 보완: 2026-12-10 · 실행 방법: 단일 세션 또는 병렬 세션. 세션별 지시문은 [run-guide.md](run-guide.md). 계획·검토는 계획 대화 또는 run-guide의 검토 세션
- 결정 요약: `docs/changes/hejo-v1/brainstorm.md`

## 1. 공식 문서

| 문서 | 상태 | 만드는 단계 |
| --- | --- | --- |
| `docs/ARCHITECTURE.md` | 단계 A에서 신설. 전역 구조·칸(공용/개인) 경계의 원본 | A |
| `docs/api-contract.md` | 단계 A에서 신설. Hermes 웹 API 사용 범위와 HEJO. 플러그인 HTTP·이벤트 계약의 원본 | A |
| `docs/api-examples/` | 단계 A에서 신설. 계약의 요청·응답·오류·이벤트 예시 JSON. B와 C의 시험이 같은 파일을 읽는다 | A |
| `design-drafts/hejo-mockup-v3.html`, `-v6.html` | 임시 UI 참고용(최종 아님) | 변경 금지 |

계약 원본은 `docs/api-contract.md` 하나이고, `docs/api-examples/`는 그 계약의 일부다(둘이 다르면 계약 오류). B와 C는 이 둘을 그대로 구현하며, 계약을 고쳐야 하면 구현을 멈추고 10절 절차를 따른다.

## 2. 요구와 수락 기준

구조: **프로젝트(직원 1~다수) → 주제별 채팅 → 채팅창.**

| AC | 수락 기준 | 주로 확인하는 단계·검사 |
| --- | --- | --- |
| AC1 | `docs/ARCHITECTURE.md`에 완성 상태 한 문장, 공항 비유와 실제 위치 대응표, 칸 표(칸/원본 위치/둘 것/두지 않을 것/쓰기 주체/수명), 설치·갱신·제거 때 보존·삭제 주체, 공용·개인 경계와 기계 검사 방법이 있고, `AGENTS.md` 맨 위에 요약과 링크가 있다. | A · 문서 대조 |
| AC2 | `scripts/check-private.sh`가 git 추적 파일과 추적 전 파일(무시 파일 제외, `design-drafts/` 포함) 전체를 검사해 종료 코드 0으로 끝나고, `--self-test`는 홈 경로·사설/CGNAT IP·토큰 형태·이메일 패턴 픽스처를 모두 잡아낸다. 사용자 고유 패턴은 git에서 무시하는 로컬 파일로만 추가한다. | A · C5 |
| AC3 | 플러그인 `hejo_app`은 기존 `hejo`·`conduit_push`와 이름이 겹치지 않고, 모든 테스트는 임시 `HERMES_HOME`에서만 실행되며 실제 `~/.hermes`를 읽거나 쓰지 않는다. | B · C4 |
| AC4 | 플러그인 API로 프로젝트(직원 1~다수) 생성·수정·삭제, 프로젝트 안 주제별 채팅 생성·보관, 직원 배치·해제와 담당 지정이 저장되고 다시 불러와도 유지된다. | B · C4 |
| AC5 | 주제 채팅에 보낸 메시지는 @멘션된 직원에게, 멘션이 없으면 프로젝트 담당에게 전달되고, 직원마다 주제별 Hermes 세션이 하나로 고정되며 답변이 스트림 이벤트로 돌아온다(가짜 Hermes 실행기로 검증). | B · C4 |
| AC6 | 메시지에 스레드를 달면 부모 메시지가 기록되고 같은 직원의 맥락으로 이어지며, 직원의 허락 요청이 대기 목록과 이벤트로 노출되고 허락·거절 응답이 Hermes로 전달된다. | B · C4 |
| AC7 | 역할 템플릿(리서처·작가·개발자·비서·분석가)으로 Hermes 프로필을 만들어 기본 도구·스킬을 지급하고 지정 프로젝트에 배치한다. 연결이 필요한 도구는 연결 필요 목록으로만 표시한다(가짜 Hermes로 검증). | B · C4 |
| AC8 | HejoCore가 Hermes 주소 자동 감지(`127.0.0.1:9119` 시도), 로그인과 키체인 저장, 상태·프로필·세션·플러그인 API 호출, SSE 스트림 해석을 제공하고 Swift Testing(모의 URLProtocol)으로 검증된다. | C · C1, C2 |
| AC9 | HejoApp이 빌드되어 연결 → 프로젝트·주제 목록 → 채팅창(실시간 답변, 허락 버튼) → 스레드 → 직원 고용 → 할 일 목록 화면이 이어진다. 화면 로직은 HejoApp에만 있고 HejoCore에 섞이지 않아 UI를 교체할 수 있다. | D · C3, 코드 대조 |

B와 C가 같은 계약을 같게 해석했는지는 AC4–AC8 공통으로 `docs/api-examples/` 예시 시험(9절 B·C)으로 확인한다.

핵심 실패 동작:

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
- AC9의 화면 흐름은 빌드(1)와 코드 대조까지만 확인한다. 앱을 띄워 화면을 넘겨 보는 확인은 이번 범위에서 `[미검증]`으로 보고한다.
- B와 C의 통신 동작이 서로 맞는지는 실제 연결 없이 공용 예시 JSON 시험으로만 확인한다(수준 2). 실제 앱↔플러그인 연결은 `[미검증]`이다.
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

검사 로그는 저장소 밖 `../hejo-logs/<세션>/<검사>.log`에 둔다(`<세션>`: `single`, `a`, `b`, `c`, `d`, `integrate`, `review`). 병렬 작업 폴더도 저장소와 같은 부모 폴더에 만들므로 어느 작업 폴더에서든 같은 위치를 가리킨다. 빌드 로그에는 실제 홈 경로가 찍히므로 저장소에 넣지 않고, 보고서에는 로그 경로와 종료 코드만 적는다(로그 내용을 옮겨 적지 않는다).

## 9. 작업 범위와 순서

단계 의존: A가 먼저, B와 C는 A에만 의존(서로 독립), D는 C에 의존한다. 한 세션이면 A → B → C → D 순서로, 여러 세션이면 A → (B ∥ C) → D → 합치기로 진행한다. 세션별 지시문은 [run-guide.md](run-guide.md)에 있다. 어느 방식이든 A가 끝나면 B·C를 시작하기 전에 계약 검토(run-guide의 규약 검토)를 통과해야 한다. 단계마다 해당 검사를 통과시킨 뒤 커밋을 하나 이상 남기고 다음으로 넘어간다. 단계별 파일 목록 밖의 파일이 필요하면 만들지 말고 보고한다.

| 단계 | 내용 | 통과할 검사 | 선행 |
| --- | --- | --- | --- |
| A | 기본 문서·API 계약·예시·개인정보 검사 | C5 | 없음 |
| B | HEJO. Hermes 플러그인 | C4, C5 | A(계약 검토 통과) |
| C | HejoCore Swift 패키지 | C1, C2, C5 | A(계약 검토 통과) |
| D | HejoApp 임시 UI | C1, C3, C5 | C |

### A — 기본 문서·API 계약·개인정보 검사 (난이도 중)

파일: `.gitignore`, `README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`, `docs/api-examples/` 아래 예시 파일 전부, `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt`

1. `docs/ARCHITECTURE.md`(15-design-guide 2절 형식): 완성 상태 한 문장, 공항 비유↔실제 위치 표, 칸 표(칸/원본 위치/둘 것/두지 않을 것/쓰기 주체/수명). 최소 칸: 앱 코드(공용), 플러그인 코드(공용), 문서·시안(공용), 앱 인증 정보(개인·키체인), 플러그인 DB(개인·`$HERMES_HOME/hejo_app/`), Hermes 세션·프로필(개인·Hermes 소유). 설치·갱신·제거 때 무엇을 누가 보존·삭제하는지, 공용/개인 경계를 `scripts/check-private.sh`로 기계 검사한다는 문장.
2. `AGENTS.md` 맨 위: 3–5줄 요약(개인정보 금지, 계약 원본 위치, 검사 명령)과 ARCHITECTURE 링크.
3. `docs/api-contract.md`: 로컬 Hermes 소스와 Conduit 저장소(패턴만)를 확인해 다음을 확정한다. 확인하지 못한 항목은 `[미확인]`으로 표시하고 결과 보고에 적는다.
   - 읽기 허용 범위: Hermes 소스 폴더 `~/.hermes/hermes-agent/`의 **읽기만** 허용한다. 그 밖의 `~/.hermes` 아래(설정·인증·DB·세션·프로필·로그)는 읽지도 쓰지도 않고, `hermes` 명령이나 웹앱을 실행하지 않는다. 로컬 소스는 수정본(v0.21.5)이므로 수정본에만 있는 것으로 보이는 동작은 그렇게 표시한다. Conduit은 저장소 밖 임시 폴더(`mktemp -d`)에 받아 읽고 작업 뒤 지운다. 코드는 복사하지 않는다.
   - 계약 문서와 예시에는 실제 경로·주소·계정 대신 `$HERMES_HOME`, `<hermes-agent 소스>`, `127.0.0.1`, `example.com` 같은 표기만 쓴다.
   - Hermes 웹앱 인증 방식(로그인 요청·세션 쿠키/토큰·`/api/auth/me`), 상태 확인, 프로필 목록·생성, 세션 생성·메시지 전송·스트림(SSE 이벤트 형식), 허락 요청 조회·응답 경로, 툴셋·스킬 이름 목록의 출처.
   - 플러그인이 Hermes 웹앱 아래에 HTTP 경로를 붙이는 방법과 인증 공유 방식(`/api/plugins/hejo_app/...`).
   - 플러그인이 특정 프로필로 한 턴을 실행하는 방법(Hermes HTTP 호출 또는 내부 모듈). B는 이것을 `HermesRunner` 인터페이스 뒤에 둔다.
   - HEJO. 플러그인 HTTP API: projects(목록·생성·수정·삭제, members 배치·해제, lead 지정), topics(프로젝트별 목록·생성·보관), messages(목록, 전송 `{text, to?: [profile], parent_id?}`), approvals(대기 목록, 응답 `{decision: allow_once|allow_always_topic|deny}`), hire(템플릿 목록, 고용), events(SSE `since` 커서). 요청·응답 JSON 예시와 오류 코드 표.
   - 이벤트 종류와 JSON: `message.created`, `message.delta`, `message.completed`, `agent.status`, `approval.requested`, `approval.resolved`, `topic.updated`.
   - 계약 문서에 "예시 파일 목록" 표를 두고, 각 경로·요청·오류·이벤트가 어느 예시 파일에 대응하는지 적는다.
3-1. `docs/api-examples/`: 계약의 모든 요청 본문, 성공 응답, 대표 오류 응답(경로마다 최소 하나), 이벤트 7종의 예시를 파일 하나에 하나씩 둔다. 예시 값은 모두 가상이다.
   - 위치: Hermes 웹 API는 `docs/api-examples/hermes/`, HEJO. 플러그인은 `docs/api-examples/plugin/`.
   - HTTP 예시 형식: `{"method": "POST", "path": "/api/plugins/hejo_app/projects", "request": {...} 또는 null, "status": 201, "response": {...}}`. 오류 예시는 같은 형식에 4xx/5xx `status`와 오류 본문.
   - 이벤트 예시 형식: `{"event": "message.delta", "id": "<커서>", "data": {...}}`. 그리고 여러 이벤트를 이어 붙인 실제 SSE 원문 `docs/api-examples/plugin/events.sse`(이벤트 7종 모두 포함, 여러 줄 `data:` 하나 이상 포함).
   - 모든 `.json` 파일은 JSON으로 파싱돼야 한다. `[미확인]` 항목의 예시는 파일 안 `"unverified": true`로 표시한다.
4. `scripts/check-private.sh`: `git ls-files --cached --others --exclude-standard` 대상(추적 파일과 아직 추가하지 않은 파일, 무시 파일 제외)을 검사한다. 그래야 커밋 전에 새 파일도 검사된다. 잡을 것: 실제 홈 경로(`/Users/<이름>`, `/home/<이름>`), 사설 IPv4(10/8, 172.16/12, 192.168/16), CGNAT 100.64/10, 토큰 형태(`sk-`, `ghp_`, `xox[abp]-`, `AKIA`, 긴 `Bearer` 값), 이메일(허용: `users.noreply.github.com`, `example.com`/`.org`/`.net`, `noreply@anthropic.com`). 허용: `127.0.0.1`, `localhost`. 픽스처 파일은 일반 검사에서 제외하고 `--self-test`에서만 쓰며, 픽스처의 모든 줄이 잡혀야 통과.
   - 로컬 개인 패턴: `.private-patterns`(한 줄에 패턴 하나, 빈 줄·`#` 줄 무시)가 있으면 그 줄들도 패턴으로 추가한다. 찾는 순서는 현재 작업 폴더 최상위, 없으면 주 저장소 최상위(`git rev-parse --path-format=absolute --git-common-dir`의 부모 폴더)다. 그래서 병렬 작업 폴더에서도 같은 파일이 적용된다. 둘 다 없으면 경고 한 줄을 출력하고 계속한다. `.private-patterns` 자체는 검사 대상에서 뺀다. 개인 단어는 저장소에 쓰지 않는다.
   - 출력: 걸린 곳은 `파일:줄: 종류`만 출력하고 일치한 값은 출력하지 않는다(보고에 개인정보가 옮겨지지 않게).
5. `.gitignore`: `.build/`, `.swiftpm/`, `.venv/`, `__pycache__/`, `.pytest_cache/`, `.DS_Store`, `.private-patterns`.
6. `README.md`: 짧은 진입점(무엇인지, 구성, 검사 명령, 문서 링크). 라이선스는 미정이라고만 적는다.
7. A 커밋 뒤 멈추고 보고한다. B·C는 계약 검토 통과 뒤 시작한다.

### B — HEJO. Hermes 플러그인 (A 다음, 난이도 상)

파일: `plugin/pyproject.toml`, `plugin/uv.lock`, `plugin/README.md`, `plugin/hejo_app/` 아래 `plugin.yaml`, `__init__.py`, `store.py`, `api.py`, `routing.py`, `sessions.py`, `threads.py`, `approvals.py`, `events.py`, `hire.py`, `templates.yaml`, `plugin/tests/` 아래 `conftest.py`, `fake_hermes.py`, `test_store.py`, `test_api.py`, `test_routing.py`, `test_threads_approvals.py`, `test_hire.py`, `test_contract_examples.py`

- `docs/api-contract.md`와 `docs/api-examples/`를 그대로 구현한다. 계약 문서와 예시는 수정하지 않는다.
- `test_contract_examples.py`: `docs/api-examples/plugin/`의 모든 HTTP 예시에 대해 (1) 요청 예시를 그대로 보내 같은 `status`가 나오고 (2) 응답의 키 이름·값 종류(문자열·수·불리언·null·배열·객체)가 예시와 같은지 확인한다. 이벤트 예시는 플러그인이 내보내는 이벤트와 키·종류가 같은지 확인한다. `fake_hermes.py`의 응답은 `docs/api-examples/hermes/` 예시에서 읽는다. 예시 경로는 테스트 파일 위치 기준(`Path(__file__).resolve().parents[2] / "docs/api-examples"`)으로 찾는다. Hermes 모듈은 테스트 실행 시 import되지 않게 얇은 어댑터에서만 지연 import한다.
- 저장: `$HERMES_HOME/hejo_app/hejo.db`. 스키마 버전 테이블을 두고 첫 실행 때 생성한다.
- 테스트: `conftest.py`가 임시 HERMES_HOME을 만들고 끝나면 지운다. 실제 `~/.hermes` 접근 시 실패하도록 방어 테스트 하나.
- `templates.yaml`: 리서처·작가·개발자·비서·분석가 → 기본 toolset·skill 목록, 연결 필요 항목. 이름은 계약 문서의 출처와 일치.
- 증거 수준 2(가짜 Hermes). 실제 Hermes 설치·실행 금지.

### C — HejoCore Swift 패키지 (A 다음, B와 독립, 난이도 중)

파일: `apps/macos/HejoCore/Package.swift`, `Sources/HejoCore/` 아래 `Models.swift`, `HermesDiscovery.swift`, `CredentialStore.swift`, `HermesClient.swift`, `PluginClient.swift`, `SSEParser.swift`, `Tests/HejoCoreTests/` 아래 `MockURLProtocol.swift`, `DiscoveryTests.swift`, `ClientTests.swift`, `SSEParserTests.swift`, `ContractExampleTests.swift`

- `ContractExampleTests.swift`: `docs/api-examples/`의 모든 응답·오류·이벤트 예시가 HejoCore 모델로 디코드되고, 클라이언트가 만드는 요청 본문이 요청 예시와 JSON으로 같으며(키 순서 무시), `events.sse`를 `SSEParser`로 읽으면 이벤트 7종이 순서대로 나오는지 확인한다. 클라이언트 시험의 모의 응답도 이 예시에서 읽는다. 예시 경로는 `#filePath` 기준으로 저장소 최상위를 찾아 읽는다(패키지 리소스로 복사하지 않는다).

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

D까지 끝나면(병렬이면 합친 뒤) 마지막 세션이 최종 커밋에서 C1–C5를 모두 실행하고 `docs/changes/hejo-v1/impl-report.md`를 작성해 커밋한다. 이 파일은 단일 방식에서는 단일 세션, 병렬 방식에서는 합치기 세션이 소유한다. 계획 담당(또는 run-guide의 최종 검토 세션)은 그 커밋과 증거를 읽고 AC별로 대조해 `docs/changes/hejo-v1/verdict.md`를 작성해 커밋한다. 판정이 완료이면 구현 브랜치를 `main`에 fast-forward로 반영하고, 푸시는 사용자가 화면에서 승인한다.

## 10. 가정·미확정 사항과 착수 차단

- [가정] 채팅방 정보는 플러그인 저장, `@멘션` 없으면 프로젝트 담당이 답함, 스레드 포함(사용자 미응답 추천안). 바뀌면 계약 문서부터 고친다.
- [미확정] 라이선스: LICENSE 파일을 만들지 않는다.
- [미확정] 최종 UI: D는 임시 UI만.
- 단계 A에서 `docs/api-contract.md`에 Hermes 쪽 핵심 경로(인증, 턴 실행, 허락)를 확인하지 못하면 해당 항목을 `[미확인]`으로 표시하고 결과 보고에 적는다. B·C는 `[미확인]` 항목을 대역 뒤에 두고 구현하되 실제 동작으로 보고하지 않는다.
- 범위 밖 파일 변경, 계약 변경, A의 읽기 허용 범위(9절 A-3) 밖의 `~/.hermes` 접근이 필요하면 멈추고 보고한다.

### 계약 변경 절차 (B·C·D 진행 중 계약 문제를 찾았을 때)

계약 변경은 `docs/api-contract.md` 또는 `docs/api-examples/`의 어떤 수정이든 해당한다.

1. 문제를 찾은 세션은 계약에 걸린 작업을 멈추고, 진행 중 변경은 커밋하지 않은 채 보고한다: 계약 위치(절·예시 파일), 무엇이 모호하거나 틀렸는지, 제안하는 수정.
2. 사용자가 수정 여부를 정한다. 병렬이면 다른 진행 세션(B 또는 C, 시작했다면 D)에도 계약 관련 작업을 멈추라고 알린다.
3. 계약 수정은 A의 소유다. 단일 방식은 같은 세션이 사용자 승인 뒤 계약·예시만 고치는 별도 커밋을 만든다. 병렬 방식은 저장소 최상위의 `hejo/a`에서 A 지시문으로 연 세션이 고쳐 커밋한다. 커밋 메시지는 `contract:`로 시작하고 C5를 통과해야 한다.
4. 병렬 방식에서 B·C·D 세션은 진행 중 변경을 먼저 자기 브랜치에 커밋한 뒤 `git merge --no-ff hejo/a`로 받는다. 충돌이 나면 `git merge --abort` 후 보고한다. 받은 뒤 자기 구현을 계약에 맞추고 자기 단계 검사를 다시 통과시킨다.

## 11. 사용자 확인

- 사용자가 브레인스토밍 뒤 병렬개발을 빼고 순차 구현 계획만 작성하도록 지시함. 구현은 사용자가 다른 세션에서 진행(2026-12-10).
- 이후 사용자가 단일 세션과 병렬 세션 두 실행 방식의 지시문(run-guide.md)을 요청했고, 검토에서 나온 보완(AC 전문, Hermes 소스 읽기 범위, 구현 기준 커밋, 공용 예시 JSON, 개인정보 검사 범위, 로그 위치, 계약 검토, 계약 변경 절차)을 이 인계서에 반영하도록 지시함(2026-12-10). 이에 따라 B와 C는 서로 독립 단계가 됐다.
- 커밋 작성자: 사용자 지시로 기존 공개 저장소와 같은 GitHub noreply 작성자를 이 저장소 로컬 설정에 적용.

[인계 전 점검]
- base_commit에 제품 코드가 없어 호환 문제 없음.
- 사용자 결정 사항과 추천안 구분 완료. 미확정 2건은 착수를 막지 않는 범위로 제한함.
