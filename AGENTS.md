# AGENTS.md

## 작업 시작과 종료

1. 새 대화에서는 저장소 루트에서 `git status --short --branch`와 `bash scripts/release.sh status`로 브랜치·기존 변경·HEAD와 출처별 버전을 확인한다. 조회할 수 없는 값은 미확인으로 남기고 그 값이 필요한 작업은 보류한다.
2. 작업마다 별도 브랜치를 쓴다. 동시 작업은 worktree를 분리하고 다른 작업자의 변경을 보존한다. 일반 개발에서는 [VERSION](VERSION)을 올리지 않는다. 공개할 변경은 [CHANGELOG.md](CHANGELOG.md)의 `[Unreleased]`에 적는다.
3. 종료 전 아래 작업 규칙에 따라 검사하고 담당 변경만 커밋한다. 브랜치·커밋·검사 결과와 미확인 항목을 보고한다. 푸시는 사용자가 대상 브랜치와 커밋을 승인한 뒤에만 진행한다. Paseo에서는 플러그인 화면에서 승인하며 에이전트가 직접 푸시하지 않는다.
4. 릴리스마다 담당자 한 명만 [패키징 안내](scripts/package/README.md)에 따라 버전을 준비하고 게시를 조율한다. 태그 생성·GitHub Release 공개·서버 게시는 각각 사용자 승인 범위를 확인한다. 푸시 승인만으로 배포하지 않는다. 푸시 승인과 릴리스 승인은 따로이고 서로 대신하지 않는다. 헤드 대화에서 확인한 푸시는 보여 준 커밋 하나의 푸시 승인일 뿐이다.

## 릴리스 요청

“릴리스해” 요청을 받으면 저장소 루트에서 `bash scripts/release.sh auto [--version X.Y.Z] [--server JSON] [--prepare | --resume]`을 쓴다. 대괄호는 선택 사항이며 JSON은 운영자가 제공한 AppRelease 응답 파일 경로다.

1. 먼저 `bash scripts/release.sh auto`로 상태와 다음 단계를 조회한다. 요청한 버전이 있으면 `--version X.Y.Z`로 지정한다.
2. 새 릴리스일 때만 같은 명령에 `--prepare`를 붙여 로컬 검사·릴리스 커밋·빌드를 진행한다. 결과를 보고하고 사용자 푸시 승인과 원격 main 반영을 기다린다.
3. 중단 후나 각 단계가 끝나면 같은 작업 폴더에서 `bash scripts/release.sh auto --resume`으로 대조한다. 실패하거나 상태가 불명확하면 원인을 확인한다. 버전을 다시 올리거나 기존 게시물을 덮어쓰지 않는다.
4. [패키징 안내](scripts/package/README.md)에 따라 승인받은 운영자가 남은 GitHub·서버 게시 단계를 진행한다. 게시 후 최신 응답으로 `bash scripts/release.sh auto --resume --server "$SERVER_JSON"`을 실행하고 일치가 확인된 경우에만 배포 완료로 보고한다.

### 시험 순서 (2026-12-25 사용자 결정)

릴리스가 전체 시험을 기다리느라 늦어지지 않게 나눠 돌린다.

1. `main`에 합칠 때: 바뀐 부분의 시험과 짧은 전체 시험(플러그인, HejoCore), 개인정보·계약 검사를 통과시킨다.
2. 릴리스 직전: 이미 통과한 시험을 되풀이하지 않는다. 그 뒤 바뀐 부분과, 데이터를 옮기거나 되돌리기 어려운 변경만 더 확인한다.
3. 릴리스 뒤: HejoApp 전체 시험을 다른 무거운 시험 없이 혼자 돌린다. 문제가 나오면 다음 버전으로 고친다.

릴리스를 보고할 때 아직 돌리지 않은 시험을 함께 적는다.

## 구조 요약 (원본: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), 계약: [docs/api-contract.md](docs/api-contract.md))

- **공용 칸**(저장소에 들어간다): 앱 코드, 플러그인 코드, 문서·시안, 펫 그림과 그 LICENSE, 검사 도구와 픽스처. 개인 경로·계정·키·사설 주소·실제 토큰이 한 글자도 있으면 안 된다.
- **개인 칸**(저장소에 절대 들어가지 않는다): 앱 인증 정보(macOS 키체인), 앱 화면 페이지 캐시(메모리만, 디스크 금지), 펫 설정(UserDefaults, 인증 정보 금지), 플러그인 DB(`$HERMES_HOME/hejo_app/hejo.db`), 헤드 저장소(`$HERMES_HOME/hejo_app/head_files/`, 헤드가 받은 첨부 사본과 헤드가 넣은 파일), Hermes 세션·프로필(Hermes 소유, 읽기만), 로컬 개인 패턴 `.private-patterns`(git 무시).
- 흐름: 펫/터미널(HejoApp) → HejoCore → Hermes 웹앱(표준 API + `/api/plugins/hejo_app/…`) → 플러그인 `hejo_app` → (`HermesRunner` 뒤) Hermes. 대화 원본은 플러그인 DB, 직원의 추론 맥락은 그 직원의 Hermes 세션이다.
- 웹앱: `plugin/dashboard/webapp/`의 정적 파일(빌드 없음)이 브라우저에서 같은 로그인과 같은 API를 쓴다(계약 1.13절). 로그인 없이 공개되는 폴더라 설치별 값을 넣지 않고, 대화·인증 정보를 브라우저에 저장하지 않는다.
- 헤드가 익힌 요령은 개인 칸이며 Hermes 소유다. HEJO는 공개 이름과 설명만 읽고 새 표시는 메모리에만 둔다. 답 평가는 개인 칸의 플러그인 DB에서 ratings.py가 다루고 글·주제와 함께 지워진다.
- 헤드: 지정된 프로필 하나(헤드)가 HEJO 대화 전체에서 만든 헤드 기억(플러그인 DB의 `head_*` 표, 개인 칸)을 갖는다. 헤드 기능은 `plugin/hejo_app/head/`가 소유하고, DB에는 `head/memory_store.py`만(예외: `head_sms_*` 표는 `sms/cards.py`와 `sms/watch.py`가, 금고의 임시 표는 `head/__init__.py`가 맡는다), 범위 판정(직원별 헤드 관리 켬/끔)과 개발 기억 구역의 판정은 `head/scope.py`만 닿는다. 개발팀장은 헤드 기억을 `head/dev_knowledge.py`의 읽기로만 받고(구역 안의 항목만, 쓰기 없음) 헤드 DB를 열지 않는다. 대화 메시지가 원본이고 헤드 기억은 다시 만들 수 있는 사본이다. 헤드 저장소의 디스크는 `head/files.py`만(예외: `data_backup.py`는 백업할 때 읽기만 한다), 위임 보고의 판정은 `head/relay.py`만 맡고, 보고 전달을 만드는 길은 `HeadDesk.report` 하나다(계약 6절 **헤드 저장소**·**위임과 자동 보고**).
- 헤드 문자: 메시지 앱의 기록은 도우미(`apps/macos/HejoMessages`)만 읽고 플러그인의 `sms/`가 기능 전체를 갖는다. 받은 문자의 본문을 DB와 로그에 남기지 않는다. 문자는 사용자가 확인 카드를 눌러야만 나간다. 개발과 시험에서 실제 `~/Library/Messages`를 읽거나 실제 문자를 보내지 않는다.
- 클로드 기억 폴더는 개인 칸이며 Claude가 소유한다. 헤드 모듈 중 `head/claude_memory.py`만 원본 디스크를 읽는다. HEJO는 파일을 수정하거나 내용을 별도로 저장하지 않는다.
- 컴퓨터 등록부(`hermes machines`)는 개인 칸이며 Hermes가 소유한다. HEJO는 `machines.py`에서 명령으로 상태만 읽고, 파일을 직접 읽거나 고치거나 결과를 보관하지 않는다.
- 계약 원본은 `docs/api-contract.md` 하나이고 `docs/api-examples/`는 그 일부다. 둘이 다르면 계약 오류다.
- 구조가 바뀌면(새 모듈, 새 저장 값, 책임의 이동) 같은 개발에서 `docs/ARCHITECTURE.md`를 함께 고친다.

## 작업 규칙

- Hermes 본체 코드는 수정하지 않는다. 플러그인은 Hermes의 문서화된 공개 표면(공개 플러그인 API, `hermes gateway attach --json`과 `/api/ws` `hermes-gateway-v1`)만 소비한다(목록 원본 `plugin/hejo_app/hermes_surface.json`, 경계 원칙은 ARCHITECTURE 3절). 예외는 설정의 컴퓨터 상태 조회가 선택 표면으로 쓰는 `hermes machines list --json`·`hermes machines test --json`, 전용 프로필 둘(`hejo-hire`·`hejo-memory`)의 기억을 비우는 `hermes memory reset`·`memory off`뿐이다. 새 플러그인 id는 `hejo_app`. 이 호스트의 옛 플러그인 `hejo`(옛 배포 폴더를 가리키던 링크)는 2026-12-15 사용자 지시로 삭제했다. 다시 설치하거나 되살리지 않는다(`install.sh`의 옛 `hejo` 비활성화 단계는 다른 기기에 남아 있을 때만 동작한다). `conduit_push` 등 다른 기존 플러그인은 건드리지 않는다.
- `design-drafts/hejo-mockup-v23.html`은 확정 시안이다. 고치지 않는다. 상태 단어는 HOLDING·PAGING·BOARDING·DEPARTED·DELAYED·STANDBY·OPEN.
- `docs/changes/hejo-v1/`의 `brainstorm.md`, `handoff.md`는 구현 담당이 고치지 않는다.
- 저장소 최상위 `LICENSE` 파일은 만들지 않는다(README 라이선스 절로 밝힌다).
- 개인정보 검사: 커밋 전에 `bash scripts/check-private.sh`(종료 0), 검사기 자체 시험 `bash scripts/check-private.sh --self-test`, 공개 푸시 전에 `bash scripts/check-private.sh --history`. 걸린 곳은 `파일:줄: 종류`만 출력되며 값은 출력되지 않는다.
- 계약 정합 검사: `python3 -I scripts/check-examples.py`(표준 라이브러리만).
- 계약 변경 절차: (1) 계약에 걸린 작업을 멈추고 진행 중 변경을 커밋하지 않은 채 보고한다(계약 위치, 문제, 제안 수정). (2) 계획 담당이 사용자 승인을 받는다. (3) 승인되면 `docs/api-contract.md`와 `docs/api-examples/`만 고친 `contract:` 커밋을 만들고 `check-private.sh`·`check-examples.py`를 통과시킨 뒤 영향 갈래의 시험을 다시 통과시킨다.
- HejoApp 전체 시험은 `bash scripts/test-app.sh`로 돌린다. 동시 실행 수를 제한하지 않으면 메인 스레드가 밀려 시간 초과로 실패할 수 있다.
- 플러그인 전체 시험은 `bash scripts/test-plugin.sh`로 돌린다. Paseo의 시험용 컴퓨터(맥북 등) 도구가 설치돼 있으면 거기서, 쓸 수 없으면 이 컴퓨터에서 돌린다. 보고할 때 마지막 줄에 나온 실행 위치를 함께 적는다.
- 사용자의 "맥북 쓰지 마"는 시험을 건너뛰라는 뜻이 아니라 어디서 돌릴지를 정하는 말이다. `python3 "${PASEO_HOME:-$HOME/.paseo}/airport/modules/test-host/test-host.py" off`로 끄고, 다시 쓰라고 하면 `on`으로 켠다. 모든 프로젝트에 함께 적용되므로 그렇게 알린다. "이번만"이면 설정은 두고 `--local`을 붙여 돌린다.
- HejoCore 시험은 화면을 쓰지 않으므로 Paseo 공용 규칙대로 시험용 컴퓨터 도구로 돌린다. 명령은 `swift test --disable-sandbox --package-path apps/macos/HejoCore`다.
- HejoApp 시험과 앱 실행은 시험용 컴퓨터로 보내지 않는다(창을 띄우는데 그 화면은 사용자가 쓰고 있다).
- 테스트는 임시 `HERMES_HOME`에서만 돈다. 실제 `~/.hermes`, 실제 키체인, 실제 트랙패드에 의존하지 않는다.
- `~/.hermes` 접근 허용 범위: 계약 조사 때는 `~/.hermes/hermes-agent/` 아래 소스 읽기만 허용한다. 그 밖의 `~/.hermes` 접근, 호스트의 `hermes` 명령 실행, 호스트 Hermes 웹앱 실행은 금지다. 구현·시험 단계에서는 임시 `HERMES_HOME`만 쓴다.
- Hermes 실행 예외(업데이트 전 호환 검사, 2026-12-12 사용자 승인): `bash scripts/hermes/check-compat.sh`만 Hermes를 실행할 수 있다. 조건은 셋이다. (1) 공식 저장소에서 새로 내려받은 복제본을 임시 폴더의 가상 환경에 설치해 쓴다. (2) 임시 `HOME`·`HERMES_HOME`에서 가짜 모델 서버(`scripts/hermes/fake_model_server.py`)로만 돌린다. (3) 임의 루프백 포트를 쓰고 9119는 쓰지 않는다. 실제 `~/.hermes`·실제 키체인·호스트 서비스(`launchctl`)·호스트 게이트웨이는 건드리지 않고, 외부 네트워크 호출은 막거나 보고서에 적으며, 임시 폴더는 `trap`으로 지운다.
- 문서 대역 표기에는 `$HERMES_HOME`, `127.0.0.1`, `localhost`, `example.com`, `user@example.com`만 쓴다. 문자 기능의 가짜 전화번호는 `010-0000-0000`과 `+821000000000`~`+821000000009`만 쓴다. 사설·CGNAT 대역은 '사설 대역'처럼 말로 쓴다.
