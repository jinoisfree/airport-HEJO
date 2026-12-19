# scripts/vault/recovery · 금고 복구 합성 시험

이 폴더는 06A(백업 예약·보관)와 06B·06C(복원) 시험 도구다. 시험 자료는 모두 합성 자료다. 임시 키와 임시 폴더만 쓴다. Hermes 금고 형식과는 관계없다. 실제 금고, 운영 프로필, 실제 키체인은 열지 않는다. `$HERMES_HOME/hejo_app/vault_backups/`는 승인되지 않은 저장 위치이므로 운영 경로에는 쓰지 않는다. 시험이 이 이름을 쓰는 곳은 `schedule_fixture.py`가 임시 HOME 안에 만든 가짜 트리뿐이다.

## 실행

저장소 최상위에서 임시 HOME·HERMES_HOME을 지정하고 돌린다.

```sh
T=$(mktemp -d) && mkdir "$T/h"
HOME="$T" HERMES_HOME="$T/h" plugin/.venv/bin/python -IB -m unittest discover -s scripts/vault/recovery -p 'test_*.py' -v
rm -rf "$T"
```

복원 시험만 돌릴 때는 `-p 'test_restore*.py'`를 쓴다. 플러그인 쪽 06C 시험(`plugin/tests/test_vault_restore_approval.py`)은 이 폴더의 `restore_fixture.restore`를 불러 쓴다.

## 06B 합성 복원에서 평문이 남지 않게 하는 방식

`restore_fixture.restore`는 키·직원·출처(`local`)를 인증한 뒤 잠근 빈 프로필(0700)에서 항목을 다시 대조한다. 이전 방식은 평문을 `items.pending`에 쓰고 `items.json`으로 연결했다. 그래서 강제 종료되면 다음 정리 실행 전까지 평문 파일이 남았다.

지금은 `test_copy.stage_private`만 평문을 디스크에 둔다.

1. `items.pending`을 `O_CREAT|O_EXCL|O_NOFOLLOW`, 0600으로 연다. 이때 파일은 비어 있다.
2. 소유자·모드·크기 0·링크 수 1을 확인하고 **내용을 쓰기 전에** 이름을 지운다(`unlink`). 지운 뒤 링크 수가 0인지 다시 확인한다.
3. 이름 없는 파일에 쓰고 같은 설명자로 다시 읽어 대조한다. 그 뒤 닫는다. 버릴 임시본이므로 `fsync`하지 않는다.

강제 종료(SIGKILL)되면 커널이 이름 없는 파일을 회수한다. 1과 2 사이에 종료되면 빈 0600 `items.pending` 하나가 남을 수 있다. 이 파일은 다음 실행의 `cleanup`이 지운다. 어느 시점에 종료돼도 평문이 든 이름 있는 파일은 0개다. `test_copy.verify_profile`의 임시 폴더 검증도 같은 함수를 쓴다.

시험 `test_restore_restart.py`가 확인하는 것:

- 단계 `empty`·`created`·`unlinked`·`partial`·`written`·`verified`마다 격리된 작업 프로세스를 멈춘다. 멈춘 동안과 SIGKILL 직후에 임시 루트 전체를 뒤진다. 평문 표식이 이름이나 내용에 든 파일이 0개여야 한다. 표식을 심은 파일은 검출되는지도 따로 시험한다.
- 매번 원본·백업·기기 등록부의 SHA-256, inode, 수정 시각, 모드가 그대로다. 폐기 기기와 활성 기기 상태도 그대로다.
- 잘못된 키와 손상된 사본은 `AUTH_FAILED`로 거절한다. 거절하기 전에 이전 잔여 프로필을 정리하고, 새 프로필은 만들지 않는다.

범위 밖:

- 파일 시스템 블록 수준의 잔여물. 이름 없는 파일이라도 커널이 쓰기 버퍼를 디스크에 내보냈을 수 있다. 이 부분은 볼륨 암호화(FileVault 등)에 맡긴다.
- 전원 손실, 실제 비밀값, 운영 프로필.
- `test_copy.restore_copy`. 이 함수는 "별도 사본으로 복원"을 시험하므로 평문 결과 파일을 만드는 것이 의도된 동작이다(06 이전 범위).

## 06A 조사: Hermes 공개 금고 내보내기·가져오기·백업·복원

조사일은 2026-12-19다. 대상은 `~/.hermes/hermes-agent`에 설치된 소스이며 읽기만 했다(태그 `v1.0.6`, 커밋 `bfc3c81`, 2026-12-16). 명령은 실행하지 않았다.

**결론: 금고 전용 공개 암호화 내보내기·가져오기·백업·복원 기능은 없다. 독립 복구 키도 없다.**

| 표면 | 근거 위치 | 내용 |
|---|---|---|
| CLI `hermes vault` | `hermes_cli/vault.py` `register_cli` | 하위 명령은 `add`·`list`·`rm`·`sources`·`key [migrate --to keychain\|file]`뿐이다. export·import·backup·restore가 없다. `key migrate`는 키 보관 위치만 옮긴다(파일 ↔ OS 키체인). |
| 금고 저장소 | `agent/vault_store.py` `VaultStore` | `vault.json.enc`를 `vault.key` 하나로 Fernet 암호화한다(`_fernet`, `_key`). 공개 내보내기나 복구 키 함수는 없다. `own_copied_key`는 프로필 복제 때 키체인 항목을 새로 만드는 내부 함수다. |
| 게이트웨이 메서드 | `apps/shared/src/gateway-contract.openrpc.json`(메서드 271개), `tests/hermes_cli/serve_handler_ledger.json` | 금고 메서드는 `vault.add`·`list`·`lock`·`preview.fill`·`remove`·`source.set`·`sources`·`unlock`·`update`뿐이다. 처리기 목록에서도 모두 `undecided`(legacy fallback, D3)로 분류돼 있다. `rollback.restore`는 작업 트리 체크포인트 복원이고, `session.export`·`pet.export`·`session.foreign.import`도 금고와 관계없다. |
| 플러그인 공개 API | `hermes_cli/data/plugin_api.json` | 금고 관련 항목은 `agent.vault_store:VaultItemMeta`와 `agent.vault_backends.base:LoginBackend` 두 개뿐이다. 둘 다 메타데이터·로그인 백엔드용이고 내보내기나 복원 기능은 없다. |
| 일반 백업 `hermes backup` / `hermes import` | `hermes_cli/subcommands/backup.py`, `hermes_cli/subcommands/import_cmd.py`, `hermes_cli/backup.py` 181~184행 | Hermes 홈 전체를 암호화하지 않은 ZIP으로 만든다. 암호·암호문 옵션이 없다. `vault.key`와 `vault.json.enc`를 비밀 파일로 분류해 함께 넣고, 복원할 때 0600으로 되돌린다. 직원(프로필) 단위나 금고 단위로 고를 수 없다. |
| 웹 대시보드 | `hermes_cli/web_routers/ops.py` `/api/ops/backup`, `transfer.py` `/api/ops/backup/chunk`·`/api/ops/transfer/restore`, `profiles.py` `/api/profiles/{name}/export` | 일반 백업 ZIP을 만들고 옮기는 기능이다. 공개 플러그인 API 목록에는 없다. 프로필 내보내기는 `vault/`를 일부러 뺀다(`apps/docs/content/en/user-guide/profile-distributions.md` 90행). |
| 공식 문서 | `apps/docs/content/en/user-guide/features/credential-vault.md` 170~182행, 232행 | 기본 파일 모드에서는 백업에 키와 금고가 같이 들어가 백업을 가진 사람이 복호화할 수 있다. 키체인 모드에서는 백업에 키가 빠진다. 키체인 항목을 잃으면 항목도 잃고, 복구는 "키체인 백업에서 항목 복원" 또는 처음부터 다시 시작뿐이다. |

판단:

- 일반 ZIP은 키와 암호문을 함께 담거나(파일 모드) 키를 아예 빼므로(키체인 모드) 독립 복구 키 요건을 채우지 못한다. 원본 파일 복사로 대신하지 않는다는 설계 5절 원칙에 따라 HEJO가 이 ZIP이나 `vault.key`·`vault.json.enc`를 직접 복사·복원하지 않는다.
- 금고 메서드는 아직 HEJO가 소비하는 공개 표면 목록(`plugin/hejo_app/hermes_surface.json`)에 없다. 처리기 목록에서도 `undecided`다.
- 이전 관측(observations 06A, 원격 v1.0.7과 HEAD `db23330`의 정적 검사)과 결론이 같다.

## 06A 제품화에 필요한 승인

1. **공식 기능 확보 또는 도입 제안**: Hermes가 금고 전용 암호화 내보내기·가져오기를 공개 표면(공개 플러그인 API 또는 `hermes-gateway-v1` 메서드)으로 제공해야 한다. 조건은 직원(프로필) 귀속, 독립 복구 키(또는 사용자 암호), 빈 대상 복원 검증이다. 그전까지 06A는 "핵심 경로 차단 유지"다. 관리자 자체 복구 안내만 한다.
2. **저장 위치 승인**: `$HERMES_HOME/hejo_app/vault_backups/<직원>/`를 개인 칸 새 저장 위치로 승인받아야 한다. 쓰기 주체는 `vault_recovery.py` 하나이고 권한은 0700/0600이다. 기본값은 예약 꺼짐, 하루 1회, 30일 보관, 마지막 검증본 보존이다. 정리·원복·구버전 원복 시 예약 정지 규칙도 함께 승인받는다. ARCHITECTURE의 개인 칸 목록과 AGENTS.md 구조 요약에도 추가가 필요하다.
3. **저장 구조 승인**: 기존 `vault_backup_policy` 표(스키마 버전 3 유지, 멱등 생성)를 제품 설정이 쓰는 것을 승인받아야 한다(설계 5절).
4. **계약 승인**: `docs/api-contract.md`에 백업 정책 조회·설정, 수동 백업, 미리보기, 빈 프로필 복원, 사본 목록·삭제 경로와 오류 형식을 정해야 한다. 소비할 Hermes 공개 기능도 `hermes_surface.json`에 등재해야 한다. 이것은 `contract:` 커밋 절차를 따른다.
5. **운영 적용**: 설치와 플러그인 갱신에는 별도 승인이 필요하다. 실제 키 복구와 기기 교체 확인은 사용자가 직접 해야 한다.
