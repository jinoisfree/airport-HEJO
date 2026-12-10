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
