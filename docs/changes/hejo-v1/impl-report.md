# HEJO. v1 구현 인계 보고

## 1단계 (갈래 A·S): 계약과 검사 도구

1. 받은 설계: [handoff.md](handoff.md) 9절 1단계, 위험도 고위험 요소 포함 일반 작업, 필요한 증거 수준 1 + C5·C7·C8(C8은 커밋 뒤) + 계약 검토 관문 K1–K7. 운영 모드 병렬개발(연합개발).
   - BASE(계획 문서 커밋): `bac58f8be7960bab1d10c81dd83fa67666a2228a`. 결정 기록 커밋 `69b5cac25a9b83a72af3869fcf4489d1b3d4e5ff`가 이 구현 브랜치의 기준 커밋이다.
   - 브랜치: `role-workflow/4-5a6223cb`(worktree). 이 보고서가 들어간 1단계 커밋이 관문 대상이며, 그 전체 해시는 result에 적는다(보고서 안에 자기 해시를 쓸 수 없다).
2. 구현자 판단 상태: 구현 완료(1단계 범위). 관문 K1–K7 판정은 계획 담당 몫이다.
3. 변경 후 구조: 문서·계약·예시(A)가 원본이고, `scripts/check-examples.py`가 계약의 표 세 개(경로 표·이벤트 표·예시 파일 목록)와 `docs/api-examples/`를 대조하며, `scripts/check-private.sh`가 공용 칸의 개인정보를 일반 검사·`--self-test`·`--history`로 검사한다. 정규식은 `check-private.sh` 상단 한 곳에 있고 세 모드가 공유한다.
4. 더한 것 / 뺀 것: 모두 신규 파일이다. 지운 것 없음.
   - A: `.gitignore`, `README.md`(라이선스 절은 설계 문구 그대로, 저작권자 이름·계정 없음), `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`(15절), `docs/api-examples/`(hermes 40 + plugin 79 = 119개 파일, `.json` 118 + `plugin/events.sse` 1).
   - S: `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt`(탐지 샘플 67줄 + `# clean` 34줄), `scripts/private-allow.txt`(펫 LICENSE 한 경로), `scripts/check-examples.py`.
   - 공유 파일: 이 보고서, 계획 담당이 고친 `handoff.md`·`plan-review.md`(내용 수정 없이 그대로 포함).
5. 설계와 달라진 점(모두 계약·검사 도구의 세부 결정이며 설계 변경은 아님):
   - A가 `docs/api-contract.md`에 `GET /health`를 경로 표에 추가했다(클라이언트가 플러그인 마운트와 계약 버전을 확인하는 용도). 설계 9절 A-2의 경로 목록에 없던 것이다. 계획 담당이 K2에서 판단한다.
   - 상수 값(페이지 `limit` 기본·최대, `PAGE_MAX_BYTES` 262144, `CURSOR_TTL_SECONDS` 3600, `CONTEXT_ATTACH_MAX_CHARS` 4000)과 오류 상태 코드(`cursor_expired`는 410, 받는 직원 없음·멤버 아님은 422)는 설계에 숫자가 없어 A가 정했다. 계약 3·12절에 있다.
   - 상태 단어 판정 규칙은 `[가정·에이전트 제안]`으로 표시했다(설계 10절과 같음).
   - 이메일 허용 목록에 `noreply@github.com`, `noreply@anthropic.com`, `git@github.com`을 `check-private.sh` 상단 상수로 더했다(`Co-Authored-By` 줄과 ssh 주소가 문서에 나올 수 있어서). 설계는 `user@example.com`과 noreply 주소만 명시했다. 불필요하면 `EMAIL_ALLOW_3`·`EMAIL_ALLOW_4`를 지우면 된다.
   - 이벤트 9종의 이름·순서는 `check-examples.py` 상수(`EVENT_ORDER`)와 계약의 이벤트 표를 서로 대조한다. 계약의 순서를 바꾸면 스크립트도 함께 고쳐야 한다.
6. 6절 형태를 쓴 곳: 허용 목록(`private-allow.txt`)은 설계 AC2가 지시한 하드코딩 예외이며 허용 경로는 상수와 정확히 일치해야 한다. 남긴 임시 코드 없음.
7. 변경 성격: 신규(동작 보존·의미 변경 해당 없음).
8. 시험: 별도 시험 파일은 없고(설계 8절) 검사 도구가 자기 시험을 가진다. `--self-test`가 픽스처 67줄의 기대 종류, `# clean` 34줄의 무탐지, 임시 git 저장소 시나리오 (a)~(d)를 확인한다. C7은 변조 시험으로 확인했다(하위 에이전트가 `/tmp` 복사본에서 19가지 변조, 17가지에서 종료 1, 나머지 둘은 규칙상 정상 통과). 구현 담당도 복사본에서 홈 경로 줄을 README에 넣었을 때 일반 검사가 `README.md:38: home-path`로 종료 1, `events.sse`를 지웠을 때 C7이 실패하는 것을 직접 확인했다. mutation check 외 생략 사유: 검사 도구 자체가 변조 시험이다. C7의 한계: 경로 표에서 행 하나만 지우면(표에 없는 라우트) 통과한다. 계약에는 그 라우트 목록의 다른 원본이 없다.
9. 실행한 검증(커밋 전, 작업 트리 기준; 로그 `../hejo-logs/stage1/pre-commit/`):
   - C5 `bash scripts/check-private.sh --self-test && bash scripts/check-private.sh`: 종료 0(`C5.log`).
   - C7 `python3 -I scripts/check-examples.py`: 종료 0, `checked 119 examples`(`C7.log`).
   - 모든 `.json`이 `python3 -m json.tool`을 통과. `bash -n`, `python3 -m py_compile` 통과. macOS 기본 bash 3.2.57에서 실행.
   - 커밋 전 C8은 증거로 쓰지 않으므로 이 보고서에 결과를 적지 않는다.
   - 커밋 뒤 검사 결과는 result와 로그 참조(`../hejo-logs/stage1/post-commit/{C5,C7,C8}.log`, 각 로그 첫 줄이 대상 커밋 전체 해시).
   - 도달한 증거 수준: 1(문서·검사 도구 구현과 정적·자체 시험). 2·3에는 해당 없음.
   - 처리 방식: 갈래 A, S 모두 하위 에이전트(claude-sonnet-5-5, 추론 high)가 구현했다. 구현 담당은 전체 diff, C5·C7, 변조 시험을 직접 확인했다.
   - `subagentRuns`:
     - A: provider claude, model claude-sonnet-5-5, effort high, files `.gitignore`, `README.md`, `AGENTS.md`, `docs/ARCHITECTURE.md`, `docs/api-contract.md`, `docs/api-examples/` 아래 119개 파일(hermes/ 40, plugin/ 79).
     - S: provider claude, model claude-sonnet-5-5, effort high, files `scripts/check-private.sh`, `scripts/fixtures/private-samples.txt`, `scripts/private-allow.txt`, `scripts/check-examples.py`.
10. 미검증 범위와 남은 위험:
    - `[미확인]` 항목(계약 13절, 예시에 `"unverified": true`):
      - U1 허용 정도 `Accept edits`·`Plan`은 Hermes에 대응 개념이 없음(저장은 하고 `applied: false`). 대역: B `FakeHermes.apply_settings`, C `MockURLProtocol`(`plugin/settings-put-unsupported.json`).
      - U2 루프백 모드에서 `/api/auth/me`가 유효 토큰에도 401인지(소스 추정). 대역: C `MockURLProtocol`(`hermes/auth-me-loopback-401.json`), 루프백이면 `/api/profiles`로 인증 판정.
      - U3 플러그인이 Hermes 세션을 여는 실제 연결 방식(`tui_gateway` 직접 호출 vs `/api/ws` 내부 클라이언트). 대역: B `HermesRunner` 뒤 `FakeHermes`(`hermes/ws-session-create.json`, `hermes/ws-prompt-submit.json`).
    - 세션별 모델·추론, Ask/Bypass, 토큰 사용량, `clarify` 형식은 `~/.hermes/hermes-agent/` 소스에서 확인했다(실행 안 함, 실제 Hermes 대상 증거 아님). 수정본(v0.21.5) 전용으로 표시한 동작은 clarify 대기 상한 하나다.
    - `.private-patterns`가 이 작업 폴더·주 저장소에 없어 로컬 개인 패턴은 적용되지 않았다(경고 한 줄). 사용자의 개인 이름·경로 패턴에 대한 검사는 사용자가 그 파일을 둔 상태에서 `--history`를 다시 돌려야 완전하다. 공개 푸시 전 필수.
    - `--history`는 병합 커밋 자체의 diff를 보지 않는다(병합된 가지의 커밋은 `--all`로 검사됨).
11. 범위 밖에서 발견한 기술 부채: 없음.
12. 검증 역할이 특히 봐 줬으면 하는 곳: 계약 0.2절(표 형식 규칙)과 `check-examples.py`의 일치, 계약 9.1절(받는 직원 결정)·10절(저장 관계)·11.4절(이벤트 순서)·7절(페이지), `check-private.sh` 토큰 패턴이 너무 좁거나 넓지 않은지(맨몸 긴 hex와 키워드 없는 긴 base64는 오탐을 피하려고 일부러 잡지 않음), 5절의 `GET /health` 추가.
13. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`(구현 worktree), 1단계 커밋(해시는 result).

---

## 2단계 (갈래 B·C·D·E): 구현

1. 받은 설계: [handoff.md](handoff.md) 9절 2단계·마무리, 위험도 고위험 요소 포함 일반 작업, 증거 수준 B·C 2(8절 관측값 기준), D·E 1 + 로직 시험. 운영 모드 병렬개발(B·C 동시 → D → E).
   - BASE: `bb722e88152927416f649df9092e7b9977c775c0`(1단계 관문 통과 커밋), 이 단계의 기준은 계약 보정 커밋 `7befedc`. 브랜치 `role-workflow/4-5a6223cb`. 이 단계 최종 커밋(이 보고서를 포함)이 관문 대상이며 전체 해시는 result에 적는다.
2. 구현자 판단 상태: 구현 완료(2단계 범위). AC11–AC13의 화면·트랙패드 동작은 `[미검증]`. 3단계(실제 Hermes 연결)는 하지 않았다.
3. 변경 후 구조: 플러그인 `hejo_app`(`plugin/`)이 SQLite 저장·라우팅·SSE를 맡고 Hermes는 `HermesRunner` 어댑터 한 곳 뒤에서만 부른다. HejoCore가 인증·HTTP·SSE·페이지 로더, HejoApp이 터미널 창(`Terminal/`)과 펫(`Pet/`)을, 앱 진입점(`App/`)이 둘을 연결한다. 통신은 HejoApp → HejoCore → Hermes 웹앱 → 플러그인.
4. 더한 것 / 뺀 것: 모두 신규. 지운 것 없음. 갈래별 변경과 커밋:

   | 갈래 | 커밋 | 변경 | 파일 수 |
   | --- | --- | --- | --- |
   | 계약 보정(N1) | `7befedc contract: clarify session idempotency window` | `docs/api-contract.md` 1.5절 한 문장 | 1 |
   | 시작(계획 문서) | `2bcd687 docs: stage 1 contract review` | `handoff.md`·`contract-review.md`·`verdict.md`(계획 담당 판 그대로 복사) | 3 |
   | B | `a8d2f4e feat: hejo_app plugin (branch B)` | `plugin/`(pyproject·uv.lock·README·plugin.yaml·dashboard·`hejo_app/`·`tests/`) | 53 |
   | C | `71d753e feat: HejoCore Swift package (branch C)` | `apps/macos/HejoCore/` | 34 |
   | D + 공유 | `a6d53ca feat: terminal screen and window (branch D) with app shell` | `Terminal/`, `Tests/HejoAppTests/Terminal/`, 공유 `Package.swift`, `App/` | 35 |
   | E + 공유 + 보고 | 이 단계 최종 커밋 | `Pet/`, `Resources/Pet/`, `Tests/HejoAppTests/Pet/`(47), 공유 `Package.swift`(Resources 선언)·`App/AppDelegate.swift`(터미널·펫 연결), 이 보고서 | — |

5. 설계와 달라진 점·계획 담당 판단이 필요한 계약 쪽 발견(계약·예시는 고치지 않았다. 10절 절차 대상):
   - B가 발견: (1) `projects-list-cursor-expired.json`·`messages-list-cursor-expired.json`의 `cur_example_old`는 해석 불가 값이라 7절 규칙대로면 400 `invalid_cursor`이지 410이 아니다. B 시험은 `cur_example_*`를 같은 목록의 실제 만료 커서(`ttl`/`epoch`)로 바꿔 보낸다(예시 요청을 글자 그대로 재생하지 못함). (2) 같은 id가 예시마다 다른 시점을 가정함(`proj_example_3`의 담당, `topic_example_2`의 `default_recipient`). 시험은 예시별 앞 상태를 따로 시드한다. (3) `hire-templates-ok.json`의 `code_execution.configured`가 템플릿마다 다름(시험은 값 종류만 비교). (4) 9.1절 동률 규칙: `completed_at`은 초 단위라 동률이 흔해, 구현은 끝난 순서 정수 `completed_ord`로 판정한다. (5) 9.3절 `last_seen_seq` 규칙이 동시에 도는 답 하나를 놓칠 수 있어, 놓칠 경우에만 그 앞까지만 올린다(시험으로 고정). (6) 7절 바이트 상한을 "앞에서부터 담기"로 읽으면 `before` 방향에서 앵커와 페이지 사이에 빈틈이 생겨, 구현은 항상 앵커에 이어지는 쪽부터 담는다. (7) 11.4절 `approval.resolved`를 Hermes 전달 앞으로 방출하고, 전달 실패 시 대기 항목을 되돌려 `*.requested`를 다시 낸다(계약에 없는 동작). (8) 자동 허락(`auto`)의 `cleared` 여부가 계약에 없다(사용자가 직접 고른 허락만 `cleared`).
   - C가 발견: (9) 6절 설정: `PUT`으로 모델·추론을 다시 `null`(프로필 기본)로 되돌리는 방법이 정해져 있지 않다(지금 `SettingsUpdate`는 값을 준 항목만 보냄). (10) 11.1절은 첫머리 `retry: 3000`·`: keepalive`를 말하는데 `plugin/events.sse` 예시에 없다(파서의 `retry`·주석 처리는 자체 입력으로 시험). (11) `hermes/forbidden-403.json`은 HEJO 클라이언트가 부르지 않는 경로, `index-token-bootstrap.json` 응답은 JSON이 아닌 문자열이라 예시 형식 규칙에 한 줄 명시가 있으면 좋다.
   - D가 보고(HejoCore 부족, 모두 우회): `PageLoaderState`·`ConnectionInfo`·`AuthRequirement`·`ConnectionResult`·`HejoClients`에 공개 이니셜라이저가 없어 화면 쪽에 같은 필드의 값 타입을 따로 둠(`ListState`, `TerminalConnectionPhase`). `Project`에 안정적 게이트 번호가 없어 `G1`·`G2`는 불러온 목록 위치. `Message`는 `cleared` 불리언뿐이라 도장 아래 글이 "허락함"(시안의 "파일 쓰기 허락"이 아님). 질문의 `multi_select` 답은 `", "`로 이은 한 문자열로 보냄(형식 `[미확인]` 가정).
   - E가 보고: `TerminalModel.respond`가 성공 여부를 돌려주지 않아 `pending`에서 빠졌는지로 판단. 특정 주제로 보내는 `send(topicID:…)`가 없어 말풍선 바로 답하기는 현재 선택 주제와 같을 때만 보냄(`PetActions`로 진입점이 대체 가능). 터미널이 닫힌 동안 선택 주제 밖의 새 답은 이벤트로 오지 않아 답장 알림은 선택 주제 직원 답과 이륙에만 뜬다.
   - 시험 환경 대응: 이 머신은 Command Line Tools(Swift 6.4.2)만 있어 (a) `swift test`가 간헐적으로 `TestingMacros` 플러그인을 못 찾는 문제를 두 `Package.swift`가 `-plugin-path`(PATH의 `swift` 옆 툴체인에서 탐색, 없으면 빈 플래그)로 막고(`unsafeFlags`는 루트·경로 의존에서만 허용), (b) SwiftUI `@State` 매크로 플러그인이 없어 `Terminal/Views/Components.swift`의 `@Local` 래퍼를 대신 쓴다.
   - 설계 문구와 다른 공유 파일 처리: 펫 그림 폴더가 생기기 전에는 `Package.swift`의 `resources`가 빌드를 막아 E가 가장 먼저 `Resources/Pet/`를 복사하도록 했다(원본과 `cmp` 바이트 동일 확인).
6. 6절 형태: 어댑터(`plugin/hejo_app/adapter.py`)는 Hermes와의 실제 경계라서 둠. 키체인·URLSession 구현은 프로토콜 뒤의 실제 경계. 남긴 임시 코드 없음. 계약의 `[미확인]`은 대역 뒤에서만 구현.
7. 변경 성격: 신규(펫은 동작 보존 이식, 원본 @ 79eb75a. 원본 파일 대응은 `Pet/` 각 파일 머리).
8. 시험(보호 계약은 각 시험 위 한 줄):
   - B `plugin/tests/` 22개 파일(145개): AC3 `test_ac3_isolation.py`·`test_plugin_layout.py`·`home_guard.py`(실제 홈 `.hermes` 접근 시 실패), AC4 `test_ac4_projects_topics.py`, AC5 `test_ac5_delivery.py`, AC6 `test_ac6_pending.py`, AC7 `test_ac7_hire.py`, AC8 `test_ac8_settings.py`, AC9 `test_ac9_pages.py`, 이벤트·상태·동시성·복구·어댑터 경계, `test_contract_examples.py`(공개 라우터에 실제 HTTP: HTTP 예시 69개 중 구독 스트림 1개를 이름으로 제외한 68개 대조 + 경로 표 26행과 라우터 (메서드, 경로) 집합 양방향 대조 + 가짜 Hermes 시나리오의 SSE 9종·`since`).
   - C `Tests/HejoCoreTests/`(84개): `ContractExampleTests`(잡은 요청 대조·재인코드·타입 오류·SSE 1·7·64바이트·전체, 확인 수+제외 수 단정), `PageLoaderTests`, `SSEParserTests`, `FlightNumberTests`, `ErrorMappingTests`, `ConnectionTests`, `ModelAndReducerTests`.
   - D `Tests/HejoAppTests/Terminal/`(61개): 글자판·편명 경계값·받는 직원·내 답 필요 순서·이륙 한 번·창 높이/`collectionBehavior`·연결 문구·재구독 정책.
   - E `Tests/HejoAppTests/Pet/`(102개): 자세 표·졸기 180초/따라보기 10초·말풍선 종류·여닫기 단계·세 손가락 실패 시 꺼짐·설정·창 설정·스프라이트.
   - mutation check: B 8건(중복 응답 1건은 첫 변형이 동치 변형이라 두 곳을 함께 제거해 확인), C 4건, D 6건, E 4건 모두 시험이 실패하는 것을 확인하고 원복.
9. 실행한 검증(로그 `../hejo-logs/stage2/pre-commit/C1–C7.log`, 커밋 전): C1·C2·C3·C4·C5·C6·C7 모두 종료 0(C2 84개, C4 145개, C6 163개(D 61 + E 102), C7 119개 예시). 커밋 전 C8은 증거로 쓰지 않는다. 커밋 뒤 C1–C8 결과는 result와 `../hejo-logs/stage2/post-commit/` 로그 참조(각 로그 첫 줄이 대상 커밋 전체 해시).
   - 도달한 증거 수준: B·C 2(가짜 Hermes, 공개 라우터 ASGI, MockURLProtocol, 공용 예시, 8절 관측값 기준 충족), D·E 1 + 로직 시험(빌드 + 순수 로직). 실제 Hermes 대상 실행(3)은 하지 않았다.
   - 하위 에이전트(모두 claude-sonnet-5-5, 추론 high): B=`plugin/`, C=`apps/macos/HejoCore/`, D=`Terminal/`·`Tests/.../Terminal/`, E=`Pet/`·`Resources/Pet/`·`Tests/.../Pet/`. 배정 블록에 B–E의 모델 지정이 없어 구현 담당과 같은 값을 기본으로 썼다. 구현 담당은 전체 diff, C1–C7, 담당 밖 변경 여부(`git status`·커밋별 파일 범위), 그림 바이트 동일, 하드코딩 경계(Hermes import는 `adapter.py` 한 곳)를 직접 확인했다. 공유 파일(`Package.swift`, `App/`)과 이 보고서·계획 문서 복사·계약 보정은 구현 담당이 만들었다.
10. 미검증 범위와 남은 위험:
    - `[미확인]`(계약 13절): U1(허용 `Accept edits`·`Plan` 미지원 → `applied:false`), U2(루프백 `/api/auth/me` 401 추정), U3(플러그인이 Hermes 세션을 여는 실제 연결 방식). B 어댑터는 `tui_gateway.server.dispatch` 직접 호출 방식으로 구현했고 `[미확인 U3]`로 표시(3단계 실측 대상). 3단계에서 실측으로 확인할 가정 목록은 `plugin/README.md`.
    - `[미검증]`: 실제 키체인 호출(`KeychainCredentialStore`), 실제 소켓 SSE(`URLSessionTransport`), 실제 Hermes 연결·로그인·재구독·점진 로딩, SQLite 동기 접근의 대량 데이터 성능, 플러그인 재시작 시 `interrupted`로 닫힌 전달은 이어 실행하지 않음.
    - 사용자 수동 확인 목록(실제 화면 필요):
      - AC11(화면): 영역 배치(1280×800 기준)와 라이트·다크, 직원 카드 회전 빛·호박 테두리, 진행선, 무빙워크, 글자판 뒤집기, 이륙 애니메이션과 TODAY, 대기 비행기, 원형 CLEARED 도장 위치·곡선 글자, 메시지 스크롤 위치 유지, 입력창 메뉴·컨텍스트 팝오버, Return 전송, 동작 줄이기에서 모든 움직임 정지, `@Local`의 실제 상태 갱신, 연결 안 됨·인증 필요 카드.
      - AC12(창): 다른 앱 전체화면 위 표시, 메뉴 막대 영역에 닿을 때 그 위로 올라가기, 포커스를 빼앗지 않음과 입력창 클릭 때만 키 창, 모든 Spaces, 위쪽 막대 드래그, `captureImage()`가 빈 그림이 아님, Dock 아이콘 없음·메뉴 막대 아이콘.
      - AC13(펫): 자세별 모양·움직임(쉬기·좌우 이동·손 흔들기·점프·오류·폰 흔들기·작업 중·컴퓨터·8방향 따라보기·졸기), 말풍선 모양·3초 알림·호버·버튼(허락·항상 허락·거절·질문 선택지)·바로 답하기, 펫 클릭 시 터미널이 펼쳐지고 닫을 때 빨려드는 모양, 펫 창·지니 패널의 전체화면 위 표시, 실제 세 손가락 탭·설정에서 끄기·프레임워크 실패 시 조용히 꺼짐, 펫 설정 창, 드래그·위치 기억·우클릭 메뉴.
      - 연결: 앱 실행 후 로그인·키체인 허용(사용자 몫)과 실제 Hermes에서의 동작은 3단계 이후.
    - 허용 범위 점검: 환경 점검 중 구현 담당이 `ls ~/.hermes/plugins`로 디렉터리 이름 목록을 한 번 읽었다(범위 밖 조회, 파일 내용 읽기·쓰기 없음, 반복하지 않음). `.private-patterns`는 열람하지 않았다.
    - 로컬 `.private-patterns`가 없어 로컬 개인 패턴은 적용되지 않았다(경고 한 줄). 공개 푸시 전 사용자가 파일을 둔 상태에서 C8을 다시 실행해야 한다.
11. 범위 밖에서 발견한 기술 부채: `Project` 게이트 번호·`Message` 허락 내용 필드 부재(HejoCore 모델·계약 확장 후보), `TerminalModel.send(topicID:)`·`respond` 결과 반환(D 개선 후보), 이벤트 스트림 자동 재연결은 D에 있음.
12. 검증 역할이 특히 봐 줬으면 하는 곳: 위 5절의 계약 쪽 발견 11건(특히 (1) 만료 커서 예시 재생, (4)(5)(6) 규칙 해석, (9) 설정 초기화), B `test_contract_examples.py`의 제외 목록, `plugin/hejo_app/adapter.py`(U3 가정), C `ContractExampleTests`의 Hermes 응답 부분집합 비교와 제외 목록 26개, D `TerminalWindowPolicy`, E `PetController`·`ThreeTapReader`의 동적 로드 실패 경로, `App/AppDelegate.swift` 연결.
13. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`(구현 worktree), 이 단계 최종 커밋(해시는 result).

---

## 3단계 (갈래 K·P·Q·R): 실제 Hermes 연결과 실사용 확인

1. 받은 설계: [handoff.md](handoff.md) 9절 3단계, 위험도 고위험(실제 설정 변경·서비스 등록·인증 경계), 증거 수준: 실측 항목 3, 화면은 `[미검증]`. 기준은 2단계 통과 커밋 `d8be1cc`. 사용자가 사전 승인했다(`~/.hermes` 쓰기 허용). 브랜치 `role-workflow/4-5a6223cb`.
2. 구현자 판단 상태: 구현·설치·실측 완료. 앱 로그인·키체인·화면은 사용자 몫.
3. 작업 방식(사실대로): 3단계는 하위 에이전트 없이 구현 담당이 **직접** 구현·설치·실측했다(사용자 지시 "너가 직접 해라", 2026-12-11). 이 단계 갈래 K·P·Q·R의 `subagentRuns`는 없다. 갈래 K·P·Q·R은 담당 파일 구분과 커밋 구분일 뿐이다.
4. 갈래별 변경과 커밋(2단계 최종 `d8be1cc` 뒤):

   | 갈래 | 커밋 | 내용 |
   | --- | --- | --- |
   | 시작 | `44981c2 docs: stage 2 verdict and stage 3 plan` | handoff.md·verdict.md 복사 |
   | K | `f7f3815 contract: stage 3 cleanup S1-S9 and reset example` | `docs/api-contract.md` S1–S9, `settings-put-reset.json` 신설, `pending-respond-question-ok.json`을 `unverified`로 표시, `AGENTS.md` 기존 플러그인 문구 |
   | P | `24e5d5c` | 설정 되돌림(S6) 시험, 예시 수 70 |
   | Q | `83b62ca` | `SettingsUpdate.clearModel/clearReasoning`(명시적 `null` 인코드), 시험·예시 대조 |
   | P | `78919d4` | 역할 템플릿을 `templates.yaml` → `templates.json`으로 바꿈(Hermes 환경에 PyYAML이 없고 패키지 설치는 금지) |
   | R | `a7d475a`, `4619363` | `scripts/hermes/`: `lib.sh`, `backup.sh`, `check-deps.sh`, `install.sh`, `service.sh`, `health.sh`, `rollback.sh`, `measure.py` |
   | K | `6c338a4 contract: record stage 3 measurements` | U2·U3·U4 확인 반영, 예시 `unverified` 표시 정리(남은 `true`는 U1·U5 둘) |
   | P | `20d2d36` | 어댑터 docstring·README에 실측 결과 |

5. 설치 상태(이 컴퓨터, 모두 `$HOME`·`$HERMES_HOME` 기준):
   - 플러그인: `$HERMES_HOME/plugins/hejo_app/`에 대상 커밋의 `plugin/`을 `git archive`로 **복사**(심볼릭 링크 아님, `.installed-commit`에 설치 커밋 기록). `hermes plugins enable hejo_app`으로 활성화, `hermes plugins disable hejo`로 기존 `hejo`를 `disabled`로 옮김(삭제 안 함). `conduit_push`·다른 플러그인은 그대로 `enabled`.
   - 웹앱: 공식 서비스 등록 명령이 없어(`hermes dashboard`는 서비스 관리자·PID 파일이 없음) 사용자 LaunchAgent 하나를 만들었다. 라벨 `app.hejo.hermes-web`, 파일 `$HOME/Library/LaunchAgents/app.hejo.hermes-web.plist`, 명령 `hermes dashboard --no-open --skip-build --isolated --host 127.0.0.1 --port 9119`(루프백만, 인증 모드 기본값 유지), 로그 `$HERMES_HOME/logs/app.hejo.hermes-web.log`. 해제: `bash scripts/hermes/service.sh uninstall`(또는 `launchctl bootout gui/$(id -u)/app.hejo.hermes-web`).
   - 확인: `GET /api/status` → 버전 0.21.5·`auth_required: false`, `GET /api/plugins/hejo_app/health` → 200(`contract_version: "1"`, `schema_version: 1`). `127.0.0.1:9119`만 LISTEN.
   - 건드리지 않은 것: Hermes 본체 코드, `conduit_push`, 게이트웨이(`ai.hermes.gateway`), 기존 hejo launchd 서비스(`io.github.hermes-hejo.hub`·`admin`)와 그 `hermes serve`(다른 포트), 기존 프로필·세션. 설치 전후 이들의 PID는 같다.
   - 실측으로 만든 것: 프로필 `hejo-test-1`(역할 템플릿 `assistant`, 고용 실측 1개), 임시 프로젝트 1개·주제 1개, 플러그인 DB `$HERMES_HOME/hejo_app/hejo.db`(실측 메시지·전달·이벤트 포함).
   - 부작용(보고): `hermes plugins enable`은 Hermes 자체가 "Python 의존성 해석·설치"를 수행하고 실행 중인 게이트웨이에 플러그인 재로딩을 알렸다. 내가 패키지를 설치한 것은 아니다. 설치 전 `check-deps.sh`로 fastapi·starlette(플러그인의 런타임 의존 전부)가 이미 있음을 확인했지만, Hermes의 해석·설치 단계가 실제로 무엇을 바꿨는지는 기록·확인하지 못했다(미확인).
6. 백업·되돌리기(저장소 밖):
   - 백업: `../hejo-logs/stage3/backup/`(디렉터리 700, 파일 600): `config.yaml`(sha256 `4cd9fd87…8967`), `plugins.txt`(`e755cd59…a85c`, 설치 전 `plugins/` 이름 목록), `plugins-block.txt`(`396e9e6e…f801`, 활성·비활성 이름만), `SHA256SUMS`. 비밀값 파일(`.env`, 키)은 복사하지 않았다.
   - 되돌리기 스크립트: `bash scripts/hermes/rollback.sh --yes`(웹앱 서비스 해제 → `plugins/hejo_app` 제거 → 백업 `config.yaml` 복원). **작성·검토만 했고 실행하지 않았다.** 플러그인 DB와 `hejo-test-1`은 지우지 않는다. 복원 뒤 Hermes 웹앱·게이트웨이는 사용자가 필요할 때 다시 시작한다.
7. 실측 결과(`../hejo-logs/stage3/measure/*.jsonl`, 토큰·홈 경로는 마스킹):

   | 항목 | 결과 |
   | --- | --- |
   | U2 `/api/auth/me`(루프백, 토큰 포함) | 401. 계약 추정과 같음 |
   | U3 어댑터 연결 방식 | `tui_gateway.server.dispatch` 직접 호출이 동작: 세션 생성·턴("네")·`message.completed`·컨텍스트(`used 39619 / limit 1000000`, `source: hermes_usage`) |
   | 고용 | `POST /hire`(assistant, 툴셋 todo·memory·clarify 켜짐) 201, 실제 프로필 생성 |
   | 설정 적용 | 추론 `Low`가 실제 턴에서 `config.set`으로 적용(`applied: true`), `Plan`은 `applied:false`(U1 그대로), `null` 되돌림 저장 |
   | 허락 | 요청 노출(`tool_name: null`, `description`이 `pattern_key`) → `deny` → Hermes가 명령을 실행하지 않음 → 재응답 409 |
   | 질문 | 요청 노출 → 응답 → 직원 재개 → 재응답 409 |
   | U4 `multi_select` 답 | `, `로 이은 한 문자열을 Hermes가 받고 직원이 올바르게 해석 |
   | SSE | `retry:`·`id:`·`event:`·`data:` 확인, `id` 단조 증가, `since` 재생은 그 뒤 이벤트만(`message.delta` 재생 없음), 다른 `epoch`는 410 |
   | `message.delta` | 0개: 이 호스트의 기본 모델 제공자가 증분을 내지 않음(`message.completed`가 전체 본문) |
   | 요약·주제 상태 | `departed_today` 증가, 주제 DEPARTED로 전환 확인 |

   수정한 것: (1) Hermes 환경에 PyYAML이 없어 플러그인이 YAML을 읽지 않도록 템플릿을 JSON으로 바꿈, (2) 계약 S1–S9와 U2–U4 확인 반영. 어긋나서 플러그인 동작을 고친 곳은 위 (1) 하나다.
8. 시험·검증(커밋 전, 작업 트리): C1·C2(85개)·C3·C4(146개)·C5·C6(163개)·C7(120개 예시) 종료 0. 릴리스 빌드 `swift build -c release --package-path apps/macos/HejoApp` 종료 0(로그 `../hejo-logs/stage3/release-build.log`). 커밋 뒤 C1–C8과 설치본 health는 result와 `../hejo-logs/stage3/post-commit/` 로그 참조.
9. 앱 실행 방법: `apps/macos/HejoApp/.build/release/HejoApp`(Dock 아이콘 없는 메뉴 막대 앱, 펫이 나타남). 기본 연결 대상 `127.0.0.1:9119`(웹앱은 이미 실행 중). 루프백 모드라 비밀번호는 필요 없고 첫 연결 때 앱이 키체인에 접근한다(허용은 사용자). 리소스(펫 그림)는 같은 폴더의 번들(`HejoApp_HejoApp.bundle`)에 있으므로 실행 파일을 폴더째 옮기지 않는다.
10. 남은 `[미확인]`: U1(`Accept edits`·`Plan`은 Hermes에 대응 개념 없음), U5(명시적 `null` 뒤 이미 적용된 세션이 기본으로 돌아가는지). `[미검증]`: 게이트 모드(비밀번호 로그인)에서의 어댑터 REST 인증과 앱 로그인, 실제 앱 화면·펫·세 손가락 탭·전체화면 위 표시(2단계 수동 확인 목록 그대로), 여러 직원이 동시에 답하는 실제 시나리오(이번 실측은 직원 1명).
11. 사용자 대기 목록: (a) 공개 저장소 `project-HEJO` 생성과 푸시 승인, (b) 앱 로그인·키체인 허용과 화면 확인(2단계 10절 AC11–AC13 목록), (c) `.private-patterns`를 두고 `bash scripts/check-private.sh --history` 다시 실행, (d) 기존 hejo launchd 서비스(`io.github.hermes-hejo.hub`·`admin`)와 기존 앱을 어떻게 할지 결정(이번엔 건드리지 않음), (e) 실측용 프로필 `hejo-test-1`·임시 프로젝트·플러그인 DB를 남길지 결정.
12. 허용 범위 점검: 2단계의 `ls ~/.hermes/plugins` 1회(디렉터리 이름만)에 더해, 3단계 백업 스크립트 첫 판이 `config.yaml`의 `plugins:` 블록 전체(플러그인 개인 설정 값 포함)를 백업 폴더의 `plugins-block.txt`에 저장했고 구현 담당이 콘솔에 출력했다. 저장소·보고서·로그에 옮기지 않았고, 스크립트를 활성·비활성 이름만 뽑도록 고쳐 백업을 다시 만들었다(저장소 밖 600 파일). `.private-patterns`는 열람하지 않았다.
13. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`, 3단계 최종 커밋(해시는 result). 설치본 `$HERMES_HOME/plugins/hejo_app/.installed-commit`은 `4619363`이고, 그 뒤 커밋은 문서(이 보고서)뿐이라 `plugin/` 내용은 같다.

---

## 4단계 (갈래 K·P·C·D·G): 다른 Mac에서 원격 접속, 5단계 (갈래 Z): 앱 패키징

1. 받은 설계: [handoff.md](handoff.md) 9절 4단계·5단계, 3단계 판정 R1·R2. 위험도: 4단계 고위험(네트워크 노출·인증 경계), 5단계 일반. 속도 우선(사용자 지시): D·G·Z를 선행을 기다리지 않고 동시에 시작했다. 4단계와 5단계를 한 번에 보고한다. 기준은 3단계 통과 커밋 `d5be19c`.
2. 구현자 판단 상태: 코드·시험·시험 대시보드 E2E·패키징 완료. **실제 호스트의 게이트 모드는 켜지 않았다(보류, 아래 7)**: 사용자 계정이 이 호스트에 설정돼 있지 않다.
3. 작업 방식(사실대로): K(계약)·P(플러그인)·C(HejoCore)와 앱 연결(`App/AppDelegate.swift`)·검사기 수정은 구현 담당이 직접 했다(사용자 지시 "너가 직접 해라"를 3단계부터 따랐고, 4단계도 K·P·C는 직접). D·G·Z는 하위 에이전트(claude-sonnet-5-5, 추론 high)가 구현했고 구현 담당이 전체 diff·검사·E2E·앱 실행 점검을 다시 했다.
4. 노출 방식과 근거(`hermes-agent` 소스, 읽기만):
   - 방식 (a) 채택: `tailscale serve`(HTTPS, tailnet 전용)가 `127.0.0.1:9119`로 넘기고, **대시보드 프로세스에만** 환경 변수 `HERMES_DASHBOARD_PUBLIC_URL`로 공개 주소를 선언한다.
   - 근거: `web_server.should_require_dashboard_auth`는 바인드가 루프백이어도 `public_url` 호스트가 비루프백이면 `auth_required`를 프로세스 전체에서 켠다. `dashboard_auth/middleware.gated_auth_middleware`에는 요청 출발지(루프백 프록시) 예외가 없고, 루프백 세션 토큰 경로(`auth_middleware`)는 게이트가 켜지면 건너뛴다. 소스 주석도 "외부 `public_url`은 로컬 리버스 프록시가 루프백 백엔드에 닿아도 게이트를 요구한다"고 적는다. 게이트가 꺼진 채 프록시되는 경로는 없다. 인증 없이 열리는 경로는 Hermes 설계의 공개 목록(`/api/status`·`/api/health`·`/api/config/defaults|schema`·`/api/model/info`·`/api/dashboard/themes|plugins`·`/api/cron/fire`(자체 JWT)와 로그인 부트스트랩·정적 파일)뿐이다. 플러그인 `/api/plugins/hejo_app/**`와 WebSocket은 세션이 필요하다.
   - `public_url`을 config.yaml이 아니라 환경 변수로 준 이유: 같은 `HERMES_HOME`을 쓰는 다른 Hermes 프로세스(기존 hejo의 `hermes serve`)가 다시 시작될 때 게이트가 번지지 않게 하려고.
   - 이 호스트의 Tailscale 사실: HTTPS 9119 → 로컬 9119 매핑(tailnet 전용)이 **이미 있고** 그 포트에 Funnel은 없다(`gate.sh status`로 확인). **다른 포트에는 사용자가 이전에 만든 것으로 보이는 Funnel(인터넷 공개) 설정이 있다**(443 → 로컬의 다른 서비스). 이번 작업과 무관하므로 건드리지 않았고 사용자 확인 항목에 넣는다.
5. 변경 목록과 커밋(3단계 최종 `d5be19c` 뒤):

   | 갈래 | 커밋 | 내용 |
   | --- | --- | --- |
   | 시작·계획 | `eff4850`, `a971358` | handoff·verdict 복사(4단계·5단계 계획) |
   | K | `d8f5dfa contract: remote and gate-mode connection rules` | 계약 1.8절(노출 방식·공개 경로·기준 주소·로그인·세션 만료·관리 호출·서명 비밀), 예시 `hermes/status-gated.json`·`hermes/gated-session-expired-401.json`(122개) |
   | C | `3fde22c` | `ConnectionTarget`(주소 검증: 비루프백은 https만, 경로·사용자 정보·포트 범위), `HejoConnector(target:)`, `HejoError.invalidAddress`, 시험·예시 대조 92개 |
   | P | `160f11d` | 어댑터의 관리 호출(`_rest`)을 같은 프로세스 안에서 앱의 안쪽 ASGI 층(예외 처리 + FastAPI 비동기 종료 스택 + 라우터)으로 직접 호출. 루프백 토큰·소켓 불필요. 시험 3개 추가(149개) |
   | 검사기 | `a93ecf8` | 예약 도메인 `example.test`를 가상 이메일 허용에 추가(시험의 사용자 정보 거부 입력 때문). 아래 12 참고 |
   | D | `af476ea` | 연결 화면 서버 주소 입력·저장(UserDefaults 키 `hejo.connection.address`), 주소마다 키체인 항목 분리(`hermes-connection@호스트[:포트]`), `App/AppDelegate.swift` 연결, HejoCore `GateE2ETests`(환경 변수가 있을 때만 실행). 시험 172개 |
   | G | `5942e26` | `scripts/hermes/`: `gate.sh`(hash·enable·disable·status·probe), `service.sh`(게이트 모드 plist), `rollback.sh`(R1), `deps-snapshot.sh`(R2), `e2e-gate.sh`, README |
   | Z | `3d7edf9` | `scripts/package/`: `build-app.sh`, `make-zip.sh`, README. `.gitignore`에 `dist/`(공유 파일, `fe30615`) |

6. 시험 대시보드 E2E 결과(`../hejo-logs/stage4/e2e-gate.log`, 증거 수준 3, 임시 Hermes): `scripts/hermes/e2e-gate.sh`가 임시 `HERMES_HOME`·다른 루프백 포트·시험 전용 계정·게이트 강제(`HERMES_DASHBOARD_PUBLIC_URL`)로 대시보드를 띄웠다. `auth_required=true`, 비인증 `GET /api/plugins/hejo_app/health` 401, `GET /login` 200. 이어서 HejoCore `GateE2E`: 비인증·루프백 토큰으로 플러그인 호출은 401, 틀린 비밀번호 거부(저장 안 함), 로그인 → 쿠키 저장 → 고용 → 프로젝트 → 주제 → 이벤트 구독 → 전송 → `message.created`·`message.completed` 수신 → 목록 조회까지 통과. 정리 확인: 남은 프로세스·임시 폴더·포트 없음. 로그에 비밀번호·서명 비밀·토큰 없음(grep 0). **같은 시험이 P의 프로세스 안 관리 호출(고용)이 실제 Hermes의 게이트 모드에서 동작함을 보인다.**
7. 실제 호스트(이 컴퓨터) 상태와 사용자 몫:
   - 이번 단계에 이 호스트에 한 일: 플러그인 `hejo_app`을 최종 커밋(`3d7edf9`)으로 다시 복사하고 서비스(`app.hejo.hermes-web`)를 재시작. R2: `hermes plugins enable/disable` 호출 전후 Hermes 환경 118개 패키지 목록이 같다(이미 활성이라 해석 단계 변화 없음. 3단계 첫 enable 때의 변화는 여전히 미확인). 루프백 health 200, 관리 호출(`/hire/templates`, `/models`) 정상. 기존 hejo launchd 서비스·게이트웨이 PID 불변.
   - **게이트 모드는 켜지 않았다**: `config.yaml`에 `dashboard.basic_auth`가 없고 `HERMES_DASHBOARD_*` 환경 변수도 없다(키 이름·존재만 확인, 값은 읽지 않음). 계정 없이 `public_url`을 선언하면 대시보드가 기동을 거부한다(`no auth providers`). 비밀번호는 만들거나 정하지 않았다.
   - 현재 tailnet 경로(읽기 전용 GET): `/api/plugins/hejo_app/health` 401, `/login`·`/api/status` 400(루프백 모드의 Host 검사). 토큰·데이터 노출 없음.
   - 사용자가 할 일(`scripts/hermes/README.md`): (1) `bash scripts/hermes/gate.sh hash`로 해시 만들기(비밀번호는 직접 입력) (2) 아이디·해시 두 줄을 권한 600 파일에 적기 (3) `bash scripts/hermes/gate.sh enable --credentials-file <파일>`(서명 비밀 자동 생성·`gate.env` 600, 서비스 게이트 모드 재등록, 실패 시 자동 되돌림) (4) `bash scripts/hermes/gate.sh probe` (5) 다른 Mac 앱에서 서버 주소 입력·로그인. 되돌리기: `gate.sh disable`, `rollback.sh --yes [--restore-config]`.
8. 되돌리기 수정(R1): `rollback.sh`는 (a) 게이트 해제 (b) `hermes plugins disable hejo_app` (c) `hermes plugins enable hejo` (d) `plugins/hejo_app` 제거 (e) 서비스 해제 순서이고, `config.yaml` 전체 복원은 `--restore-config`일 때만 한다. 가짜 `launchctl`·`HERMES_BIN`·임시 홈으로 건조 시험(호출 순서 확인)만 했고 실제 호스트에서는 실행하지 않았다.
9. 5단계(패키징): `build-app.sh`가 `HEJO.app`(`Contents/MacOS/HejoApp`, `Info.plist`(`LSUIElement`, 번들 id 상수, macOS 14+), `Contents/Resources/HejoApp_HejoApp.bundle`)을 만들고 ad-hoc 서명한다. 리소스 번들 위치는 빌드가 만든 `resource_bundle_accessor.swift`가 `Bundle.main.resourceURL`(= `Contents/Resources`)을 먼저 찾는 것을 코드로 확인해 정했다. `make-zip.sh`가 zip과 sha256을 만든다. 검증(임시 사본, 저장소 밖): `plutil -lint` OK, `codesign --verify --deep --strict` 통과, `Bundle(url:)`로 번들·`Pet/spritesheet.webp` 로드, 앱을 `-hejo.connection.address http://127.0.0.1:1`로 실행(실제 Hermes·키체인에 닿지 않게)해 8초 뒤 프로세스 생존·펫 로딩 실패 로그 0건·종료 뒤 잔여 프로세스 없음. 공증과 GitHub Release 업로드는 하지 않았다. 맥북 설치 안내는 `scripts/package/README.md`.
10. 시험: C2 HejoCore 92개(주소 규칙·세션 만료·예시 42개 대조, `GateE2E`는 환경 변수가 없으면 건너뜀), C4 149개, C6 172개. mutation check는 이번 단계에서 하지 않았다(주소 규칙·세션 만료는 시험이 경계값을 literal로 고정, 어댑터는 게이트 미들웨어가 모든 요청을 401로 막는 가짜 앱에서 통과해야 하는 시험으로 고정).
11. `[미확인]`·`[미검증]`·사용자 확인: 실제 다른 Mac에서의 로그인·tailnet 접속(게이트 모드 활성화 후), 서명 비밀 고정 뒤 서버 재시작 시 세션 유지, 세션·갱신 쿠키 만료 후 앱의 로그인 화면 복귀(코드·시험은 있으나 실제 만료는 미관측), 맥북에서 Gatekeeper 첫 실행 동작, 키체인 허용 창, 기존 U1·U5. 프로세스 안 관리 호출로 바꾼 뒤 실제 호스트의 모델 목록 항목 수가 54(3단계 REST)에서 85로 달라졌다(원인 미확인: 라이브 카탈로그 차이 가능). 기존 Funnel 설정(443)에 대한 사용자 확인.
12. 허용 범위·실수 기록: (a) 구현 담당이 `check-private.sh` 실패(`ConnectionTargetTests`의 가짜 `user:pw@example.test` 입력)를 게이트하지 않는 명령 체인에서 놓쳐 `3fde22c`에 포함해 커밋했다. 기록은 다시 쓰지 않고 검사기에 예약 도메인 `example.test` 허용(RFC 2606, 가상 값)을 더해(`a93ecf8`) C5·C8이 통과한다. (b) 조사 중 `tailscale serve status`의 호스트 이름이 구현 담당·G 하위 에이전트 터미널에 한 번씩 보였다(저장소·보고서·로그에는 쓰지 않았다). (c) `.private-patterns`는 열람하지 않았고 파일이 없어 로컬 패턴은 적용되지 않았다(공개 푸시 전 사용자가 두고 C8 재실행). (d) 3단계의 두 건(`ls ~/.hermes/plugins`, 백업 스크립트 첫 판의 `plugins:` 블록 출력)은 위 3단계 절 12항 그대로다.
13. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`, 이 단계 최종 커밋(해시는 result). 설치본 `plugin/`은 `3d7edf9`와 같다.

---

## 6단계 (갈래 K·P·C·D·E·U): 버튼 동작 검증과 입력창 개선

1. 받은 설계: [handoff.md](handoff.md) 9절 6단계, 수락 기준 [controls.md](controls.md)(첫 표 T·G·C·H·I·P·M, 둘째 표 C5–C8·H6–H8·I9+·I4+, 프로젝트 작업 폴더 G3+·G6–G8). 기준은 4·5단계 통과 커밋 `0fc2383`. 위험도 일반, 증거 수준: 동작 시험 2, AX 스모크 3(권한이 있어 실행), 실제 화면 `[미검증]`. 속도 우선(사용자 지시): 갈래 6개를 선행 없이 동시에 시작했다.
2. 범위 확대(사용자 지시, 작업 중 두 번): (a) controls.md '정적 점검 결과'·'Conduit 참고 설계' 표 → 새 경로 4개(`PATCH /topics/{id}`, `GET /agents/{profile}`, `POST /deliveries/{id}/retry`, `POST /topics/{id}/agents/{profile}/compress`)와 C8·H6·H7·H8·I9+·I4+ (b) 프로젝트 작업 폴더(`workspace_path`, `GET /fs/complete`, G3+·G6·G7·G8). 7단계(설정 창 S1–S25)는 이 단계에 넣지 않았다. 7단계 갈래 S(`Settings/`)는 사용자 지시로 같은 시각에 시작해 완료했으나 **이 단계 커밋에 포함하지 않았고** 7단계 보고에서 다룬다.
3. 작업 방식(사실대로): K·P·C·D·E·U는 모두 하위 에이전트(claude-sonnet-5-5, 추론 high)가 구현했다. 구현 담당은 공통 명세(`../hejo-logs/stage6/SPEC.md`, 저장소 밖: 계약 추가분·HejoCore API 이름·예시 파일 이름·스키마 규칙을 하나로 고정)를 쓰고 갈래를 동시에 시작했으며, 범위 확대 두 번은 K·C·P를 재개하고 D에 추가 지시를 보냈다. 구현 담당이 직접 한 일: 문서 복사 커밋 3개, 공유 파일 `App/AppDelegate.swift`(메뉴 항목을 `MenuBarCommand`·`MenuBarRouter`로 연결, M1), 이 보고서, 통합 검사. 중간에 세션이 끊겨 하위 에이전트가 모두 중단 표시가 되었고 같은 컨텍스트로 재개했다. 하위 에이전트 자체 보고(시험 통과 수 등)는 구현 담당이 합친 트리에서 다시 돌려 확인했다(아래 6).
4. 갈래별 변경(커밋은 한 개로 합쳤다. 경로는 저장소 기준):
   - K: `docs/api-contract.md`, `scripts/check-examples.py`, `docs/api-examples/plugin/` 예시 44개(새 31개: 전송 옵션·첨부·중단·활동 이벤트·제목·직원 조회·재시도·압축·작업 폴더·`fs/complete`. 기존 13개 수정: Message 키 `activities`·`activities_truncated`, `health-ok` schema_version 2, `events.sse` 10번째 블록, Project `workspace_path`). 예시 153개. `events.sse`는 마지막 블록 뒤 빈 줄이 필요하다(SSE 파서가 버림). 검사기가 이를 확인하도록 했다.
   - P: `plugin/hejo_app/`(attachments·workspace 새 모듈, adapter·api·engine·events·service·store·views 등 13개 수정), `plugin/tests/`(새 시험 5개 파일 + 기존 6개 갱신). 시험 295개.
   - C: `apps/macos/HejoCore/Sources`(Resources·AgentModels·Statuses·ContractConstants·HejoEvent·EventReducers·PluginClient·HejoError, 새 `ActivityMerge.swift`), `Tests`(새 `ActivityAndAttachmentTests.swift`, ContractExampleTests·ModelAndReducerTests 갱신). 시험 127개.
   - D: `apps/macos/HejoApp/Sources/HejoApp/Terminal/`(입력창을 `NSTextView` 래퍼로 재작성, 작업 줄·사용 목록, 문맥 메뉴, `TerminalAction`, 새 Logic 11개·Views 2개·Model 1개), `Tests/HejoAppTests/Terminal/`(`ControlInventory*Tests` 3개, `ComposerLogicTests`, Support 2개).
   - E: `apps/macos/HejoApp/Sources/HejoApp/Pet/`(`PetAction`·`PetActionRunner` 새, P3 주제로 전송, 작업 말풍선에 활동 이름, 위치 초기화는 저장값 삭제), `Tests/HejoAppTests/Pet/PetActionTests` 외 2개.
   - U: `scripts/ui-smoke/`(run.sh, ax-helper.swift, seed.py, checklist.md, README.md).
   - 구현 담당: `App/AppDelegate.swift`.
5. 계약 추가 요약: 전송 본문 `client_message_id`(24시간 멱등)·`attachments`·`mode`(queue/steer), 첨부 업로드(16 MiB, 이미지 10·전체 20, 7일 정리, 권한 600), 중단(`interrupt`), 이벤트 `message.activity`(10번째, 보관·재생)와 `Message.activities`(최대 50), 새 경로 4개(제목 바꾸기·직원 조회·전달 재시도·압축), 작업 폴더(`Project.workspace_path`, 기본 `~/HEJO/<이름>`, 홈 아래만, `GET /fs/complete`, `session.create {cwd}`·`session.cwd.set`·Hermes `projects_db` 등록), 오류 코드 8개(`attachment_not_found`·`attachment_too_large`·`too_many_attachments`·`delivery_not_found`·`delivery_not_retryable`·`agent_busy`·`invalid_workspace`·`workspace_in_use`), `topic.updated` reason `renamed`, `recipient_rule` `retry`. DB 스키마는 1→2(제자리 이전, 데이터·`db_epoch` 보존, 기존 프로젝트는 기본 폴더 생성).
6. 검사 결과(커밋 전 C1–C7, 7단계 파일을 뺀 복사본 `/tmp`에서 실행, 로그 `../hejo-logs/stage6/pre-commit/`): C1·C2(HejoCore 127개)·C3·C4(295개)·C5(401개 파일)·C6(HejoApp 268개)·C7(153개 예시) 모두 종료 0. 커밋 뒤 C1–C8은 result에 적는다(`../hejo-logs/stage6/post-commit/`).
7. controls.md ID → 동작 시험(요청·화면 상태 단정). `ControlInventoryTests`는 controls.md에서 ID를 읽어 동작 매핑과 시험 함수가 없으면 실패한다(S* 제외, 7단계). D 시험은 `Tests/HejoAppTests/Terminal/ControlInventory*Tests.swift`, P 시험은 `Tests/HejoAppTests/Pet/PetActionTests.swift`.

   | ID | 시험 |
   | --- | --- |
   | T1 | `t1_attentionJumpFollowsPendingOrderAndWraps`, `t1_attentionJumpWithNothingPendingStaysPut` |
   | T2 | `t2_closeCallsCloseHandlerAndKeepsState` |
   | T3 | `t3_reconnectRefetchesStatusAndListsAndDistinguishesFailures` |
   | T4 | `t4_changeAddressValidatesSavesAndProbesStatus` |
   | T5 | `t5_loginPostsCredentialsAndLoadsListsOrShowsRejection` |
   | G1 | `g1_selectProjectRequestsTopicsFirstPage` |
   | G2 | `g2_nearEndRequestsNextPageExactlyOnce` |
   | G3 | `g3_createProjectPostsNameAppendsAndSelects` |
   | G3+ | `g3plus_emptyFolderShowsDefaultPreviewAndOmitsWorkspacePath`, `g3plus_folderAutocompleteAndWorkspaceErrors` |
   | G4 | `g4_searchFiltersLoadedListWithoutRequestsAndResetsOnClose` |
   | G5 | `g5_retryRefetchesOnlyTheFailedPageKeepingVisibleItems` |
   | G6 | `g6_revealInFinderOnlyWhenServerIsLocal` |
   | G7 | `g7_copyWorkspacePathPutsServerPathOnClipboard` |
   | G8 | `g8_changeWorkspacePatchesPathAndShowsBusyAndInvalidMessages` |
   | C1 | `c1_hireLoadsTemplatesPostsAndAddsCrewCard` |
   | C2 | `c2_filterRequestsFirstPageWithFilterAndShowsCounts` |
   | C3 | `c3_selectTopicRequestsMessagesSettingsAndContext`, `c3_topicListPagesOnceAndRetriesOnlyFailedPage` |
   | C4 | `c4_createTopicPostsTitleAndSelectsNewTopicOnTop` |
   | C5 | `c5_crewMenuAssignsClearsAndRemovesWithBusyMessage` |
   | C6 | `c6_projectMenuRenamesAndDeletesAfterConfirmation` |
   | C7 | `c7_topicMenuArchivesAndRenames` |
   | C8 | `c8_crewCardClickShowsAgentInfo` |
   | H1 | `h1_approvalChoicesPostRespondClosesCardAndStampsCleared` |
   | H2 | `h2_questionAnswersCoverEveryQidAndJoinMultiSelect` |
   | H3 | `h3_scrollUpRequestsOlderPageOnceAndPrepends`, `h3_retryMessagesRefetchesOnlyTheFailedOlderPage` |
   | H4 | `h4_workLineFollowsActivityEventsAndStopsOnlyThatAgent`, `h4_activitiesAreCappedAtFiftyOldestDropped` |
   | H5 | `h5_usageListSummarizesExpandsAndSurvivesReopen` |
   | H6 | `h6_copyMessagePutsTextOnClipboardWithoutRequests` |
   | H7 | `h7_retryFailedDeliveryPostsRetryOnceAndKeepsOldReply` |
   | H8 | `h8_undoRequestSendsFixedTextToThatAgent` |
   | I1 | `i1_enterSendsShiftEnterNewlineCommandReturnSendsAndComposingNeverSends`, `i1_retryReusesClientMessageIDAndEditChangesIt` |
   | I2 | `i2_mentionAutocompleteInsertsTokenAndSendsTo` |
   | I3 | `i3_sendButtonPostsSameRequestShapeAsEnter` |
   | I4 · I4+ | `i4_stopRequestsInterruptKeepsDraft`, `i4plus_stopRequestedNoticeStaysUntilCancelledEvent` |
   | I5 | `i5_sendWhileRunningQueuesByDefaultAndOptionReturnSteers` |
   | I6 | `i6_chipShortcutsPutPartialSettingsAndShowUnapplied` |
   | I7 | `i7_attachUploadsChipsBlockSendWhileUploadingAndEnforceLimits`, `i7_failedUploadBlocksSendUntilRemoved` |
   | I8 | `i8_historyBrowsesSentMessagesFromMemory` |
   | I9 · I9+ | `i9_contextPopoverShowsUsageOrUnknown`, `i9plus_compressRequestsAndRefreshesUsageButNotWhileRunning` |
   | I10 | `i10_draftsAreKeptPerTopicInMemoryOnly` |
   | P1 | `p1_clickTogglesTerminal`, `p1_threeFingerTapTogglesTerminalWhenOn`, `p1_threeFingerTapOffIsSilentButClickStillWorks` 외 |
   | P2 | `p2_approvalButtonsPostChoice`, `p2_denyPostsDeny`, `p2_sameRequestAsTerminalCardH1`, `p2_alreadyResolvedRemovesItem` 외 |
   | P3 | `p3_replySendsToBubbleTopic`, `p3_retryKeepsClientMessageIDUntilSuccess`, `p3_withoutClientNeverSendsToAnotherTopic` 외 |
   | P4 | `p4_bubbleChecksSaveThenApplyImmediately`, `p4_previewButtonsStartTheirPreviews`, `p4_resetPositionRestoresDefault` 외 |
   | M1 | `m1_menuBarItemsRouteToTheirActionsAndToggleFlips` (메뉴 항목·동작 연결은 `MenuBarCommand`·`MenuBarRouter`, 실제 `AppDelegate`가 사용) |

8. AX 스모크(`scripts/ui-smoke/run.sh`, 증거 수준 3): 구현 담당이 이 Mac에서 직접 실행했다(손쉬운 사용 권한 확인됨, 종료 코드 0, 로그 `../hejo-logs/stage6/ui-smoke.log`). 시험 대시보드(임시 `HERMES_HOME`·시험 전용 계정·게이트 강제)에 `HEJO.app`을 붙여 **PASS 15 / FAIL 0 / SKIP 0**: G1, C2, C3, T1, H1, C4, G3, C1, I1, I3, I2, I6, H4, I4, M1을 실제로 누르고 플러그인 DB·이벤트로 확인했다. 정리 확인(앱·대시보드 프로세스·임시 폴더·포트·시험 키체인 항목 없음). 한계: (a) GATES 프로젝트 박스와 출발 안내판 주제 행은 `AXPress` 동작이 없어 좌표 클릭(실제 마우스 클릭)으로 대신했다(프로젝트 박스 3회, 주제 행 8회). 화면 쪽에 접근성 동작을 더하면 좋다. (b) 시험 대시보드에는 실제 Hermes 턴이 없어 H1은 `approval.resolved` 기록까지, H4·I4는 시드한 진행 중 전달이 `failed(interrupted)`로 닫히는 것까지만 확인했고 작업 줄의 도구·스킬 문구는 확인하지 못했다. (c) I6의 모델 칩·⌘/ 단축키, Shift+Enter, ⌘↩, 한글 IME, 펫 항목은 AX 범위 밖이라 수동 확인이다. (d) 이 실행의 앱 빌드에는 같은 작업 트리의 7단계 `Settings/` 소스가 컴파일에 들어갔으나 아직 연결되지 않아 동작에는 영향이 없다.
9. 채택·제외 기능: 채택은 handoff 6단계 표 그대로(Enter·Shift+Enter·⌘↩·IME 조합 중 전송 금지, @ 자동완성, 보내기↔정지·Esc, 기본 대기·⌥↩ 끼워 넣기, `client_message_id`, 첨부, 칩 단축키, ↑ 히스토리, 주제별 초안(메모리만), 컨텍스트 팝오버와 압축). 제외: 음성·마이크(자리 표시도 삭제), `/` 명령, `@` 경로 멘션, redirect·`/btw`, 큐 편집, 초안 디스크 저장.
10. 실제 Hermes와 계약이 다른 점·`[미확인]`(P 보고, `tui_gateway` 소스 읽기로 확인): (a) `steer`는 진행 중 세션에 `prompt.submit`을 보내고, 결과는 Hermes `display.busy_input_mode` 설정(기본 `interrupt`)에 달려 있다. 호출마다 순수 끼워 넣기를 강제하는 인자가 없고 전역 설정은 바꾸지 않았다. 이 호스트 설정이 `steer`가 아니면 현재 턴 수정이 아닐 수 있다 `[미확인, 실측 필요]`. (b) 파일 첨부는 `file.attach`가 돌려주는 `ref_text`(`@file:…`)를 프롬프트 앞에 붙여야 직원이 읽는다(어댑터가 처리, 계약에는 상세 없음). (c) 도구 결과 오류 판정 전용 필드가 없어 `error`·`result.error`·`success=false`·`status=error`를 실패로 본다. (d) `session.compress`는 `compressed` 상태일 때만 사용량을 읽고 `aborted`·`lock_held`는 사용량 없음으로 돌려준다. (e) Hermes 프로젝트 등록(`hermes_cli.projects_db`)은 가짜 모듈 시험으로만 확인했다 `[미검증]`. (f) 모델 목록 54→85 변화 원인은 여전히 미확인.
11. 시험 한계·위험: (a) 한글 IME·Shift+Enter·⌘↩·드래그·파일 선택·단축키는 순수 함수와 모의로 시험했고 실제 `NSTextView` 입력은 사람이 확인해야 한다(특히 IME 확정 Enter 뒤 남는 줄바꿈 방어는 실제 한글 IME 미확인). (b) 시험 대시보드에는 실제 Hermes 턴이 없어 AX 스모크의 H1·H4·I4는 이벤트·DB 기록까지만 보고, 작업 줄의 실제 도구·스킬 문구는 보지 못했다. (c) 첫 전체 시험 때 한 번 `test_ac5_delivery`의 맥락 붙이기 시험이 시점 문제로 어긋났으나 재현되지 않았다(P 보고). (d) 가짜 경로 형식: 검사기 `home-path` 규칙 때문에 예시·시험은 `/srv/example-home/…`를 쓴다.
12. 허용 범위·실수 기록: (a) 이 단계 초반 하위 에이전트 6개를 시작한 뒤 세션이 끊겨 모두 중단 표시가 되었으나 작업 트리 변경은 유지되었고 같은 에이전트를 재개했다(재개 뒤 보고만 인정). (b) `check-private.sh`가 하위 에이전트 시험 파일 두 곳의 가짜 경로 형식에 걸렸고(커밋 전) 각 갈래가 고쳐서 통과한다. 커밋에는 걸린 값이 없다. (c) `~/.hermes`는 P가 `hermes-agent/` 소스를 읽기만 했다(P 보고). 실제 `~/HEJO`에는 시험이 폴더를 만들지 않도록 시험 HOME을 임시로 격리했다(`test_tests_run_with_an_isolated_home`). 실제 호스트에는 아래 13에서 설치본만 갱신한다.
13. 설치본 갱신·실제 호스트: 코드 커밋 `c3c90d2cd2ff1e1238a0e609c45ad310fa456c3f`의 `plugin/`을 `scripts/hermes/install.sh`로 실제 호스트 `$HERMES_HOME/plugins/hejo_app/`에 복사하고 `service.sh install`로 웹앱 서비스를 다시 등록했다(첫 시도는 `bootout` 직후 `bootstrap`이 입출력 오류로 실패해 서비스가 잠시 내려가 있었고, 같은 명령을 한 번 더 실행해 올라왔다). 이전에 DB를 `.backup`으로 백업했다(권한 600, 저장소 밖 백업 폴더의 `stage6/`). 결과: 루프백 `/api/status` 0.21.5·`auth_required` false, `/api/plugins/hejo_app/health` 200(`schema_version` 2), 실제 플러그인 DB가 스키마 1→2로 제자리 이전됨(프로젝트 1개 유지, 새 표 `attachments`·`message_activities`·`client_messages` 생성, 기존 프로젝트의 `workspace_path` 채워짐과 `~/HEJO` 아래 폴더 생성 확인). 다른 서비스 PID(`io.github.hermes-hejo.hub`·`admin`, `ai.hermes.gateway`)는 전후 같다(웹앱 `app.hejo.hermes-web`만 새 PID). R2: 설치 전후 Hermes 환경 패키지 목록 118개 동일. 게이트 모드는 계속 꺼져 있다(미적용, 4단계와 같음). 실제 호스트의 새 경로(첨부·중단·재시도·압축·`fs/complete`)를 앱으로 호출해 보는 일은 사용자 확인 목록에 있다.
   - 홈 폴더 부작용(구현 담당·하위 에이전트의 실수): 시험 대시보드를 쓰는 AX 스모크와 일부 시험이 **실제 홈의 `~/HEJO`**에 `proj-a`·`proj-b`·`smoke-*` 빈 폴더 11개를 만들었다(작업 폴더 기본값이 실제 홈이기 때문). 모두 비어 있고 이 단계 시험이 만든 것임을 확인해 `rmdir`로 지웠다. 남은 것은 실제 프로젝트의 폴더 하나뿐이다. `scripts/ui-smoke/run.sh`가 임시 `HOME`을 쓰도록 고치는 일은 다음 작업으로 남긴다.
14. 사용자 확인 목록: 한글 IME 입력(조합 중 Enter), Shift+Enter 줄바꿈, ⌘↩, 붙여넣기·끌어 놓기·파일 선택, 이미지 첨부 후 실제 직원 답, 진행 중 보내기(대기/끼워 넣기) 동작, 작업 줄에 실제 도구·스킬 이름이 뜨는지, 정지 버튼, 직원 카드 문맥 메뉴·프로젝트 문맥 메뉴·탑승권 메뉴, Finder에서 보기(같은 Mac일 때만), 새 프로젝트 기본 폴더 `~/HEJO/<이름>` 생성, 다른 폴더 지정, 기존 프로젝트의 폴더 이행, 펫 말풍선 바로 답하기(다른 주제), 메뉴 막대 항목, 맥북 Gatekeeper 첫 실행.
15. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`, 이 단계 최종 커밋(해시는 result). `Settings/`(7단계)는 이 커밋에 없다.

---

## 7단계 (갈래 K·P·C·D·E·S·U): 설정 창

1. 받은 설계: [handoff.md](handoff.md) 9절 7단계, 수락 기준 [controls.md](controls.md) '설정 창' 표 S1–S25. 사용자 결정: 목업 금지, 모든 설정은 실제로 동작하고 시험으로 효과를 단정. 속도 우선(사용자 지시)으로 갈래 S는 6단계 작업 중 먼저 시작했고(6단계 커밋 `0b48245`에는 넣지 않음), 나머지 갈래는 6단계 result 직후 선행 없이 동시에 시작했다. 기준은 6단계 통과 커밋 `0b48245720a38f1c5b18e2db2616f89377f70728`.
2. 작업 방식(사실대로): K·P·C·D·E·S·U 모두 하위 에이전트(claude-sonnet-5-5, 추론 high). 구현 담당이 직접 한 일: 공통 명세(`../hejo-logs/stage6/SPEC.md` 12절) 작성, 갈래 시작·재개·조정(K 후속 수정 지시, S 타입 이름 충돌 정리 지시, D 시험 흔들림 수정 지시), 공유 파일 `App/` 연결(`App/SettingsAdapters.swift`·`App/AppDelegate.swift`)과 그에 필요한 `TerminalModel` 훅 한 곳(`onEvent`·`connectedStatus`, D 담당 파일에 구현 담당이 추가), App 어댑터 시험, 통합 검사, 이 보고서. 사용량 한도(5시간)로 E·U가 한 번 중단됐다가 재개됐다. 하위 에이전트 자체 보고 수치는 합친 트리에서 구현 담당이 다시 돌려 확인했다(6).
3. 갈래별 변경(경로는 저장소 기준):
   - K: `docs/api-contract.md`(경로 표 41행, 2절 HermesAdmin 확장, 5절 AgentSummary·AgentConfig·WorkspaceSettings, 6절 규칙, 12절 `confirmation_required`, reason `unarchived`), `scripts/check-examples.py`(`check_stage7_shapes`), 새 예시 17개와 6단계 예시 1개(`agents-get-not-found.json` details를 복수형으로 통일). 예시 170개.
   - P: `plugin/hejo_app/`(runner·adapter·service·api·workspace·constants·errors·announce), `plugin/tests/`(`test_stage7_settings.py` 55개 외). 시험 350개.
   - C: `apps/macos/HejoCore/`(새 `AgentConfigModels.swift`, PluginClient·HejoError·Statuses·ContractConstants·EventReducers, 새 `AgentConfigTests.swift`, ErrorMappingTests·ContractExampleTests). 시험 152개.
   - D: `apps/macos/HejoApp/.../Terminal/`(설정을 읽어 입력창 보내기 키·기본 mode·도구 표시·메시지 버튼·동작 줄이기가 실제로 바뀜, 새 `ComposerSendHints`·`MessageButtonRules`·`MotionEnvironment`), `Tests/.../Terminal/ChatSettingsEffectTests.swift`(21개), 시험 하니스 대기 시간(5→20초)과 시간 초과 시 즉시 실패 기록.
   - E: 옛 `Pet/Window/PetSettingsWindow.swift` **삭제**, `PetController`(`onOpenSettings`·`makeSettingsModel`·`showNotice`), `PetBubbleNotice`(알림 말풍선), Pet 시험 갱신(`PetActionTests`·`PetBubbleNoticeTests`·`PetSettingsTests`).
   - S: `apps/macos/HejoApp/Sources/HejoApp/Settings/`(모델 9·로직 4·서비스 2·화면 5·창 1), `Tests/HejoAppTests/Settings/`(`SettingsEffectTests`·`SettingsSupportTests`·`SettingsTestSupport`). 시스템 기능은 프로토콜 뒤(`LoginItemControlling`·`GlobalHotKeyControlling`·`NotificationControlling`·`AppearanceApplying`·`StatusItemControlling`·클립보드·Finder·확인창)에 두고 시험은 호출 기록으로 효과를 단정.
   - U: `scripts/ui-smoke/`(AX 스모크를 임시 HOME으로 격리, 설정 창 항목 추가).
   - 구현 담당: `App/SettingsAdapters.swift`(`PluginSettingsAPI`가 `SettingsServerAPI`를 HejoCore `PluginClient`로 구현, 모델·추론의 되돌림은 `SettingsValueChange`→HejoCore 겹 옵셔널로 변환, `TerminalConnectionSwitcher`), `App/AppDelegate.swift`(설정 창 환경 구성, 상태 막대 메뉴에 `MenuBarCommand` 항목과 '설정…' 항목, 연결된 서버 이벤트를 `NotificationDispatcher`로, 시작 때 저장된 설정 적용), `Terminal/Model/TerminalModel.swift`(`onEvent`·`connectedStatus`), `Tests/HejoAppTests/App/AppAdaptersTests.swift`(3개).
4. 새 계약(7단계): `GET /agents`, `GET|PUT /agents/{profile}/config`(모델은 Hermes `POST /api/model/set`, 승인·추론은 `PUT /api/config?profile=`, 쓴 뒤 다시 읽어 응답, 확인 요구는 409 `confirmation_required`와 `confirm: true` 재전송), `PUT /agents/{profile}/toolsets|skills/{name}`, `GET|PUT /settings {workspace_root}`, `POST /topics/{id}/unarchive`(reason `unarchived`). 새 오류 코드 `confirmation_required`.
5. controls.md S1–S25 → 시험(`SettingsEffectTests`, 이름 머리말이 ID이고 `coverage` 시험이 S1–S25 전체와 controls.md의 S 행 집합을 단정): S1 `S1_launchAtLoginRegistersAndUnregisters`, S2 `S2_menuBarIconCreatesAndRemovesStatusItem`, S3 `S3_globalHotKeyRegistersTogglesAndReportsConflict`, S4 `S4_themeAppliesAppearance`, S5 `S5_reduceMotionStopsAnimations`(+D `ChatSettingsEffectTests`의 동작 줄이기 시험), S6 `S6_switchingServerReconnectsAndRereadsStatus`, S7 `S7_statusShowsValuesAndRefreshRequestsAgain`, S8 `S8_logoutDeletesKeychainEntryAndDisconnects`, S9 `S9_addValidatesAddressAndRemoveDeletesKeychainEntry`, S10 `S10_permissionRequestsThenOpensSystemSettingsWhenDenied`, S11 `S11_perKindToggleDecidesWhetherEventPosts`, S12 `S12_displayModeAndSoundChangePostingPath`, S13 `S13_sendKeyChangesComposerKeyHandling`(+D 시험), S14 `S14_defaultSendModeChangesSendMode`(+D), S15 `S15_toolDisplayChangesWorkLineAndUsageList`(+D), S16 `S16_messageButtonsVisibility`(+D), S17 `S17_petTabUsesSameKeysAndActionRunner`(+E `p4_settingsTab…`), S18 `S18_defaultModelUpdatesViaPutAndConfirmsExpensive`, S19 `S19_defaultReasoningUpdatesProfileConfig`, S20 `S20_toolsetAndSkillTogglesPersistOnServer`, S21 `S21_approvalModeChangesAndOffAsksConfirmation`, S22 `S22_approvalTimeoutValidatesRangeAndUpdates`, S23 `S23_workspaceRootValidatesHomeAndPersists`, S24 `S24_archivedTopicsListAndRestore`, S25 `S25_aboutValuesLogFolderAndRedactedDiagnostics`. 서버 쪽 S18–S24는 모의 서버에 나간 요청과 다시 읽은 값으로 단정하고, 플러그인 쪽은 `plugin/tests/test_stage7_settings.py`(FakeHermes)가 요청이 Hermes에 나가는지·다시 읽은 값이 응답에 반영되는지·확인 흐름을 단정한다.
6. 검사 결과(커밋 전 C1–C7, 합친 작업 트리, 로그 `../hejo-logs/stage7/pre-commit/`): C1·C3 빌드 종료 0, C2 HejoCore 152개, C4 플러그인 350개, C5 개인정보 검사 451개 파일, C6 HejoApp 322개, C7 예시 170개 모두 종료 0. D는 흔들리던 ControlInventory 시험(부하 때 5초 대기 실패)의 대기를 20초로 늘리고 시간 초과를 즉시 실패로 기록하게 했으며 같은 하위 에이전트 보고로 전체 3회 연속 통과했다. 커밋 뒤 C1–C8은 result에 적는다(`../hejo-logs/stage7/post-commit/`).
7. 실제 Hermes와 계약이 다른 점(P 보고, `~/.hermes/hermes-agent/` 소스 읽기): (a) `GET /api/config`는 모델을 문자열로 납작하게 만들어 제공자가 사라져 모델은 `GET /api/model/auxiliary?profile=`의 `main`에서 읽는다. (b) 비싼 모델 확인은 HTTP 409가 아니라 200 `{ok:false, confirm_required, confirm_message}`로 오고 어댑터가 `HermesConfirmationRequired`로 바꾼다. (c) `PUT /api/config`에는 키 삭제가 없어 '기본으로 되돌리기'는 빈 문자열을 쓰며 `model: ""`는 디스크 `model` 섹션 전체를 덮어쓰는 **파괴적 동작**이다(앱은 확인 뒤에만 보내야 한다). (d) 추론이 꺼져 있으면 GET이 `"none"`을 주지만 PUT은 받지 않는다. (e) `POST /api/skills/toggle`은 이름을 검증하지 않아 플러그인이 먼저 확인한다. 이 항목들은 FakeHermes 시험과 소스 읽기로만 확인했고 **실제 Hermes에 쓰기 호출은 하지 않았다(`[미검증]`)**.
8. AX 스모크(설정 창 항목 포함): 구현 담당이 합친 트리(설정 창 연결 포함)에서 직접 실행했다(손쉬운 사용 권한 확인됨, 종료 코드 0, 로그 `../hejo-logs/stage7/ui-smoke.log`): **PASS 27 / FAIL 0 / SKIP 0**. 6단계 15개(G1·C2·C3·T1·H1·C4·G3·C1·I1·I3·I2·I6·H4·I4·M1)에 설정 창 항목을 더했다: S1(표시만 확인, 로그인 항목 등록은 시스템 항목을 남겨 누르지 않음)·S4·S5·S6(서버 목록 표시만)·S7·S9·S13·S14·S15·S16·S17·S23과 M1(메뉴 '펫 설정…'이 'HEJO 설정' 창을 엶). 설정 값은 `defaults`와 화면 값(도움말·버튼 수)으로, S23은 서버의 `workspace_root`·폴더 생성·새 프로젝트 경로·홈 밖 거절로 확인했다. **시험 격리 수정(6단계에서 실제 `~/HEJO`에 폴더를 만든 문제)**: 대시보드(플러그인·Hermes)를 임시 `HOME`으로 실행하고 종료 때 지우며, 실행 전후 실제 `~/HEJO`의 이름을 비교해 새 폴더가 있으면 실패로 본다. 이번 실행에서 새 폴더 없음을 확인했다(`hejo-measure` 하나 그대로). 정리 확인: 앱·대시보드 프로세스·임시 폴더·포트·시험 키체인 항목 없음. 한계: 좌표 클릭으로 대신한 요소는 6단계와 같다(프로젝트 박스 3회·주제 행 11회, `AXPress` 동작 없음). S2·S3·S8·S10–S12·S18–S22·S24·S25는 시스템 대화상자·실제 Hermes 쓰기가 필요해 `scripts/ui-smoke/checklist.md`의 수동 목록이다. 실제 키 입력(Enter·⌘↩)·색·애니메이션·작업 줄 도구 표시는 수동 확인이다. 이전 실행 하나는 설정 창이 연결되기 전 빌드라 설정 항목 13개가 SKIP이었다(U 보고, 연결 뒤 27 PASS).
9. `[미확인]`·`[미검증]`·사용자 확인: 로그인 항목·전역 단축키·알림 권한 창·알림 게시·상태 막대 실제 구현은 시험에서 실행하지 않았다(프로토콜 모의로만). 설정 창이 실제로 뜨는지, 테마·동작 줄이기가 화면에 반영되는지, 직원 탭에서 실제 Hermes 모델·승인 설정을 바꿔 보기(실제 관리자 프로필에는 하지 않았다), 알림이 펫 말풍선·시스템 알림으로 나오는지, 서버 추가·전환·로그아웃의 실제 동작. D가 6단계에 없던 '복사' 버튼을 끝난 메시지 아래에 추가했다(S16 '메시지 버튼' 때문, 없애려면 알려 달라). P의 `set_model`은 계약 6절에 없는 사전 검사(`/models` 목록에 있는지)를 한다.
10. 허용 범위·실수 기록: (a) 설정 창 이름 충돌: C가 HejoCore에 `AgentConfig` 등을 더하자 S의 앱 쪽 타입과 겹쳐 작업 트리 `swift test`가 한동안 컴파일되지 않았고 S가 `Settings` 접두로 정리했다. (b) K가 6단계 예시 `agents-get-not-found.json`을 7단계에서 수정했다(details 복수형 통일). 6단계 커밋의 파일이지만 내용 규칙을 맞추는 변경이다. (c) `~/.hermes`는 P가 `hermes-agent/` 소스를 읽기만 했고, 실제 호스트 설정은 바꾸지 않았다(설치본 갱신 제외, 13).
11. 설치본 갱신·실제 호스트: 코드 커밋 `b1cc5a9b32e55c40863496f70b532148a39a5a77`의 `plugin/`을 `scripts/hermes/install.sh`로 실제 호스트 `$HERMES_HOME/plugins/hejo_app/`에 복사하고 `service.sh install`로 웹앱 서비스를 다시 등록했다(6단계와 같이 첫 시도는 `bootout` 직후 `bootstrap`이 입출력 오류로 실패해 서비스가 잠시 내려갔고, 같은 명령을 한 번 더 실행해 올라왔다. 이 재등록 경합은 `service.sh`가 `bootout` 완료를 기다리지 않아서이며 다음 작업으로 남긴다). 이전에 DB를 `.backup`으로 백업했다(권한 600, 저장소 밖 백업 폴더 `stage7/`, 7단계는 스키마 변경 없음). 결과: 루프백 `/api/status` 0.21.5·`auth_required` false, `/api/plugins/hejo_app/health` 200(`schema_version` 2), 새 경로 **읽기만** 확인: `GET /agents` 200(직원 7명, 키 `profile`·`display_name`·`role`), `GET /settings` 200(`workspace_root`), `GET /agents/<첫 프로필>/config` 200(승인 `smart`·300초, 툴셋 32·스킬 59). 쓰기 호출(모델·승인·툴셋 변경, `PUT /settings`, 보관 해제)은 실제 호스트에 하지 않았다(`[미검증]`). 다른 서비스 PID(`hub`·`admin`·`gateway`)는 전후 같고 웹앱만 새 PID. 의존성 목록은 전후 차이 없음. 게이트 모드는 계속 꺼져 있다. 시험이 실제 `~/HEJO`에 만든 폴더는 없다(`hejo-measure` 하나 그대로).
12. 사용자 확인 목록: 설정 창 열기(메뉴 막대 '설정…', 펫 우클릭·메뉴 막대 '펫 설정…'), 일반 탭(로그인 시 열기·메뉴 막대 아이콘 숨기기·전역 단축키·테마·동작 줄이기), 연결 탭(서버 목록·전환·로그아웃·추가·삭제), 알림 탭(권한 창·종류별·펫 말풍선/시스템), 채팅 탭(보내기 키·기본 대기/끼워 넣기·도구 표시·메시지 버튼), 직원·안전 탭(모델·추론·툴셋·스킬·승인 모드 off 확인·시간 제한), 프로젝트 탭(기본 폴더·보관 주제 복원), 정보 탭(진단 복사에 주소·계정·토큰·경로 없음 확인).
13. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`, 이 단계 최종 커밋(해시는 result).

---

## 8단계 (갈래 K·P·S·D·G·U): 7단계 결함 수정과 마무리 보완

1. 받은 설계: [handoff.md](handoff.md) 9절 8단계, [verdict.md](verdict.md) '7단계 판정'의 B1·F2·F3·F4·G1·R7. 기준은 7단계 통과 커밋 `3ce978826067de4b696ff0b22fb8fe9a9358875d`. 금지(지시): `hejo-test-1` 밖 프로필 쓰기, Hermes 전역 설정 변경, 게이트 활성화, 실제 `~/HEJO`에 시험 폴더, git push.
2. 작업 방식(사실대로): K·P·S·D·G·U 모두 하위 에이전트(claude-sonnet-5-5, 추론 high, 선행 없이 동시에 시작). 구현 담당이 직접 한 일: 공통 명세(`../hejo-logs/stage6/SPEC.md` 13절) 작성, HejoCore의 모델 null 경로 제거와 시험 갱신, `App/SettingsAdapters.swift`·`AppAdaptersTests` 수정, 통합 검사, 실제 호스트 설치·R7·F3·F4 실행, `SteerBehavior` 확정, `scripts/ui-smoke/run.sh`의 S14 문구 갱신, 이 보고서.
3. B1(차단) 수정:
   - 계약: `PUT /agents/{p}/config`의 `model: null`은 `400 invalid_value`(`details.field=model`). 직원(프로필)의 모델 설정 자체가 기본값이라 되돌릴 대상이 없다. `model: ""`는 Hermes가 `model` 섹션 전체를 덮어쓰는 결함이라 금지로 기록(소스 확인).
   - 플러그인: `model: null` 거절(Hermes 호출 전), 어댑터 `update_config`는 패치에 최상위 `model` 키가 있으면 `PUT /api/config` 전에 예외를 내 **구조적으로** 막는다. 가짜 Hermes가 `model` 키를 받으면 시험이 실패하며, 모든 경로(모델 변경·확인 흐름·추론·승인)에서 받은 `PUT /api/config` 본문에 `model`이 없음을 단정하는 시험이 있다.
   - 앱: 직원 탭에서 모델 '되돌리기' 제거(안내 문구로 대체), `SettingsAgentConfigUpdate.model`을 `AgentModelRef?`로 바꿔 null을 보내는 경로를 타입에서 없앴고, HejoCore `AgentConfigUpdate.model`도 `ModelRef?`로(구현 담당, `clearModel` 삭제).
   - 추론: 소스 확인(`resolve_reasoning_config`·`parse_reasoning_effort`·`_deep_merge`)으로 빈 문자열이 기본으로 받아들여지고 `agent` 섹션의 다른 키가 유지됨을 확인해 **`null` 허용**(`agent.reasoning_effort: ""` 전송), `none`(추론 끔)은 PUT도 받음, 빈 문자열을 직접 보내면 400. 한계: Hermes는 모델별 `agent.reasoning_overrides`를 전역 값보다 먼저 적용하므로 `null` 뒤에도 실제 추론이 모델별 값을 따를 수 있다.
4. R7 실제 호스트 쓰기 E2E(`scripts/hermes/e2e-settings.sh --real`, 로그 `../hejo-logs/stage8/e2e-settings-real.log`): 대상은 `hejo-test-1` 하나. 승인 모드·승인 시간 제한·추론·툴셋 하나·스킬 하나를 쓰고 다시 읽어 일치를 단정했고(통과 22줄, 불일치·실패 0줄), 모델은 읽기만 했으며(원래와 같음), 원래 값으로 복원한 뒤 다시 읽어 전체 일치를 단정했다. 다른 프로필 7개와 전역 설정 파일의 sha256 앞 12자리가 전후 모두 일치(값·경로는 로그에 없음). 시험 대시보드 모드(임시 HOME·HERMES_HOME)도 통과(G 보고: 통과 26건). **발견·조치**: 값은 복원됐지만 Hermes가 쓰면서 `hejo-test-1`의 `config.yaml`에 기본값 키(`approvals`, `known_builtin_toolsets`, `known_plugin_toolsets`, `platform_toolsets.cli`, `skills.disabled`)를 명시적으로 남겼다(키 경로 비교, 값은 출력 안 함). 실행 전 구현 담당이 만든 백업(권한 600, 저장소 밖 백업 폴더 `stage8/`)에서 이 파일 하나를 되돌려 sha256 앞 12자리가 실행 전과 같음(`774985ce7b04`)을 확인했고, 플러그인 `GET /agents/hejo-test-1/config`가 원래 값(승인 smart·300초, 추론 medium, 툴셋 30·켜짐 21, 스킬 59·켜짐 59)을 돌려줌을 확인했다. 이 직접 복원은 `~/.hermes/profiles/hejo-test-1/`(지시된 대상 프로필) 하나에만 했다.
5. F3 steer 실측(`scripts/hermes/measure-steer.sh --real`, 로그 `../hejo-logs/stage8/measure-steer-real.log`): 이 호스트 `display.busy_input_mode`는 **`steer`**(읽기만 함, 바꾸지 않음). `hejo-test-1`이 속한 기존 프로젝트 1개에 시험 주제를 만들고 메시지 2개(A는 `queue`, 진행 중 B는 `steer`)만 보낸 뒤 시험 주제를 보관했다(모델 호출 2턴). 결과 **`.unknown`**: B 전달은 A의 답에 붙었지만 A의 답이 B의 요청을 반영하지 않고 끝났다(Hermes 안에서 대기됐거나 무시됐을 수 있음, 한 번의 실측). 따라서 끼워 넣기를 보장한다고 말하지 않는다: `SteerBehavior.current = .unknown`으로 확정하고 문구를 '끼워 넣기를 시도 · 현재 답에 반영되지 않을 수 있어요'로 했다(보내기 버튼 도움말, 전달 상태 줄, 설정 창 S14 '끼워 넣기 시도'와 안내 문구). `.interrupts` 문구는 이 호스트 설정과 맞지 않아 쓰지 않는다. `[미확인]`: 더 긴 턴·여러 번 반복에서의 동작.
6. F4 `projects_db` 등록(`scripts/hermes/check-projects-db.sh`, 읽기 전용): 실제 호스트에서 등록됨 **0개/1개**(프로필 DB가 아직 없음). 원인: 기존 프로젝트의 작업 폴더는 6단계 스키마 이행 때 만들어졌지만 **이행 시점에는 Hermes 등록을 시도하지 않는다**(등록은 프로젝트 생성·폴더 변경·새 멤버 추가 때만). 멱등 멤버 추가로 다시 시도해 봤지만 새 멤버가 없어 등록 호출이 없었다. 실제 등록 경로(`register_project`)를 실호스트에서 실행해 보려면 새 프로젝트를 만들거나 폴더를 옮겨야 하고 둘 다 실제 `~/HEJO`에 폴더를 만드는 일이라 지시된 금지에 걸려 하지 않았다. **`[미검증]`**: 실제 호스트에서 등록이 성공하는지. 등록 실패를 조용히 삼키지 않도록 플러그인이 프로필 이름과 사유 코드(예외 클래스 이름)만 로그에 남기게 했다(시험으로 확인). 계획 담당 판단 필요: 이행·시작 때 빈 등록을 보충하는 변경이 필요한가.
7. G1: `service.sh install|restart`가 `bootout` 뒤 서비스·포트가 풀릴 때까지(최대 30초) 기다린 뒤 `bootstrap`하고 실패하면 2초씩 최대 3번 다시 시도한다(총 4번 시도). 가짜 `launchctl` 시험 12건 통과, 경합을 일으키는 변형본에서 4건이 실패해 시험이 경합을 실제로 잡음을 확인. 실제 호스트에서 이번 설치의 `service.sh install`이 **첫 시도에서 성공**했다(6·7단계에서는 첫 시도가 `bootstrap` I/O 오류).
8. F2: GATES 프로젝트 박스와 출발 안내판 주제 행을 `Button(.plain)` + 접근성 라벨(`이름, 주제 N, 상태`·`HJ001 제목 상태`)로 바꿔 `AXPress`가 된다. AX 스모크는 좌표 클릭 대체 0건이다(로그 `../hejo-logs/stage8/ui-smoke.log`): 구현 담당이 합친 트리에서 직접 실행: **PASS 27 / FAIL 0 / SKIP 0**, 종료 0, 좌표 클릭 대체 **0건**(7단계는 프로젝트 박스 3회·주제 행 11회 좌표 클릭이었음), 정리 확인(앱·대시보드 프로세스·임시 폴더·포트·시험 키체인 항목 없음, 실제 `~/HEJO`에 새 폴더 없음). 한 번의 실행(steer 문구 확정 직후)은 S14가 SKIP이었고 `run.sh` 문구를 고친 뒤 다시 실행해 27 PASS를 확인했다.
9. 변경 파일(요지): K `docs/api-contract.md`·예시 3개(`agent-config-put-model-null`·`-reasoning-none`·`-reasoning-null`)·`scripts/check-examples.py`(173개), P `plugin/hejo_app/{service,adapter,runner,constants}.py`·시험(360개), S `Settings/` 5개·시험, D `Terminal/`(F2, `SteerBehavior.swift`), G `scripts/hermes/`(service.sh 수정, 새 스크립트 8개), U `scripts/ui-smoke/`, 구현 담당 `HejoCore`·`App/SettingsAdapters.swift`·`AppAdaptersTests`·`SteerBehavior`·`run.sh` 문구.
10. 검사 결과(커밋 전 C1–C7, 합친 작업 트리, `../hejo-logs/stage8/pre-commit/`): C2 HejoCore 152, C4 플러그인 360, C5 개인정보 검사, C6 HejoApp 326, C7 예시 173 모두 종료 0. 커밋 뒤 C1–C8은 result에 적는다(`../hejo-logs/stage8/post-commit/`).
11. 허용 범위·실수 기록: (a) 구현 담당이 `SteerBehavior` 문구를 실측 뒤 바꾸면서 AX 스모크 S14 확인이 한 번 SKIP(문구 못 찾음)이 되었고, `run.sh`의 문구를 맞춰 고쳤다. (b) 실제 호스트 쓰기는 `hejo-test-1` 프로필(승인·추론·툴셋·스킬)과 그 프로필 `config.yaml` 복원, 시험 주제 1개 생성·보관, 멱등 멤버 추가 1회뿐이다. 다른 프로필·전역 설정·게이트·Tailscale·기존 서비스는 건드리지 않았고(sha256 일치, PID 불변) 실제 `~/HEJO`에 폴더를 만들지 않았다(`hejo-measure` 하나 그대로). (c) 실제 호스트의 hejo.db는 설치 전 `.backup`(stage8)을 떴고 스키마 변경은 없다.
12. `[미확인]`·`[미검증]`·사용자 확인: F4 실호스트 등록 성공 여부(위 6), steer 반복 실측, 직원 탭의 실제 화면 동작(설정 창이 열리고 값이 바뀌는지), 한글 IME·키 입력·색·애니메이션, 로그인 항목·전역 단축키·알림 권한 창. 사용자 확인 목록은 7단계 12항과 같다.
13. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`, 이 단계 최종 커밋(해시는 result). 설치본 `plugin/`은 코드 커밋 `b9f083e`와 같다(이후 커밋은 앱·스크립트·문서만).

## 9단계 (갈래 P·G + 공개 준비): F4 등록 보충과 공개 저장소 준비

1. 받은 설계: [handoff.md](handoff.md) 9절 '9단계'. 기준은 8단계 통과 대상 `d93814097ce7abd0107e0f5c4191a236501f5798`. 금지(지시): git push, 원격 설정 변경, `hejo-test-1` 밖 프로필 `config.yaml` 쓰기, Hermes 전역 설정 변경, 게이트 활성화, 실제 `~/HEJO`에 시험 폴더, `.private-patterns` 열람, 기록 재작성.
2. 작업 방식(사실대로): P·G는 하위 에이전트(claude-sonnet-5-5, 추론 high, 선행 없이 동시에 시작). 구현 담당이 직접 한 일: 두 갈래의 diff 검토, 합친 트리 C1–C7, 계획 담당 문서 복사, 실제 호스트 설치·재시작·확인(전후 비교), G에게 WAL 읽기 폴백 수정 재요청(실호스트에서 발견), 이 보고서. 하위 에이전트가 고친 파일은 구현 담당이 다시 고치지 않았다.
3. F4 등록 보충(P): `Service.reconcile_workspace_registrations()`를 추가해 `build_runtime`이 `workspace_mod.ensure_all` 직후(스키마 이행 직후이자 플러그인 시작 때)에 부른다. 작업 폴더가 있는 모든 프로젝트 × 멤버 프로필마다 기존 `admin.register_project`를 부른다(어댑터가 같은 폴더를 건너뛰므로 멱등, 새 Hermes 호출 API 없음). 실패는 프로필 이름과 사유 코드(예외의 `reason` 또는 클래스 이름)만 경고로 남기고 다음으로 넘어가며 시작을 막지 않는다. 끝에 대상 쌍 수·실패 수만 정보 로그로 남긴다(이름·경로·메시지 없음). 시험 `plugin/tests/test_stage9_register_backfill.py` 5건 추가(전체 365 통과): 모든 프로젝트×멤버 호출, 폴더 없는 프로젝트·멤버 없는 프로젝트는 호출 없음, 한 프로필 실패해도 나머지 등록과 시작 성공과 로그에 이름·경로 없음, 재시작에도 오류 없음과 실제 어댑터로 같은 폴더 두 번 시작해도 프로젝트 1개. 계약은 바꾸지 않았다(내부 동작).
4. 등록 확인 스크립트(G): `check-projects-db.sh`가 미등록 쌍을 사유별 개수로 보고한다(프로필 DB 파일 없음 / 읽기 실패 / DB는 있으나 해당 폴더 없음 / 보관된 프로젝트에만 있음). 프로필 이름·경로는 계속 출력하지 않는다. **실호스트에서 발견한 결함과 조치**: Hermes 프로필 `projects.db`는 WAL 모드이고 마지막 연결이 닫힌 뒤 `-wal`/`-shm` 파일이 없어 `sqlite3 -readonly`가 `unable to open database file (14)`로 실패한다. 그래서 등록돼 있어도 '프로필 DB 읽기 실패'로 센다(8단계의 0/1 보고도 이 영향을 받았을 수 있다: 8단계 보고의 '프로필 DB 없음·읽기 실패 1'은 파일이 없던 것이 아니라 이 읽기 실패였을 가능성이 있고, 그때 등록이 실제로 0개였는지는 이 도구로 가릴 수 없었다). G가 `-readonly` 실패 시 `file:<경로>?mode=ro&immutable=1`로 다시 읽는 폴백을 넣었고(둘 다 읽기 전용), 이 상태를 재현하는 WAL 픽스처를 self-test에 추가했다(self-test 60건 통과). `config.yaml` 해시는 `e2e-settings.sh`의 방식과 같게 구현 담당이 전후를 직접 비교했다.
5. 실제 호스트 확인(코드 커밋 `328503dcf7c3d3c33f46c2080bbc8cf06eff236c`의 `plugin/`을 설치, 로그 `../hejo-logs/stage9/`):
   - 설치 전 백업 후 `install.sh`(종료 0, 의존성 전후 차이 없음) → `service.sh restart`(종료 0) → health 200.
   - 재시작 후 플러그인 로그: `Hermes 프로젝트 등록 보충: 대상 1쌍, 실패 0`. 폴백이 들어간 `check-projects-db.sh`: 프로젝트 1개·쌍 1개·**등록됨 1개**·미등록 0개, 종료 0(`check-projects-db-after.log`). 한 번 더 재시작해도 같은 로그(대상 1쌍, 실패 0)이고 멤버 프로필의 Hermes 프로젝트 수는 1개로 그대로(멱등), 종료 0.
   - 프로필 `config.yaml` sha256 앞 12자리: 전역 1개와 프로필 7개(라벨 `profile#n`, 이름·경로 없음) 모두 설치·재시작 두 번 전후 동일(`config-sha-before.txt`·`-after.txt`·`-after-2.txt`). 쓰기는 멤버 프로필의 Hermes 프로젝트 DB(`projects.db`)에만 일어났다(기능상 의도된 쓰기).
   - 서비스: `app.hejo.hermes-web`만 재시작으로 PID가 바뀌었고 `io.github.hermes-hejo.hub`·`admin`·`ai.hermes.gateway` PID는 그대로. 게이트는 켜지 않았다. 실제 `~/HEJO`는 `hejo-measure` 하나 그대로(시험 폴더 없음).
6. 공개 준비: 계획 담당 폴더의 `handoff.md`·`verdict.md`·`controls.md`·`plan-review.md`·`contract-review.md`를 내용 수정 없이 복사했다(`handoff.md`·`verdict.md`만 변경, 나머지 셋은 이미 같음). 공개 저장소 이름은 `project-HEJO`에서 **`airport-HEJO`**로 바뀌었다(사용자 결정 2026-12-11, 원격 `origin`). 브레인스토밍과 이전 보고의 `project-HEJO` 표기는 당시 기록이라 고치지 않았다. **`.private-patterns`는 없다**(로컬 개인 패턴 미적용): 기본 패턴으로만 검사했고, 이 파일을 두고 C8을 다시 실행해야 한다.
7. 변경 파일: P `plugin/hejo_app/{runtime,service}.py`·`plugin/tests/test_stage9_register_backfill.py`, G `scripts/hermes/{check-projects-db.sh,README.md}`, 구현 담당 `docs/changes/hejo-v1/{handoff,verdict,impl-report}.md`.
8. 검사 결과(커밋 전 C1–C7, 합친 작업 트리의 복사본, `../hejo-logs/stage9/pre-commit/`): C4 플러그인 365 통과 포함 모두 종료 0. 커밋 뒤 C1–C8은 result에 적는다(`../hejo-logs/stage9/post-commit/`).
9. `[미확인]`·`[미검증]`·남은 사용자 몫: 위 7단계·8단계 목록(직원 탭 실제 화면, IME·키 입력·색·애니메이션, 로그인 항목·단축키·알림 권한, steer 반복 실측)과 같다. 새로 만든 프로젝트·폴더 이동 경로의 실제 호스트 등록은 여전히 실행하지 않았다(실제 `~/HEJO`에 폴더를 만들기 때문). 시작 때 등록 보충만 실호스트에서 확인했다. 게이트 켜기(사용자 계정 필요), 다른 Mac 로그인, 443 Funnel 확인, `airport-HEJO` 푸시 승인은 사용자 몫이다.
10. 검토 대상 코드 상태: 브랜치 `role-workflow/4-5a6223cb`, 이 단계 최종 커밋(해시는 result). 설치본 `plugin/`은 코드 커밋 `328503d`와 같다(이후 커밋은 스크립트·문서만).

## 10단계 (갈래 K·P·C·D·G·U): 고객 채널(flowave에 고객 DM 주제 연결)

1. 받은 설계: [handoff.md](handoff.md) 9절 '10단계 — 고객 채널'. 기준은 9단계 통과 대상 `b2b87a5a853b1b77834f25b027f380200732a74c`. 금지(지시): 실제 흑우·전역·소유자 설정·`state.db` 쓰기, 실제 flowave 연결과 `customer-channel.sh enable` 실행, 실제 `~/HEJO`·`~/flowave` 쓰기, git push. 읽기 허용은 `hermes-agent/` 소스, 흑우 `instagram-dm` 소스·시험, team-kit `lib/` 소스, `bin/hermes-naver-talk`뿐이다.
2. 작업 방식(사실대로): K → (P, C 동시) → D(C 뒤), G(P 뒤), U(D 뒤) 순서로 하위 에이전트(claude-sonnet-5-5, 추론 high) 6개가 맡았다(K 완료 뒤 P·C 동시, C 완료 즉시 D, P 완료 즉시 G, D 완료 즉시 U). 구현 담당이 직접 한 일: 공통 명세 14절 작성, 갈래별 보고·diff 확인, 합친 트리 C1–C7, AX 스모크 직접 실행, 실제 호스트 설치·재시작·읽기 전용 상태 확인, G 스크립트 재실행, 이 보고서. 하위 에이전트가 고친 파일은 구현 담당이 다시 고치지 않았다.
3. 계약(K, `docs/api-contract.md`·예시 15개 추가·기존 예시 28개에 `customer_channel`·`origin`·`card`를 null로 더함, `scripts/check-examples.py` 새 규칙, 188개): `Project.customer_channel`, `PUT·DELETE /projects/{id}/customer-channel`, `Topic.origin`, `Message.card`, 오류 `409 customer_channel_in_use`, 스키마 3, 발견·가져오기·next 버튼 규칙, 1.9절(Hermes 쪽 근거), 16절(구현 참고). **`session.resume` 조사(소스 확인, 등급 '소스')**: Hermes는 `session.resume`에 압축 계보의 뿌리 세션 id를 주면 tip에서 이어 간다(`tui_gateway`의 `_resume_follow_tip` → `SessionDB.resolve_resume_session_id`). 그래서 HEJO는 뿌리 id를 저장하고 그대로 넘기며 tip으로 덮어쓰지 않는다. 실제 압축된 고객 세션에서의 동작은 `[미검증]`. **발견한 결함**: 기존 어댑터는 `session.resume`에 `profile`을 넘기지 않아 시작 프로필의 `state.db`에서만 찾고 고객 세션(연결 프로필의 `state.db`)은 4007로 실패한다. P가 `{session_id, profile}`로 보내게 고쳤다. 계약 가정(`[가정·에이전트 제안]`): 새 이벤트 종류 없음(주제 생성은 `topic.updated`의 `reason: created` 재사용), 가져온 직원 메시지는 `delivery_id: null`·`completed`, 연결 프로필을 멤버에서 해제하면 고객 채널도 비움, `sources` 중복은 앞의 것만 남김, **주제 제목 대체 규칙은 핸드오프 원문('id 앞 6자')과 달리 `<source>_` 접두를 뗀 뒤 앞 6자**(접두를 두면 같은 출처의 모든 세션 제목이 같아져서).
4. 플러그인(P, 시험 80개 추가, 기본 C4 444 통과·1 건너뜀, 환경 변수로 실제 라이브러리 시험을 켜면 445 통과): 스키마 3 데이터 보존 이행, 연결 API(검사 순서 404→형식→sources→멤버 422→사용 중 409, 멱등), `CustomerSessionReader`(실제: `SessionDB(read_only=True)`, 시험: 가짜) 뒤의 발견·가져오기 비동기 작업(첫 요청 때 한 번 + 5초 주기, 한 주기·프로젝트·주제의 실패를 가둠, 같은 읽기 실패 경고는 한 번만), 묶인 세션 `session.resume {뿌리 id, profile}`. 시험은 임시 홈과 실제 `hermes_state.SessionDB`·team-kit `append_card`로 만든 가짜 고객 세션(라이브러리를 import할 수 있을 때만, 위치는 `HEJO_HERMES_AGENT_DIR`·`HEJO_TEAMKIT_LIB`)이다. 로그에는 고객 글·이름이 없고 세션 id 앞 8자·개수·행 id·사유 코드만. **해석**: 플러그인 '시작 때'는 `get_runtime()`을 처음 부르는 첫 요청이다(대시보드 로더에 시작 훅이 없다. 앱은 연결 때 `/health`를 부르므로 실제로는 같다). 한계: 사용자 행(`role=user`)은 시험에서 임시 `state.db`에 쓰지 않는다(`SessionDB.append_message`가 Hermes 부트스트랩을 불러 실제 `~/.hermes`를 stat하려 해 시험 방어 장치가 막았다).
5. HejoCore(C, 시험 175개 통과, 새 22개): `CustomerChannel`·`TopicOrigin`·`CustomerCard`(관대한 디코드, 모르는 요소는 `.unknown`, `isDrawable`이 false면 `markdown` 폴백)·`Project.customerChannel`·`Topic.origin`·`Message.card`, `PluginClient.connect/disconnectCustomerChannel`, `ConflictReason.customerChannelInUse`, 편의 API(`Message.lastCardNextButtons(in:)`, `Topic.isCustomer`, `TopicOrigin.sourceDisplayName`).
6. 앱(D, 시험 352개 통과, 새 `cust_` 26개): 카드 그리기(섹션·텍스트·뱃지·구분선, 접기), next 버튼(마지막 메시지가 카드일 때만, 누르면 `POST /topics/{id}/messages {text}` 한 건·중복 누름 방지·실패 안내), 출처 뱃지(주제 행·채팅 머리 라벨 뒤에 `, 인스타`/`, 톡톡`), 프로젝트 헤더 칩·문맥 메뉴의 '고객 채널' 켜기·바꾸기·끄기(409·422·400 안내). **`controls.md`에는 고객 채널 ID가 없어** D가 임시 ID `CU1–CU4`를 `TerminalControlMap.customerActions`에 따로 두었다(효과 시험 이름 `cust_…`). controls.md 표에 올리는 것은 계획 담당 몫. 화면 모양은 빌드·로직 시험만 되고 실제 그림은 `[미검증]`(수동 확인).
7. 운영(G): `scripts/hermes/customer-channel.sh status|enable|disable|--self-test`, `e2e-customer.sh`, `test-real-mode-guards.sh` 확장. **키 위치(team-kit 소스 확인)**: 흑우 전환 값은 `$HERMES_HOME/owner/policy.yaml`의 `customer_chat.delivery`(허용 `hejo`·`conduit`), 고객 채널 프로젝트·폴더는 `$HERMES_HOME/owner/vault.yaml`의 `customer_chat.project`·`customer_chat.folder`. 두 파일은 프로필 폴더가 아니라 루트 홈 아래라서 전환은 같은 루트 홈을 쓰는 모든 프로필에 적용된다. `enable`·`disable`은 `--home`(임시 홈)을 명시하지 않거나 실제 호스트 홈이면 무조건 거부(코드에 실제 호스트 쓰기 경로가 없다). 구현 담당이 임시 홈에서 직접 실행: `--self-test` 종료 0(47건), `e2e-customer.sh` 종료 0(통과 20·실패 0: 고객 2명 주제 origin·세션 묶임, 카드 가져오기, 재실행 중복 없음, 보관 뒤 재문의 되살림, 버튼 글자가 실제 어댑터로 `session.resume {뿌리 id, profile}`·`prompt.submit`에 실림, 실제 `~/.hermes` 접근 0건), `test-real-mode-guards.sh` 종료 0(104건).
8. AX 스모크(U): 시나리오 CU1–CU4 추가(주제 행 출처 접미, 카드·next 버튼 4개, `의견` AXPress 전송과 버튼 소멸, 칩·켜기·바꾸기·끄기 흐름과 '만든 주제는 그대로' 안내). U는 키체인 제약으로 앱 실행을 하지 않아 구현 담당이 합친 트리에서 직접 실행: **PASS 31 / FAIL 0 / SKIP 0**, 종료 0, 좌표 클릭 대체 0건, 정리 확인(프로세스·임시 폴더·포트·시험 키체인 항목 없음, 실제 `~/HEJO`에 새 폴더 없음). 로그 `../hejo-logs/stage10/ui-smoke.log`. 우클릭 문맥 메뉴 `고객 채널…`은 AX로 열지 않고 같은 카드를 여는 헤더 칩으로 대신했다.
9. 실제 호스트(코드 커밋 `448031da431e6a583ad62b5808641609da9e9b7b`의 `plugin/` 설치, 로그 `../hejo-logs/stage10/`): 설치 전 `backup.sh`와 `hejo.db` `.backup`(권한 600). `install.sh`(종료 0, 의존성 전후 차이 없음) → `service.sh restart`(종료 0) → health 200, **`schema_version` 3**(2→3 이행이 실제 DB에서 성공). 이행 뒤 프로젝트 1개·고객 채널 연결 0·고객 출처 주제 0(기존 데이터 보존). `customer-channel.sh status`(읽기 전용, 종료 0): 전환 `customer_chat.delivery == conduit` **아니오**, 소유자 설정의 `customer_chat.project`·`customer_chat.folder` 키는 **있음**, 흑우 `state.db`의 고객 세션 24개(뿌리 24, instagram 19·naver_talk 5, 값·이름 출력 없음). 프로필 `config.yaml` sha256 앞 12자리(전역 1·프로필 7, 라벨 `profile#n`)와 `hub`·`admin`·`gateway` PID는 전후 동일, web 서비스만 재시작으로 PID가 바뀌었다. 실제 flowave 연결·`enable`·흑우 전환은 하지 않았다(`delivery`가 아직 `conduit`이 아니고 고객 채널 연결이 0이라 플러그인은 흑우 `state.db`를 읽지 않는다).
10. **계획 담당 참고**: 흑우를 전환하고 flowave에 연결하면 발견 규칙(`source`·뿌리 세션·`cwd` 실경로 == flowave 작업 폴더)에 맞는 기존 고객 세션마다 주제가 생긴다. 지금 24개 세션의 `cwd`는 확인하지 않았다(읽기 범위 밖). 전환 전에 어느 세션이 flowave 폴더를 가리키는지 `status`로는 알 수 없다. 기존 hejo의 대화·주제는 가져오지 않는다는 결정은 `cwd`가 flowave 폴더인 기존 세션(있다면)에는 적용되지 않는다는 점을 확인해 주세요.
11. 검사 결과(커밋 전 C1–C7, 합친 작업 트리 복사본, `../hejo-logs/stage10/pre-commit/`): C2 HejoCore 175, C4 플러그인 444 통과·1 건너뜀, C6 HejoApp 352, C7 188개 모두 종료 0. C5는 복사본이 git 저장소가 아니라 실패했고(`no-git`), 실제 작업 트리에서 `bash scripts/check-private.sh`는 통과(502개 파일)했다. 커밋 뒤 C1–C8은 result에 적는다(`../hejo-logs/stage10/post-commit/`). 이 worktree에서는 `.private-patterns`가 보이지 않아 기본 패턴으로만 검사한다.
12. 변경 파일 요지: K `docs/api-contract.md`·`docs/api-examples/plugin/`(신규 15·갱신 28)·`scripts/check-examples.py`, P `plugin/hejo_app/{store,views,service,api,errors,constants,runner,adapter,runtime,customer_channel}.py`·시험 18개 안팎, C `apps/macos/HejoCore`(모델·클라이언트·오류·시험), D `apps/macos/HejoApp/.../Terminal/`(카드·칩·출처, 신규 4개)·시험, G `scripts/hermes/`(신규 4개), U `scripts/ui-smoke/`, 구현 담당 `docs/changes/hejo-v1/impl-report.md`.
13. `[미확인]`·`[미검증]`·남은 사용자 몫: 실제 흑우 전환과 flowave 연결 뒤의 실동작(실제 고객 DM → 주제·카드, 버튼 → 흑우 처리), 실제 압축된 고객 세션에서 뿌리 id `session.resume`의 동작, 카드의 실제 화면 모양, 24개 기존 고객 세션의 `cwd`, 7·8단계 사용자 확인 목록(직원 탭 화면, IME·키·색, 로그인 항목·단축키·알림 권한), 게이트 켜기·다른 Mac 로그인·`airport-HEJO` 푸시 승인.

## 10단계 보완 (갈래 K·P·C·D·E·G·S·R·B): 연결 시점, 채팅 화면, 펫 붙이기, 창 크기, 직원 입장·퇴장, 새 프로젝트 직원 고르기, 서식 렌더링

1. 받은 설계: [handoff.md](handoff.md) '10단계 보완 1'(connected_at), '10단계 추가'(채팅 화면, 탑승권은 2026-12-11 개정 시안 [boarding-mock.html](boarding-mock.html)), '추가 2'(펫에 붙는 터미널 창), '추가 3'(창 크기 L1·채팅 너비 L2), '추가 4'(＋ 입장·퇴장 C1, 고용은 설정 S26), '추가 5'(1명이면 '○○에게 전달됨' 숨김), '추가 6'(새 프로젝트 직원 고르기 G3m), '추가 7'(서식 렌더러 R1, 공용 스킬 `hejo_app:format`, 첫 전달 서식 안내, S27)와 '10단계 보완 묶음 — 최종 갈래 배정'. 기준은 10단계 대상 `c7d08d3c3f99e09176400f1b4c8d6de94c3427b1`. 계획 담당 폴더 문서는 복사할 때마다 소유자 계정명을 `<소유자>/hejo`로 가렸다(계획 담당 원본에는 계정명이 남아 있어 원본도 고쳐야 한다).
2. 작업 방식(사실대로): 지시가 여러 번 더해져 갈래가 순서대로 늘었다. 하위 에이전트가 모든 소스·시험을 맡았고 구현 담당은 diff 확인·합치기·검사·`App/` 연결·`scripts/ui-smoke`·문서 복사·이 보고서를 맡았다.
   - claude-sonnet-5-5·추론 high(사용자의 모델 지시 전 시작): K(계약), P(connected_at·서식 스킬·첫 전달 안내), C(HejoCore), D(채팅 보완·CU 표·추가 3·4), D2(추가 5·6), D3(본문 렌더러 연결·R1 칩), E(펫 붙이기·창 크기), G(e2e connected_at), S(S26·S27·S16 문구), R(렌더러), U 초안(BP1·H9·H4·S16 스모크 초안).
   - claude-opus-5-5·추론 medium(사용자 지시 뒤 새로 연 갈래): D4(스모크 실패 원인 조사), B(탑승권 머리), R2(고정 이름 `MessageTextStyle`·시험 폴더 이동), E2(창 최소 크기), D5(탑승권 연결·L2 AX 값).
   - 최종 배정표의 P는 기존 K·C·P 세 갈래가 나눠 했다. 하위 에이전트끼리 공용 조정 도구(coordination_submit 등)는 이 환경에 없어 구현 담당이 메시지로 전달했다.
3. 계약(K): `Project.customer_channel.connected_at`(연결·바꾸기 때 정해지고 같은 값 재요청은 유지, 예시 `customer-channel-put-replay.json`), 발견·가져오기는 `connected_at` 이후 고객 행만. `GET·PUT /settings`의 `format_guide`(불리언, 부분 저장, 기본 켬), 첫 전달 서식 안내 규칙(9.4절, `topic_sessions.format_guide_sent_at`, 압축·새 세션이면 다시), 스킬 이름 `hejo_app:format`, 렌더링 지원 목록(앱 규칙), 예시 3개 새로·갱신, `scripts/check-examples.py` 191개. **스킬 노출 조건(소스·임시 홈 실측)**: 플러그인 스킬은 그 프로필 홈에 `hejo_app`이 설치·활성(`plugins.enabled`)돼 있어야 `skill_view`에서 보인다. handoff의 '모든 프로필에 보인다'는 직원 프로필마다 활성일 때만 맞다. 안내 본문에 요약이 있어 스킬이 안 보여도 서식은 따를 수 있다. 실제 직원 프로필에서 보이는지는 `[미검증]`.
4. 플러그인(P): connected_at 저장·가져오기 경계(시험 `test_stage10_connected_at.py`), 스킬 등록(`register(ctx)`에서 `ctx.register_skill`, 실패는 경고만), `format_guide.py`(6줄 안내, 첫 줄 `[HEJO 서식 안내]`, 고객에게 보내는 글 금지 문장), 첫 전달 `context_block` 앞에 붙임, 표시 열은 시작 때 열 유무로 더함(스키마 번호 3 유지), `/settings format_guide`(오류 400 `invalid_value`·`invalid_request`). Hermes 자동 압축(턴 도중)은 플러그인이 알 수 없어 표시를 지우지 못한다(계약 9.4절 한계).
5. HejoCore(C): `CustomerChannel.connectedAt`, `WorkspaceSettings.formatGuide`, `PluginClient.updateFormatGuide(_:)`, 시험 183개.
6. 앱:
   - D(채팅 보완): 메시지별 복사 버튼 제거(S16은 '다시 시도'만), H9 대화 복사(전체 페이지, 가짜 클립보드 시험), H4 작업 줄 정지 제거, 활주로·가운데 최소 폭(ViewProbe), L2 채팅 너비 손잡이(최소 448, 24pt, UserDefaults `hejo.terminal.chatWidth`, AX는 Slider 대체 표현), ＋ 입장·퇴장 팝오버 C1(고용 링크는 설정 › 직원), CU1–CU4를 TerminalAction 공식 표로.
   - D2: 1명 프로젝트에서 '○○에게 전달됨' 숨김(실패 표시는 유지), 새 프로젝트 직원 고르기 G3m(1명 이상과 담당 필수, 폴더 미리 보기는 이름을 따라감).
   - R·R2(렌더러): `Terminal/Markdown`의 `FormattedMessageText(source:style: MessageTextStyle, onMention:onFlight:)`, 11서식, 잘못 닫힘은 원문, HTML 미실행, http(s)만 링크, 스트리밍 중 닫히지 않은 코드 블록, 20,000자 이상은 일반 글, 다크·라이트 대비 4.5:1, 시험은 `Tests/HejoAppTests/Markdown`. 기존 hejo `MessageFormat.swift`에서 이식한 파일은 머리 주석에 출처.
   - D3: 본문을 렌더러로 교체(직원 답·사용자 메시지·카드 대체 본문), R1 칩(멘션은 최장 접두 일치 직원 정보, 편명은 주제 선택), H9·H6은 원문 마크다운 유지. **계획과 다른 점**: 스트리밍 커서 ' ▍'를 뺐다(원문 끝에 붙이면 열린 표·코드가 깨진다, 진행 표시는 작업 줄 H4). 짧은 글 말풍선이 넓어지지 않게 `ShrinkWrapLayout`을 더했다. 본문 글자 크기 설정은 없어 13.5 고정.
   - B·D5(탑승권): `Terminal/Header/BoardingPassHeader`(표 64, 머리 76 ≤ 80, GATE 64, 펀치 12, 448에서 이름 숨김), D5가 옛 한 줄 머리를 지우고 연결. **계획과 다른 점**: 머리가 76이 되자 창 높이 700에서 목록 비율이 0.68~0.70이 되어 D5가 입력창 여백을 위 12→10, 아래 12→10으로 줄였다(비율 0.703, 기준을 겨우 넘음). 시안 밖 변경이라 계획 담당 확인이 필요하다. 시안과 다른 점(B): 복사 버튼과 직원 칸 간격 8(시안 18), 색은 기존 팔레트, 출처 배지는 기존 호박색 캡슐.
   - E·E2(펫·창): 펫에 붙어 다니는 터미널 창(창을 옮기면 펫이, 펫을 끌면 창이 따라감), 창 스타일 `[.titled, .fullSizeContentView, .resizable, .nonactivatingPanel]`, 신호등 숨김, 크기 저장. **E2가 찾은 결함**: SwiftUI `NSHostingView`가 첫 배치 때 창 `contentMinSize`를 0으로 덮어써 끌기·AX·`setFrame`이 최소(1228×680) 아래로 내려갔다(실측 600×400). `TerminalPanel`이 크기 한도를 따로 들고 재정의로 막는다(시험 `Tests/HejoAppTests/Window`).
   - S: S26 고용(설정 › 직원, 프로젝트에 넣지 않음), S27 서식 안내 토글(`settings.chat.formatGuide`), S16 문구.
   - 구현 담당 `App/`: `SettingsAdapters`(고용 템플릿·고용·서식 안내 읽기/쓰기, 옛 서버는 켬으로 봄), `AppDelegate`(팝오버의 고용 링크 → 설정 창 탭).
7. 운영(G): `e2e_customer.py`·`e2e-customer.sh`에 connected_at 시나리오(연결 전 고객 행은 가져오지 않음).
8. AX 스모크(구현 담당, U 초안 포함): BP1(새 머리 기준 표 64·머리 ≤ 80·목록 70%), H9, H4, S16, G3(G3m), S26, C1(팝오버), R1(서식 본문: 제목·목록·코드·표 칸·인라인 코드 글이 있고 원문 기호가 AX 값에 없음), L1, L2, PET 추가. **1차 실행 실패(PASS 11/FAIL 25)의 원인**: 앱 멈춤이 아니라(D4가 메인 스레드 스택으로 확인) 스크립트의 글자 일부 조건 `text~내 답 필요`가 펫 버튼 라벨에도 걸렸고, 이번 묶음에서 펫이 터미널보다 한 단계 위에 떠서 먼저 눌려 터미널이 닫혔다. AX 도우미가 펫 창을 기본으로 찾기 대상에서 빼도록(`pet=1`로만 포함) 고쳤다. 설정 팝업 고르기는 한 번 다시 시도하게 했다. 최종 실행 결과는 커밋 뒤 result에 적는다(`../hejo-logs/stage10b/post-commit/`).
9. 남은 `[미검증]`·사용자 몫: 실제 직원 프로필에서 `hejo_app:format`이 보이는지, 실제 직원이 서식을 따르는지, 탑승권·서식 본문의 실제 모양(다크·라이트), 펫 끌기 체감, 입력창 여백 변경 승인, 글자 크기 설정이 필요한지(지금 없음), 실제 flowave 고객 채널 연결(계획 담당 검토 뒤).

## 10단계 보완 2 (갈래 D·E): AX 스모크 실패 4건 수정

1. 받은 설계: [handoff.md](handoff.md) '10단계 보완 2'. 기준은 `2fce36b51bc9a824417527a8a4ea7b4c7f402a53`(스모크 PASS 34 / FAIL 4). 하위 에이전트는 claude-opus-5-5·추론 medium: E3(PET), D6(L2·S16·BP1). 구현 담당은 스모크 BP1 기준(60%)·문서 복사·검사·커밋을 맡았다. 플러그인은 바뀌지 않아 실제 호스트 설치는 하지 않았다.
2. PET(E3): 원인은 셋이 겹친 것이다(실제 창으로 재현). (1) 터미널이 열려 말풍선이 숨어도 펫 패널 프레임에 말풍선 자리가 남아, 화면 오른쪽 가장자리에서 패널 x가 말풍선 제한에 묶였다(창 +40 → 패널 0). (2) 창을 따라갈 때 펫을 화면 안으로 제한했다. (3) 펫 끌기에서 창 위치를 따로 계산해 화면 안으로 밀고 크기를 되돌렸다(-27 끌기 → 창 -80). 이동 알림 억제나 델타 누적은 아니었다(`didMove` 수로 확인). 고침: 열린 동안은 펫 칸만 감싸는 배치(`PetPlacement(dockedSprite:)`), 창을 옮기면 펫이 상대 위치 그대로(화면 제한 없음), 펫을 끌면 펫만 화면 안으로 제한하고 창은 펫이 실제로 움직인 만큼 평행 이동, 늦은 창 알림은 지금 프레임을 읽음. 시험 `Tests/HejoAppTests/Window/PetDockRealWindowTests.swift`(실제 창, +40·AX 위치·-27 끌기·스모크 순서). **바뀐 동작(계획 담당 판단)**: 1:1을 위해 원본 T3의 '펫을 가장자리로 끌면 창을 화면 안으로 밀기·줄이기'를 하지 않는다. 창이 화면 밖에 걸칠 수 있고, 창을 화면 밖으로 끌면 펫도 같이 나간다.
3. L2(D6): SwiftUI `accessibilityRepresentation { Slider }`는 실제 AX에서 역할 `AXUnknown`·값 없음이었다. SwiftUI 손잡이 모양은 AX에서 숨기고 AppKit 뷰가 `slider` 역할·라벨 '채팅 너비 조절'·정수 값·최소/최대·증가/감소(±24pt, 끌기와 같은 저장 경로)를 맡는다. 다른 프로세스 `ax-helper` 실측(같은 구조의 작은 실행 파일): AXSlider, 448 → 472 → 448, 최소·최대에서 멈춤.
4. S16(D6): 버튼 규칙·S16 기본값은 그대로였고 원인은 스크롤이다. 첫 페이지가 오면 맨 위 행이 먼저 나타나 과거 페이지 미리 받기를 부르고, '보던 자리 지키기'가 목록을 위쪽에 묶어 화면 밖 실패 답 행이 만들어지지 않았다. `MessageScrollPolicy`로 첫 페이지 뒤 맨 아래로 내려 '정착'할 때까지 미리 받기·자리 지키기·자동 스크롤을 하지 않는다. 시험 `MessageListScrollTests`(1280×768 실제 창, 맨 아래·`message.retry` 1개·S16 끔이면 0).
5. BP1: 계획 담당 기준 변경대로 `ChatHeaderLayout.minMessageListRatio` 0.60, 입력창 여백 12 원복(D6). 스모크 `check-layout.py` 기준 0.60(구현 담당). 창 높이 700 단위 측정 비율 0.697.
6. 검사(커밋 전, 합친 작업 트리): `swift test` HejoApp 554 2회 통과, `check-examples` 191, `check-private` 562파일. 커밋 뒤 C1–C8과 AX 스모크는 result에 적는다(`../hejo-logs/stage10c/post-commit/`).
7. 커밋 `3dc29db5fa32eb6c86fae705f2523cea5c312d41` 뒤 확인(로그 `../hejo-logs/stage10c/post-commit/attempt1/`): AX 스모크 PASS 36 / FAIL 2(S16, M1). C1–C8은 C4만 1개 실패(`test_stage6_send.py::test_interrupt_without_profiles_…`, 스모크와 동시 실행 중 144초 걸린 부하 타이밍 실패. 같은 트리 단독 재실행 485 통과·3 건너뜀, 그 시험 5회 통과). 그래서 마지막 확인은 스모크와 C1–C8을 차례로 돌린다.
8. S16 실제 원인(D7, claude-opus-5-5·medium, 실제 앱 디버그 스모크로 확인): 메시지 스크롤 뷰의 `.defaultScrollAnchor(.bottom)`. 빈 목록에 첫 페이지 30개가 한꺼번에 들어올 때 게으른 목록이 내용 높이를 짧게 잡아(1453pt, 정상 1573pt) 맨 아래 행(seq 103–105, 실패 답과 '다시 시도')이 만들어지지 않았다(사본 스모크 7회 중 5회 재현, 앵커만 뺀 빌드 3회 모두 정상). D6의 '정착' 규칙은 유지하고 기본 앵커를 없애 `ScrollViewReader`로만 내리며, 맨 아래 표식이 보일 때까지 최대 6번 다시 내린다. 진행 중 답이 길어질 때는 맨 아래가 보일 때만 따라간다. 회귀 시험 `s16_reopeningTopicRepeatedlyAlwaysShowsLastRowsAndRetry`(옛 코드에서 8회 모두 실패).
9. M1(구현 담당, 스크립트): '펫 설정…' 뒤 1.5초에 창 수만 비교하던 단정을 설정 창 제목이 보일 때까지 최대 6초 기다리게 고쳤다.
10. 갈래 E3 바뀐 동작(계획 담당 판단 필요): 펫·창 1:1을 위해 펫을 가장자리로 끌 때 창을 화면 안으로 밀거나 줄이지 않는다.
