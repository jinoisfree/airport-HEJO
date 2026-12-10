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
