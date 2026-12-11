# scripts/hermes

Hermes 웹앱 설치·서비스·되돌리기 도구(bash 3.2, python3 표준 라이브러리). 개인 경로·계정·주소는 `$HOME`·`$HERMES_HOME`·명령 출력에서 계산한다.

## 게이트 모드 켜기(다른 Mac에서 Tailscale HTTPS로 접속)

전제: `tailscale serve`에 HTTPS 9119 → `127.0.0.1:9119` 매핑이 이미 있고 그 포트에 Funnel(인터넷 공개)이 없다. 도구는 serve·Funnel 설정을 바꾸지 않고 어긋나면 안내만 하고 멈춘다.

1. 해시를 만든다. 비밀번호는 터미널에서 직접 입력한다(화면·인자·로그에 남지 않음).

   ```
   bash scripts/hermes/gate.sh hash
   # HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=scrypt$16384$8$1$<salt>$<dk>   (예시 모양)
   ```

2. 자격 파일을 권한 600으로 직접 만든다(저장소 밖). 평문 비밀번호 변수는 거부된다.

   ```
   HERMES_DASHBOARD_BASIC_AUTH_USERNAME=example-user
   HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=scrypt$16384$8$1$<salt>$<dk>
   ```

   `chmod 600 <파일>`

3. 켠다. 서명 비밀은 없으면 자동 생성되어 `$HERMES_HOME/hejo_app/gate.env`(권한 600)에만 저장된다. 서비스가 게이트 모드로 다시 등록되고, `/api/status`의 `auth_required: true`를 30초 안에 확인한다. 실패하면 자동으로 되돌린다.

   ```
   bash scripts/hermes/gate.sh enable --credentials-file <파일>
   ```

4. 다른 Mac에서 보는 것과 같게 확인한다(비인증 `/api/plugins/hejo_app/health` 401, `/login` 200).

   ```
   bash scripts/hermes/gate.sh probe
   bash scripts/hermes/gate.sh status     # 값 없이 존재·권한·모드만 출력
   ```

5. 되돌리기

   ```
   bash scripts/hermes/gate.sh disable                          # gate.env 삭제, 서비스를 루프백 모드로 재등록
   bash scripts/hermes/rollback.sh --yes [--restore-config]     # 전체 되돌리기
   ```

   `rollback.sh` 순서: 게이트 해제 → `hejo_app` 끄기 → `hejo` 켜기 → 플러그인 폴더 제거 → 서비스 해제. `config.yaml` 전체 복원은 `--restore-config`를 줄 때만 한다. 플러그인 DB와 `hejo-test-` 프로필은 지우지 않는다.

## 기타 도구

- `deps-snapshot.sh <라벨>`: Hermes 환경 패키지 목록을 읽기 전용으로 `../hejo-logs/stage4/deps-<라벨>.txt`에 저장(`$HEJO_STAGE4_DIR`로 변경). 라벨이 `after`면 `before`와 비교해 `deps-diff.txt`를 남긴다. `install.sh`가 플러그인 켜기 앞뒤로 부른다.
- `gate-read.sh [--username <이름>] [--password-file <권한 600 파일>] <경로>`: 게이트 모드(`auth_required: true`)용 읽기 전용 도구. `POST /auth/password-login`으로 로그인한 뒤 허용된 GET 하나(`/api/status`, 플러그인 `/health`·`/projects`·`/projects/<id>`·`/summary`)만 읽어 JSON을 출력한다. 고객 채널 상태는 `GET /projects/<id>` 응답의 `customer_channel`로 읽는다(`/projects/<id>/customer-channel`에는 PUT·DELETE만 있고 GET이 없어 허용하지 않는다). 그 밖의 경로·메서드는 요청 전에 거절한다. 비밀번호는 권한 600 파일 또는 숨김 입력으로만 받고, 쿠키는 권한 700 임시 폴더에만 두었다가 끝날 때 지운다. 대상은 `127.0.0.1`·`localhost`만. 종료 코드: 2 거절·입력 오류, 3 게이트 꺼짐, 4 로그인 401, 5 로그인 429, 6 연결 실패, 7 대상이 200이 아님, 8 세션 거부(재시도 없음). `--self-test`는 `fake_hermes_server.py`의 게이트 흉내(`gatemode*`)로 `127.0.0.1` 임시 포트에서 시험한다(Hermes 대시보드를 띄우지 않는다). 실제 대시보드와의 호환은 미검증.
- `e2e-gate.sh [커밋]`: 시험 전용. 임시 `HERMES_HOME`·빈 포트에 게이트 모드 대시보드를 띄워 `swift test --filter GateE2E`를 돌리고, 끝나면 프로세스와 임시 폴더를 정리한다. 시험 파일이 없으면 "시험 없음"과 종료 코드 3.
- `service.sh install|restart|uninstall|status`: 사용자 LaunchAgent(`app.hejo.hermes-web`) 등록·해제. `install`·`restart`는 `bootout` 뒤 서비스가 `launchctl print`에서 사라지고 포트가 풀릴 때까지(최대 30초, `HEJO_BOOTOUT_WAIT_SECONDS`) 기다린 뒤 `bootstrap`하고, `bootstrap`이 실패하면 2초씩(`HEJO_BOOTSTRAP_RETRY_DELAY`) 쉬며 최대 3회(`HEJO_BOOTSTRAP_RETRIES`, 처음 시도 뒤 재시도 3번이라 총 4번까지) 다시 시도한다. `restart`도 같은 경로(`kickstart`를 쓰지 않는다)이고 등록돼 있지 않으면 거부한다.
- `test-service-race.sh`: 위 경합을 가짜 `launchctl`·`lsof`(임시 `PATH` 맨 앞, 임시 `HOME`)로 흉내 내는 시험. 실제 `launchctl`은 부르지 않는다. 종료 코드 0 통과.

## 직원 설정 쓰기 E2E (R7) — `e2e-settings.sh`

승인 모드·승인 시간 제한·추론·툴셋 하나·스킬 하나를 바꿨다가 되돌리며 플러그인 `PUT /agents/{p}/config`·`PUT .../toolsets|skills/...` → `GET /agents/{p}/config`로 다시 읽어 단정한다. **모델은 쓰지 않고 읽기만 한다**(Hermes `model` 섹션 덮어쓰기 위험, 계약 6절). 추론은 허용 값(`minimal`·`low`·`medium`·`high`·`xhigh`·`max`·`ultra`)으로 바꾸고, 되돌릴 때 원래가 `null`이면 `null`, 값이면 그 값(`none` 포함)을 쓴다. 쓰기 전에 원래 값을 그대로 한 번 써서 되돌리는 쓰기가 받아지는지 확인하고, 받아지지 않으면 추론은 쓰지 않고 건너뛴다.

```
bash scripts/hermes/e2e-settings.sh                 # 기본: 시험 대시보드(실제 호스트에 쓰지 않음), 플러그인은 HEAD 커밋 것
bash scripts/hermes/e2e-settings.sh --worktree      # 같은 모드, 플러그인은 작업 폴더 것(커밋 전 확인)
bash scripts/hermes/e2e-settings.sh --rev <커밋>
bash scripts/hermes/e2e-settings.sh --real          # 실제 호스트 루프백 웹앱의 hejo-test-1 에만 쓴다
```

- **시험 대시보드(기본):** 임시 `HERMES_HOME`·임시 `HOME`·빈 루프백 포트·매 실행 새로 만드는 시험 세션 토큰(루프백 모드, 출력하지 않음)으로 `hermes dashboard`를 띄우고 임시 프로필 `hejo-test-1`(대상)과 `hejo-test-other`(구경꾼)을 만든다. 이 모드는 `off`(승인 끔)와 추론 `none` 쓰기도 해 본다. 첫 기동은 격리 런타임 준비로 1~2분 걸릴 수 있다(최대 240초 대기). 끝나면 프로세스 그룹·임시 폴더·포트를 정리하고 확인한다.
- **`--real` 가드(쓰기 전, 하나라도 어긋나면 종료 코드 4·쓰기 0건):** 루프백 세션 토큰을 읽을 수 있음(게이트 모드 아님, `auth_required: false`), 플러그인 `/health` 200, `GET /agents`에 `hejo-test-1`이 있음, `$HERMES_HOME/profiles/hejo-test-1` 폴더가 있음. 대상 프로필은 스크립트 상수 하나이고 바꾸는 인자가 없다. `off`와 추론 `none`은 실제 호스트에서는 쓰지 않는다.
- **원래 값 기록·복원:** 시작 전 원래 값을 권한 600 임시 파일(`mktemp`, 저장소·보고서 밖)에 기록하고, 단정이 실패하거나 중단돼도(`trap`·`SIGTERM`) 원래 값으로 복원을 시도하며 복원 뒤 다시 읽어 전체가 같은지 단정한다. 복원이 안 되면 파일을 남기고(이름만 알림) 종료 코드 5.
- **다른 프로필·전역 `config.yaml`:** 실행 전후 sha256을 계산해 같은지 단정한다. 로그에는 `다른 프로필 #n`·`전역 설정` 라벨과 해시 앞 12자리, 일치/불일치만 쓴다(이름·경로·값 없음).
- 로그에는 설정 값·경로·토큰을 쓰지 않는다. 종료 코드: 0 통과, 1 단정 실패(복원은 함), 2 사용법, 4 가드 실패, 5 복원 실패.
- `test-real-mode-guards.sh`: `--real` 모드의 가드·복원·해시·신호 중단을 가짜 서버(`fake_hermes_server.py`, 임시 포트)로 시험한다. 실제 호스트·모델은 쓰지 않는다.

## `steer`(⌥↩) 실측 (F3) — `measure-steer.sh`

```
bash scripts/hermes/measure-steer.sh --real
```

시험 대시보드에는 모델이 없어 `--real` 전용이다(없으면 아무것도 하지 않고 종료 코드 2). 실제 호스트 루프백 웹앱에서 `hejo-test-1`에게만 짧은 메시지 2개를 보낸다: A(`mode: queue`) → A 답이 진행 중일 때 B(`mode: steer`, 답 끝에 임의 표식 한 단어를 적어 달라는 요청). 이벤트(SSE)와 메시지 목록으로 A 답이 `cancelled`로 끊겼는지(`.interrupts`), 하나의 답에 합쳐져 B 요청이 반영됐는지(`.steers`), 따로 이어졌거나(queued) 판단 불가인지(`.unknown`)를 분류해 세 줄을 출력한다: `busy_input_mode: <값 하나>`(읽기만, 비어 있거나 모르는 값이면 Hermes처럼 실효 값 `interrupt`), `결과: .steers|.interrupts|.unknown`, `근거: <한 줄>`.

- **사전 준비(구현 담당):** `hejo-test-1`이 이미 멤버인 기존 HEJO 프로젝트가 있어야 한다. 없으면 모델 호출 전에 사유를 출력하고 종료 코드 4로 멈춘다(프로젝트를 만들지 않는다). 시험 주제는 그 프로젝트 안에 시험 전용 제목으로 만들고, 끝나면(실패·중단 포함) 보관(archive)한다.
- 모델 호출은 메시지 2개까지다(A가 B 전송 전에 끝나면 B는 보내지 않고 `.unknown`). 수신자는 `to: ["hejo-test-1"]` 하나. 메시지 본문·직원 답·토큰·경로는 출력하지 않는다(표식 포함 여부만 메모리에서 판정).
- 직원 설정(`display.busy_input_mode` 포함)은 쓰지 않는다. 게이트 모드(`auth_required: true`)면 중단한다.
- 환경 변수(시험용): `HEJO_STEER_GRACE_SECONDS`(기본 8), `HEJO_STEER_SETTLE_TIMEOUT`(180), `HEJO_STEER_LIVE_TIMEOUT`(60), `HEJO_STEER_MIN_LIVE_SECONDS`(1.5).
- 분류 로직(`measure_steer.py`의 `classify`)과 가드는 `test-real-mode-guards.sh`가 가짜 서버로 시험한다.

## Hermes 프로젝트 DB 등록 확인 (F4) — `check-projects-db.sh`

```
bash scripts/hermes/check-projects-db.sh              # 실제 $HERMES_HOME 읽기 전용
bash scripts/hermes/check-projects-db.sh --self-test  # 임시 폴더의 가짜 DB로 검사기 자체 시험
```

플러그인 DB(`$HERMES_HOME/hejo_app/hejo.db`)의 프로젝트 작업 폴더가 각 멤버 프로필의 Hermes 프로젝트 DB(`default`는 `$HERMES_HOME/projects.db`, 그 밖은 `$HERMES_HOME/profiles/<이름>/projects.db`)에 (보관되지 않은 프로젝트로) 등록돼 있는지 `sqlite3 -readonly`로만 확인한다. 출력은 개수뿐이다(경로·프로젝트 이름·프로필 이름 없음): 작업 폴더가 있는 프로젝트 수, 확인한 쌍(프로젝트 × 멤버 프로필) 수, 등록됨, 미등록, 그리고 미등록의 사유별 개수 네 줄.

- 미등록 사유(네 개를 더하면 미등록 개수): 프로필 DB 파일 없음 / 프로필 DB 읽기 실패(손상·표 없음) / 프로필 DB는 있으나 해당 폴더 없음 / 해당 폴더가 보관(archived)된 프로젝트에만 있음.
- 9단계에서 플러그인이 시작·이행 때 등록을 보충하므로, 실제 호스트에서는 보충 전후에 한 번씩 실행해 개수를 비교한다(구현 담당이 수행).
- 프로필 `config.yaml` 해시 전후 비교는 이 도구가 하지 않는다. `e2e-settings.sh`의 해시 절차(다른 프로필·전역 `config.yaml`의 sha256을 실행 전후에 계산해 라벨과 앞 12자리만 기록)와 같은 방식으로 수동·구현 담당이 한다.
- 읽기 폴백: DB는 먼저 `sqlite3 -readonly`로 읽고, 실패하면 `file:<경로>?mode=ro&immutable=1`(경로는 퍼센트 인코딩)로 한 번 더 읽는다(플러그인 DB·프로필 DB 모두, 둘 다 쓰기 없음). 마지막 연결이 닫힌 WAL 모드 DB는 `-wal`/`-shm` 파일이 없어 `-readonly` 읽기가 `unable to open database file (14)`로 실패하지만 immutable 읽기는 되기 때문이며, 둘 다 실패해야 '읽기 실패'로 센다.
- 종료 코드: 0 전부 등록됨, 1 미등록 있음, 2 사용법, 3 플러그인 DB 없음·읽기 실패.
- `--self-test`는 WAL 모드 프로필 DB(-wal/-shm 없음, 폴더 쓰기 불가)가 '등록됨'으로 세어지는지와 손상 파일이 폴백 뒤에도 '읽기 실패'인지도 단정하고, 그 밖에 보관 전용·폴더 없음·DB 없음·손상 파일·사유 혼합·플러그인 DB 없음/손상·읽기 전용(해시 불변)·출력에 이름 없음을 단정한다.

## 고객 채널(10단계 G) — `customer-channel.sh`·`e2e-customer.sh`

흑우의 고객 DM(인스타그램·네이버 톡톡)이 HEJO 프로젝트의 고객 주제로 들어오게 하는 **Conduit 전환**의 운영 도구다. **실제 호스트에서는 `status`만 쓴다.** 실제 전환(`enable`에 해당하는 일)은 이 도구가 하지 않으며 계획 담당이 사용자 승인 뒤 별도 절차로 한다(이 도구의 `enable`·`disable`은 실제 호스트 홈이면 우회 옵션 없이 거부한다).

**키 위치(team-kit 소스 `conduit_chat.destination`·`project_settings`로 확인, 파일 종류·키 이름만).** 둘 다 프로필 폴더가 아니라 **루트 홈(`$HERMES_HOME`)** 아래라 흑우 프로필만이 아니라 같은 루트 홈을 쓰는 모든 프로필에 적용된다(team-kit이 프로필 홈에서 불러도 두 단계 위 루트 홈을 쓴다).

| 무엇 | 파일(YAML, JSON도 읽힘) | 키 |
| --- | --- | --- |
| 흑우 전환 값 | `$HERMES_HOME/owner/policy.yaml`(소유자 결정 정책) | 최상위 `customer_chat:` 아래 `delivery` — `conduit`이면 Conduit 방식, `hejo`·없음은 기존 방식. 허용 값은 `hejo`·`conduit` |
| 소유자 설정의 고객 채널 | `$HERMES_HOME/owner/vault.yaml`(소유자 금고) | 최상위 `customer_chat:` 아래 `project`(HEJO·Hermes 프로젝트 이름 문자열)·`folder`(고객 세션 `cwd`가 되는 절대 경로, Hermes 홈 밖) |

고객 세션은 흑우 프로필의 `$HERMES_HOME/profiles/<프로필>/state.db`(`sessions.source`가 `instagram`·`naver_talk`)에 있다.

```
bash scripts/hermes/customer-channel.sh status [--home <HERMES_HOME>] [--profile <이름>]          # 읽기 전용
bash scripts/hermes/customer-channel.sh enable  --home <임시 HERMES_HOME> --project <이름> --folder <절대 경로> [--profile <이름>]
bash scripts/hermes/customer-channel.sh disable --home <임시 HERMES_HOME> [--profile <이름>]
bash scripts/hermes/customer-channel.sh --self-test
bash scripts/hermes/e2e-customer.sh
```

- **`status`**(환경 변수 `HERMES_HOME`·`HEJO_CUSTOMER_PROFILE`(기본 `black-cow`) 또는 `--home`·`--profile`): 출력은 예/아니오/키 없음/있음/없음/읽기 실패와 숫자뿐이다. 전환 값이 `conduit`인가(예·아니오·키 없음), 소유자 설정에 프로젝트·폴더 키가 있는가(**존재 여부만**), 그 프로필 `state.db`의 고객 세션 수(전체·뿌리·출처별). 값·고객 이름·경로·세션 id는 출력하지 않는다. 아무 파일에도 쓰지 않는다: `state.db`는 `mode=ro`로 읽고, WAL 모드인데 `-wal`·`-shm`이 없으면(읽기 전용 연결도 `-shm`을 만들 수 있다) 처음부터 `mode=ro&immutable=1`로 읽는다(`check-projects-db.sh`와 같은 폴백).
- **`enable`**(임시 홈 전용): `--home`을 명시하지 않으면 거부(환경 변수 `HERMES_HOME`은 쓰지 않는다). `$HOME/.hermes`와 그 안·밖(윗 폴더·그곳을 가리키는 링크)이면 무조건 거부(종료 코드 4, `--i-know-this-is-real` 같은 우회 옵션 없음). 통과하면 백업(임시 홈 안 `.customer-channel-backup/`, 폴더 700·파일 600, 원래 파일이 없었다는 사실과 sha256 포함) → 두 설정 쓰기(`customer_chat.delivery=conduit`, 소유자 금고의 `project`·`folder`; 다른 키·주석·파일 권한은 그대로) → 다시 읽어 단정 → 값 없이 성공 출력. 단정이 틀리면 백업으로 되돌린다. 고칠 수 없는 파일 모양이면 아무것도 쓰지 않고 거부한다. 백업이 이미 있으면 두 번째 `enable`을 거부한다.
- **`disable`**(같은 거부 규칙): 백업으로 두 파일을 복원하고 복원 해시가 같음(원래 없던 파일은 다시 없음)을 단정한 뒤 백업을 지운다. 해시는 앞 12자리만 출력한다.
- **`--self-test`**: 임시 홈의 가짜 정책·금고·`state.db`(일반·WAL)로 `status` 출력(값 없음·파일 불변·새 파일 없음), `enable`→`status`→`disable` 왕복(복원 sha256 일치·권한), 원래 없던 파일·JSON 모양 파일, 실제 호스트 거부(HOME을 임시 폴더로 바꿔 그 안의 `.hermes`를 '실제 홈'으로 보는 방식 — 실제 `~/.hermes`는 열지 않는다)를 단정한다.
- **`e2e-customer.sh`**: 임시 `HERMES_HOME`·임시 `HOME`에서 **Hermes 파이썬**으로 돈다. 라이브러리 위치는 `plugin/tests/test_stage10_real_library.py`와 같은 환경 변수 `HEJO_HERMES_AGENT_DIR`(기본 `$HOME/.hermes/hermes-agent`)·`HEJO_TEAMKIT_LIB`(기본 `$HOME/.hermes/plugin-store/team-kit/lib`)이고, 파이썬은 `HEJO_HERMES_PYTHON` → `$HEJO_HERMES_AGENT_DIR/venv/bin/python3` → `hermes` 실행 파일이 `exec`하는 인터프리터 순으로 `hermes_state`·`conduit_chat`·`ruamel.yaml` import가 되는 첫 후보를 쓴다(`hermes` 명령은 실행하지 않는다). 흐름: `customer-channel.sh enable`(임시 홈) → team-kit이 같은 값을 읽는지 → 실제 `SessionDB`·`ensure_session`·`append_card`로 **연결 전 고객 세션 3개(옛 카드)** → 연결(PUT, `connected_at` 기록) → 연결 뒤 새 세션 1개(새 카드)와 연결 전부터 있던 옛 세션 1개에 새 카드 → 플러그인 런타임(`build_runtime` + 실제 `HermesCustomerSessions`) 한 주기로 **주제 2개·옛 카드 0개 가져옴·새 카드 2개만 메시지**(origin·세션 묶임)·재실행 중복 없음·보관 뒤 재문의 되살림 단정 → **같은 값 재PUT에 `connected_at` 불변**, DELETE 뒤 재연결하면 `connected_at` 갱신·끊긴 동안의 행(새 세션·옛 세션·기존 주제 세션) 0개 가져옴·재연결 뒤 새 카드만 들어옴 단정(10단계 보완 1, 계약 `CustomerChannel.connected_at`. 서버 시각은 시험 시계로, 행 시각은 임시 `state.db`의 `messages.timestamp`로 통제) → 버튼 글자를 **실제 `GatewayAdapter`**로 보내 가짜 게이트웨이(`tui_gateway.server.dispatch` 대역)가 `session.resume {뿌리 session id, profile}`·`prompt.submit` 글(버튼 글자)을 받고 그 고객 세션의 사용자 턴이 되며 다른 고객 세션엔 없음을 단정 → `disable` 해시 복원 → 임시 폴더 삭제. 단정은 `통과:`/`실패:` 줄, 실패가 있으면 종료 코드 1, 라이브러리·파이썬이 없으면 사유와 종료 코드 3. 출력에 고객 이름·글·경로·값은 없다. 파이썬 프로세스는 `plugin/tests/home_guard.py`를 켜서 읽기 허용 소스 폴더 밖의 실제 `~/.hermes` 접근을 즉시 실패시키고 끝에 0건임을 단정한다.
  - 한계: 사용자 행(`role=user`)은 임시 `state.db`에 쓰지 않는다(Hermes `SessionDB`가 user 행을 읽으면 에이전트 모듈 부트스트랩이 따라와 이 별개 프로세스에서 실제 홈을 열려 한다 — 가드가 막는다). 그래서 사용자 턴은 가짜 게이트웨이가 받은 `prompt.submit` 글·세션으로 단정한다. 어댑터의 프로필·모델 목록처럼 Hermes 웹앱(fastapi)을 거치는 읽기는 가짜 관리자가 한다.
- `test-real-mode-guards.sh`는 `customer-channel.sh`의 실제 호스트 거부 규칙도 같은 방식으로 시험한다(가짜 '실제 홈' 파일 해시·폴더 목록이 거부·`status` 뒤에도 그대로, 임시 홈은 통과).

## 안전 규칙(R7·F3·F4·고객 채널 공통)

- 실제 호스트에 쓰는 것은 `e2e-settings.sh --real`(hejo-test-1의 설정)과 `measure-steer.sh --real`(hejo-test-1의 시험 주제·메시지)뿐이고, 둘 다 `hejo-test-1` 하나만 대상으로 한다. 고객 채널 도구는 실제 호스트에서 `customer-channel.sh status`(읽기 전용)만 쓴다. 시험 대시보드·가짜 서버·가짜 `launchctl` 시험은 실제 `~/.hermes`·키체인·서비스를 쓰지 않는다.
- 모델 값은 쓰지 않는다(`PUT /api/config`에 `model` 키를 보내지 않는다). `display.busy_input_mode`는 읽기만 한다.
- 세션 토큰은 환경 변수(`HEJO_E2E_TOKEN`)로만 넘기고 인자·로그에 남기지 않는다. 대상 주소는 루프백(`127.0.0.1`)만 허용한다.
