# 직원별 CLI 상태 확인

**실행 전 주의**  [Bitwarden 공개 구현](https://github.com/bitwarden/clients/blob/3383e47dc0f51e4cd07218dc152f164ec6209db2/apps/cli/src/commands/status.command.ts#L48-L71)에서 `bw status`는 사용자 ID가 있으면 자동 해제 키로 잠금 해제를 시도한다. 설치 버전의 동작은 별도로 확인해야 한다. 상태 변경이 허용되지 않은 환경에서는 이 진단을 실행하지 않는다. 두 관리자 모두 `owner_match`만으로 항목 조회나 자동 입력을 허용하지 않는다.

서버 소유자가 직원의 동의를 받은 뒤 해당 직원의 전용 실행 환경에서 한 관리자씩 확인한다. 이 도구는 Apple Silicon Mac의 기본 Homebrew 설치 경로를 사용한다. 먼저 공식 배포본과 설치 경로를 확인한다.

직원 전용 환경이 이미 아래 조건을 만족할 때만 실행한다. 검사를 통과하려고 새 빈 설정 폴더를 만들거나 공용 계정 설정을 복사하지 않는다.

- 실제 직원의 `HERMES_HOME` 끝 두 경로가 `profiles/직원명`이어야 한다.
- 해당 직원이 사용하는 `OP_CONFIG_DIR`은 `$HERMES_HOME/onepassword`, `BITWARDENCLI_APPDATA_DIR`은 `$HERMES_HOME/bitwarden`의 실제 절대 경로여야 한다. 선택한 관리자만 검사한다. 직원 폴더와 설정 폴더는 실행 사용자 소유이며 다른 사용자 권한이 없어야 한다. 다른 직원 설정과 공유하거나 링크하지 않는다.

예시에서 atlas를 해당 직원명으로 바꾼다.

    python3 -I scripts/vault/managers/check_manager.py atlas onepassword
    python3 -I scripts/vault/managers/check_manager.py atlas bitwarden

1. 인증 전에 선택한 직원과 관리자에 해당하는 명령을 한 번 실행한다.
2. 인증이 필요하면 소유자가 공식 화면에서 직접 인증하고 같은 직원 환경에서 같은 명령을 다시 실행한다. 아래 사용자 ID 대조도 진행한다. 잠금 또는 만료 이후에는 처음부터 다시 확인한다.
3. HEJO에서 직원명을 대조하고 해당 관리자의 ‘인증 후 잠금 상태 확인’을 누른다. 앱은 계정 정보를 받지 않는다. 직원의 이전 목록을 비우고 두 관리자의 Hermes 상태를 다시 읽는다. CLI 상태와 다르면 직원 설정과 세션부터 점검한다.
4. 보관함에서 별도 동의 후 목록을 다시 조회한다. 실패하거나 항목이 없으면 계정 연결을 확인할 수 없다.

## 사용자 ID 대조

소유자가 서버 로컬 터미널에서 선택한 관리자 명령 하나만 실행한다.

    python3 -I scripts/vault/managers/check_manager.py atlas onepassword --verify-owner
    python3 -I scripts/vault/managers/check_manager.py atlas bitwarden --verify-owner

숨김 입력 안내가 뜨면 해당 직원에게 배정한 계정에서 미리 독립적으로 확인한 사용자 ID를 정확히 입력한다. [1Password CLI](https://developer.1password.com/docs/cli/reference/commands/whoami/)는 `user_uuid`를 사용한다. 조직의 `account_uuid`와 구분한다. [Bitwarden CLI](https://bitwarden.com/help/cli/#status)는 `userId`를 사용한다. ID를 알 수 없으면 중단한다. 현재 검사 대상에서 막 읽은 값을 그대로 넣으면 잘못된 계정을 구별할 수 없다.

명령 인자·환경 변수·채팅·앱에 ID를 넣지 않는다. 도구는 입력한 ID를 CLI에 전달하거나 출력·저장하지 않는다. 비밀번호와 세션 토큰은 입력하지 않는다. 표준 입출력과 오류 출력은 실행 사용자 소유의 같은 전경 터미널이어야 한다. SSH 환경 표시가 있으면 중단한다. 환경 표시가 제거된 원격 세션이나 터미널 녹화는 감지할 수 없으므로 직접 관리하는 로컬 터미널에서만 실행한다.

## 결과

| 출력 | 의미와 조치 |
| --- | --- |
| invalid_selection | 직원·전용 설정 경로·권한 확인 필요. CLI 호출 없음 |
| missing | 설치 경로와 실행 환경 확인 필요 |
| unknown | 오류·시간 초과·예상 밖 응답. 인증 여부 확인 불가 |
| no_account | 1Password CLI에서 계정을 찾지 못함 |
| unauthenticated | Bitwarden CLI가 미인증을 보고함 |
| locked / unlocked | Bitwarden CLI가 보고한 잠금 상태 |
| cli_identity | 1Password CLI가 현재 사용자 계정 정보를 반환함 |
| owner_match | 선택한 CLI의 사용자 ID 일치. 잠긴 Bitwarden에서도 일치할 수 있음 |
| owner_mismatch | 사용자 ID 불일치. 목록 조회를 중단하고 직원 설정과 계정 확인 필요 |
| tty_required | 로컬 터미널 조건 미충족. CLI 호출 없음 |
| input_failed | 숨김 입력 실패·취소 또는 사용자 ID 형식 오류. CLI 호출 없음 |

기본 명령에서 종료 코드 0은 상태 판독 성공을 뜻한다. `--verify-owner`에서는 `owner_match`만 종료 코드 0이다. 다른 결과라면 계정을 확인할 때까지 목록을 조회하지 않는다. ID 일치만으로 로그인 세션의 유효성이나 Hermes의 실제 항목 접근 권한을 확인할 수 없다.

실행할 때마다 `op whoami` 또는 `bw status`를 최대 한 번 호출하며 CLI가 설정 파일을 초기화할 수 있다. 공용 데스크톱 연동과 셸의 세션 토큰을 전달하지 않으므로 기존 세션과 결과가 다를 수 있다.

## 계정과 공유 범위의 추가 확인 조건

아래는 직원별 직접 연결을 위한 검증 조건이다. 현재 도구는 사용자 ID까지만 비교하며 다음 권한 조회를 실행하지 않는다.

|관리자|직원별 계정 확인|공유 범위 확인|
|---|---|---|
|1Password|[설정 폴더](https://developer.1password.com/docs/cli/environment-variables/)와 [계정 선택](https://developer.1password.com/docs/cli/sign-in-manually/)은 별개다. 매 호출에 배정된 계정을 명시하고 `whoami`의 계정 ID와 사용자 ID를 모두 독립적인 배정 정보와 비교한다.|[금고 명령](https://developer.1password.com/docs/cli/reference/management-commands/vault/)의 `vault list`로 후보를 확인한다. 허용된 금고 ID별로 `vault user list`와 `vault group list`, 실제 그룹 소속과 유효 권한을 구분한다.|
|Bitwarden|[직원별 데이터 폴더와 상태](https://bitwarden.com/help/cli/)에서 배정 서버와 사용자 ID, 인증·잠금 상태를 각각 확인한다. 서버 정보가 비어 있으면 임의로 기본 서버를 선택하지 않는다.|[조직 및 컬렉션 목록](https://bitwarden.com/help/cli/#list)에서 조직 ID와 컬렉션 ID를 함께 대조한다. 전체 컬렉션 목록은 여러 조직을 포함할 수 있다. [공유 권한](https://bitwarden.com/help/collection-permissions/)과 직원별 허용 범위가 모두 확인된 경우에만 해당 작업을 허용한다.|

계정 정보, 서버, 권한이 누락되거나 바뀌면 이전 항목 선택과 승인을 폐기하고 재확인한다. 공유 목록을 볼 권한이 없으면 범위 미확인으로 처리한다. 항목 전체를 출력하거나 다른 관리자에서 같은 도메인의 항목을 대신 선택하지 않는다.

## 05A 합성 응답 시험

임시 HOME과 HERMES_HOME에서 저장소 루트 기준으로 `python3 -IB -m unittest discover -s scripts/vault/managers -p 'test_binding*.py' -v`를 실행한다. 공식 CLI를 호출하지 않는다.

`binding_fixture.py`는 직원 배정 정보와 합성 응답을 분리한다. 기존 진단의 사용자 ID 비교를 통과한 뒤에도 1Password 계정과 금고, Bitwarden 서버와 조직 및 컬렉션을 대조한다. 이번 시험은 배정된 단일 금고 또는 단일 컬렉션으로 한정한다. 컬렉션이 여럿이거나 중복되면 거절한다.

선택 시점의 배정과 권한 버전을 고정한다. 조회 전 검증 실패 시 조회 호출은 0회다. 조회 응답 자체와 반환 직전 검증에서 변경이 발견되면 참조를 폐기한다. 선택은 한 번만 사용하며 권한 복원 후에도 새 선택이 필요하다. 성공 시 가상 항목 참조만 반환한다.

`revision`, `unlocked`, `canRead`와 범위 정보는 시험에서 제공하는 증거다. 실제 CLI 응답에서 이 정보를 모두 얻을 수 있다고 가정하지 않는다. 관측 사이의 변경을 감지하려면 배정 또는 권한이 변경될 때마다 버전도 바뀌어야 한다.

### 같은 도메인의 후보 선택

`item_choices`는 합성 배정 목록에서 요청 직원과 허용된 HTTPS 출처가 일치하는 후보만 추린다. 같은 출처와 배정 범위에 동일 항목이 중복되면 버전이 달라도 모두 제외한다. `choose_item`은 후보가 하나여도 출처와 전체 배정을 명시해야 한다. 선택 정보는 시험 내부 비교용이며 화면이나 모델에 전달하지 않는다.

목록 순서가 바뀌어도 선택한 행의 검사와 조회만 호출한다. 행 또는 조회 경로 교체, 잠금, 시간 초과, 조회 중 출처 변경 시 다른 후보를 시도하지 않는다. 한 번 사용한 조회 함수는 실패 후에도 다시 쓸 수 없다. 이 시험은 브라우저의 실제 출처 증명이나 사용자 승인 서명을 다루지 않는다.

## 05B 재인증과 재연결

위의 합성 응답 시험 명령에 `test_binding_reconnect.py`와 `test_binding_delayed.py`가 포함된다. `Connections`는 직원과 관리자 조합당 가상 항목 하나를 사용한다. 재인증 시작과 동시에 이전 연결을 무효화한다. 동일 계정과 동일 항목으로 돌아와도 연결마다 새 객체를 부여해 기존 선택과 지연 응답을 구분한다. 인증 도중 연결이 해제되거나 교체되면 늦게 도착한 인증 결과로 연결을 복구할 수 없다.

공유 잠금은 연결 상태를 읽고 갱신할 때만 사용한다. 시험은 별도 스레드에서 조회 응답을 보류한 동안 다른 관리자 조회를 완료하고, 이후 보류한 응답을 풀어 폐기를 확인한다. 한 프로세스 안의 합성 시험이며 실제 세션 폐기, 프로세스 간 동기화, 승인 서명과 자동 입력은 다루지 않는다.

### 05B 헤드 입력 승인과 선택 연결

`fill_fixture.py`는 기존 `signing_data_v2`의 `password.fill` 형식을 사용한다. 서명의 `generation`은 직원 실행 세대다. 외부 관리자 연결은 요청마다 새로 만든 `itemRef`와 함께 메모리에 고정한 선택으로 확인한다. 연결이 바뀌면 같은 항목에도 새 선택과 새 승인이 필요하다. 검증과 조회 전후에 연결과 대상, 만료를 대조한다. 가상 입력에는 항목 식별자만 전달한다.

위의 합성 응답 시험은 검증 함수를 대역으로 사용한다. 별도로 임시 HOME과 HERMES_HOME에서 `plugin/.venv/bin/python -IB scripts/vault/managers/test_fill_signature.py -v`를 실행하면 임시 P-256 기기와 `VaultDevices.verify`를 사용한다. 실제 헤드 큐, Mac 본인 인증, 브라우저 입력, 최종 확인과 외부 쓰기의 원자성은 이 시험 범위 밖이다.

### 05B 연결 변경과 입력 순서

`Connections`는 직원·관리자 조합별 잠금을 연결 해제 후에도 유지한다. 연결 해제와 재인증 시작·완료가 가상 입력과 같은 잠금을 사용한다. 변경이 먼저 반영되면 이전 승인으로 입력할 수 없다. 입력이 먼저 잠금을 얻으면 대상·만료·선택·연결을 다시 확인하고 동기 입력이 끝난 뒤 변경을 허용한다. 다른 직원 또는 관리자는 별도로 진행한다.

가상 입력 함수와 잠금 안에서 호출하는 대상·시간 확인 함수는 같은 연결의 변경 함수를 다시 호출하지 않아야 한다. 단일 프로세스에서 이 경로를 거치는 변경만 순서를 보장한다. 지연 실행되는 외부 쓰기, 브라우저 자체 탐색, 관리자에서 직접 변경한 권한은 별도 보호가 필요하다.

## 제품 모듈 연결 (plugin/hejo_app/vault_cli.py)

이 폴더의 진단 도구와 합성 시험에서 정한 규칙을 제품 모듈 `vault_cli.py`가 이어받는다. 진단 도구는 그대로 소유자 수동 점검용으로 남긴다.

- `ManagerCLI(manager, profile, *, home, binary, account, expected_user, scope, session, runner, clock, timeout)`: 한 직원·한 관리자 연결이다. 매 호출 전에 직원 홈(`profiles/직원명`)과 전용 설정 폴더(`$HERMES_HOME/onepassword`, `$HERMES_HOME/bitwarden`)가 실행 사용자 전용인지 다시 확인하고, 아니면 CLI를 부르지 않는다. 환경은 `HOME`·`HERMES_HOME`·설정 폴더 변수·최소 `PATH`만 넘긴다. 1Password는 `OP_BIOMETRIC_UNLOCK_ENABLED=false`로 공용 데스크톱 연동을 끈다.
- `status()`: `op whoami --format=json` 또는 `bw status`를 한 번 부른다. 상태는 connected·locked·signed_out·reauth_required·missing·error다. 계정은 프로세스 소금으로 만든 불투명 해시(`acct_…`)로만 돌려준다. 처음 연결된 계정을 고정하고, 연결 중 계정이 바뀌거나 세션이 만료·해제되면 reauth_required로 바꾸고 이전 참조를 폐기한다. `expected_user`를 주면 배정된 사용자 ID와도 대조한다.
- `list_items()`, `search(origin)`: 1Password는 `op item list --categories Login --format=json`, Bitwarden은 `bw list items [--search 호스트]`를 쓴다. 정확한 HTTPS 출처(호스트와 포트 완전 일치)만 맞춘다. 하위 도메인·유사 도메인·HTTP는 맞지 않는다. 같은 출처 항목이 여럿이면 모두 돌려주고 고르지 않는다. 결과는 `itemRef`(`op:`·`bw:` 접두사의 불투명 값, 세대마다 새로 발급)·라벨·출처만 담는다. `scope`를 주면 1Password `--vault`, Bitwarden `--collectionid`로 좁히고 응답도 다시 거른다.
- `disconnect()`: 세대 번호를 올리고 계정 고정과 참조를 지운다. 해제 전에 시작한 호출의 늦은 결과는 버린다.
- `read_field(manager, profile, item_ref, field)`(모듈 함수, plan 6.1 규약): `register(cli)`로 등록한 같은 직원·관리자 연결에서만 찾는다. 읽기 직전에 계정과 세대를 다시 확인한다. 1Password는 `op item get ID --vault 금고 --fields label=필드 --reveal`(OTP는 `--otp`), Bitwarden은 `bw get 필드 ID`로 표준 출력 파이프에서 단일 필드만 미리 잡은 bytearray에 읽는다. 계정 불일치·잠김·재인증 필요·다른 직원 참조면 None이다. 세션 토큰은 CLI가 문서로 요구하는 환경 변수(`BW_SESSION`, `OP_SESSION_계정`)로만 넘기고 기록하지 않는다. 값·식별자는 로그·예외·repr에 넣지 않는다.

시험: 저장소 루트에서 `cd plugin && uv run --frozen pytest -q tests/test_vault_cli.py`. 시험은 tmp_path에 만든 가짜 `op`·`bw`와 임시 HOME·HERMES_HOME만 쓴다.

알려진 한계: Bitwarden CLI에는 비밀 없는 목록 명령이 없어 `bw list items` 출력에 비밀 필드가 섞인다. 모듈은 출력 버퍼를 파싱 직후 덮어쓰지만 JSON 파싱 중 만든 파이썬 문자열 사본은 지울 수 없다. 세션 토큰을 환경 변수 문자열로 바꿀 때의 사본도 같다.

## 남은 실계정 확인 (사용자 로그인 필요)

아래는 가짜 CLI로 확인할 수 없고, 소유자가 직원 전용 설정 폴더에서 공식 로그인·잠금 해제를 직접 한 뒤에만 확인할 수 있다. 확인 전에는 실사용 판정을 하지 않는다.

1. 설치된 `op`·`bw` 버전의 실제 출력 형식: `op whoami`의 `user_uuid`·`account_uuid`, `op item list`의 `category`·`vault.id`·`urls[].href`, `bw status`의 `status`·`userId`·`serverUrl`, `bw list items`의 `type`·`login.uris[].uri`·`collectionIds`.
2. 오류 문구 분류: 1Password 세션 만료·미로그인·계정 없음, Bitwarden `Vault is locked.`·`You are not logged in.`가 설치 버전에서 이 모듈의 상태 분류와 맞는지.
3. 1Password `--reveal` 지원 여부(구버전은 거절)와 `--fields label=password`가 정확히 한 값만 내는지. 같은 라벨 필드가 여럿인 항목의 동작.
4. 1Password 수동 로그인 세션 변수 이름(`OP_SESSION_계정`)과 `--account` 값의 대응, Bitwarden `BW_SESSION` 전달로 잠금 해제 상태가 유지되는지.
5. `bw list items --search`가 출처 대소문자와 관계없이 후보를 빠짐없이 돌려주는지. 빠지면 같은 도메인 후보 누락이 생긴다.
6. 직원 둘을 각각 다른 계정으로 로그인한 상태에서 다른 직원 항목이 0개인지, 연결 중 계정 교체 시 reauth_required로 바뀌는지.
