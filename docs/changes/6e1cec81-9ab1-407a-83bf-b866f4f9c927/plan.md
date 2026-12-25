# 옛 hejo 연결 기록 정리 계획

- 작업 ID: 6e1cec81-9ab1-407a-83bf-b866f4f9c927 · 진행 방식: 병렬개발 · 위험도: **고위험**(실제 데이터 삭제)
- 판: 2판(계획 검증 1차 지적 반영, [plan-review.md](plan-review.md))
- 기준: `origin/main` 커밋 `26534001ff634692f5d76245286af2d8bd2d99e3`
- 사용자 결정(2026-12-25): "정리 도구로 지금 지우기". 이번 한 번 `~/.hermes`의 세션 DB와 `sessions.json`을 읽고 고치는 것, 게이트웨이 재시작까지 승인했다.

## 1. 원인과 현재 상태

- 삭제한 옛 플러그인 `hejo`는 메신저 플랫폼 `hejo`로 동작했고, Hermes에 대화 연결 기록을 남겼다. 지금은 그 플랫폼이 등록되지 않아 게이트웨이가 시작할 때마다 `'hejo' is not a valid Platform` 경고를 한 건씩 남긴다.
- Hermes는 이런 기록을 지우지 않고 보관했다가 다시 저장한다(Hermes `bfc3c81caa`, `gateway/session_persistence.py`의 `_keep_unparsed_route`, `_routing_data_locked`). 그래서 건수가 늘 같다.
- 읽기 전용 조회 결과(2026-12-25):

| 위치 | 전체 | hejo |
|---|---|---|
| `$HERMES_HOME/state.db`의 `gateway_routing` | 633 | 202 |
| `$HERMES_HOME/sessions/sessions.json` | 464 | 202(DB와 키가 모두 같음) |
| 각 프로필의 `state.db` | - | 0 |

- 마지막 사용은 2026-11-15부터 2026-12-11까지다. 정지 표시, 재개 대기, 진행 중인 차례는 모두 0건이다.

## 2. 범위와 소유

- 한다: 연결 기록 202건을 DB와 `sessions.json`에서 함께 지운다. 한쪽만 지우면 다음 시작 때 `sessions.json`에서 되살아난다.
- 하지 않는다: 옛 대화 내용(`sessions`·메시지) 삭제, 다른 플랫폼의 기록·보관 기간 설정·Hermes 코드·HEJO 플러그인·앱 변경, 옛 플러그인 재설치.

### 소유 칸 점검표

| 자료 | 칸 | 공식 원본 | 쓰기 주체 | 수명 |
|---|---|---|---|---|
| 연결 기록 | 개인(Hermes 소유) | `$HERMES_HOME/state.db`의 `gateway_routing` | Hermes. 이번 한 번만 정리 도구 | 이번에 삭제 |
| `sessions.json` | 개인(Hermes 소유) | 위 DB의 사본 | Hermes. 이번 한 번만 정리 도구 | Hermes가 저장할 때마다 다시 씀 |
| 정리 백업 | 개인 | `$HERMES_HOME/backups/` 아래 새 폴더(0700) | 정리 도구 | 사용자가 지울 때까지 |
| 정리 도구·시험·설명 | 공용(저장소) | `scripts/hermes/` | 개발자 | 저장소와 같음. 개인 값은 담지 않음 |

### 기존 규칙과의 관계

이번 승인은 아래 세 규칙의 **일회성 예외**다. 규칙 자체는 바꾸지 않는다.

| 규칙 | 처리 |
|---|---|
| AGENTS.md: `~/.hermes` 접근과 호스트 `hermes` 실행 금지 | 6절에 적은 조회·정리·정지·시작에만 예외를 적용한다 |
| `docs/ARCHITECTURE.md` 4절: Hermes 세션은 Hermes만 쓴다 | 표를 고치지 않는다. 앱·플러그인·설치 과정은 계속 쓰지 않는다 |
| `scripts/hermes/README.md` 안전 규칙: 실제 호스트 도구는 읽기 전용 둘뿐 | 아래 예외 문장을 덧붙인다 |

README 안전 규칙의 첫 항목 뒤에 넣을 내용: "예외: `clean_legacy_routes.py`는 삭제한 옛 `hejo` 플러그인의 연결 기록을 지우려고 2026-12-25 사용자 승인으로 실제 호스트에 한 번 썼다. 쓰기 명령은 `--home`을 명시해야 하고 게이트웨이가 멈춰 있어야 한다. 다시 쓰려면 새 승인이 필요하며 설치·업데이트 스크립트에서 부르지 않는다." 도구의 쓰임새와 종료 코드는 별도 절에 짧게 적는다. 실제로 정리하지 못했다면 "썼다"를 사실에 맞게 고친다.

`customer-channel.sh enable`처럼 실제 홈을 무조건 거부하지는 않는다. 이 도구의 목적이 실제 홈 정리이기 때문이다. 대신 `--home` 명시, 건수 일치, 게이트웨이 정지, 백업을 모두 요구한다.

### 대안

| 대안 | 판정 | 이유 |
|---|---|---|
| Hermes `sessions repair-profiles --apply` | 기각 | 프로필 이름이 어긋난 기록만 다루고 플랫폼은 보지 않는다 |
| 옛 세션 삭제 | 기각 | 대화 내용까지 사라진다 |
| 보관 기간 단축 | 기각 | 다른 메신저 대화에도 적용된다 |
| 연결 기록만 지우는 작은 도구 | 채택 | 대상이 좁고 되돌릴 수 있다 |

## 3. 도구 계약(두 갈래가 함께 따른다)

파일은 `scripts/hermes/clean_legacy_routes.py` 하나다. 표준 라이브러리만 쓰고 `python3 -I`로 돈다. 플랫폼 이름 `hejo`는 상수로 고정한다.

```
clean_legacy_routes.py [--home DIR]                                    # 조회만(기본)
clean_legacy_routes.py --home DIR --apply --expect N --backup-dir DIR   # 정리
clean_legacy_routes.py --home DIR --restore DIR                         # 연결 기록 되돌리기
```

- 조회의 `--home` 기본값은 `$HERMES_HOME`, 없으면 `~/.hermes`. **`--apply`와 `--restore`는 `--home`을 명시해야 하며**, 환경 변수로 대신할 수 없다.
- 조회는 잠금이 필요 없고 DB를 읽기 전용(`mode=ro`)으로 연다.

### 3.1 자료 모양

`$HERMES_HOME/state.db`의 표(Hermes `persistence/sqlite/_schema_ddl.py`와 같음). DB는 WAL 방식이다.

```sql
CREATE TABLE gateway_routing (
    scope TEXT NOT NULL DEFAULT '',
    session_key TEXT NOT NULL,
    entry_json TEXT NOT NULL,
    updated_at REAL NOT NULL,
    PRIMARY KEY (scope, session_key)
);
```

- `scope`: 빈 문자열이거나 폴더 경로 문자열. 같은 `session_key`가 다른 `scope`에도 있을 수 있다.
- `updated_at`: 유닉스 초(실수).
- `entry_json`: 객체. 도구가 보는 필드는 `platform`과 `origin.platform`뿐이다. 그 밖의 필드는 해석하지 않고 원문 그대로 다룬다.

대상 기록의 예(가짜 값, `session_key`는 `agent:kai:hejo:dm:room:r1:t1`):

```json
{"session_key": "agent:kai:hejo:dm:room:r1:t1", "session_id": "20260101_000000_aaaa0001",
 "created_at": "2026-01-01T00:00:00", "updated_at": "2026-01-02T00:00:00",
 "platform": "hejo", "chat_type": "dm", "metadata": {}, "suspended": false,
 "origin": {"platform": "hejo", "chat_id": "room:r1:t1", "chat_name": "예시", "chat_type": "dm", "user_id": "u1"}}
```

`$HERMES_HOME/sessions/sessions.json`은 최상위가 객체다. 첫 항목은 문자열 값인 `_README`이고, 나머지는 `session_key`를 키로 하고 `entry_json`과 같은 모양의 객체를 값으로 둔다. `_`로 시작하는 키는 기록이 아니므로 세지도 지우지도 않는다. UTF-8이며 들여쓰기는 2칸, 권한은 0600이다.

`$HERMES_HOME/gateway.lock`은 일반 파일이다. 실행 중인 게이트웨이가 `fcntl.flock`으로 잡고 있고, 멈춰도 파일은 남는다.

### 3.2 대상 판정

조건은 셋이다. **K** 키가 `^agent:[^:]+:hejo:`에 맞는다. **O** `origin.platform`이 `hejo`다. **P** `platform`이 `hejo`다.

| 상황 | 분류 | 예 |
|---|---|---|
| K·O·P 모두 맞음 | 대상 | 위의 예 |
| 셋 다 아님 | 그 밖 | 키 `agent:kai:telegram:dm:42`, 두 필드 모두 `telegram` |
| 일부만 맞음 | 애매함 | 대상 키인데 `platform`이 `telegram`이거나 없음. 대상 키인데 `origin`이 없음. 키는 `agent:kai:telegram:…`인데 두 필드가 `hejo` |
| JSON을 읽지 못하거나 객체가 아님 | K면 애매함, 아니면 그 밖 | 대상 키에 `entry_json`이 `{broken` |
| `sessions.json`에만 있는 대상(DB의 어느 `scope`에도 그 키의 대상이 없음) | 애매함 | 되돌리기로 복구할 수 없어서다 |

`ambiguous`는 DB와 `sessions.json`의 애매한 기록을 각각 세어 더한 값이다.

### 3.3 출력과 종료 코드

- 모든 명령은 표준 출력에 네 줄을 낸다: `db_total=<수>`, `db_target=<수>`, `mirror_target=<수>`, `ambiguous=<수>`. `db_total`은 표의 모든 행 수다. 정리와 되돌리기에서는 시작할 때의 값이다. 거부하거나 실패하면 이 줄이 없을 수 있다.
- 정리 성공은 `deleted_db=<수>`와 `deleted_mirror=<수>`를, 되돌리기 성공은 실제로 넣은 수 `restored_db=<수>`를 더 낸다.
- 어디에도 키·세션 id·scope·이름을 출력하지 않는다. 오류는 표준 오류에 이유만 적는다.

| 코드 | 뜻 | 경우 |
|---|---|---|
| 0 | 성공 | 대상이 0건인 조회, `--expect 0`이고 대상이 0건인 정리 포함 |
| 1 | 실행 실패 | `state.db`가 없거나 SQLite가 아님, 다른 연결의 쓰기 잠금이 10초 안에 풀리지 않음, 백업·삭제 도중 오류나 자료 변경 |
| 2 | 사용법 오류 또는 거부 | `--home` 없는 쓰기, `--expect`나 `--backup-dir` 없는 `--apply`, `--apply`와 `--restore` 동시 사용, 잠금을 잡지 못함, 잠금 파일 없음, 수 불일치, 애매함, 읽을 수 없거나 최상위가 객체가 아닌 `sessions.json`, 이미 있는 백업 폴더, 읽을 수 없는 `rows.json` |

코드 2에서는 DB·`sessions.json`이 그대로이고 백업 폴더도 만들지 않는다. 코드 1에서도 DB의 기록은 그대로다. 백업을 시작한 뒤의 실패라면 백업 폴더가 남을 수 있다. 조회는 `state.db`가 없어도 새로 만들지 않는다.

### 3.4 정리 순서

1. `gateway.lock`에 `fcntl.flock(LOCK_EX | LOCK_NB)`를 건다. Hermes의 상태 조회도 이 잠금을 순간적으로 잡으므로 0.1초 간격으로 최대 5초 다시 시도한다. 그래도 안 되면 거부한다. 성공하면 끝날 때까지 잡아 둔다. 파일을 만들거나 내용을 고치지 않는다.
2. 대상을 읽고 3.3의 거부 조건을 모두 확인한다.
3. 백업 폴더(0700)에 0600 파일로 저장한다. **쓰기 트랜잭션을 열기 전**에 하므로 다른 Hermes 프로세스의 쓰기를 막지 않는다.
   - `rows.json`: 지울 행의 `scope`, `session_key`, `entry_json`, `updated_at`을 담은 객체의 배열. `entry_json`은 원문 문자열 그대로 둔다
   - `sessions.json`: 원본의 바이트 사본(있을 때)
   - `state.db`: SQLite 백업 기능으로 만든 전체 사본. `PRAGMA quick_check`가 `ok`여야 한다
4. 대기 시간 10초로 `BEGIN IMMEDIATE`를 연다. 대상을 다시 읽어 2단계와 다르면 롤백하고 코드 1로 끝낸다.
5. 행마다 `scope`, `session_key`, `entry_json`이 모두 읽은 값과 같을 때만 지운다. 지운 수가 다르면 롤백한다.
6. `sessions.json`에서 대상만 뺀 새 파일을 같은 폴더에 0600으로 쓰고 바꿔치기한다. 나머지 항목의 값과 순서는 그대로 둔다. 파일이 없으면 건너뛴다. 임시 파일을 남기지 않는다.
7. 커밋한다. 6번 뒤 커밋이 실패해도 DB에 기록이 남아 처음 상태로 돌아갈 뿐 잃는 것은 없다.

되돌리기는 1번과 같은 잠금을 잡고 `rows.json`의 행을 한 트랜잭션에서 `INSERT OR IGNORE`로 넣는다. `sessions.json`은 고치지 않는다. 게이트웨이가 DB에서 다시 만든다.

## 4. 수락 기준과 시험

자동 시험은 임시 `HERMES_HOME`과 3.1의 표로 만든 SQLite 파일로만 돈다. 도구는 하위 프로세스로 실행하고, 임시 폴더는 끝나면 지운다. 시험이 `HOME`과 `HERMES_HOME`도 임시 폴더로 바꿔 실제 홈에 닿지 않게 한다.

실행 명령: `python3 scripts/hermes/test_clean_legacy_routes.py -v`(종료 코드 0이 통과)

| ID | 기준 | 시험 |
|---|---|---|
| AC-1 | 조회는 `state.db`, `sessions.json`, `gateway.lock`을 바꾸지 않고 수만 출력한다. 다른 파일도 만들지 않는다(SQLite의 `-wal`·`-shm`은 제외) | 자동 |
| AC-2 | 정리하면 대상만 DB와 `sessions.json`에서 사라진다. 다른 플랫폼 행, 다른 표, `_README`는 그대로다. 다시 쓴 `sessions.json`은 0600이고 나머지 항목의 순서가 같다. 같은 키가 두 `scope`에 있어도 모두 처리한다 | 자동 |
| AC-3 | 3.3의 코드 2 경우마다 종료 코드가 2이고 아무것도 바뀌지 않는다. 애매함은 3.2의 변형(플랫폼 불일치, `origin` 없음, 키 불일치, 깨진 JSON, 사본에만 있음)을 각각 확인한다. 잠금 거부는 `--apply`와 `--restore` 모두 확인한다 | 자동 |
| AC-4 | 백업에 세 파일이 있고 권한이 0700·0600이다. 되돌리면 지운 행이 네 열 모두 원래 값으로 돌아온다. 두 번째 되돌리기는 `restored_db=0`이고 결과가 같다 | 자동 |
| AC-5 | `sessions.json`이 없어도 정리된다. 정리 뒤 다시 조회하면 대상이 0이다. 표준 출력과 표준 오류에 키·세션 id가 없다 | 자동 |
| AC-6 | `state.db`가 없거나 SQLite가 아니면 코드 1이고, 다른 연결이 쓰기 잠금을 쥐고 있으면 정리가 코드 1로 끝나며 DB와 `sessions.json`이 그대로다. 잠금이 1초 뒤 풀리면 정리가 성공한다(게이트웨이 잠금 재시도) | 자동 |
| AC-7 | 실제 환경에서 재시작 뒤 새 시작 로그의 해당 경고가 0건이고 DB와 `sessions.json`의 대상도 0건이다 | 실제 실행(증거 수준 3) |
| AC-8 | 재시작 뒤 메신저 연결 상태가 정리 전과 같고, 기본·프로필 DB의 `sessions` 행이 줄지 않으며, HEJO 웹이 응답한다 | 실제 실행(증거 수준 3) |

## 5. 갈래

두 갈래는 3절과 4절만 보고 동시에 시작한다. 선행 관계는 없다. 시험을 따로 쓰면 도구 작성자의 오해가 시험에 그대로 옮겨지는 것을 막을 수 있다. 더 나누면 한 파일을 여럿이 고치게 되어 나누지 않는다.

| 갈래 | 파일 | 할 일 |
|---|---|---|
| T1 | `scripts/hermes/clean_legacy_routes.py` | 3절 계약 구현 |
| T2 | `scripts/hermes/test_clean_legacy_routes.py` | AC-1~AC-6 시험(`unittest`). T1 파일은 읽지 않는다 |

이 대화만 고칠 파일: `scripts/hermes/README.md`(2절의 예외 문장과 도구 설명), 이 작업 문서 폴더.

하위 에이전트는 실제 `~/.hermes`에 접근하지 않고 Hermes나 게이트웨이를 실행하지 않는다. 담당 파일은 Write/Edit로만 수정한다. 셸로 파일을 고치지 않는다.

## 6. 통합과 실제 정리(이 대화가 한다)

1. `origin/main`에서 별도 worktree와 브랜치 `hejo/legacy-route-cleanup`을 만든다. 현재 폴더의 다른 작업은 건드리지 않는다.
2. 두 갈래를 합치고 코드를 직접 읽는다. 4절의 시험 명령, `check-private.sh`와 `--self-test`, `check-examples.py`를 돌린다. 앱과 플러그인은 바뀌지 않으므로 그 전체 시험은 대상이 아니다. 통과하면 커밋한다.
3. 실제 환경을 조회한다. `db_target=202`, `mirror_target=202`, `ambiguous=0`이 아니면 멈추고 보고한다.
4. 정리 전 상태를 기록한다.
   - 진행 중인 답과 연결 상태: `python3 -I -c 'import json,os;s=json.load(open(os.path.expanduser("~/.hermes/gateway_state.json")));print(s["pid"],s["gateway_state"],s["active_agents"],{k:v.get("state") for k,v in s["platforms"].items()})'`
   - `sessions` 행 수: 기본 DB와 각 프로필 DB를 `mode=ro`로 열어 `select count(*) from sessions`
   - `active_agents`가 0이 아니면 1분 간격으로 다시 보고, 30분 안에 0이 되지 않으면 멈추고 보고한다.
5. `hermes gateway stop`으로 멈춘다. 이 명령은 진행 중인 작업이 있으면 종료 1로 거부한다. **`--interrupt`·`--yes`는 쓰지 않는다.** 거부하면 아무것도 바뀌지 않았으므로 4단계로 돌아가 기다린다.
6. 도구로 정리한다: `python3 -I scripts/hermes/clean_legacy_routes.py --home "$HOME/.hermes" --apply --expect 202 --backup-dir "$HOME/.hermes/backups/legacy-hejo-routes-<날짜시각>"`. 잠금 때문에 거부되면 게이트웨이가 정말 멈췄는지 확인하고 한 번만 다시 실행한다.
7. 정리의 성공 여부와 관계없이 바로 `hermes gateway start`로 다시 켠다. 정지할 때 launchd 등록이 풀리므로 저절로 다시 켜지지 않는다.
8. 시작을 확인한다. 4단계의 상태 명령에서 `pid`가 새 값이고 `gateway_state`가 `running`이어야 한다. `launchctl print "gui/$(id -u)/ai.hermes.gateway"`에도 등록돼 있어야 한다. 최대 2분 기다린다.
   - 실패하면 `hermes gateway start`를 한 번 더 실행한다. 그래도 켜지지 않으면 **다른 작업을 하지 않고 즉시 사용자에게 알린다.** 메신저와 직원이 멈춘 상태라는 점, 마지막 오류, 직접 실행할 명령을 함께 전한다.
9. AC-7과 AC-8을 확인하고 결과를 `impl-report.md`에 적는다. README 예외 문장이 실제 결과와 맞는지 보고 문서를 커밋한다.

멈춘 동안에는 메신저와 HEJO 직원이 답하지 않는다.

### 되돌리기

- 메신저 연결이나 다른 대화에 이상이 생기면 게이트웨이를 멈추고 `--restore`로 기록만 되돌린 뒤 다시 켠다.
- `state.db` 전체 사본은 DB 자체가 손상됐을 때만 쓴다. 이 사본으로 덮으면 그 뒤의 대화가 사라지므로 먼저 사용자에게 묻는다.
- 백업에는 개인 대화가 들어 있으므로 저장소에 넣지 않는다. 지우는 시점은 결과 보고에서 사용자에게 맡긴다.

## 7. 남은 위험

- `gateway_routing`은 Hermes의 비공개 저장 구조다. 도구는 이번 정리에만 쓰고 설치·업데이트 과정에 넣지 않는다.
- 이 대화가 통합하므로 점검은 자체 점검이다. 고위험 작업이라 다른 모델이나 사용자가 구현을 독립 검토하기 전까지 판정은 최대 "부분 완료"다. 계획 검증은 이 검토를 대신하지 않는다.
